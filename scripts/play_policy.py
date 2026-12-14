#!/usr/bin/env python3
"""Play policy gate (ludens-engine #23, E18): what the shipped bundle can do, checked by machine.

Google Play forbids an app to download executable code (dex, native libraries) from anywhere but Play, except code that
runs in a virtual machine or interpreter and reaches Android only indirectly (Device and Network Abuse policy). A game
here is a wasm module run by the shell; it reaches the world only through its imports, so the imports are the policy
surface. Three checks:

    python3 scripts/play_policy.py imports build/app.wasm [more.wasm ...]
        every import of each module is in shell/imports.allow; an allowed `os_*` name never names a forbidden ability
        (running commands, loading code, installing, raw paths)
    python3 scripts/play_policy.py aab build/android/ludens-release.aab [--report out.json]
        the native libraries are exactly shell/android/aab_libs.allow; no dex code calls a code loader
        (DexClassLoader, PathClassLoader, InMemoryDexClassLoader, DexFile, System.load, Runtime.load) except the
        callers listed in shell/android/code_loading.allow with a reason; every native library's LOAD segments are
        aligned to 16 KB (Play: target API 35 and later); THIRD_PARTY_NOTICES.txt is in the assets with sections (listing the
        com.google.android.gms artifacts when the dex uses Play services) and libludens.so loads it for the licenses screen (#370)
    python3 scripts/play_policy.py --selftest
        each check must fail on an injected violation: an import outside the list, an `os_exec` import, an unexpected
        .so, a DexClassLoader call, a 4 KB-aligned library

Standard library only: the wasm import section, the dex call graph (invoke instructions of every method) and the ELF
program headers are read here, so the gate needs neither the SDK nor the NDK. `scripts/check_layout.py` (R9) reads the
import list with `read_allow` from this file."""
import argparse
import fnmatch
import json
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IMPORTS_ALLOW = ROOT / "shell/imports.allow"
LIBS_ALLOW = ROOT / "shell/android/aab_libs.allow"
LOADING_ALLOW = ROOT / "shell/android/code_loading.allow"
PAGE_16K = 16384

FORBIDDEN_OS_WORDS = ("exec", "spawn", "system", "shell", "dlopen", "load_lib", "load_code", "install", "abs_path", "chmod")
"""Words an `os_*` import may not contain, whatever the list says: the host never runs a command, loads code, installs a
package or reaches a path outside the app's storage (shell/web/os_host.mjs, w2c_android_os.c)."""

CODE_LOADERS = {
    "Ldalvik/system/DexClassLoader;-><init>": "loads dex from a file",
    "Ldalvik/system/PathClassLoader;-><init>": "loads dex from a path",
    "Ldalvik/system/InMemoryDexClassLoader;-><init>": "loads dex from memory",
    "Ldalvik/system/BaseDexClassLoader;-><init>": "loads dex",
    "Ldalvik/system/DexFile;-><init>": "opens a dex file",
    "Ldalvik/system/DexFile;->loadDex": "opens a dex file",
    "Ljava/lang/System;->load": "loads a native library from a path",
    "Ljava/lang/Runtime;->load": "loads a native library from a path",
}
"""Calls that load code. `System.loadLibrary` (a library inside the APK, by name) is not one of them."""


# ---- allow files -----------------------------------------------------------------------------------------------------


def read_allow(path: Path) -> list[tuple[str, str]]:
    """Entries of an allow file: one per line, `pattern  # reason`; `#` lines and blank lines are skipped. Returns
    (pattern, reason) pairs; the pattern may hold fnmatch wildcards."""
    out = []
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        pat, _, why = line.partition("#")
        out.append((pat.strip(), why.strip()))
    return out


def allowed(name: str, entries: list[tuple[str, str]]) -> bool:
    return any(fnmatch.fnmatchcase(name, p) for p, _ in entries)


def forbidden_os_name(name: str) -> str:
    """The forbidden word in an os_* name, or ""."""
    if not name.startswith("os_"):
        return ""
    return next((w for w in FORBIDDEN_OS_WORDS if w in name), "")


# ---- wasm ------------------------------------------------------------------------------------------------------------


def _leb(b: bytes, i: int) -> tuple[int, int]:
    r = s = 0
    while True:
        x = b[i]
        i += 1
        r |= (x & 0x7F) << s
        s += 7
        if x < 0x80:
            return r, i


def _limits(b: bytes, i: int) -> int:
    flags = b[i]
    _, i = _leb(b, i + 1)
    if flags & 1:
        _, i = _leb(b, i)
    return i


def wasm_imports(data: bytes) -> list[tuple[str, str, int]]:
    """(module, name, kind) of every import; kind 0 function, 1 table, 2 memory, 3 global, 4 tag."""
    if data[:4] != b"\0asm":
        raise ValueError("not a wasm module")
    out = []
    i = 8
    while i < len(data):
        sid = data[i]
        size, i = _leb(data, i + 1)
        end = i + size
        if sid == 2:
            n, i = _leb(data, i)
            for _ in range(n):
                ml, i = _leb(data, i)
                mod = data[i:i + ml].decode()
                i += ml
                nl, i = _leb(data, i)
                name = data[i:i + nl].decode()
                i += nl
                kind = data[i]
                i += 1
                if kind == 0:
                    _, i = _leb(data, i)
                elif kind == 1:
                    i = _limits(data, i + 1)
                elif kind == 2:
                    i = _limits(data, i)
                elif kind == 3:
                    i += 2
                elif kind == 4:
                    _, i = _leb(data, i + 1)
                out.append((mod, name, kind))
            return out
        i = end
    return out


def check_imports(wasm: Path, allow: list[tuple[str, str]]) -> tuple[list[str], list[str]]:
    """(problems, the imports) of one module. An import is `module.name` in the list."""
    problems = []
    names = []
    for mod, name, _ in wasm_imports(wasm.read_bytes()):
        full = f"{mod}.{name}"
        names.append(full)
        if not allowed(full, allow):
            problems.append(f"{wasm.name}: import {full} is not in {IMPORTS_ALLOW.relative_to(ROOT)}")
        w = forbidden_os_name(name)
        if w:
            problems.append(f"{wasm.name}: import {full} names a forbidden ability ({w})")
    return problems, names


def check_allow_file(entries: list[tuple[str, str]]) -> list[str]:
    """The list itself: every entry has a reason, and no os_* entry names a forbidden ability."""
    problems = []
    for pat, why in entries:
        if not why:
            problems.append(f"{IMPORTS_ALLOW.relative_to(ROOT)}: `{pat}` has no reason (`pattern  # why`)")
        name = pat.partition(".")[2]
        w = forbidden_os_name(name)
        if w:
            problems.append(f"{IMPORTS_ALLOW.relative_to(ROOT)}: `{pat}` names a forbidden ability ({w})")
    return problems


# ---- dex -------------------------------------------------------------------------------------------------------------

# Code units per Dalvik opcode (source.android.com/docs/core/runtime/dalvik-bytecode), by opcode byte.
_WIDTH = [1] * 256
for _ops, _w in (((0x02, 0x05, 0x08), 2), ((0x03, 0x06, 0x09), 3), ((0x13, 0x15, 0x16, 0x19, 0x1A, 0x1C, 0x1F, 0x20, 0x22, 0x23, 0x29), 2),
                 ((0x14, 0x17, 0x1B, 0x24, 0x25, 0x26, 0x2A, 0x2B, 0x2C), 3), ((0x18,), 5), ((0xFA, 0xFB), 4), ((0xFC, 0xFD), 3),
                 ((0xFE, 0xFF), 2)):
    for _o in _ops:
        _WIDTH[_o] = _w
for _lo, _hi, _w in ((0x2D, 0x3D, 2), (0x44, 0x6D, 2), (0x6E, 0x72, 3), (0x74, 0x78, 3), (0x90, 0xAF, 2), (0xD0, 0xE2, 2)):
    for _o in range(_lo, _hi + 1):
        _WIDTH[_o] = _w
_INVOKES = set(range(0x6E, 0x73)) | set(range(0x74, 0x79)) | {0xFA, 0xFB}


class Dex:
    def __init__(self, data: bytes):
        if not data.startswith(b"dex\n"):
            raise ValueError("not a dex file")
        self.d = data
        u = lambda o: struct.unpack_from("<I", data, o)[0]  # noqa: E731
        self.n_str, self.o_str = u(0x38), u(0x3C)
        self.n_type, self.o_type = u(0x40), u(0x44)
        self.n_meth, self.o_meth = u(0x58), u(0x5C)
        self.n_cls, self.o_cls = u(0x60), u(0x64)
        self._strs: dict[int, str] = {}

    def string(self, i: int) -> str:
        if i not in self._strs:
            off = struct.unpack_from("<I", self.d, self.o_str + 4 * i)[0]
            _, p = _leb(self.d, off)
            end = self.d.index(b"\0", p)
            self._strs[i] = self.d[p:end].decode("utf-8", "replace")
        return self._strs[i]

    def type(self, i: int) -> str:
        return self.string(struct.unpack_from("<I", self.d, self.o_type + 4 * i)[0])

    def method(self, i: int) -> str:
        cls, _, name = struct.unpack_from("<HHI", self.d, self.o_meth + 8 * i)
        return f"{self.type(cls)}->{self.string(name)}"

    def calls(self, targets: set[int]):
        """(caller class, caller method, callee index) for every invoke of a method index in `targets`."""
        d = self.d
        for c in range(self.n_cls):
            cls_idx, _, _, _, _, _, data_off, _ = struct.unpack_from("<8I", d, self.o_cls + 32 * c)
            if data_off == 0:
                continue
            p = data_off
            sf, p = _leb(d, p)
            inf, p = _leb(d, p)
            dm, p = _leb(d, p)
            vm, p = _leb(d, p)
            for _ in range(2 * (sf + inf)):
                _, p = _leb(d, p)
            for count in (dm, vm):
                midx = 0
                for _ in range(count):
                    diff, p = _leb(d, p)
                    _, p = _leb(d, p)
                    code, p = _leb(d, p)
                    midx += diff
                    if code:
                        for callee in self._invokes(code, targets):
                            yield self.type(cls_idx), midx, callee

    def _invokes(self, code: int, targets: set[int]):
        d = self.d
        n = struct.unpack_from("<I", d, code + 12)[0]
        base = code + 16
        pc = 0
        while pc < n:
            unit = struct.unpack_from("<H", d, base + 2 * pc)[0]
            op = unit & 0xFF
            if op == 0 and unit != 0:  # a payload: packed-switch, sparse-switch, fill-array-data
                if unit == 0x0100:
                    pc += struct.unpack_from("<H", d, base + 2 * pc + 2)[0] * 2 + 4
                elif unit == 0x0200:
                    pc += struct.unpack_from("<H", d, base + 2 * pc + 2)[0] * 4 + 2
                elif unit == 0x0300:
                    width = struct.unpack_from("<H", d, base + 2 * pc + 2)[0]
                    size = struct.unpack_from("<I", d, base + 2 * pc + 4)[0]
                    pc += (size * width + 1) // 2 + 4
                else:
                    pc += 1
                continue
            if op in _INVOKES:
                m = struct.unpack_from("<H", d, base + 2 * pc + 2)[0]
                if m in targets:
                    yield m
            pc += _WIDTH[op]


def code_loader_calls(dex: Dex) -> list[tuple[str, str]]:
    """(caller class, loader) for every call of a CODE_LOADERS method in the dex."""
    targets = {}
    for i in range(dex.n_meth):
        m = dex.method(i)
        if m in CODE_LOADERS:  # exact: System->loadLibrary is not System->load
            targets[i] = m
    found = []
    for caller, _, callee in dex.calls(set(targets)):
        found.append((caller, targets[callee]))
    return found


# ---- ELF -------------------------------------------------------------------------------------------------------------


def load_alignment(so: bytes) -> int:
    """The smallest p_align of the PT_LOAD segments of a 64- or 32-bit little-endian ELF (0: none)."""
    if so[:4] != b"\x7fELF":
        raise ValueError("not an ELF file")
    is64 = so[4] == 2
    if is64:
        phoff, = struct.unpack_from("<Q", so, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", so, 0x36)
    else:
        phoff, = struct.unpack_from("<I", so, 0x1C)
        phentsize, phnum = struct.unpack_from("<HH", so, 0x2A)
    aligns = []
    for k in range(phnum):
        o = phoff + k * phentsize
        if struct.unpack_from("<I", so, o)[0] != 1:  # PT_LOAD
            continue
        aligns.append(struct.unpack_from("<Q", so, o + 48)[0] if is64 else struct.unpack_from("<I", so, o + 28)[0])
    return min(aligns) if aligns else 0


# ---- the bundle ------------------------------------------------------------------------------------------------------


PROGUARD_MAP = "BUNDLE-METADATA/com.android.tools.build.obfuscation/proguard.map"


def class_names(proguard_map: str) -> dict[str, str]:
    """R8's map (kept in the bundle) from shrunk class name to the source one: `com.x.Y -> a.b:` lines."""
    out = {}
    for line in proguard_map.splitlines():
        if line and not line[0].isspace() and line.endswith(":") and " -> " in line:
            orig, _, obf = line[:-1].partition(" -> ")
            out[obf] = orig
    return out


def java_name(descriptor: str, names: dict[str, str]) -> str:
    """`Lgq2;` -> the source class name through R8's map (as it is when not renamed)."""
    plain = descriptor[1:-1].replace("/", ".") if descriptor.startswith("L") and descriptor.endswith(";") else descriptor
    return names.get(plain, plain)


def check_aab(aab: Path, libs_allow: list[tuple[str, str]], loading_allow: list[tuple[str, str]]) -> dict:
    """An allow entry of `loading_allow` matches `<caller class> <loader>`, the caller as named in the source (R8's map
    in the bundle undoes the renaming), e.g. `com.google.android.gms.dynamite.* Ldalvik/system/PathClassLoader;-><init>`."""
    problems: list[str] = []
    libs: dict[str, int] = {}
    loads: list[dict] = []
    dex_files = 0
    with zipfile.ZipFile(aab) as z:
        names = class_names(z.read(PROGUARD_MAP).decode("utf-8", "replace")) if PROGUARD_MAP in z.namelist() else {}
        for info in z.infolist():
            name = info.filename
            if name.endswith(".so"):
                lib = name.split("/lib/", 1)[-1] if "/lib/" in name else name
                libs[lib] = load_alignment(z.read(info))
                if not allowed(lib, libs_allow):
                    problems.append(f"unexpected native library {name} (not in {LIBS_ALLOW.relative_to(ROOT)})")
                if libs[lib] < PAGE_16K:
                    problems.append(f"{name}: LOAD segments aligned to {libs[lib]} bytes, Play needs 16 KB")
            elif name.endswith(".dex"):
                dex_files += 1
                for desc, loader in code_loader_calls(Dex(z.read(info))):
                    caller = java_name(desc, names)
                    ok = any(fnmatch.fnmatchcase(f"{caller} {loader}", p) for p, _ in loading_allow)
                    loads.append({"dex": name, "caller": caller, "shrunk": desc, "calls": loader, "allowed": ok})
                    if not ok:
                        problems.append(f"{name}: {caller} calls {loader} ({CODE_LOADERS[loader]}), not in {LOADING_ALLOW.relative_to(ROOT)}")
        problems += check_notices(z)
    for pat, _ in libs_allow:
        if not any(fnmatch.fnmatchcase(lib, pat) for lib in libs):
            problems.append(f"{LIBS_ALLOW.relative_to(ROOT)}: `{pat}` is not in the bundle")
    for pat, why in libs_allow + loading_allow:
        if not why:
            problems.append(f"allow entry `{pat}` has no reason")
    return {"aab": str(aab), "renamed_classes": len(names), "native_libs": libs, "dex_files": dex_files, "code_loader_calls": loads, "problems": problems}


NOTICES = "base/assets/THIRD_PARTY_NOTICES.txt"
NOTICE_RULE = "=" * 100


def check_notices(z: zipfile.ZipFile) -> list[str]:
    """The licenses screen (#370): Google asks an app that uses Play services to show the open-source notices inside
    the app. The bundle has to carry THIRD_PARTY_NOTICES.txt in the format ui/licenses.mojo reads (sections between
    rules of 100 `=`), listing the Play services artifacts (com.google.android.gms:...) when its dex code uses them, and the native shell
    has to load that file for the screen (its name is in libludens.so, as w2c_android.c passes it to app_load_notices)."""
    names = set(z.namelist())
    if NOTICES not in names:
        return [f"{NOTICES} is not in the bundle: the licenses screen has nothing to show"]
    text = z.read(NOTICES).decode("utf-8", "replace")
    rules = sum(1 for line in text.splitlines() if line.rstrip("\r") == NOTICE_RULE)
    problems = []
    if rules < 2:
        problems.append(f"{NOTICES} has no section (no rule of 100 `=`): the licenses screen would show one block of text")
    uses_gms = any(n.endswith(".dex") and b"Lcom/google/android/gms/" in z.read(n) for n in names)
    if uses_gms and "com.google.android.gms:" not in text:
        problems.append(f"the dex code uses Play services but {NOTICES} lists no com.google.android.gms artifact")
    shells = [n for n in names if n.endswith("/libludens.so")]
    if not shells:
        problems.append("no libludens.so: no shell to show the licenses screen")
    for n in shells:
        if b"THIRD_PARTY_NOTICES.txt" not in z.read(n):
            problems.append(f"{n} does not load THIRD_PARTY_NOTICES.txt for the licenses screen")
    return problems


# ---- self-test -------------------------------------------------------------------------------------------------------


def _wasm_with_imports(names: list[tuple[str, str]]) -> bytes:
    def vec(items: list[bytes]) -> bytes:
        return _uleb(len(items)) + b"".join(items)

    def s(x: str) -> bytes:
        return _uleb(len(x)) + x.encode()

    types = vec([b"\x60\x00\x00"])
    imports = vec([s(m) + s(n) + b"\x00\x00" for m, n in names])
    return b"\0asm\1\0\0\0" + b"\x01" + _uleb(len(types)) + types + b"\x02" + _uleb(len(imports)) + imports


def _uleb(v: int) -> bytes:
    out = bytearray()
    while True:
        b = v & 0x7F
        v >>= 7
        out.append(b | (0x80 if v else 0))
        if not v:
            return bytes(out)


def _elf(align: int) -> bytes:
    """A 64-bit ELF header with one PT_LOAD program header of p_align `align`."""
    h = bytearray(64 + 56)
    h[:4] = b"\x7fELF"
    h[4], h[5] = 2, 1
    struct.pack_into("<Q", h, 0x20, 64)
    struct.pack_into("<HH", h, 0x36, 56, 1)
    struct.pack_into("<I", h, 64, 1)
    struct.pack_into("<Q", h, 64 + 48, align)
    return bytes(h)


def _dex(caller: str, callee_cls: str, callee: str) -> bytes:
    """A dex with one class `caller` whose one method invokes `callee_cls->callee` (invoke-direct), then returns."""
    strings = sorted({caller, callee_cls, callee, "run", "V"})
    types = sorted({caller, callee_cls, "V"})
    hdr = 0x70
    n_s, n_t = len(strings), len(types)
    o_str = hdr
    o_type = o_str + 4 * n_s
    o_proto = o_type + 4 * n_t
    o_meth = o_proto + 12
    o_cls = o_meth + 16
    o_data = o_cls + 32
    sdata = bytearray()
    soffs = []
    base_sdata = o_data + 64
    for x in strings:
        soffs.append(base_sdata + len(sdata))
        sdata += _uleb(len(x)) + x.encode() + b"\0"
    code_off = base_sdata + len(sdata)
    code_off += (-code_off) % 4
    si = {x: i for i, x in enumerate(strings)}
    ti = {x: i for i, x in enumerate(types)}
    methods = sorted([(ti[callee_cls], si[callee]), (ti[caller], si["run"])])
    mi = {m: i for i, m in enumerate(methods)}
    out = bytearray(code_off + 32)
    out[:8] = b"dex\n035\0"
    struct.pack_into("<IIIIIIIIII", out, 0x38, n_s, o_str, n_t, o_type, 1, o_proto, 0, 0, 2, o_meth)
    struct.pack_into("<II", out, 0x60, 1, o_cls)
    for i, o in enumerate(soffs):
        struct.pack_into("<I", out, o_str + 4 * i, o)
    for i, x in enumerate(types):
        struct.pack_into("<I", out, o_type + 4 * i, si[x])
    struct.pack_into("<III", out, o_proto, si["V"], ti["V"], 0)
    for i, (c, n) in enumerate(methods):
        struct.pack_into("<HHI", out, o_meth + 8 * i, c, 0, n)
    struct.pack_into("<8I", out, o_cls, ti[caller], 1, 0xFFFFFFFF, 0, 0xFFFFFFFF, 0, o_data, 0)
    cd = _uleb(0) + _uleb(0) + _uleb(1) + _uleb(0) + _uleb(mi[(ti[caller], si["run"])]) + _uleb(1) + _uleb(code_off)
    out[o_data:o_data + len(cd)] = cd
    out[base_sdata:base_sdata + len(sdata)] = sdata
    # registers 1, ins 0, outs 1, tries 0, debug 0, insns 4: const/4 v0 0 (1 unit), invoke-direct {} (3 units)... then return-void
    struct.pack_into("<HHHHII", out, code_off, 1, 0, 1, 0, 0, 5)
    struct.pack_into("<HHHHH", out, code_off + 16, 0x0012, 0x0070, mi[(ti[callee_cls], si[callee])], 0, 0x000E)
    return bytes(out)


def selftest() -> int:
    fails = 0

    def expect(label: str, problems: list[str], want: str):
        nonlocal fails
        ok = any(want in p for p in problems) if want else not problems
        fails += not ok
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}" + ("" if ok else f": {problems}"))

    allow = [("env.host_*", "the runtime"), ("env.os_poll", "results"), ("env.wgpu*", "webgpu.h")]
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        w = tmp / "ok.wasm"
        w.write_bytes(_wasm_with_imports([("env", "host_write"), ("env", "os_poll"), ("env", "wgpuDeviceCreateBuffer")]))
        expect("imports inside the list pass", check_imports(w, allow)[0], "")
        w.write_bytes(_wasm_with_imports([("env", "os_poll"), ("env", "net_raw")]))
        expect("an import outside the list fails, named", check_imports(w, allow)[0], "env.net_raw is not in")
        w.write_bytes(_wasm_with_imports([("env", "os_exec")]))
        expect("os_exec fails even when a wildcard lets it in", check_imports(w, allow + [("env.os_*", "all")])[0], "forbidden ability (exec)")
        expect("an allow entry without a reason fails", check_allow_file([("env.os_poll", "")]), "has no reason")

        libs = [("arm64-v8a/libludens.so", "the game"), ("*/libwgpu_native.so", "WebGPU")]
        loading = [("dev.ludens.shell.Ok *", "reason")]

        def aab(entries: dict[str, bytes]) -> dict:
            p = tmp / "b.aab"
            with zipfile.ZipFile(p, "w") as z:
                for k, v in entries.items():
                    z.writestr(k, v)
            return check_aab(p, libs, loading)

        notices = (f"{NOTICE_RULE}\nludens-engine\nLicense: MIT\n{NOTICE_RULE}\nMIT License\n\n"
                   f"{NOTICE_RULE}\nJava / Android libraries (Maven)\n{NOTICE_RULE}\n  com.google.android.gms:play-services-ads:24.0.0  Android SDK License\n").encode()
        good = {"base/lib/arm64-v8a/libludens.so": _elf(16384) + b"THIRD_PARTY_NOTICES.txt\0", "base/lib/arm64-v8a/libwgpu_native.so": _elf(65536),
                "base/dex/classes.dex": _dex("Ldev/ludens/shell/Ok;", "Ljava/lang/System;", "loadLibrary"), NOTICES: notices}
        r = aab(good)
        expect("a clean bundle passes (loadLibrary is not a loader)", r["problems"], "")
        expect("the dex walk found no loader call", [] if not r["code_loader_calls"] else ["calls"], "")
        expect("an unexpected .so fails", aab({**good, "base/lib/arm64-v8a/libextra.so": _elf(16384)})["problems"], "unexpected native library base/lib/arm64-v8a/libextra.so")
        expect("a 4 KB-aligned .so fails", aab({**good, "base/lib/arm64-v8a/libludens.so": _elf(4096)})["problems"], "aligned to 4096 bytes")
        bad = aab({**good, "base/dex/classes2.dex": _dex("Lcom/x/Loader;", "Ldalvik/system/DexClassLoader;", "<init>")})
        expect("a DexClassLoader call fails, with its caller", bad["problems"], "com.x.Loader calls Ldalvik/system/DexClassLoader;-><init>")
        renamed = aab({**good, "base/dex/classes2.dex": _dex("La;", "Ldalvik/system/DexClassLoader;", "<init>"),
                       PROGUARD_MAP: "dev.ludens.shell.Ok -> a:\n    void run() -> b\n"})
        expect("a renamed caller is named through R8's map and allowed", renamed["problems"], "")
        expect("a System.load call fails", aab({**good, "base/dex/classes2.dex": _dex("Lcom/x/N;", "Ljava/lang/System;", "load")})["problems"], "calls Ljava/lang/System;->load")
        expect("an allowed caller passes", aab({**good, "base/dex/classes2.dex": _dex("Ldev/ludens/shell/Ok;", "Ldalvik/system/DexClassLoader;", "<init>")})["problems"], "")
        no_notices = dict(good)
        del no_notices[NOTICES]
        expect("a bundle without THIRD_PARTY_NOTICES.txt fails", aab(no_notices)["problems"], "the licenses screen has nothing to show")
        expect("notices without sections fail", aab({**good, NOTICES: b"MIT License\n"})["problems"], "has no section")
        gms = {**good, "base/dex/classes2.dex": _dex("Lcom/google/android/gms/ads/A;", "Ljava/lang/Object;", "toString"),
               NOTICES: f"{NOTICE_RULE}\nludens-engine\n{NOTICE_RULE}\nMIT\n".encode()}
        expect("Play services code with no gms artifact in the notices fails", aab(gms)["problems"], "lists no com.google.android.gms artifact")
        expect("a shell that does not load the notices fails",
               aab({**good, "base/lib/arm64-v8a/libludens.so": _elf(16384)})["problems"], "does not load THIRD_PARTY_NOTICES.txt")
        missing = dict(good)
        del missing["base/lib/arm64-v8a/libludens.so"]
        expect("a listed library missing from the bundle fails", aab(missing)["problems"], "`arm64-v8a/libludens.so` is not in the bundle")
    print(f"play_policy selftest: {'ok' if not fails else f'{fails} failed'}")
    return 1 if fails else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("what", nargs="?", choices=["imports", "aab"])
    ap.add_argument("files", nargs="*", type=Path)
    ap.add_argument("--report", type=Path, help="aab: write the findings as JSON")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if not a.what or not a.files:
        ap.error("give `imports <module.wasm ...>` or `aab <bundle.aab>`")
    if a.what == "imports":
        allow = read_allow(IMPORTS_ALLOW)
        problems = check_allow_file(allow)
        for f in a.files:
            p, names = check_imports(f, allow)
            problems += p
            print(f"{f}: {len(names)} imports, {len(names) - len(p)} in the list")
        unused = [pat for pat, _ in allow if not any(fnmatch.fnmatchcase(n, pat) for f in a.files for n in [f"{m}.{x}" for m, x, _ in wasm_imports(f.read_bytes())])]
        if unused:
            print(f"  listed, not imported by these modules (allowed for other modules or hosts): {len(unused)}")
    else:
        r = check_aab(a.files[0], read_allow(LIBS_ALLOW), read_allow(LOADING_ALLOW))
        print(f"{a.files[0]}: {len(r['native_libs'])} native libraries, {r['dex_files']} dex files, "
              f"{len(r['code_loader_calls'])} code loader calls ({sum(c['allowed'] for c in r['code_loader_calls'])} allowed)")
        for lib, al in sorted(r["native_libs"].items()):
            print(f"  {lib}: LOAD align {al}")
        for c in r["code_loader_calls"]:
            print(f"  {'allowed' if c['allowed'] else 'NOT ALLOWED'}: {c['caller']} calls {c['calls']} ({c['dex']})")
        if a.report:
            a.report.write_text(json.dumps(r, indent=1))
        problems = r["problems"]
    for p in problems:
        print("FAIL:", p)
    print("play policy:", "ok" if not problems else f"{len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
