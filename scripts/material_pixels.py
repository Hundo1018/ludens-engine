#!/usr/bin/env python3
"""The #16 pixel comparison: the editor's `materials-100` scene (100 boxes, a material each: color, uv, triplanar, pbr)
drawn natively and in the browser, and the per-browser difference against the native frame.

    pixi run -e wasm material-pixels [--no-build] [--reuse] [--chrome PATH] [--firefox PATH --geckodriver PATH]

Native: the same build/editor.wasm through wasm2c and wgpu-native (scripts/w2c_host.py `build(gpu=True)`,
shell/native/w2c_host.c with W2C_SCENE / W2C_WIDTH / W2C_HEIGHT), on the first Vulkan adapter (lavapipe without a GPU),
960 x 540, the HUD font loaded. Browser: `?offscreen&scene=materials-100` in a real window under Xvfb, one frame read back
through the shell's capture (scripts/panel_spike.mjs, scripts/panel_spike_firefox.mjs `--shot`). Both are RGBA8 frames
of the shell's own texture, not of the window. For each browser: the largest channel difference of any pixel and the
fraction of pixels over 8 and over 32, against the `materials` row of shell/web/pixel_tolerance.json. Writes
build/material_pixels.json and the frames to build/shots/materials_*.png."""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
PORT = 8175
W, H = 960, 540
SCENE = "materials-100"
OUT = ROOT / "build/w2c/editor-gpu"
SHOTS = ROOT / "build/shots"


def build_wasm() -> None:
    env = {**os.environ, "LUDENS_SHELL_GAME": "editor/shell"}
    subprocess.run(["bash", "scripts/build_wasm.sh", "build/editor.wasm"], cwd=ROOT, check=True, env=env)
    subprocess.run([sys.executable, "scripts/build_web.py", "--editor"], cwd=ROOT, check=True, stderr=subprocess.DEVNULL)


def native(reuse: bool) -> Image.Image:
    import w2c_host
    exe = OUT / "app_native"
    if not (reuse and exe.is_file()):
        w2c_host.build(ROOT / "build/editor.wasm", False, w2c_host.HOST_C, OUT, gpu=True)
    ppm = OUT / "materials.ppm"
    env = {**os.environ, "W2C_SCENE": SCENE, "W2C_WIDTH": str(W), "W2C_HEIGHT": str(H)}
    p = subprocess.run([str(exe), "0", str(ppm), str(ROOT / "build/editor-web/font.lfont")], env=env, capture_output=True,
                       text=True, check=False)
    if p.returncode or not ppm.is_file():
        sys.exit(f"material_pixels: {exe} failed ({p.returncode}):\n{(p.stdout + p.stderr)[-2000:]}")
    adapter = next((ln.split("adapter ", 1)[1] for ln in p.stderr.splitlines() if "w2c wgpu: adapter" in ln), "?")
    print(f"material_pixels: native frame on {adapter}")
    return Image.open(ppm).convert("RGB")


def browser(cmd: list[str], png: Path) -> Image.Image | None:
    for _ in range(2):  # a run that fails is run once more
        png.unlink(missing_ok=True)
        subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
        if png.is_file():
            return Image.open(png).convert("RGB")
    return None


def diff(a: Image.Image, b: Image.Image) -> dict:
    if a.size != b.size:
        return {"error": f"sizes differ: {a.size} {b.size}"}
    pa, pb = a.tobytes(), b.tobytes()
    worst, over8, over32 = 0, 0, 0
    for i in range(0, len(pa), 3):
        d = max(abs(pa[i] - pb[i]), abs(pa[i + 1] - pb[i + 1]), abs(pa[i + 2] - pb[i + 2]))
        worst = max(worst, d)
        over8 += d > 8
        over32 += d > 32
    n = len(pa) // 3
    return {"maxDelta": worst, "fracOver8": round(over8 / n, 6), "fracOver32": round(over32 / n, 6), "over8": over8, "over32": over32}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("--reuse", action="store_true", help="keep build/w2c/editor-gpu/app_native if it exists")
    ap.add_argument("--chrome", default=shutil.which("google-chrome") or shutil.which("chromium"))
    ap.add_argument("--firefox", default=shutil.which("firefox"))
    ap.add_argument("--geckodriver", default=shutil.which("geckodriver"))
    a = ap.parse_args()
    if not shutil.which("xvfb-run"):
        sys.exit("material_pixels: needs xvfb-run")
    if not a.no_build:
        build_wasm()
    SHOTS.mkdir(parents=True, exist_ok=True)
    ref = native(a.reuse)
    ref.save(SHOTS / "materials_native.png")
    url = f"http://127.0.0.1:{PORT}/index.html?offscreen&scene={SCENE}&nomusic"
    runs = {}
    if a.chrome:
        runs["chrome"] = ["xvfb-run", "-a", "node", "scripts/panel_spike.mjs", a.chrome, url, "500", "--headed", "--warm", "5000",
                          "--shot", str(SHOTS / "materials_chrome.png")]
    if a.firefox and a.geckodriver:
        runs["firefox"] = ["xvfb-run", "-a", "node", "scripts/panel_spike_firefox.mjs", a.geckodriver, a.firefox, url, "500",
                           "--headed", "--warm", "6000", "--shot", str(SHOTS / "materials_firefox.png")]
    limits = json.loads((ROOT / "shell/web/pixel_tolerance.json").read_text()).get("materials", {})
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(PORT), "build/editor-web"], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    report = {}
    try:
        time.sleep(1.5)
        for name, cmd in runs.items():
            img = browser(cmd, Path(cmd[-1]))
            report[name] = diff(ref, img) if img else {"error": "no frame captured"}
    finally:
        server.kill()
    (ROOT / "build/material_pixels.json").write_text(json.dumps(report, indent=1))
    ok = True
    print("| browser | max delta | pixels over 8 | over 32 | limit (max / over 8 / over 32) |")
    print("|---|---:|---:|---:|---|")
    for name, r in report.items():
        lim = limits.get(name)
        if "error" in r:
            print(f"| {name} | {r['error']} | | | |")
            ok = False
            continue
        within = lim is not None and r["maxDelta"] <= lim["maxDelta"] and r["fracOver8"] <= lim["fracOver8"] and r["fracOver32"] <= lim["fracOver32"]
        ok = ok and within
        lt = f"{lim['maxDelta']} / {lim['fracOver8']} / {lim['fracOver32']}" if lim else "no row"
        print(f"| {name} | {r['maxDelta']} | {r['over8']} ({r['fracOver8']}) | {r['over32']} ({r['fracOver32']}) | {lt} {'ok' if within else 'OVER'} |")
    return 0 if ok and report else 1


if __name__ == "__main__":
    sys.exit(main())
