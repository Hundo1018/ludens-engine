#!/usr/bin/env python3
"""The same build/app.wasm as a native program: wasm2c (WABT) -> C -> clang, with shell/native/w2c_host.c as the host.
Probe for the shared native shell (docs/native-shell.md).

    pixi run -e wasm w2c-host                    # build/w2c/app_native, then node vs native on the game_node.mjs script
    pixi run -e wasm w2c-host -- --reps 5        # repeat the timed runs (median reported)
    pixi run -e wasm w2c-host -- --range-check   # keep wasm2c's memory64 bounds checks (default: patched out)
    pixi run -e wasm w2c-host -- --reuse         # keep build/w2c/app_native if it exists
    pixi run -e wasm w2c-host -- --gpu           # also build/w2c/gpu/app_native on wgpu-native: draw on the first Vulkan
                                                 # adapter (lavapipe on a machine without a GPU), write one frame as PPM
    pixi run -e wasm w2c-host -- --android       # also the same C with the Android NDK (pinned, downloaded to build/ndk/):
                                                 # build/w2c/android/<abi>/app_native for arm64-v8a and x86_64
    python3 scripts/w2c_host.py --expect build/w2c/report.json --frames 600 --reps 1
                                                 # no node and no pixi env (an arm64 runner): build with this machine's
                                                 # clang, compare with the node results in a report from another machine
    pixi run -e wasm w2c-host -- --os-probe      # the file, clipboard and crash imports: files on disk, a trap caught
                                                 # and its crash report read back by a second process
    python3 scripts/w2c_host.py --adb x86_64 --expect build/w2c/report.json
                                                 # run build/w2c/android/x86_64/app_native on the device adb sees

Steps: wasm2c --enable-memory64 --enable-tail-call; fix the split local declarations WABT 1.0.41 emits (same fix as
ludens-core scripts/wasm_probe_platform.py); generate build/w2c/stubs.c for every import w2c_host.c does not define (the
wgpu* imports: headless, no adapter is ever delivered, like node without navigator.gpu); clang -O3 -march=x86-64
-ffp-contract=off (the reference build's float policy); run the binary and scripts/game_node.mjs with the same stats
frames. Fails unless meshHash, hash and rmsAfterJump are equal. Writes build/w2c/report.json and prints a table.
Needs `pixi run -e wasm build-wasm` first. WABT and simde (wasm2c lowers simd128 through it) come from `pixi exec` (not in the lock).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "w2c"
HOST_C = ROOT / "shell" / "native" / "w2c_host.c"
# wasm2c's runtime calls w2c_host.c's trap handler, which takes the native stack for the crash report (#147); every unit that
# links w2c_host.c and wasm-rt-impl.c is compiled with it, the bench (its own host) without.
TRAP_DEF = "-DWASM_RT_TRAP_HANDLER=ludens_trap_handler"
DEPS = ROOT / "build" / "deps"
WABT_VERSION = "1.0.41"
WGPU_NATIVE_VERSION = "29.0.1.1"  # same pin as wgpu-mojo pixi.toml
WGPU_C = ROOT / "shell" / "native" / "w2c_wgpu.c"
# -march=x86-64: the reference build's target (no FMA); on arm64 the default target. -ffp-contract=off on both.
CFLAGS = ["-O3", *(["-march=x86-64"] if platform.machine() == "x86_64" else []), "-ffp-contract=off", "-w"]
# Android NDK LTS r30 (developer.android.com/ndk/downloads, SHA-1 as published there). r28+ aligns LOAD segments at
# 16 KB by default, which Play requires of native code from 2027-02-01 (target API 35+).
NDK_VERSION, NDK_SHA1 = "r30", "5107f898313790e449e87eee2183d9a20602dee9"
ANDROID_API = 26  # minSdk of the probe executables (Vulkan 1.0 and AAudio are both API 26)
ANDROID_ABIS = {"arm64-v8a": "aarch64-linux-android", "x86_64": "x86_64-linux-android"}


def sh(cmd: list[str], **kw) -> str:
    p = subprocess.run(cmd, capture_output=True, text=True, check=False, **kw)
    if p.returncode:
        sys.exit(f"{' '.join(map(str, cmd[:6]))} ... failed ({p.returncode}):\n{(p.stdout + p.stderr)[-3000:]}")
    return p.stdout


def wabt_prefix(gpu: bool = False) -> Path:
    extra = ["-s", f"wgpu-native=={WGPU_NATIVE_VERSION}"] if gpu else []
    out = sh(["pixi", "exec", "-s", f"wabt=={WABT_VERSION}", "-s", "simde", *extra, "--", "sh", "-c", "echo $CONDA_PREFIX"])
    return Path(out.strip().splitlines()[-1])


def fix_w2c_decls(c: Path) -> int:
    """Two WABT 1.0.41 `--enable-tail-call` bugs in the C it writes. Returns how many places were fixed.

    1. The first local of some wasm_tailcall_* functions comes out as `  u64   u32 var_i0;` ... `var_l2 = 0;`: move the
       type back in front of the name (the C does not compile otherwise).
    2. A plain function that ends in return_call runs the callee through a trampoline whose instance pointer,
       `void *instance_ptr_storage;`, is never set: the callee reads its instance from stack garbage and crashes (found
       through Mojo's abort(), whose message printing is such a tail call: app.c has 11 of these places). Set it to the
       caller's instance."""
    text = c.read_text()
    bad = "    void *instance_ptr_storage;\n    void **instance_ptr = &instance_ptr_storage;\n"
    n = text.count(bad)
    text = text.replace(bad, "    void *instance_ptr_storage = instance;\n    void **instance_ptr = &instance_ptr_storage;\n")
    lines = text.split("\n")
    for i, line in enumerate(lines):
        m = re.match(r"^  ([uf]\d+|v128)   (\S.*)$", line)
        if not m:
            continue
        lines[i] = "  " + m.group(2)
        j = i + 1
        while not re.match(r"^var_l\d+ = ", lines[j]):
            if lines[j].startswith("}"):
                sys.exit(f"fix_w2c_decls: no split local after line {i + 1} of {c}")
            j += 1
        lines[j] = f"{m.group(1)} {lines[j]}"
        n += 1
    c.write_text("\n".join(lines))
    return n


def drop_range_check(c: Path) -> None:
    """Trusted engine module (core ROADMAP 17.104): no memory64 bounds checks. An out-of-bounds access is then undefined."""
    text = c.read_text()
    pat = re.compile(r"#define RANGE_CHECK\(mem, offset, len\)\s*\\\n(?:.*\\\n)*?\s*\} while \(0\);")
    text, k = pat.subn("#define RANGE_CHECK(mem, offset, len) do {} while (0);", text)
    if k != 1:
        sys.exit(f"drop_range_check: RANGE_CHECK matched {k} times (wasm2c output changed?)")
    c.write_text(text)


def imports(header: Path) -> list[tuple[str, str, str]]:
    """(return type, name, parameter list) of every env import in the generated header."""
    pat = re.compile(r"^(\w+) w2c_env_(\w+)\(struct w2c_env\*((?:, \w+)*)\);$", re.M)
    return [(m.group(1), m.group(2), m.group(3)) for m in pat.finditer(header.read_text())]


def write_stubs(header: Path, host_c: list[Path], out: Path) -> list[str]:
    defined = {n for f in host_c for n in re.findall(r"\bw2c_env_(\w+)\(struct w2c_env\* env", f.read_text())}
    # A u64 result is a handle (object or future): a fresh non-zero number, as node's handle table gives, so app_init
    # gets past instance creation. Pointer results (mapped ranges) stay 0. No callback is ever called back.
    stubs, names = ['#include "app.h"', "struct w2c_env;", "static u64 next_handle = 1;"], []
    for ret, name, params in imports(header):
        if name in defined:
            continue
        args = ", ".join(f"{t} a{i}" for i, t in enumerate(p.strip() for p in params.split(",") if p.strip()))
        sig = f"{ret} w2c_env_{name}(struct w2c_env* env{', ' + args if args else ''})"
        val = "" if ret == "void" else " next_handle++" if ret == "u64" and "MappedRange" not in name else " 0"
        stubs.append(f"{sig} {{ (void)env; return{val}; }}")
        names.append(name)
    out.write_text("\n".join(stubs) + "\n")
    return names


def build(wasm: Path, range_check: bool, host_c: Path = HOST_C, out: Path = OUT, gpu: bool = False) -> dict:
    """gpu: also compile shell/native/w2c_wgpu.c and the generated build/w2c/.../wgpu_imports.c (scripts/w2c_wgpu_gen.py)
    and link wgpu-native, so the wgpu* imports reach a real adapter instead of the stubs."""
    out.mkdir(parents=True, exist_ok=True)
    wabt = wabt_prefix(gpu)
    c, h = out / "app.c", out / "app.h"
    t0 = time.perf_counter()
    sh([str(wabt / "bin/wasm2c"), "--enable-memory64", "--enable-tail-call", "-n", "app", str(wasm), "-o", str(c)])
    w2c_s = time.perf_counter() - t0
    fixed = fix_w2c_decls(c)
    if not range_check:
        drop_range_check(c)
    sources = [host_c]
    if gpu:
        sh([sys.executable, str(ROOT / "scripts/w2c_wgpu_gen.py"), str(DEPS / "wgpu-mojo/web/webgpu_layout.json"), str(h),
            str(out / "wgpu_imports.c")])
        sources += [WGPU_C, out / "wgpu_imports.c"]
    stubbed = write_stubs(h, sources, out / "stubs.c")
    clang = shutil.which("clang", path=str(Path(sys.executable).parent)) or "clang"
    base = [clang, *CFLAGS, f"-I{out}", f"-I{wabt / 'include'}", f"-I{wabt / 'share/wabt/wasm2c'}",
            f"-I{DEPS / 'wgpu-mojo/ffi/include'}",
            f"-I{ROOT / 'shell/native'}", *(["-DW2C_GPU"] if gpu else []), *([TRAP_DEF] if host_c == HOST_C else [])]
    t0 = time.perf_counter()
    sh([*base, "-c", str(c), "-o", str(out / "app.o")])
    cc_s = time.perf_counter() - t0
    rt = wabt / "share/wabt/wasm2c"
    objs = [out / "app.o"]
    for src in (rt / "wasm-rt-impl.c", rt / "wasm-rt-mem-impl.c", *sources, out / "stubs.c"):
        objs.append(out / (src.stem + ".o"))
        sh([*base, "-c", str(src), "-o", str(objs[-1])])
    exe = out / "app_native"
    libs = [f"-L{wabt / 'lib'}", "-lwgpu_native", f"-Wl,-rpath,{wabt / 'lib'}"] if gpu else []
    sh([clang, *map(str, objs), *libs, "-lm", "-ldl", "-lpthread", "-o", str(exe)])
    return {"wasm_bytes": wasm.stat().st_size, "c_bytes": c.stat().st_size, "c_lines": c.read_text().count("\n"),
            "wasm2c_s": w2c_s, "clang_module_s": cc_s, "object_bytes": (out / "app.o").stat().st_size,
            "exe_bytes": exe.stat().st_size, "fixed_decls": fixed, "stubbed_imports": stubbed,
            "imports": len(imports(h)), "range_check": range_check, "clang": sh([clang, "--version"]).splitlines()[0],
            "wasm2c": WABT_VERSION}


def fetch_ndk() -> Path:
    d = ROOT / "build" / "ndk" / f"android-ndk-{NDK_VERSION}"
    if d.is_dir():
        return d
    d.parent.mkdir(parents=True, exist_ok=True)
    z = d.parent / f"android-ndk-{NDK_VERSION}-linux.zip"
    if not z.is_file():
        sh(["curl", "-sSfL", "-o", str(z), f"https://dl.google.com/android/repository/{z.name}"])
    h = hashlib.sha1(z.read_bytes()).hexdigest()
    if h != NDK_SHA1:
        z.unlink()
        sys.exit(f"{z.name}: SHA-1 {h}, expected {NDK_SHA1}")
    sh(["unzip", "-q", "-o", str(z), "-d", str(d.parent)])  # unzip keeps the tools' exec bits; zipfile does not
    z.unlink()
    return d


def android_build(range_check: bool) -> dict:
    """The C that build() wrote (build/w2c/app.c, stubs.c), host w2c_host.c, compiled with the NDK's clang for each ABI.
    Executables, not an APK: adb runs them from /data/local/tmp. Checks that every LOAD segment is 16 KB aligned."""
    ndk = fetch_ndk()
    bin_ = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin"
    wabt = wabt_prefix()
    rt = wabt / "share/wabt/wasm2c"
    res = {"ndk": NDK_VERSION, "api": ANDROID_API, "clang": sh([str(bin_ / "clang"), "--version"]).splitlines()[0]}
    for abi, triple in ANDROID_ABIS.items():
        d = OUT / "android" / abi
        d.mkdir(parents=True, exist_ok=True)
        cc = [str(bin_ / f"{triple}{ANDROID_API}-clang"), "-O3", "-ffp-contract=off", "-w", TRAP_DEF, f"-I{OUT}", f"-I{wabt / 'include'}", f"-I{rt}"]
        objs, t0 = [], time.perf_counter()
        for src in (OUT / "app.c", rt / "wasm-rt-impl.c", rt / "wasm-rt-mem-impl.c", HOST_C, OUT / "stubs.c"):
            objs.append(d / (src.stem + ".o"))
            sh([*cc, "-c", str(src), "-o", str(objs[-1])])
        exe = d / "app_native"
        sh([*cc, *map(str, objs), "-lm", "-ldl", "-llog", "-o", str(exe)])  # -llog: host_write goes to logcat
        aligns = re.findall(r"^\s*LOAD\s.*\s(0x[0-9a-f]+)$", sh([str(bin_ / "llvm-readelf"), "-lW", str(exe)]), re.M)
        res[abi] = {"exe_bytes": exe.stat().st_size, "compile_s": time.perf_counter() - t0,
                    "load_align": sorted({int(x, 16) for x in aligns})}
        if not aligns or min(int(x, 16) for x in aligns) < 16384:
            sys.exit(f"{exe}: LOAD alignment {aligns}, Play needs 16 KB")
        print(f"android {abi}: {exe.relative_to(ROOT)} {res[abi]['exe_bytes']:,} bytes, "
              f"{res[abi]['compile_s']:.0f} s, LOAD align {res[abi]['load_align']}")
    return res


def adb_run(abi: str, frames: int) -> dict:
    exe = OUT / "android" / abi / "app_native"
    sh(["adb", "push", str(exe), "/data/local/tmp/app_native"])
    out = sh(["adb", "shell", f"chmod 755 /data/local/tmp/app_native && /data/local/tmp/app_native {frames}"])
    r = json.loads(out.strip().splitlines()[-1])
    r["device"] = sh(["adb", "shell", "getprop ro.product.model; getprop ro.build.version.sdk; uname -m"]).split()
    return r


def check_expect(results: list[dict], expect: Path, fields: tuple[str, ...] = ("meshHash", "hash", "rmsAfterJump")) -> bool:
    """The three result fields against the node runs of a report.json written by a full run on another machine."""
    node = json.loads(expect.read_text())["node"]
    want = next(iter(node.values()))[0]
    ok = True
    print("| field | node (report) | this run | equal |")
    print("|---|---:|---:|:---:|")
    for k in fields:
        same = all(str(r[k]) == str(want[k]) for r in results)
        ok &= same
        print(f"| {k} | {want[k]} | {results[0][k]} | {'yes' if same else 'NO'} |")
    return ok


def run_native(frames: int) -> dict:
    return json.loads(sh([str(OUT / "app_native"), str(frames)]).strip().splitlines()[-1])


def run_gpu(frames: int) -> dict:
    """The -DW2C_GPU build: same script, then the HUD font and one captured frame (build/w2c/gpu/frame.ppm)."""
    exe, ppm = OUT / "gpu" / "app_native", OUT / "gpu" / "frame.ppm"
    p = subprocess.run([str(exe), str(frames), str(ppm), str(ROOT / "assets/fonts/NotoSansTC-Regular-24.lfont")],
                       capture_output=True, text=True, check=False)
    if p.returncode:
        sys.exit(f"{exe} failed ({p.returncode}):\n{(p.stdout + p.stderr)[-3000:]}")
    r = json.loads(p.stdout.strip().splitlines()[-1])
    r["adapter"] = next((ln.split("adapter ", 1)[1] for ln in p.stderr.splitlines() if "w2c wgpu: adapter" in ln), "")
    return r


def run_node(frames: int) -> dict:
    import ludens_wasm_rt
    t0 = time.perf_counter_ns()
    out = sh(["node", str(ROOT / "scripts/game_node.mjs"), str(ROOT / "build/app.wasm"), str(ludens_wasm_rt.HOST_MJS),
              str(DEPS / "wgpu-mojo"), str(DEPS / "miniaudio-mojo"), str(frames)], cwd=ROOT)
    r = json.loads(out.strip().splitlines()[-1])
    r["processNs"] = time.perf_counter_ns() - t0
    return r


def bench(reps: int, range_check: bool) -> dict:
    """B3 (scripts/bench.py): one physics tick + pose gather per frame, 1e3 / 1e4 boxes resting on a floor; native Mojo
    serial (the reference build, x86-64 without FMA), the same .wasm under node, and under wasm2c. Each pinned to one core."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import bench as b3
    import ludens_wasm_rt
    import native_libs
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True, capture_output=True)
    native_libs.build_all()
    b3.build("--target", "native", "-o", "build/bench_serial", engine=b3.serial_engine())
    b3.build("--target", "wasm64", "-o", "build/bench.wasm", "--export", "bench_*")
    d = OUT / "bench"
    info = build(ROOT / "build/bench.wasm", range_check, ROOT / "shell/native/w2c_bench.c", d)
    pin = ["taskset", "-c", "1"] if shutil.which("taskset") else []
    pat = r"n (\d+) frames \d+ physics_ms ([\d.]+) gather_ms ([\d.]+) hash (\d+)"
    js = (f"import('{ludens_wasm_rt.HOST_MJS}').then(async m => {{ const rt = await m.instantiate(require('fs')"
          f".readFileSync('{ROOT / 'build/bench.wasm'}')); const p = rt.alloc(24); const out = {{}};"
          "for (const [n, f] of [[1000, 30], [10000, 10]]) { if (rt.call('bench_run', n, f, p) !== 0) throw 1;"
          "const v = new BigUint64Array(rt.mem(), Number(p), 3); out[n] = [Number(v[0]), Number(v[1]), v[2].toString()]; }"
          "console.log(JSON.stringify(out)); })")
    rows = {"native": [], "node": [], "wasm2c": []}
    for _ in range(reps):
        out = sh([*pin, str(ROOT / "build/bench_serial")])
        rows["native"].append({m[0]: [float(m[1]) * 1e6, float(m[2]) * 1e6, m[3]] for m in re.findall(pat, out)})
        rows["node"].append(json.loads(sh([*pin, "node", "-e", js]).strip().splitlines()[-1]))
        rows["wasm2c"].append(json.loads(sh([*pin, str(d / "app_native")]).strip().splitlines()[-1]))
    ok = True
    print("\nB3 bench (app/bench.mojo): physics + gather per frame, median over runs of each run's median frame, one core.")
    print(f"wasm {info['wasm_bytes']:,} bytes -> C {info['c_bytes']:,} bytes, clang -O3 {info['clang_module_s']:.1f} s\n")
    print("| bodies | native Mojo serial ms | node ms | wasm2c ms | node / native | wasm2c / native | hash equal |")
    print("|---:|---:|---:|---:|---:|---:|:---:|")
    res = {}
    for n in ("1000", "10000"):
        t = {k: statistics.median((r[n][0] + r[n][1]) / 1e6 for r in v) for k, v in rows.items()}
        same = len({r[n][2] for v in rows.values() for r in v}) == 1
        ok &= same
        res[n] = t
        print(f"| {n} | {t['native']:.2f} | {t['node']:.2f} | {t['wasm2c']:.2f} | {t['node'] / t['native']:.2f} | "
              f"{t['wasm2c'] / t['native']:.2f} | {'yes' if same else 'NO'} |")
    return {"build": info, "runs": rows, "ms": res, "equal": ok}


def os_probe_c(out: Path, gpu: bool = False) -> Path:
    """app/os_probe.mojo (scripts/test_os.py builds it) through wasm2c as the module "osp", into out/osp.c."""
    import test_os
    test_os.build()
    out.mkdir(parents=True, exist_ok=True)
    sh([str(wabt_prefix(gpu) / "bin/wasm2c"), "--enable-memory64", "--enable-tail-call", "-n", "osp",
        str(ROOT / "build/os_probe.wasm"), "-o", str(out / "osp.c")])
    fix_w2c_decls(out / "osp.c")
    return out / "osp.c"


def check_crash_report(data: bytes, context: bytes) -> list[str]:
    """Problems with a crash report file (platform/crash_report.mojo, encodeCrash in shell/web/crash_host.mjs): magic,
    format, the context bytes as armed, a reason, at least 3 native frames each naming its object file, and the trailing
    FNV-1a 64 checksum."""
    import struct
    bad = []
    if len(data) < 8 + len(context) + 4 + 8:
        return [f"crash report has {len(data)} bytes"]
    magic, fmt, _ = struct.unpack_from("<IHH", data)
    if magic != 0x5352434C or fmt != 1:
        bad.append(f"crash report magic {magic:#x} format {fmt}")
    if data[8:8 + len(context)] != context:
        bad.append("crash report context differs from the armed bytes")
    at = 8 + len(context)
    (rl,) = struct.unpack_from("<H", data, at)
    reason = data[at + 2:at + 2 + rl].decode("utf-8", "replace")
    at += 2 + rl
    (frames,) = struct.unpack_from("<H", data, at)
    at += 2
    # the native stack (ludens_trap_handler, #147): func_index 0xffffffff, offset, line 0, column 0, file, symbol
    files = []
    for _ in range(frames):
        if at + 16 + 2 > len(data) - 8:
            break
        fi, _off, line, col = struct.unpack_from("<IIII", data, at)
        at += 16
        (fl,) = struct.unpack_from("<H", data, at)
        files.append((fi, line, col, data[at + 2:at + 2 + fl].decode("utf-8", "replace")))
        at += 2 + fl
        (nl,) = struct.unpack_from("<H", data, at)
        at += 2 + nl
    native_ok = len(files) == frames and all(fi == 0xFFFFFFFF and line == 0 and col == 0 and f for fi, line, col, f in files)
    if not reason.startswith("wasm trap: ") or frames < 3 or not native_ok or at + 8 != len(data):
        bad.append(f"crash report reason {reason!r}, {frames} frames ({len(files)} read, native {native_ok}), "
                   f"{len(data) - at - 8} bytes after them")
    h = 0xCBF29CE484222325
    for b in data[:-8]:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    if h != int.from_bytes(data[-8:], "little"):
        bad.append("crash report checksum differs")
    return bad


CRASH_CONTEXT = bytes(0xA0 ^ i for i in range(40))  # what w2c_os_probe.c arms (ctx_byte)


def os_probe() -> dict:
    """shell/native/w2c_os_probe_main.c: phase 1 and phase 2 as two processes over one files directory, then the crash
    report checked byte by byte here. Links the app objects build() left in build/w2c (w2c_host.c refers to them)."""
    out = OUT / "os_probe"
    osp = os_probe_c(out)
    wabt = wabt_prefix()
    rt = wabt / "share/wabt/wasm2c"
    clang = shutil.which("clang", path=str(Path(sys.executable).parent)) or "clang"
    cc = [clang, *CFLAGS, TRAP_DEF, f"-I{OUT}", f"-I{out}", f"-I{wabt / 'include'}", f"-I{rt}", f"-I{ROOT / 'shell/native'}"]
    need = [OUT / n for n in ("app.o", "stubs.o", "wasm-rt-impl.o", "wasm-rt-mem-impl.o")]
    if not all(p.is_file() for p in need):
        sys.exit("--os-probe links build/w2c/app.o: run `pixi run -e wasm w2c-host` first")
    sh([*cc, "-c", str(osp), "-o", str(out / "osp.o")])
    sh([*cc, "-c", str(ROOT / "shell/native/w2c_os_probe_main.c"), "-o", str(out / "main.o")])
    exe = out / "os_probe"
    sh([*cc, str(out / "osp.o"), str(out / "main.o"), *map(str, need), "-lm", "-ldl", "-lpthread", "-o", str(exe)])
    files = out / "files"
    shutil.rmtree(files, ignore_errors=True)
    files.mkdir()
    res, problems = {}, []
    for phase in (1, 2):
        p = subprocess.run([str(exe), str(phase), str(files)], capture_output=True, text=True, check=False)
        line = next((ln for ln in p.stdout.splitlines() if ln.startswith("LUDENS_OS ")), None)
        res[f"phase{phase}"] = json.loads(line[10:]) if line else None
        print(f"phase {phase}: exit {p.returncode}, {line or p.stdout + p.stderr}")
        if p.returncode or not line:
            problems.append(f"phase {phase} failed (exit {p.returncode})")
    report = files / "saves/crash/pending"
    problems += check_crash_report(report.read_bytes(), CRASH_CONTEXT) if report.is_file() else ["no crash report file"]
    leftovers = sorted(str(p.relative_to(files)) for p in files.rglob("*.tmp"))
    if leftovers:
        problems.append(f"temporary files left: {leftovers}")
    res["files"] = sorted(str(p.relative_to(files)) for p in files.rglob("*") if p.is_file())
    res["problems"] = problems
    print("files:", res["files"])
    print("os probe:", "ok" if not problems else "; ".join(problems))
    return res


def os_input() -> dict:
    """shell/native/w2c_os_input_main.c: tests/test_os_input.mjs's checks (directory list in memory and on disk, open
    and save dialogs, text input and IME through a ui/ text field) against w2c_host.c's imports with scripted dialogs
    and a recording text input. app/os_input_probe.mojo through wasm2c as "oip"; links the app objects like --os-probe."""
    import test_os
    out = OUT / "os_input"
    out.mkdir(parents=True, exist_ok=True)
    test_os.build("app/os_input_probe.mojo", "build/os_input_probe.wasm")
    wabt = wabt_prefix()
    sh([str(wabt / "bin/wasm2c"), "--enable-memory64", "--enable-tail-call", "-n", "oip",
        str(ROOT / "build/os_input_probe.wasm"), "-o", str(out / "oip.c")])
    fix_w2c_decls(out / "oip.c")
    rt = wabt / "share/wabt/wasm2c"
    clang = shutil.which("clang", path=str(Path(sys.executable).parent)) or "clang"
    cc = [clang, *CFLAGS, TRAP_DEF, f"-I{OUT}", f"-I{out}", f"-I{wabt / 'include'}", f"-I{rt}", f"-I{ROOT / 'shell/native'}"]
    need = [OUT / n for n in ("app.o", "stubs.o", "wasm-rt-impl.o", "wasm-rt-mem-impl.o")]
    if not all(p.is_file() for p in need):
        sys.exit("--os-input links build/w2c/app.o: run `pixi run -e wasm w2c-host` first")
    sh([*cc, "-c", str(out / "oip.c"), "-o", str(out / "oip.o")])
    sh([*cc, "-c", str(ROOT / "shell/native/w2c_os_input_main.c"), "-o", str(out / "main.o")])
    exe = out / "os_input"
    sh([*cc, str(out / "oip.o"), str(out / "main.o"), *map(str, need), "-lm", "-ldl", "-lpthread", "-o", str(exe)])
    files = out / "files"
    shutil.rmtree(files, ignore_errors=True)
    files.mkdir()
    p = subprocess.run([str(exe), str(files)], capture_output=True, text=True, check=False)
    print(p.stdout + p.stderr)
    line = next((ln for ln in p.stdout.splitlines() if ln.startswith("LUDENS_OS_INPUT ")), None)
    res = json.loads(line[16:]) if line else {}
    res["problems"] = [] if p.returncode == 0 and line else [f"os_input failed (exit {p.returncode})"]
    return res


CRASH_WASM = "(wasm address 0xfffffff00000000"  # the console's crash: app/main.mojo CRASH_ADDRESS (+ frame & 1)
TEL_PHASES = (("crash", 70, "signal SIGSEGV at 0x"), ("launch", 0, None), ("fault", -11, "signal SIGSEGV at "), ("launch", 0, None),
              ("abort", -6, "signal SIGABRT at "), ("launch", 0, None))
# #444: the crash again with address space randomization off (setarch -R), where the memory's base is near the top of the
# address space: the base plus the crash address must still be a canonical address the report names
TEL_NO_ASLR = (("crash", 70, "signal SIGSEGV at 0x"), ("launch", 0, None))


def no_aslr() -> list[str]:
    """`setarch <machine> -R`, or [] where setarch is missing or may not turn randomization off (a container that denies
    personality(2))."""
    sa = shutil.which("setarch")
    if not sa:
        return []
    cmd = [sa, os.uname().machine, "-R"]
    return cmd if subprocess.run([*cmd, "true"], capture_output=True, check=False).returncode == 0 else []


def telemetry(wasm: Path) -> dict:
    """#147 on the native shell: shell/native/w2c_host.c's LUDENS_TEL_PHASE launches over one files directory and one
    collector directory. The console's `crash` (a load at wasm address 2^64 - 2^36: a SIGSEGV inside app_frame, since this
    build has no bounds checks, then a trap), a SIGSEGV in the host's C and an abort() each leave the armed report on disk
    with the native stack; the next launch sends exactly those bytes and empties the slot. Each report is read with
    scripts/telemetry_read.py and its frames named with scripts/native_stack.py from the executable. The crash and the
    launch after it run once more with address space randomization off (TEL_NO_ASLR, #444)."""
    import native_stack
    import telemetry_read
    out = OUT / "telemetry"
    b = build(wasm, False, out=out)
    exe = out / "app_native"
    files, coll = out / "files", out / "collector"
    for d in (files, coll):
        shutil.rmtree(d, ignore_errors=True)
        d.mkdir(parents=True)
    env = {**os.environ, "LUDENS_FILES_ROOT": str(files), "LUDENS_COLLECTOR_DIR": str(coll)}
    slot = files / "saves/crash/pending"
    res: dict = {"exe_bytes": b["exe_bytes"], "phases": [], "problems": []}
    bad = res["problems"]
    pending = None

    def on_disk() -> bool:  # the module empties the slot after sending (a zero-byte file)
        return slot.is_file() and slot.stat().st_size > 0

    pre = no_aslr()
    res["no_aslr"] = " ".join(pre)
    if not pre:
        bad.append("setarch -R is missing or refused: the crash with randomization off (#444) did not run")
    runs = [(ph, w, r, []) for ph, w, r in TEL_PHASES] + [(ph, w, r, pre) for ph, w, r in (TEL_NO_ASLR if pre else ())]
    for phase, want_exit, reason, prefix in runs:
        label = phase + (" (no ASLR)" if prefix else "")
        before = set(coll.glob("*.bin"))
        p = subprocess.run([*prefix, str(exe)], env={**env, "LUDENS_TEL_PHASE": phase}, capture_output=True, text=True, check=False)
        info = next((json.loads(ln[11:]) for ln in p.stdout.splitlines() if ln.startswith("LUDENS_TEL ")), None)
        new = sorted(set(coll.glob("*.bin")) - before)
        msgs = [telemetry_read.decode(f.read_bytes()) for f in new]
        sent = [f for f, m in zip(new, msgs, strict=True) if m["type"] == "crash"]
        row = {"phase": label, "exit": p.returncode, "batches": sum(m["type"] == "batch" for m in msgs),
               "events": sum(len(m["events"]) for m in msgs if m["type"] == "batch"), "reports_sent": len(sent),
               "slot_after": on_disk(), "upload": info and info.get("upload")}
        print(f"{label}: exit {p.returncode}, {row['batches']} batches ({row['events']} events), {len(sent)} reports sent, "
              f"report on disk after: {row['slot_after']}")
        if p.returncode != want_exit:
            bad.append(f"{label}: exit {p.returncode}, want {want_exit}; {p.stderr.strip()[-300:]}")
        trap = next((ln for ln in p.stderr.splitlines() if ln.startswith("trap in app_frame: ")), None)
        row["trap"] = trap
        # the console's crash is a SIGSEGV inside app_frame: the host names the signal, not wasm2c's trap for it
        if phase == "crash" and (not trap or not trap.startswith("trap in app_frame: SIGSEGV;")):
            bad.append(f"crash: the trap line does not name the signal: {trap}")
        if reason:
            if not on_disk():
                bad.append(f"{label}: no report on disk")
                pending = None
            else:
                pending = slot.read_bytes()
                rep = telemetry_read.decode(pending)
                rep_path = out / f"report_{phase}{'_no_aslr' if prefix else ''}.bin"
                rep_path.write_bytes(pending)
                named = native_stack.name_frames(rep, exe)
                # Mojo's mangled names run to kilobytes: the first 60 characters say which function
                names = [f"{f['file']}:{f['name'][:60]}" for f in rep["frames"]]
                row.update(reason=rep["reason"], frames=len(rep["frames"]), named=named, names=names[:12],
                           log=rep["log"][-3:], report_bytes=len(pending))
                print(f"  reason {rep['reason']!r}, {len(rep['frames'])} native frames, {named} named in the executable:")
                for n_ in names[:10]:
                    print("   ", n_)
                if not rep["reason"].startswith(reason) or (phase == "crash" and CRASH_WASM not in rep["reason"]):
                    bad.append(f"{label}: reason {rep['reason']!r}")
                # the innermost frame is the faulting instruction (the handler's own frames are dropped)
                first = {"crash": "app_native:w2c_app_", "fault": "app_native:telemetry_main", "abort": "libc"}[phase]
                if not names or not names[0].startswith(first):
                    bad.append(f"{label}: innermost frame {names[:1]}, want {first}*")
                if named < 3 or not any("telemetry_main" in n_ for n_ in names):
                    bad.append(f"{label}: {named} named frames, telemetry_main not among them")
                if phase == "crash" and not any("console: crash" in ln for ln in rep["log"]):
                    bad.append(f"crash: last log lines {rep['log'][-3:]}")
                if not rep["blackbox"]:
                    bad.append(f"{label}: empty black box")
        else:
            if pending is None:
                bad.append("launch without a report before it")
            elif len(sent) != 1 or sent[0].read_bytes() != pending:
                bad.append(f"launch: {len(sent)} reports sent, same bytes as on disk: {bool(sent) and sent[0].read_bytes() == pending}")
            if on_disk():
                bad.append("launch: the report is still on disk after sending")
            pending = None
        res["phases"].append(row)
    ids = {m["install_id"] for f in coll.glob("*.bin") for m in [telemetry_read.decode(f.read_bytes())]}
    res["install_ids"] = len(ids)
    if len(ids) != 1:
        bad.append(f"{len(ids)} install ids over the launches")
    print("telemetry:", "ok" if not bad else "; ".join(bad))
    return res


SEG = {"step": 1, "physics": 2, "frame": 8}  # app/frame_stats.mojo SEG_*; fields avg, p50, p95, p99, max, frames


def touch_check(wasm: Path, script: Path) -> int:
    """Step 2 of the A2 editor plan: the same fingers through app_touch under wasm2c (shell/native/w2c_host.c,
    LUDENS_TOUCH_SCRIPT) and under node (scripts/touch_node.mjs) give the same gestures, camera, refusals, selection,
    controls and journal, both in an 844 x 390 window at 1 pixel per dp (step 3's layout depends on the window)."""
    import ludens_wasm_rt
    out = OUT / "touch"
    b = build(wasm, False, out=out)
    native = json.loads(sh([str(out / "app_native")], env={**os.environ, "LUDENS_TOUCH_SCRIPT": str(script)}).strip().splitlines()[-1])
    node = json.loads(sh(["node", str(ROOT / "scripts/touch_node.mjs"), str(wasm), str(ludens_wasm_rt.HOST_MJS),
                          str(DEPS / "wgpu-mojo"), str(DEPS / "miniaudio-mojo"), str(script)], cwd=ROOT).strip().splitlines()[-1])
    st = native["state"]
    keys = ("touch", "ui", "selection", "journal")
    diff = [k for k in keys if st[k] != node[k]]
    same = not diff
    t = node["touch"]
    print(f"touch {script.name}: {native['events']} events, wasm2c (executable {b['exe_bytes']:,} bytes) and node: "
          f"{'the same' if same else 'DIFFERENT ' + str(diff)} report: {t['total']} gestures, {t['refused']} refused, "
          f"camera {t['cam']}, selection {node['selection']}, controls {node['ui']['clicks']}")
    (out / "report.json").write_text(json.dumps({"wasm2c": {k: st[k] for k in keys}, "node": {k: node[k] for k in keys},
                                                 "same": same}, indent=1))
    return 0 if same and native["wants"] == 1 else 1


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--wasm", type=Path, default=ROOT / "build/app.wasm")
    ap.add_argument("--frames", type=int, nargs="+", default=[600, 6000],
                    help="stats frames after the 240 scripted ones; app_frame_stats keeps the last 300. 600 shows the "
                    "first seconds (V8 still partly on its baseline tier), 6000 the steady state")
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--range-check", action="store_true")
    ap.add_argument("--reuse", action="store_true")
    ap.add_argument("--bench", action="store_true", help="also the B3 bench (app/bench.mojo): native Mojo serial, node, wasm2c")
    ap.add_argument("--gpu", action="store_true", help="also the wgpu-native build: draw, capture a frame, time the frame")
    ap.add_argument("--android", action="store_true", help="also the NDK executables (arm64-v8a, x86_64)")
    ap.add_argument("--expect", type=Path, help="no node: compare with the node results in this report.json")
    ap.add_argument("--os-probe", action="store_true", help="only the file, clipboard and crash imports (app/os_probe.mojo, "
                    "two processes over one files directory); links the app objects of an earlier run")
    ap.add_argument("--os-input", action="store_true", help="only the directory list, dialog and text input imports "
                    "(app/os_input_probe.mojo, tests/test_os_input.mjs's checks); links the app objects of an earlier run")
    ap.add_argument("--telemetry", action="store_true", help="only the #147 crash and telemetry launches (a wasm trap, a "
                    "SIGSEGV and an abort, each sent by the next launch)")
    ap.add_argument("--adb", choices=sorted(ANDROID_ABIS), help="with --expect: run that ABI's executable through adb")
    ap.add_argument("--touch", type=Path, help="only the touch script (tests/data/touch/*.txt) through app_touch: the module "
                    "(--wasm, default build/editor.wasm) under wasm2c and under node must make the same touch report")
    a = ap.parse_args()
    if a.touch:
        wasm = a.wasm if a.wasm != ROOT / "build/app.wasm" else ROOT / "build/editor.wasm"
        return touch_check(wasm, a.touch)
    if a.os_probe:
        r = os_probe()
        (OUT / "os_probe" / "report.json").write_text(json.dumps(r, indent=1))
        return 1 if r["problems"] else 0
    if a.telemetry:
        r = telemetry(a.wasm)
        (OUT / "telemetry" / "report.json").write_text(json.dumps(r, indent=1))
        return 1 if r["problems"] else 0
    if a.os_input:
        r = os_input()
        (OUT / "os_input" / "report.json").write_text(json.dumps(r, indent=1))
        return 1 if r["problems"] else 0
    if a.adb:
        if not a.expect:
            sys.exit("--adb needs --expect")
        rs = [adb_run(a.adb, f) for f in a.frames for _ in range(a.reps)]
        print(f"adb device {' '.join(rs[0]['device'])}, {a.adb}, {len(rs)} run(s)\n")
        ok = check_expect(rs, a.expect)
        (OUT / f"report_adb_{a.adb}.json").write_text(json.dumps(rs, indent=1))
        return 0 if ok else 1
    if a.expect:
        b = build(a.wasm, a.range_check)
        rs = [run_native(f) for f in a.frames for _ in range(a.reps)]
        print(f"{platform.machine()}, {b['clang']}, executable {b['exe_bytes']:,} bytes, clang -O3 {b['clang_module_s']:.0f} s\n")
        ok = check_expect(rs, a.expect)
        (OUT / f"report_{platform.machine()}.json").write_text(json.dumps({"build": b, "native": rs}, indent=1))
        return 0 if ok else 1
    if not a.wasm.is_file():
        sys.exit(f"{a.wasm} missing: run `pixi run -e wasm build-wasm` first")
    rep_path = OUT / "report.json"
    if a.reuse and (OUT / "app_native").is_file() and rep_path.is_file():
        b = json.loads(rep_path.read_text())["build"]
    else:
        b = build(a.wasm, a.range_check)
    runs = {f: ([run_native(f) for _ in range(a.reps)], [run_node(f) for _ in range(a.reps)]) for f in a.frames}
    nat, node = runs[a.frames[0]]
    ok = True
    print(f"wasm {b['wasm_bytes']:,} bytes, {b['imports']} imports ({len(b['stubbed_imports'])} stubbed) -> "
          f"C {b['c_bytes']:,} bytes / {b['c_lines']:,} lines (wasm2c {b['wasm2c_s']:.1f} s) -> "
          f"object {b['object_bytes']:,} bytes (clang -O3 {b['clang_module_s']:.1f} s), executable {b['exe_bytes']:,} bytes; "
          f"range check {'kept' if b['range_check'] else 'removed'}")
    print()
    print("| field | node (V8) | wasm2c native | equal in every run |")
    print("|---|---:|---:|:---:|")
    every = [r for n_, o_ in runs.values() for r in n_ + o_]
    for k in ("meshHash", "hash", "rmsAfterJump"):
        same = len({str(r[k]) for r in every}) == 1
        ok &= same
        print(f"| {k} | {node[0][k]} | {nat[0][k]} | {'yes' if same else 'NO'} |")
    print()
    print(f"Per frame over the last 300 of N frames after the script, median of {a.reps} runs (app_frame_stats; microseconds):")
    print()
    print("| N | segment | node avg | native avg | node / native | node p95 | native p95 |")
    print("|---:|---|---:|---:|---:|---:|---:|")
    timing = {}
    for f, (nat_f, node_f) in runs.items():
        for name, s_ in SEG.items():
            na = statistics.median(r["stats"][s_][0] for r in nat_f) / 1e3
            no = statistics.median(r["stats"][s_][0] for r in node_f) / 1e3
            n95 = statistics.median(r["stats"][s_][2] for r in nat_f) / 1e3
            o95 = statistics.median(r["stats"][s_][2] for r in node_f) / 1e3
            timing[f"{f}/{name}"] = {"node_avg_us": no, "native_avg_us": na, "node_p95_us": o95, "native_p95_us": n95}
            print(f"| {f} | {name} | {no:.1f} | {na:.1f} | {no / na:.2f} | {o95:.1f} | {n95:.1f} |")
    nat = {f: r[0] for f, r in runs.items()}
    node = {f: r[1] for f, r in runs.items()}
    rep = {"build": b, "native": nat, "node": node, "timing": timing, "equal": ok}
    if a.gpu:
        if not (a.reuse and (OUT / "gpu" / "app_native").is_file()):
            rep["gpu_build"] = build(a.wasm, a.range_check, HOST_C, OUT / "gpu", gpu=True)
        f = a.frames[-1]
        g = [run_gpu(f) for _ in range(a.reps)]
        same = all(r[k] == node[f][0][k] for r in g for k in ("meshHash", "hash"))
        drawn = all(r.get("captureColours15", 0) >= 20 for r in g)
        ok &= same and drawn
        print(f"\nwgpu-native build on {g[0]['adapter']}: hashes equal to node: {'yes' if same else 'NO'}; frame captured "
              f"after {g[0]['captureFrames']} frame(s), {g[0].get('captureColours15', 0)} distinct 15-bit colours "
              f"(build/w2c/gpu/frame.ppm)\n")
        print(f"Per frame over the last 300 of {f}, median of {a.reps} runs (microseconds, CPU side):\n")
        print("| segment | avg | p95 |")
        print("|---|---:|---:|")
        gseg = {"step": 1, "scene": 3, "push": 4, "hud": 5, "draw (encode+submit)": 6, "present": 7, "frame": 8}
        rep["gpu"] = {"runs": g, "equal": same, "drawn": drawn, "us": {}}
        for name, s_ in gseg.items():
            av = statistics.median(r["stats"][s_][0] for r in g) / 1e3
            p95 = statistics.median(r["stats"][s_][2] for r in g) / 1e3
            rep["gpu"]["us"][name] = [av, p95]
            print(f"| {name} | {av:.1f} | {p95:.1f} |")
    if a.android:
        rep["android"] = android_build(a.range_check)
    if a.bench:
        rep["bench"] = bench(a.reps, a.range_check)
        ok &= rep["bench"]["equal"]
    rep_path.write_text(json.dumps(rep, indent=1))
    print(f"\n{'equal' if ok else 'DIFFERENT'}: report in {rep_path.relative_to(ROOT)}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
