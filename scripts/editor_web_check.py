#!/usr/bin/env python3
"""The editor GUI (#10) in the browser, checked against the command line.

    pixi run -e wasm editor-web-check [--no-build]

Builds build/editor.wasm (the shell around the editor GUI, `LUDENS_SHELL_GAME=editor/shell`) and build/editor-web,
serves it, and drives it in headless Chrome with real pointer events (scripts/editor_web_check.mjs: select in the scene
tree, drag a position field, Undo, Redo, Play, Pause, a timeline drag, Resume, Stop, a typed field, a material, the tile
painter, Box, Save). Then it replays the GUI's journal, the command lines the
panels ran, with `ludens-core script` on the same scene natively, and compares the world hash: the GUI (wasm64, in the
page) and the CLI (native) must end on the same world. The scene text Save wrote, loaded natively, must too. Frames go
to build/shots/editor_*.png."""
import json
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import build_core  # noqa: E402

PORT = 8151


def build() -> None:
    env = {**__import__("os").environ, "LUDENS_SHELL_GAME": "editor/shell"}
    subprocess.run(["bash", "scripts/build_wasm.sh", "build/editor.wasm"], cwd=ROOT, check=True, env=env)
    subprocess.run([sys.executable, "scripts/build_web.py", "--editor"], cwd=ROOT, check=True, stderr=subprocess.DEVNULL)


def material_rows(text: str) -> list[str]:
    """The `material.` rows (#16, editor/materials.mojo) and `tiles.` rows (#150, editor/tiles.mojo) of a scene's text."""
    return [line for line in text.splitlines() if line.startswith(("material.", "tiles."))]


def replay_hash(journal: Path, scene_file: Path | None = None, rows: list | None = None) -> str:
    """The world hash (16 hex digits) after `ludens-core script` runs the journal on the demo scene, or on `scene_file`.
    `rows`, when given, gets the material rows of the scene the script saved."""
    core = build_core.core()
    with tempfile.TemporaryDirectory() as d:
        scene = Path(d) / "world.scene"
        if scene_file is None:
            subprocess.run([str(core), "demo", str(scene)], check=True, capture_output=True, text=True)
        else:
            shutil.copyfile(scene_file, scene)
        r = subprocess.run([str(core), "script", str(scene), str(journal), "-o", str(Path(d) / "out.scene")],
                           capture_output=True, text=True, check=False)
        if r.returncode:
            sys.exit(f"editor_web_check: ludens-core script failed: {r.stderr.strip()}")
        if rows is not None:
            rows.extend(material_rows((Path(d) / "out.scene").read_text()))
        words = r.stdout.split()
        return words[words.index("hash") + 1]


def main(argv: list[str]) -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("editor_web_check: no Chrome found")
    if "--no-build" not in argv:
        build()
    out = ROOT / "build/shots"
    out.mkdir(parents=True, exist_ok=True)
    prefix = out / "editor"
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(PORT), "build/editor-web"], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        r = subprocess.run(["node", "scripts/editor_web_check.mjs", chrome, f"http://127.0.0.1:{PORT}/index.html?offscreen%26manual%26nomusic",
                            str(prefix), "240"], cwd=ROOT, check=False)
    finally:
        server.kill()
    if r.returncode:
        return r.returncode
    state = json.loads(Path(f"{prefix}_state.json").read_text())
    gui = f"{int(state['hash']):016x}"
    cli_rows: list[str] = []
    cli = replay_hash(Path(f"{prefix}_journal.txt"), rows=cli_rows)
    same = gui == cli
    print(f"editor_web_check: GUI in the page (wasm64) hash {gui}, its journal through ludens-core script (native) {cli}: "
          f"{'same' if same else 'DIFFERENT'} ({len(state['journal'])} journal lines)")
    # The file the Save button wrote, loaded natively with no commands, is the same world.
    empty = out / "editor_empty.txt"
    empty.write_text("")
    loaded_rows: list[str] = []
    loaded = replay_hash(empty, Path(f"{prefix}_saved.scene"), rows=loaded_rows)
    print(f"editor_web_check: the saved scene loaded by ludens-core (native) hash {loaded}: {'same' if loaded == gui else 'DIFFERENT'}")
    page_rows = material_rows(Path(f"{prefix}_saved.scene").read_text())
    tiles = sum(1 for line in page_rows if line.startswith("tiles."))
    mats = bool(page_rows) and tiles > 0 and page_rows == cli_rows == loaded_rows
    print(f"editor_web_check: {len(page_rows) - tiles} material and {tiles} tile rows saved by the page; the native replay's and the reloaded "
          f"scene's: {'same' if mats else 'DIFFERENT'}")
    for line in page_rows:
        print("  " + line)
    return 0 if same and loaded == gui and mats else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
