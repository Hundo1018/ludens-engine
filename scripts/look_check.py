#!/usr/bin/env python3
"""The example game of docs/game-look.md (app/shell_look) in a real page (ludens-engine #321): scripts/look_web.mjs in headless
Chrome, against build/look_web: the engine's page around build/look.wasm, with a packed texture, a packed photo of the sky and a packed stream.

    pixi run -e wasm test-look-web              # builds build/look.wasm and the page first; --no-build uses build/look_web

Pictures are written to build/shots/look_*.png."""
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

import build_web

ROOT = Path(__file__).resolve().parent.parent
PORT = "8321"
SITE = ROOT / "build/look_web"


def site() -> None:
    build_web.build(SITE, ROOT / "build/look.wasm", music=True, offline=False)
    pack = SITE / "assets"
    pack.mkdir(exist_ok=True)
    files = {"wall wall.ltexture": "assets/starter/grid_orange.ltexture", "wall wall.ktx2": "tests/data/ktx2/paint_u.ktx2", "sky sky.lenv": "tests/data/look_sky.lenv", "horn horn.flac": "tests/data/look_tone.flac"}
    for line, src in files.items():
        shutil.copy(ROOT / src, pack / line.split()[1])
    (pack / "unread.lcharacter").write_bytes(b"not wanted")
    lines = [f"{line} {(ROOT / src).stat().st_size}" for line, src in files.items()] + ["unread unread.lcharacter 10"]
    (pack / "index.txt").write_text("\n".join(lines) + "\n")


def main() -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("look_check: no Chrome found")
    if "--no-build" not in sys.argv:
        subprocess.run(["bash", "scripts/build_wasm.sh", "build/look.wasm"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL,
                       env={**os.environ, "LUDENS_SHELL_GAME": "app/shell_look"})
        site()
    (ROOT / "build/shots").mkdir(parents=True, exist_ok=True)
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", PORT, str(SITE)], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        return subprocess.run(["node", "scripts/look_web.mjs", chrome,
                               f"http://127.0.0.1:{PORT}", "build/shots/look"], cwd=ROOT, check=False, timeout=960).returncode
    finally:
        server.kill()


if __name__ == "__main__":
    sys.exit(main())
