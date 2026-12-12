#!/usr/bin/env python3
"""Measurements that need real phones (ludens-engine #21, #22, #25; docs/bench-mobile.md), as steps a person with the
phones runs. Each step writes JSON under build/phones/; `report` turns them into the tables of docs/bench-mobile.md.

    python3 scripts/phone_check.py prepare                 # this machine: bench.wasm, the site, reference hashes, the
                                                           # wasm2c bench here, and its arm64-v8a build (NDK r30)
    python3 scripts/phone_check.py inventory               # every phone adb sees: model, SoC, GPU, Android, Chrome, WebView
    python3 scripts/phone_check.py web --serial S          # route A on that phone's Chrome (needs USB debugging)
    python3 scripts/phone_check.py web --chrome PATH       # the same steps in a desktop Chrome (checks the script)
    python3 scripts/phone_check.py native --serial S [--apk] [--sustain 300]
                                                           # route B: the wasm2c bench on the phone (peak RSS); --apk
                                                           # also scripts/android_apk.py --run there, start time, size;
                                                           # --sustain: the 1000-body scene back to back for N seconds
    python3 scripts/phone_check.py godot --godot BIN [--engine default|jolt] [--serial S] [--threads N] [--sustain 300]
                                                           # the same scenes in Godot 4: here headless, or exported,
                                                           # installed and run on the phone
    python3 scripts/phone_check.py report [--csv F]        # markdown tables (and a CSV) from everything under build/phones/

Run it with the project environment (`pixi run -e wasm phone-check -- ...`); `prepare` needs
`pixi run -e wasm build-web` and `pixi run -e wasm w2c-host` first (build/web, build/w2c/report.json).

The scenes (app/bench.mojo; scripts/phone/godot/main.gd builds the same in Godot): `boxes` n unit cubes in one layer
on a static floor, a tick and a pose gather per frame; `stack` 10 cubes in a column, 600 ticks, the largest horizontal
drift. The same .wasm gives the same hashes everywhere, so every run is also compared with the reference here."""
from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
OUT = ROOT / "build/phones"
SITE = OUT / "site"
SIZES = [(100, 600), (1000, 300), (10000, 60)]  # bodies, frames measured (app/bench.mojo bench_run)
STACK = (10, 600)  # boxes, ticks (app/bench.mojo bench_stack)
SUSTAIN = (1000, 600)  # bodies, frames of one block of the sustained run
PORT = 8000
DEVTOOLS_PORT = 9333
GODOT_PKG = "org.ludens.bench"
GODOT_ENGINES = {"default": "DEFAULT", "jolt": "Jolt Physics"}


def sh(cmd: list[str], **kw) -> str:
    r = subprocess.run(cmd, capture_output=True, text=True, check=False, **kw)
    if r.returncode:
        sys.exit(f"phone_check: {' '.join(map(str, cmd))[:200]} failed ({r.returncode}):\n{(r.stdout + r.stderr)[-3000:]}")
    return r.stdout


def adb(serial: str, *args: str) -> str:
    return sh(["adb", "-s", serial, *args])


def bench_args() -> list[str]:
    return [f"{n}:{f}" for n, f in SIZES] + [f"stack:{STACK[0]}:{STACK[1]}"]


def bench_query() -> str:
    return "n=" + ",".join(f"{n}:{f}" for n, f in SIZES) + f"&stack={STACK[0]}:{STACK[1]}"


def write(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=1))
    print(f"phone_check: wrote {path.relative_to(ROOT)}")


def bench_json(line: str) -> dict:
    """w2c_bench.c's line -> {"<n>": {"physics_ms", "gather_ms", "hash"}, "stack": {"drift_um", "hash"}}."""
    raw = json.loads([x for x in line.splitlines() if x.startswith("{")][-1])
    out = {}
    for k, v in raw.items():
        out[k] = {"drift_um": v[0], "hash": v[1]} if k == "stack" else {"physics_ms": v[0] / 1e6, "gather_ms": v[1] / 1e6, "hash": v[2]}
    return out


# ---- prepare: everything the phones are compared with, made on this machine


def prepare(args) -> int:
    import bench as b3
    import ludens_wasm_rt
    import w2c_host
    web = ROOT / "build/web"
    if not (web / "app.wasm").is_file():
        sys.exit("phone_check: build/web missing: run `pixi run -e wasm build-web` first")
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True, capture_output=True)
    b3.build("--target", "wasm64", "-o", "build/bench.wasm", "--export", "bench_*")
    if SITE.exists():
        shutil.rmtree(SITE)
    shutil.copytree(web, SITE)
    shutil.copyfile(ROOT / "build/bench.wasm", SITE / "bench.wasm")
    shutil.copyfile(ROOT / "scripts/phone/bench.html", SITE / "bench.html")
    ref: dict = {"sizes": SIZES, "stack": STACK}
    # the game page's hash after 300 ticks, seed 0, no drawing: node runs the same app.wasm (scripts/game_run.mjs)
    job = OUT / "job.json"
    job.parent.mkdir(parents=True, exist_ok=True)
    job.write_text(json.dumps({"ticks": 300, "seed": 0, "scene": "", "state": False}))
    deps = ROOT / "build/deps"
    lines = sh(["node", "--experimental-strip-types", str(ROOT / "scripts/game_run.mjs"), str(web / "app.wasm"),
                str(ludens_wasm_rt.HOST_MJS), str(deps / "wgpu-mojo"), str(deps / "miniaudio-mojo"), str(job)], cwd=ROOT).splitlines()
    ref["game_hash300"] = next(json.loads(ln)["hash"] for ln in reversed(lines) if ln.startswith("{") and json.loads(ln).get("tick") == 300)
    # the bench scenes under node: their hashes are what every phone must give
    js = (f"import('{ludens_wasm_rt.HOST_MJS}').then(async m => {{ const rt = await m.instantiate(require('fs')"
          f".readFileSync('{ROOT / 'build/bench.wasm'}')); const p = rt.alloc(24); const out = {{}};"
          f"for (const [n, f] of {json.dumps(SIZES)}) {{ if (rt.call('bench_run', n, f, p) !== 0) throw 1;"
          "const v = new BigUint64Array(rt.mem(), Number(p), 3); out[n] = [Number(v[0]), Number(v[1]), v[2].toString()]; }"
          f"if (rt.call('bench_stack', {STACK[0]}, {STACK[1]}, p) !== 0) throw 2;"
          "const s = new BigUint64Array(rt.mem(), Number(p), 2); out.stack = [Number(s[0]), s[1].toString()];"
          "console.log(JSON.stringify(out)); })")
    ref["node"] = bench_json(sh(["node", "-e", js]))
    # route B here: the bench through wasm2c on this machine, then the same C for the phone (arm64-v8a, NDK)
    d = w2c_host.OUT / "bench"
    ref["w2c_build"] = w2c_host.build(ROOT / "build/bench.wasm", False, ROOT / "shell/native/w2c_bench.c", d)
    ref["wasm2c_here"] = bench_json(sh([str(d / "app_native"), *bench_args()]))
    ref["android_exe"] = android_bench_build(d)
    bad = [k for k in ref["node"] if ref["node"][k]["hash"] != ref["wasm2c_here"][k]["hash"]]
    print(f"phone_check: game hash after 300 ticks {ref['game_hash300']}")
    for k, v in ref["node"].items():
        print(f"  {k}: node {v} | wasm2c {ref['wasm2c_here'][k]}")
    write(OUT / "reference.json", ref)
    if bad:
        print(f"phone_check: node and wasm2c differ on {bad}")
        return 1
    return 0


def android_bench_build(d: Path) -> dict:
    """The C that w2c_host.build wrote for the bench, with the NDK's clang for arm64-v8a: an executable adb runs from
    /data/local/tmp. Every LOAD segment must be 16 KB aligned (Play, #22)."""
    import w2c_host
    ndk = w2c_host.fetch_ndk()
    bin_ = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin"
    wabt = w2c_host.wabt_prefix()
    rt = wabt / "share/wabt/wasm2c"
    out = d / "android"
    out.mkdir(parents=True, exist_ok=True)
    cc = [str(bin_ / f"aarch64-linux-android{w2c_host.ANDROID_API}-clang"), "-O3", "-ffp-contract=off", "-w", f"-I{d}",
          f"-I{wabt / 'include'}", f"-I{rt}"]
    objs = []
    for src in (d / "app.c", rt / "wasm-rt-impl.c", rt / "wasm-rt-mem-impl.c", ROOT / "shell/native/w2c_bench.c", d / "stubs.c"):
        objs.append(out / (src.stem + ".o"))
        sh([*cc, "-c", str(src), "-o", str(objs[-1])])
    exe = out / "bench_arm64"
    sh([*cc, *map(str, objs), "-lm", "-o", str(exe)])
    aligns = sorted({int(x, 16) for x in re.findall(r"^\s*LOAD\s.*\s(0x[0-9a-f]+)$", sh([str(bin_ / "llvm-readelf"), "-lW", str(exe)]), re.M)})
    if not aligns or min(aligns) < 16384:
        sys.exit(f"phone_check: {exe} LOAD alignment {aligns}, Play needs 16 KB")
    print(f"phone_check: {exe.relative_to(ROOT)} {exe.stat().st_size:,} bytes, LOAD align {aligns}")
    return {"exe": str(exe.relative_to(ROOT)), "bytes": exe.stat().st_size, "load_align": aligns, "ndk": w2c_host.NDK_VERSION}


def reference() -> dict:
    f = OUT / "reference.json"
    if not f.is_file():
        sys.exit("phone_check: run `phone_check.py prepare` first")
    return json.loads(f.read_text())


# ---- inventory


PROPS = {"model": "ro.product.model", "maker": "ro.product.manufacturer", "soc": "ro.soc.model", "soc_maker": "ro.soc.manufacturer",
         "board": "ro.board.platform", "android": "ro.build.version.release", "sdk": "ro.build.version.sdk",
         "abi": "ro.product.cpu.abi", "vulkan_hw": "ro.hardware.vulkan", "page_size": None}


def devices() -> list[str]:
    return [ln.split()[0] for ln in sh(["adb", "devices"]).splitlines()[1:] if ln.strip().endswith("device")]


def package_version(serial: str, pkg: str) -> str:
    m = re.search(r"versionName=(\S+)", adb(serial, "shell", "dumpsys", "package", pkg))
    return m.group(1) if m else ""


def device_info(serial: str) -> dict:
    info = {"serial": serial}
    for k, p in PROPS.items():
        info[k] = adb(serial, "shell", "getconf PAGE_SIZE" if p is None else f"getprop {p}").strip()
    gles = re.search(r"GLES: (.+)", adb(serial, "shell", "dumpsys", "SurfaceFlinger"))
    info["gpu"] = gles.group(1).strip() if gles else ""
    feats = adb(serial, "shell", "pm", "list", "features")
    vk = re.search(r"android\.hardware\.vulkan\.version=(\d+)", feats)
    info["vulkan"] = f"{int(vk.group(1)) >> 22}.{(int(vk.group(1)) >> 12) & 0x3FF}" if vk else ""
    mem = re.search(r"MemTotal:\s+(\d+)", adb(serial, "shell", "cat", "/proc/meminfo"))
    info["ram_mb"] = int(mem.group(1)) // 1024 if mem else 0
    info["chrome"] = package_version(serial, "com.android.chrome")
    info["webview"] = package_version(serial, "com.google.android.webview")
    return info


def inventory(args) -> int:
    for s in ([args.serial] if args.serial else devices()):
        info = device_info(s)
        print(json.dumps(info))
        write(OUT / s / "device.json", info)
    return 0


# ---- route A: the web build in the phone's Chrome


def compare_bench(got: dict, ref: dict) -> list[str]:
    bad = []
    for k, v in ref["node"].items():
        g = got.get(k)
        h = g.get("hash") if isinstance(g, dict) else (g[-1] if g else None)
        if str(h) != str(v["hash"]):
            bad.append(f"bench {k}: hash {h}, reference {v['hash']}")
    return bad


def web(args) -> int:
    ref = reference()
    server = subprocess.Popen([sys.executable, str(ROOT / "shell/web/serve.py"), str(PORT), str(SITE)],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    name = args.serial or "desktop-chrome"
    out = OUT / name / "web.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    try:
        time.sleep(1.5)
        if args.serial:
            adb(args.serial, "reverse", f"tcp:{PORT}", f"tcp:{PORT}")  # the phone's localhost:8000 is this machine's
            adb(args.serial, "shell", "am", "start", "-n", "com.android.chrome/com.google.android.apps.chrome.Main", "-d", "about:blank")
            time.sleep(3)
            adb(args.serial, "forward", f"tcp:{DEVTOOLS_PORT}", "localabstract:chrome_devtools_remote")
            target = ["--port", str(DEVTOOLS_PORT)]
        else:
            target = ["--chrome", args.chrome]
        r = subprocess.run(["node", str(ROOT / "scripts/phone_web.mjs"), *target, f"http://localhost:{PORT}", bench_query(), str(out)],
                           cwd=ROOT, check=False)
    finally:
        server.kill()
    if r.returncode:
        return r.returncode
    got = json.loads(out.read_text())
    bench = {k: ({"drift_um": v[0], "hash": v[1]} if k == "stack" else {"physics_ms": v[0], "gather_ms": v[1], "hash": v[2]})
             for k, v in got.get("bench", {}).items() if k != "error"}
    got["bench"] = {**bench, "error": got.get("bench", {}).get("error", "")}
    bad = compare_bench(bench, ref)
    game = got.get("game", {})
    if str(game.get("hash300")) != str(ref["game_hash300"]):
        bad.append(f"game hash after 300 ticks {game.get('hash300')}, reference {ref['game_hash300']}")
    if not game.get("drawn"):
        bad.append("the game page drew no frame in 20 s (no WebGPU device?)")
    if got.get("memory64") is not True:
        bad.append(f"memory64: {got.get('memory64')}")
    got["problems"] = bad
    write(out, got)
    for b in bad:
        print("PROBLEM:", b)
    print(f"phone_check web {name}: {'PASS' if not bad else 'FAIL'}")
    return 1 if bad else 0


# ---- route B: wasm2c on the phone


def native(args) -> int:
    ref = reference()
    exe = ROOT / ref["android_exe"]["exe"]
    adb(args.serial, "push", str(exe), "/data/local/tmp/ludens_bench")
    runs, rss = [], []
    for _ in range(args.reps):
        # toybox time -v prints the peak resident set ("Max RSS: N KiB") on stderr
        out = adb(args.serial, "shell", "chmod 755 /data/local/tmp/ludens_bench && /system/bin/time -v /data/local/tmp/ludens_bench "
                  + " ".join(bench_args()) + " 2>&1")
        runs.append(bench_json(out))
        m = re.search(r"Max RSS:\s*(\d+)", out)
        rss.append(int(m.group(1)) if m else None)
    res = {"device": device_info(args.serial), "runs": runs, "rss_kb_max": max([r for r in rss if r] or [0]) or None,
           "problems": [p for r in runs for p in compare_bench(r, ref)]}
    if args.sustain:
        res["sustained"] = sustained(lambda: bench_json(adb(args.serial, "shell", f"/data/local/tmp/ludens_bench {SUSTAIN[0]}:{SUSTAIN[1]}")),
                                     args.sustain)
    if args.apk:
        env = {**__import__("os").environ, "ANDROID_SERIAL": args.serial}
        r = subprocess.run([sys.executable, str(ROOT / "scripts/android_apk.py"), "--run", "--expect", str(ROOT / "build/w2c/report.json")],
                           cwd=ROOT, env=env, check=False)
        res["apk_run"] = r.returncode
        if r.returncode:
            res["problems"].append("scripts/android_apk.py --run failed (build/android/logcat.txt)")
        t = re.search(r"TotalTime: (\d+)", adb(args.serial, "shell", "am", "start", "-W", "-S", "-n", "org.ludens.probe/.LudensActivity"))
        res["start_ms"] = int(t.group(1)) if t else None
        res["apk_bytes"] = (ROOT / "build/android/ludens-debug.apk").stat().st_size
    write(OUT / args.serial / "native.json", res)
    for p in res["problems"]:
        print("PROBLEM:", p)
    return 1 if res["problems"] else 0


def sustained(run_block, seconds: float) -> list[dict]:
    """Runs the SUSTAIN scene back to back for `seconds` of wall time (#25 "持續效能": does the tick slow down as the
    phone heats up and lowers its clocks?). One row per block: seconds since the start, physics ms per tick (p50)."""
    rows, t0 = [], time.time()
    while time.time() - t0 < seconds:
        r = run_block()[str(SUSTAIN[0])]
        rows.append({"t_s": round(time.time() - t0, 1), "physics_ms": r["physics_ms"]})
    first, last = rows[0]["physics_ms"], rows[-1]["physics_ms"]
    print(f"sustained {len(rows)} blocks over {seconds:.0f} s: physics ms first {first:.3f}, last {last:.3f}, ratio {last / first:.2f}")
    return rows


# ---- Godot 4 on the same scenes


def godot_project(engine: str, threads: int, sustain: float = 0) -> Path:
    d = OUT / f"godot-{engine}"
    if d.exists():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    shutil.copyfile(ROOT / "scripts/phone/godot/main.gd", d / "main.gd")
    (d / "bench.json").write_text(json.dumps({"n": SIZES, "stack": STACK, "sustain": [*SUSTAIN, sustain]}))
    (d / "main.tscn").write_text('[gd_scene load_steps=2 format=3]\n\n[ext_resource type="Script" path="res://main.gd" id="1"]\n\n'
                                 '[node name="Main" type="Node3D"]\nscript = ExtResource("1")\n')
    (d / "project.godot").write_text(f"""config_version=5

[application]
config/name="ludens-bench-{engine}"
run/main_scene="res://main.tscn"

[physics]
3d/physics_engine="{GODOT_ENGINES[engine]}"
common/physics_ticks_per_second=60
common/max_physics_steps_per_frame=1
3d/default_gravity=9.81

[rendering]
renderer/rendering_method="mobile"
""" + (f"\n[threading]\nworker_pool/max_threads={threads}\n" if threads else ""))
    (d / "export_presets.cfg").write_text(f"""[preset.0]
name="Android"
platform="Android"
runnable=true
export_filter="all_resources"
include_filter="bench.json"
export_path="ludens-bench-{engine}.apk"

[preset.0.options]
gradle_build/use_gradle_build=false
architectures/arm64-v8a=true
architectures/armeabi-v7a=false
architectures/x86=false
architectures/x86_64=false
package/unique_name="{GODOT_PKG}.{engine}"
package/name="ludens bench {engine}"
version/code=1
version/name="1.0"
""")
    return d


def godot_line(text: str) -> dict:
    m = re.search(r"LUDENS_GODOT (\{.*\})", text)
    if not m:
        sys.exit(f"phone_check: no LUDENS_GODOT line:\n{text[-3000:]}")
    return json.loads(m.group(1))


def godot(args) -> int:
    d = godot_project(args.engine, args.threads, args.sustain)
    version = sh([args.godot, "--version"]).strip()
    if not args.serial:
        # here: headless, one tick per frame with no waiting (--fixed-fps 60 turns real-time sync off)
        t0 = time.time()
        r = subprocess.run([args.godot, "--headless", "--path", str(d), "--fixed-fps", "60"], capture_output=True, text=True,
                           check=False, timeout=3600)
        res = {"godot": version, "where": "here", "seconds": time.time() - t0, "result": godot_line(r.stdout + r.stderr)}
        write(OUT / "here" / f"godot-{args.engine}{'-t' + str(args.threads) if args.threads else ''}.json", res)
        print(json.dumps(res["result"], indent=1))
        return 0
    # the phone: export templates for this Godot version and the Android SDK must be set up in Godot's editor settings
    apk = d / f"ludens-bench-{args.engine}.apk"
    sh([args.godot, "--headless", "--path", str(d), "--export-release", "Android", str(apk)])
    adb(args.serial, "install", "-r", str(apk))
    adb(args.serial, "logcat", "-c")
    pkg = f"{GODOT_PKG}.{args.engine}"
    start = adb(args.serial, "shell", "am", "start", "-W", "-S", "-n", f"{pkg}/com.godot.game.GodotApp")
    t = re.search(r"TotalTime: (\d+)", start)
    deadline, text = time.time() + 1800, ""
    rss = []
    while time.time() < deadline and "LUDENS_GODOT" not in text:
        time.sleep(5)
        m = re.search(r"TOTAL RSS:\s+(\d+)|TOTAL:\s+(\d+)", adb(args.serial, "shell", "dumpsys", "meminfo", pkg))
        if m:
            rss.append(int(m.group(1) or m.group(2)))
        text = sh(["adb", "-s", args.serial, "logcat", "-d", "-s", "godot:*"])
    res = {"godot": version, "where": args.serial, "start_ms": int(t.group(1)) if t else None, "apk_bytes": apk.stat().st_size,
           "rss_kb_max": max(rss) if rss else None, "device": device_info(args.serial), "result": godot_line(text)}
    write(OUT / args.serial / f"godot-{args.engine}.json", res)
    return 0


# ---- report


def report(args) -> int:
    rows = []
    for f in sorted(OUT.glob("*/*.json")):
        if f.parent.name in ("site",) or f.name == "device.json":
            continue
        data = json.loads(f.read_text())
        where = f.parent.name
        if f.name == "web.json":
            b = data.get("bench", {})
            for n, _ in SIZES:
                v = b.get(str(n), {})
                rows.append((where, "ours, A (browser wasm64), 1 thread", str(n), v.get("physics_ms"), None, None, v.get("gather_ms"), None))
            s = b.get("stack", {})
            rows.append((where, "ours, A (browser wasm64), 1 thread", "stack", None, None, None, None, s.get("drift_um")))
        elif f.name == "native.json":
            r = data["runs"][0]
            for n, _ in SIZES:
                v = r[str(n)]
                rows.append((where, "ours, B (wasm2c), 1 thread", str(n), v["physics_ms"], None, None, v["gather_ms"], None))
            rows.append((where, "ours, B (wasm2c), 1 thread", "stack", None, None, None, None, r["stack"]["drift_um"]))
        elif f.name.startswith("godot-"):
            r = data["result"]
            threads = r.get("worker_threads", -1)
            label = f"Godot {data['godot'].split('.official')[0]} {r['engine']}, " + ("all cores" if threads in (-1, 0) else f"{threads} thread")
            for n, _ in SIZES:
                v = r.get(str(n), {})
                rows.append((where, label, str(n), v.get("physics_ms_p50"), v.get("physics_ms_mean"), v.get("physics_ms_p95"),
                             v.get("gather_ms_p50"), None))
            rows.append((where, label, "stack", None, None, None, None, r.get("stack", {}).get("drift_um")))
    ref = OUT / "reference.json"
    if ref.is_file():
        r = json.loads(ref.read_text())["wasm2c_here"]
        for n, _ in SIZES:
            rows.append(("here", "ours, B (wasm2c), 1 thread", str(n), r[str(n)]["physics_ms"], None, None, r[str(n)]["gather_ms"], None))
        rows.append(("here", "ours, B (wasm2c), 1 thread", "stack", None, None, None, None, r["stack"]["drift_um"]))
    fmt = lambda v: "" if v is None else (f"{v:.3f}" if isinstance(v, float) else str(v))  # noqa: E731
    head = ["device", "engine", "scene", "physics ms / tick p50", "mean", "p95", "gather ms p50", "stack drift µm"]
    print("| " + " | ".join(head) + " |")
    print("|---|---|---|---:|---:|---:|---:|---:|")
    for row in rows:
        print("| " + " | ".join(fmt(v) for v in row) + " |")
    # the other #25 columns where a run recorded them: start time, package size, peak memory, sustained ratio
    extra = []
    for f in sorted(OUT.glob("*/*.json")):
        if f.parent.name == "site":
            continue
        data = json.loads(f.read_text())
        sus = data.get("sustained") or data.get("result", {}).get("sustained") if isinstance(data, dict) else None
        cells = (data.get("start_ms"), data.get("apk_bytes"), data.get("rss_kb_max"),
                 f"{sus[-1]['physics_ms'] / sus[0]['physics_ms']:.2f} ({len(sus)} blocks, {sus[-1]['t_s']:.0f} s)" if sus else None)
        if any(c is not None for c in cells):
            extra.append((f.parent.name, f.stem, *cells))
    if extra:
        print("\n| device | run | start ms | APK bytes | peak RSS KiB | sustained: last / first block |")
        print("|---|---|---:|---:|---:|---|")
        for row in extra:
            print("| " + " | ".join(fmt(v) for v in row) + " |")
    if args.csv:
        import csv
        with open(args.csv, "w", newline="") as fh:
            w = csv.writer(fh)
            w.writerow(head)
            w.writerows(rows)
        print(f"\nphone_check: {len(rows)} rows -> {args.csv}")
    return 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("prepare")
    p = sub.add_parser("inventory")
    p.add_argument("--serial")
    p = sub.add_parser("web")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--serial")
    g.add_argument("--chrome")
    p = sub.add_parser("native")
    p.add_argument("--serial", required=True)
    p.add_argument("--reps", type=int, default=3)
    p.add_argument("--apk", action="store_true")
    p.add_argument("--sustain", type=float, default=0, help="also run the 1000-body scene back to back for this many seconds (#25: 300)")
    p = sub.add_parser("godot")
    p.add_argument("--godot", required=True)
    p.add_argument("--engine", choices=sorted(GODOT_ENGINES), default="default")
    p.add_argument("--serial")
    p.add_argument("--threads", type=int, default=0, help="Godot's worker pool size (0: its default, all cores); ours is one thread")
    p.add_argument("--sustain", type=float, default=0, help="also run the 1000-body scene back to back for this many seconds (#25: 300)")
    p = sub.add_parser("report")
    p.add_argument("--csv", help="also write every row to this CSV file (the raw data #25 asks for)")
    a = ap.parse_args(argv)
    return {"prepare": prepare, "inventory": inventory, "web": web, "native": native, "godot": godot, "report": report}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
