#!/usr/bin/env python3
"""Generate the wgpu* imports of the wasm2c host (build/w2c/wgpu_imports.c) from wgpu-mojo's webgpu_layout.json.

    python3 scripts/w2c_wgpu_gen.py LAYOUT.json APP_H OUT.c

The module's wgpu* imports mirror webgpu.h; under wasm64 every struct has the same layout as on a 64-bit native host
(webgpu_layout.json gives each field's offset and kind), so a descriptor only differs from the native one in its
pointer values, which are offsets into linear memory. A struct that holds pointers (kind p or sv, a chain, or a nested
struct that does) is copied into a per-call arena and its pointers are rebased (or, for pointers to such structs,
converted in turn); a pointer to data without pointers (bytes, u32 arrays, handle arrays, plain structs) is rebased
and passed as it is. Handles are the native object pointers themselves. Hand-written: callbacks (queued and delivered
inside wgpuInstanceProcessEvents, as the web host does), mapped ranges (shadow copies in linear memory), adapter info,
and the surface (headless: an offscreen texture the app renders into; see shell/native/w2c_wgpu.c).
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

HAND = {  # written by hand in shell/native/w2c_wgpu.c
    "wgpuInstanceRequestAdapter", "wgpuAdapterRequestDevice", "wgpuBufferMapAsync", "wgpuInstanceProcessEvents",
    "wgpuBufferGetMappedRange", "wgpuBufferGetConstMappedRange", "wgpuBufferUnmap", "wgpuAdapterGetInfo",
    "wgpuInstanceCreateSurface", "wgpuSurfaceGetCapabilities", "wgpuSurfaceConfigure", "wgpuSurfaceGetCurrentTexture",
    "wgpuSurfaceRelease", "wgpuSurfaceUnconfigure", "wgpuSurfaceCapabilitiesFreeMembers", "wgpuBufferRelease",
}
OPAQUE_P = {"userdata1", "userdata2", "callback"}  # left as they are (CallbackInfo structs are converted by hand)
SCALAR_KINDS = {"u32", "i32", "u64", "f32", "f64", "u16", "u8", "h"}


def count_field(name: str) -> str:
    return name[:-3] + "yCount" if name.endswith("ies") else name[:-1] + "Count"


def pointee(t: str) -> str:
    return re.sub(r"\b(const|WGPU_NULLABLE)\b", "", t).replace("*", "").strip()


class Gen:
    def __init__(self, layout: dict):
        self.s = layout["structs"]
        self.f = layout["functions"]
        self.stypes = layout["stypes"]
        self._deep: dict[str, bool] = {}

    def deep(self, name: str) -> bool:
        """Does a copy of this struct need fixing (it holds a pointer, string view or chain)?"""
        if name not in self._deep:
            self._deep[name] = False
            d = False
            for fl in self.s[name]["fields"]:
                k = fl["k"]
                if k == "sv" or (k == "p" and fl["n"] not in OPAQUE_P) or (k.startswith("s:") and self.deep(k[2:])):
                    d = True
            self._deep[name] = d
        return self._deep[name]

    def fix_fn(self, name: str) -> list[str]:
        st = self.s[name]
        out = [f"void fix_{name}(u8* d) {{", "  (void)d;"]
        if name.endswith("CallbackInfo"):
            out.append(f'  (void)0; /* {name}: converted by hand where a function takes it */')
        fields = {fl["n"]: fl for fl in st["fields"]}
        for fl in st["fields"]:
            k, n, off, t = fl["k"], fl["n"], fl["off"], fl["t"]
            at = f"(d + {off})"
            if k == "sv":
                out.append(f"  fix_sv({at});")
            elif k.startswith("s:") and self.deep(k[2:]):
                out.append(f"  fix_{k[2:]}({at});")
            elif k == "p" and n not in OPAQUE_P:
                tgt = pointee(t)
                if "WGPUChainedStruct" in t:
                    out.append(f"  *(void**){at} = chain(*(u64*){at});")
                elif tgt in self.s and self.deep(tgt):
                    cf = count_field(n)
                    if cf in fields:
                        cfl = fields[cf]
                        ctype = "u64" if cfl["k"] == "u64" else "u32"
                        out.append(f"  *(void**){at} = conv_array(*(u64*){at}, (u64)*({ctype}*)(d + {cfl['off']}), "
                                   f"{self.s[tgt]['size']}, fix_{tgt});")
                    else:
                        out.append(f"  *(void**){at} = conv_array(*(u64*){at}, 1, {self.s[tgt]['size']}, fix_{tgt});")
                else:
                    out.append(f"  *(void**){at} = rebase(*(u64*){at});")
        out.append("}")
        return out

    def wrapper(self, fn: str, ret_c: str, wasm_params: list[str]) -> list[str]:
        spec = self.f[fn]
        params = spec["params"]
        if len(params) != len(wasm_params):
            raise SystemExit(f"{fn}: {len(params)} webgpu.h params, {len(wasm_params)} wasm params")
        args = [f"{t} a{i}" for i, t in enumerate(wasm_params)]
        sig = f"{ret_c} w2c_env_{fn}(struct w2c_env* env{', ' + ', '.join(args) if args else ''})"
        out = [f"{sig} {{", "  (void)env;", "  arena_reset();"]
        call = []
        for i, p in enumerate(params):
            t = p["t"]
            a = f"a{i}"
            tgt = pointee(t)
            if "*" in t:
                if "const" not in t:
                    raise SystemExit(f"{fn}: output parameter {t} needs a hand-written import")
                if tgt in self.s and self.deep(tgt):
                    call.append(f"({t})conv_array({a}, 1, {self.s[tgt]['size']}, fix_{tgt})")
                else:
                    call.append(f"({t})rebase({a})")
            elif t in self.s:
                raise SystemExit(f"{fn}: struct {t} by value needs a hand-written import")
            elif wasm_params[i] == "u64" and t not in ("uint64_t", "size_t"):
                call.append(f"({t})(uintptr_t){a}")  # a handle
            else:
                call.append(f"({t}){a}")
        body = f"{fn}({', '.join(call)})"
        r = spec["ret"]
        if ret_c == "void":
            out.append(f"  {body};")
        elif r == "WGPUFuture":
            out.append(f"  return {body}.id;")
        elif ret_c == "u64":
            out.append(f"  return (u64)(uintptr_t){body};")
        else:
            out.append(f"  return (u32){body};")
        out.append("}")
        return out


def main() -> int:
    layout_p, app_h, out_c = map(Path, sys.argv[1:4])
    g = Gen(json.loads(layout_p.read_text()))
    pat = re.compile(r"^(\w+) w2c_env_(wgpu\w+)\(struct w2c_env\*((?:, \w+)*)\);$", re.M)
    imports = [(m.group(1), m.group(2), [p.strip() for p in m.group(3).split(",") if p.strip()])
               for m in pat.finditer(app_h.read_text())]
    lines = ["/* Generated by scripts/w2c_wgpu_gen.py from wgpu-mojo's web/webgpu_layout.json. Do not edit. */",
             '#include "w2c_wgpu.h"', ""]
    deep = [n for n in g.s if g.deep(n)]
    lines += [f"void fix_{n}(u8* d);" for n in deep] + [""]
    for n in deep:
        lines += g.fix_fn(n) + [""]
    # chain(): sType -> the struct to copy and fix
    lines += ["void* chain(u64 off) {", "  if (!off) return NULL;", "  u32 st = *(u32*)wasm_at(off + 8);", "  switch (st) {"]
    for name, v in sorted(g.stypes.items(), key=lambda x: x[1]):
        sn = "WGPU" + name
        if sn in g.s:
            fx = f"fix_{sn}" if g.deep(sn) else "NULL"
            lines.append(f"    case {v}: return conv_array(off, 1, {g.s[sn]['size']}, {fx});")
    lines += ['    default: fprintf(stderr, "w2c wgpu: unknown sType %u in a chain\\n", st); return NULL;', "  }", "}", ""]
    done = []
    for ret, fn, wp in imports:
        if fn in HAND:
            continue
        lines += g.wrapper(fn, ret, wp) + [""]
        done.append(fn)
    out_c.write_text("\n".join(lines) + "\n")
    print(f"w2c_wgpu_gen: {len(done)} generated, {len([i for i in imports if i[1] in HAND])} hand-written, "
          f"{len(deep)} structs fixed by copy")
    return 0


if __name__ == "__main__":
    sys.exit(main())
