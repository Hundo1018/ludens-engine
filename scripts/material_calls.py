#!/usr/bin/env python3
"""The #16 count: wasm -> JS `wgpu*` imports and browser WebGPU calls in one frame of the editor GUI with 0, 1, 10 and 100
materials (`?scene=materials-<n>`, editor/demo_scene.mojo `material_grid`: one box per material), with the frame rate and
the renderer main thread's time per frame. Chrome in a real window under Xvfb (headless Chrome loses its WebGPU device on
a canvas draw), the counters of `?countcalls` (shell/web/app.ts), measured by scripts/panel_spike.mjs.

    pixi run -e wasm material-calls [--no-build] [--window MS] [--chrome PATH]

Writes build/material_calls.json and build/shots/materials-100.png, prints the table (docs/materials.md)."""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PORT = 8174
SCENES = [("", 0), ("materials-1", 1), ("materials-10", 10), ("materials-100", 100)]


def build() -> None:
    env = {**os.environ, "LUDENS_SHELL_GAME": "editor/shell"}
    subprocess.run(["bash", "scripts/build_wasm.sh", "build/editor.wasm"], cwd=ROOT, check=True, env=env)
    subprocess.run([sys.executable, "scripts/build_web.py", "--editor"], cwd=ROOT, check=True, stderr=subprocess.DEVNULL)


def measure(chrome: str, scene: str, window: int, shot: Path | None = None) -> dict:
    """One scene: the counts and timing, or with `shot` a PNG of one frame (?offscreen: the shell captures from its own
    texture; the canvas's texture cannot be read back)."""
    q = (f"scene={scene}&" if scene else "") + ("offscreen&nomusic" if shot else "nomusic&countcalls")
    cmd = ["xvfb-run", "-a", "node", "scripts/panel_spike.mjs", chrome, f"http://127.0.0.1:{PORT}/index.html?{q}", str(window),
           "--headed", "--warm", "5000"] + (["--shot", str(shot)] if shot else ["--counts"])
    last = {}
    for _ in range(2):  # a run that fails is run once more
        r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
        lines = [line for line in r.stdout.splitlines() if line.startswith("{")]
        last = json.loads(lines[-1]) if lines else {"error": (r.stdout + r.stderr).strip()[-400:]}
        if r.returncode == 0 and not last.get("error"):
            return last
    return last


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("--window", type=int, default=3000, help="ms measured per scene")
    ap.add_argument("--chrome", default=shutil.which("google-chrome") or shutil.which("chromium"))
    a = ap.parse_args()
    if not a.chrome or not shutil.which("xvfb-run"):
        sys.exit("material_calls: needs Chrome and xvfb-run")
    if not a.no_build:
        build()
    shots = ROOT / "build/shots"
    shots.mkdir(parents=True, exist_ok=True)
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(PORT), "build/editor-web"], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    rows = []
    try:
        time.sleep(1.5)
        for scene, n in SCENES:
            r = measure(a.chrome, scene, a.window)
            b = r.get("boundary") or {}
            names = b.get("names", {})
            rows.append({"materials": n, "imports": b.get("imports"), "webgpu": b.get("webgpu"),
                         "draws": sum(v for k, v in names.items() if k.startswith("wgpuRenderPassEncoderDraw")),
                         "pipelines": names.get("wgpuRenderPassEncoderSetPipeline"), "writes": names.get("wgpuQueueWriteBuffer"),
                         "fps": r.get("fps"), "task_ms": r.get("task_ms"), "names": names, "error": r.get("error")})
        measure(a.chrome, "materials-100", 500, shots / "materials-100.png")
    finally:
        server.kill()
    (ROOT / "build/material_calls.json").write_text(json.dumps(rows, indent=1))
    print("| materials | wgpu* imports | WebGPU calls | draws | pipelines set | buffer writes | fps | main-thread ms |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|")
    for r in rows:
        print(f"| {r['materials']} | {r['imports']} | {r['webgpu']} | {r['draws']} | {r['pipelines']} | {r['writes']} | {r['fps']} | {r['task_ms']} |")
    bad = [r for r in rows if r["error"] or r["imports"] is None]
    for r in bad:
        print(f"material_calls: {r['materials']} materials: {r['error']}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
