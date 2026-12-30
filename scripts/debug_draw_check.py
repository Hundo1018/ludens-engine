#!/usr/bin/env python3
"""Debug drawing in a real page (ludens-engine #314): scripts/debug_draw_web.mjs in headless Chrome.

    pixi run -e wasm test-debug-draw-web              # builds build/app.wasm and build/web first; --no-build uses them

Pictures are written to build/shots/debug_*.png."""
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PORT = "8314"


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("debug_draw_check: no Chrome found")
    if "--no-build" not in sys.argv:
        subprocess.run(["bash", "scripts/build_wasm.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([sys.executable, "scripts/build_web.py"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    (ROOT / "build/shots").mkdir(parents=True, exist_ok=True)
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", PORT, "build/web"], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        return subprocess.run(["node", "scripts/debug_draw_web.mjs", chrome,
                               f"http://127.0.0.1:{PORT}", "build/shots/debug"], cwd=ROOT, check=False, timeout=300).returncode
    finally:
        server.kill()


if __name__ == "__main__":
    sys.exit(main())
