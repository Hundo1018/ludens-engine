#!/usr/bin/env python3
"""The third-party licenses screen (#370) in the web shell, in headless Chrome on a software WebGPU adapter.

    pixi run -e wasm licenses-web [-- --no-build]

Builds the web bundle (unless --no-build), serves build/web, and runs scripts/licenses_shot.mjs: the page loads
THIRD_PARTY_NOTICES.txt, L opens the screen, Page Down, the wheel, End and Home scroll it, Escape closes it, and a 2 MB
notices file stays under the HUD's 8192 glyphs a page. Frames go to build/shots/licenses_*.rgba."""
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("licenses_web: no Chrome found")
    if "--no-build" not in sys.argv:
        subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    out = ROOT / "build/shots"
    out.mkdir(parents=True, exist_ok=True)
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", "8143", "build/web"], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        r = subprocess.run(["node", "scripts/licenses_shot.mjs", chrome, "http://127.0.0.1:8143/index.html?offscreen", str(out / "licenses"), "600"], cwd=ROOT, check=False)
    finally:
        server.kill()
    return r.returncode


if __name__ == "__main__":
    sys.exit(main())
