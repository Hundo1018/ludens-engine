#!/usr/bin/env python3
"""The #7 measurement: the same 200-field inspector and game HUD drawn in the module with `ui/` (editor/panel_spike.mojo,
build/panel-spike.wasm in the web shell) and as page elements (scripts/panel_spike/dom.html), in Chrome and Firefox.

    pixi run -e wasm panel-spike [--no-build] [--window MS] [--chrome PATH] [--firefox PATH --geckodriver PATH]

For each browser, version and scene (static, scroll, typing, menu; editor/panel_spike.mojo says what each changes) it
loads the page in a real window under Xvfb, waits, and measures a window of frames with the frame rate limit off:
frames per second, and in Chrome the renderer main thread's time per frame (scripts/panel_spike.mjs). Then the shell
page once more per scene with ?countcalls for the wasm -> JS wgpu* imports and browser WebGPU calls of a frame, and the
module's code size by package from its name section (llvm-nm -S) with the font file it loads. A run that fails is run
once more; one that fails twice is reported. Writes build/panel_spike.json and prints the tables (docs/panel-spike.md).
Firefox needs a WebGPU adapter: with no GPU, Mesa's lavapipe (`apt-get install mesa-vulkan-drivers`)."""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCENES = ["static", "scroll", "typing", "menu"]
SPIKE_PORT = 8171
DOM_PORT = 8172


def build() -> None:
    env = {**os.environ, "LUDENS_SHELL_GAME": "editor/spike"}
    subprocess.run(["bash", "scripts/build_wasm.sh", "build/panel-spike.wasm"], cwd=ROOT, check=True, env=env)
    subprocess.run([sys.executable, "scripts/build_web.py", "--spike"], cwd=ROOT, check=True, stderr=subprocess.DEVNULL)


def run_json(cmd: list[str]) -> dict:
    """Run one measurement (twice if the first fails); its last stdout line is the JSON."""
    last = {}
    for _ in range(2):
        r = subprocess.run(["xvfb-run", "-a", "-s", "-screen 0 1280x800x24", *cmd], cwd=ROOT, capture_output=True, text=True, check=False)
        lines = [ln for ln in r.stdout.splitlines() if ln.startswith("{")]
        last = json.loads(lines[-1]) if lines else {"error": (r.stdout + r.stderr)[-400:]}
        if r.returncode == 0 and "error" not in last:
            return last
    return last


def module_sizes(wasm: Path, nm: str) -> dict:
    """Code bytes by package (the first two parts of each function's name), from the module's name section."""
    out = subprocess.run([nm, "-S", "--defined-only", str(wasm)], capture_output=True, text=True, check=True).stdout
    by = defaultdict(int)
    for ln in out.splitlines():
        m = re.match(r"^[0-9a-f]+ ([0-9a-f]+) [tT] (.*)$", ln)
        if not m:
            continue
        name = m.group(2)
        parts = name.split("::")
        key = "::".join(parts[:2]) if len(parts) > 1 else "(other)"
        by[key] += int(m.group(1), 16)
    return dict(by)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("--window", type=int, default=5000, help="ms measured per page and scene")
    ap.add_argument("--chrome", default=shutil.which("google-chrome") or shutil.which("chromium"))
    ap.add_argument("--firefox", default=shutil.which("firefox"))
    ap.add_argument("--geckodriver", default=shutil.which("geckodriver"))
    a = ap.parse_args()
    if not shutil.which("xvfb-run"):
        sys.exit("panel_spike: needs xvfb-run (a real window: headless Chrome loses its WebGPU device on a canvas draw)")
    if not a.no_build:
        build()
    servers = [
        subprocess.Popen([sys.executable, "shell/web/serve.py", str(SPIKE_PORT), "build/panel-spike-web"], cwd=ROOT,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL),
        subprocess.Popen([sys.executable, "-m", "http.server", str(DOM_PORT), "-d", "scripts/panel_spike"], cwd=ROOT,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL),
    ]
    rows = []
    try:
        time.sleep(2)
        browsers = []
        if a.chrome:
            browsers.append(("chrome", lambda url, extra: ["node", "scripts/panel_spike.mjs", a.chrome, url, str(a.window), "--headed", *extra]))
        if a.firefox and a.geckodriver:
            browsers.append(("firefox", lambda url, extra: ["node", "scripts/panel_spike_firefox.mjs", a.geckodriver, a.firefox, url,
                                                            str(a.window), "--headed", *extra]))
        for name, cmd in browsers:
            for scene in SCENES:
                for version, url in (("ui/", f"http://127.0.0.1:{SPIKE_PORT}/index.html?nomusic&scene={scene}"),
                                     ("page", f"http://127.0.0.1:{DOM_PORT}/dom.html?scene={scene}")):
                    r = run_json(cmd(url, []))
                    rows.append({**r, "browser": name, "scene": scene, "version": version})
                    print(json.dumps(rows[-1]), flush=True)
                c = run_json(cmd(f"http://127.0.0.1:{SPIKE_PORT}/index.html?nomusic&countcalls&scene={scene}", ["--counts"]))
                rows.append({"browser": name, "scene": scene, "version": "ui/ calls", **{k: c.get(k) for k in ("boundary", "error")}})
    finally:
        for s in servers:
            s.kill()
    nm = shutil.which("llvm-nm") or "llvm-nm"
    sizes = module_sizes(ROOT / "build/panel-spike.wasm", nm)
    font = (ROOT / "build/panel-spike-web/font.lfont").stat().st_size
    report = {"rows": rows, "code_bytes": sizes, "module_bytes": (ROOT / "build/panel-spike.wasm").stat().st_size, "font_bytes": font}
    (ROOT / "build/panel_spike.json").write_text(json.dumps(report, indent=1) + "\n")

    print("\n| browser | scene | ui/ fps | page fps | ui/ main thread ms / frame | page main thread ms / frame |")
    print("|---|---|---:|---:|---:|---:|")
    for name in sorted({r["browser"] for r in rows}):
        for scene in SCENES:
            u = next((r for r in rows if r["browser"] == name and r["scene"] == scene and r["version"] == "ui/"), {})
            p = next((r for r in rows if r["browser"] == name and r["scene"] == scene and r["version"] == "page"), {})
            cell = lambda r, k: str(r.get(k, "-")) if "error" not in r else "failed"  # noqa: E731
            print(f"| {name} | {scene} | {cell(u, 'fps')} | {cell(p, 'fps')} | {cell(u, 'task_ms')} | {cell(p, 'task_ms')} |")
    print("\n| browser | scene | wgpu* imports / frame | browser WebGPU calls / frame |")
    print("|---|---|---:|---:|")
    for r in rows:
        if r["version"] == "ui/ calls":
            b = r.get("boundary") or {}
            print(f"| {r['browser']} | {r['scene']} | {b.get('imports', 'failed')} | {b.get('webgpu', '-')} |")
    text = sum(v for k, v in sizes.items() if k in ("ui::text", "ui::sdf_font", "ui::font"))
    widgets = sum(v for k, v in sizes.items() if k.startswith("ui::")) - text
    print(f"\nmodule {report['module_bytes']:,} bytes; code: ui/ text and fonts {text:,}, other ui/ {widgets:,}; font file {font:,} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
