#!/usr/bin/env python3
"""2D draw cost at scale (#191): draw calls and frame time of SpritePass for 10,000 sprites and a 256 x 256 tilemap at
1920 x 1080 (app/sprite_bench.mojo), natively (wgpu-native, headless) and in headless Chrome (WebGPU).

    pixi run -e wasm sprite-bench                 # both
    pixi run -e wasm sprite-bench -- --native     # native only
    pixi run -e wasm sprite-bench -- --web        # web only (builds the web bundle)

`ms/frame` is wall time over the frames (CPU and GPU overlapped, the last frame read back); `draw ms` is the CPU part
of SceneRendererOf.draw (build_scene, sort, pack, upload, encode, submit). With no hardware adapter (CI, containers)
the GPU is a software rasterizer: lavapipe natively, SwiftShader in Chrome; the numbers then measure those."""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import native_libs  # noqa: E402
from parity_hashes import D, entry_build  # noqa: E402
from bench import serial_engine  # noqa: E402

FRAMES = 60
LINE = re.compile(r"scene (\d+) frames (\d+) draws (\d+) triangles (\d+) records (\d+) update_ns (\d+) draw_ns (\d+) "
                  r"wall_ns (\d+) dropped (\d+) build_ns (\d+) \| (.*)")
NAMES = ["10k sprites, 1 atlas", "10k sprites, 2 atlases interleaved", "256x256 tilemap, 1:1, scrolling",
         "256x256 tilemap, whole map in view"]


def native(frames: int) -> list[dict]:
    native_libs.build_all()
    if not native_libs.wgpu_native_present():
        sys.exit("libwgpu_native.so / libwgpu_mojo_cb.so are missing from .pixi/envs/wasm/lib")
    ma, wg, eng = D / "miniaudio-mojo", D / "wgpu-mojo", serial_engine()
    entry_build("app/sprite_bench_main.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/sprite_bench")
    env = dict(os.environ, CONDA_PREFIX=str(ROOT / ".pixi/envs/wasm"))
    r = subprocess.run([str(ROOT / "build/sprite_bench"), str(frames)], capture_output=True, text=True, env=env, check=False)
    if r.returncode:
        sys.exit((r.stdout + r.stderr)[-2000:])
    return [_row(m) for m in LINE.findall(r.stdout)]


def _row(m) -> dict:
    s, f, d, t, rec, u, dr, w, drop, bld, name = m
    f = int(f)
    return {"scene": int(s), "name": name.strip(), "frames": f, "draws": int(d), "triangles": int(t), "records": int(rec),
            "update_ms": int(u) / 1e6 / f, "draw_ms": int(dr) / 1e6 / f, "frame_ms": int(w) / 1e6 / f, "dropped": int(drop),
            "build_ms": int(bld) / 1e6 / f}


def web(frames: int) -> tuple[list[dict], str]:
    chrome = os.environ.get("CHROME") or shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("sprite_bench: no Chrome found (set CHROME)")
    subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    port = os.environ.get("PORT", "8144")
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", port, "build/web"], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        r = subprocess.run(["node", "scripts/sprite_bench_web.mjs", chrome, f"http://127.0.0.1:{port}/index.html?offscreen",
                            str(frames), "600"], cwd=ROOT, capture_output=True, text=True, check=False)
    finally:
        server.kill()
    if r.returncode:
        sys.exit((r.stdout + r.stderr)[-2000:])
    out = json.loads(r.stdout.strip().splitlines()[-1])
    rows = [_row((str(i), *[str(v) for v in s["r"]], NAMES[i])) for i, s in enumerate(out["scenes"])]
    return rows, out["adapter"]


def table(title: str, rows: list[dict]) -> None:
    print(f"\n{title}\n")
    print("| scene | draw calls | triangles | records | ms/frame (wall) | draw ms (CPU) | of it build_scene ms | update ms (CPU) | dropped |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for r in rows:
        print(f"| {r['name']} | {r['draws']} | {r['triangles']} | {r['records']} | {r['frame_ms']:.2f} | {r['draw_ms']:.2f} "
              f"| {r['build_ms']:.2f} | {r['update_ms']:.3f} | {r['dropped']} |")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--native", action="store_true")
    ap.add_argument("--web", action="store_true")
    ap.add_argument("--frames", type=int, default=FRAMES)
    a = ap.parse_args()
    both = not a.native and not a.web
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    nat = webr = None
    if a.native or both:
        nat = native(a.frames)
        table(f"native (wgpu-native, {os.environ.get('WGPU_BACKEND', 'default backend')}), 1920 x 1080, {a.frames} frames", nat)
    if a.web or both:
        webr, adapter = web(a.frames)
        table(f"web (headless Chrome, adapter: {adapter}), 1920 x 1080, {a.frames} frames", webr)
    ok = True
    if nat and webr:  # the work is the same on both sides; only the times differ
        for n, w in zip(nat, webr, strict=True):
            if (n["draws"], n["triangles"], n["records"]) != (w["draws"], w["triangles"], w["records"]):
                print(f"MISMATCH {n['name']}: native {n['draws']}/{n['triangles']}/{n['records']} web {w['draws']}/{w['triangles']}/{w['records']}")
                ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
