#!/usr/bin/env python3
"""The editor module (#10) in the browser, checked against the command line.

    pixi run -e wasm editor-web-check [--no-build]

Builds build/editor.wasm (the shell around editor/editor_mode.mojo, `LUDENS_SHELL_GAME=editor/shell`) and
build/editor-web, serves it, and drives it in headless Chrome (an 844 x 390 window, the shell's 960 x 540 canvas) through its
command lines (scripts/editor_web_check.mjs: select, move, add, rotate, resize, delete, undo and redo, a refused line, play,
seek, stop, save). Then it replays the page's journal with `ludens-core script` on the same scene natively and compares
the world hash: the module (wasm64, in the page) and the CLI (native) must end on the same world. The scene text `save`
wrote, loaded natively, must too. Frames go to build/shots/editor_*.png.

Touch (step 2 of the A2 plan): the fingers of tests/data/touch/editor_gestures.txt go into the module three ways, and the
gestures and camera they make must be the same: natively (tests/editor_touch.mojo, which writes
build/editor_touch_native.json; built here when it is missing), the wasm64 module under node through `app_touch`
(scripts/touch_node.mjs), and the page in Chrome through real touch events (CDP), the shell's pointer listeners and
`app_touch`. Native and node must agree on the whole report; the page leaves out the events no touch screen sends, so
it is held to the gestures and the camera."""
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


def replay_hash(journal: Path, scene_file: Path | None = None) -> str:
    """The world hash (16 hex digits) after `ludens-core script` runs the journal on the demo scene, or on `scene_file`."""
    return replay(journal, scene_file)[0]


def replay(journal: Path, scene_file: Path | None = None) -> tuple[str, str]:
    """The world hash and the scene text `ludens-core script` writes after running the journal."""
    core = build_core.core()
    with tempfile.TemporaryDirectory() as d:
        scene = Path(d) / "world.scene"
        if scene_file is None:
            subprocess.run([str(core), "demo", str(scene)], check=True, capture_output=True, text=True)
        else:
            shutil.copyfile(scene_file, scene)
        (Path(d) / "assets").mkdir()
        shutil.copyfile(HERO, Path(d) / "assets/hero.glb")  # the files the page picked (`asset_import` reads them from here)
        shutil.copyfile(MODEL_FBX, Path(d) / "assets/model.fbx")
        (Path(d) / "data").mkdir()
        for name in ("weapons.table", "weapons.schema"):  # the data table pair the page picked (`table_open`)
            picked = journal.parent / f"{journal.name.removesuffix('_journal.txt')}_{name}"
            if picked.exists():
                shutil.copyfile(picked, Path(d) / "data" / name)
        r = subprocess.run([str(core), "script", str(scene), str(journal), "-o", str(Path(d) / "out.scene")],
                           capture_output=True, text=True, check=False)
        if r.returncode:
            sys.exit(f"editor_web_check: ludens-core script failed: {r.stderr.strip()}")
        words = r.stdout.split()
        return words[words.index("hash") + 1], (Path(d) / "out.scene").read_text()


TOUCH_SCRIPT = ROOT / "tests/data/touch/editor_gestures.txt"
MODEL_FBX = ROOT / "tests/data/fbx/tri_cm.fbx"  # and this one as assets/model.fbx (#153)
HERO = ROOT / "assets/starter/src/humanoid.glb"  # scripts/editor_web_check.mjs picks it as assets/hero.glb


def cli_artifact(settings: str, source: Path = HERO, name: str = "hero.glb") -> str:
    """The artifact SHA-256 `ludens-core import` writes for `source` as assets/<name> with this .import text."""
    core = build_core.core()
    with tempfile.TemporaryDirectory() as d:
        (Path(d) / "assets").mkdir()
        shutil.copyfile(source, Path(d) / "assets" / name)
        if settings:
            (Path(d) / f"assets/{name}.import").write_text(settings)
        out = Path(d) / "out"
        out.mkdir()
        r = subprocess.run([str(core), "import", str(out), d, f"assets/{name}"], capture_output=True, text=True, check=False)
        if r.returncode:
            sys.exit(f"editor_web_check: ludens-core import failed: {r.stderr.strip()}")
        return (out / "assets.manifest").read_text().split()[2]
NATIVE_TOUCH = ROOT / "build/editor_touch_native.json"


def touch_node(out: Path) -> dict:
    """The editor module under node, fed the touch script through app_touch: its touch report."""
    import ludens_wasm_rt
    deps = ROOT / "build/deps"
    r = subprocess.run(["node", "scripts/touch_node.mjs", "build/editor.wasm", str(ludens_wasm_rt.HOST_MJS), str(deps / "wgpu-mojo"),
                        str(deps / "miniaudio-mojo"), str(TOUCH_SCRIPT)], cwd=ROOT, check=True, capture_output=True, text=True)
    report = json.loads(r.stdout.strip().splitlines()[-1])
    out.write_text(json.dumps(report["touch"], indent=1))
    return report


def touch_native() -> dict:
    """tests/editor_touch.mojo built for the reference CPU (x86-64, no FMA: the target the wasm64 module is built like),
    so its camera can be compared bit for bit; a host build fuses `yaw - dx * k` and differs in the last bit."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import build_core
    exe = build_core.build_native("tests/editor_touch.mojo", ROOT / "build/editor_touch_ref", asserts=True, cpu=build_core.REFERENCE_CPU)
    subprocess.run([str(exe)], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    return json.loads(NATIVE_TOUCH.read_text())


def main(argv: list[str]) -> int:
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if not chrome:
        sys.exit("editor_web_check: no Chrome found")
    if "--no-build" not in argv:
        build()
    out = ROOT / "build/shots"
    out.mkdir(parents=True, exist_ok=True)
    prefix = out / "editor"
    native = touch_native()
    node = touch_node(Path(f"{prefix}_touch_node.json"))
    same_touch = node["touch"] == native
    print(f"editor_web_check: touch script, {node['accepted']} events: native Mojo and the wasm64 module under node make "
          f"{'the same' if same_touch else 'DIFFERENT'} report ({native['total']} gestures, camera {native['cam']})")
    server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(PORT), "build/editor-web"], cwd=ROOT,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(2)
        r = subprocess.run(["node", "scripts/editor_web_check.mjs", chrome, f"http://127.0.0.1:{PORT}/index.html?offscreen&manual&nomusic",
                            str(prefix), "300", str(TOUCH_SCRIPT), f"{prefix}_touch_node.json"], cwd=ROOT, check=False)
    finally:
        server.kill()
    if r.returncode:
        return r.returncode
    state = json.loads(Path(f"{prefix}_state.json").read_text())
    gui = f"{int(state['hash']):016x}"
    cli, cli_text = replay(Path(f"{prefix}_journal.txt"))
    same = gui == cli
    print(f"editor_web_check: the page (wasm64) hash {gui}, its journal through ludens-core script (native) {cli}: "
          f"{'same' if same else 'DIFFERENT'} ({len(state['journal'])} journal lines)")
    # The file `save` wrote is the scene text ludens-core writes after the same lines, byte for byte. (Its world hash
    # once loaded is not the page's: a deleted body's slot and an undone add's slot are kept with their generations in
    # the page's world and are not in a scene file.)
    saved = Path(f"{prefix}_saved_end.scene").read_text()
    same_text = saved == cli_text
    n_mat = sum(1 for ln in saved.splitlines() if ln.startswith("draw_material."))
    print(f"editor_web_check: the scene `save` wrote in the page at the end, {len(saved)} bytes ({n_mat} draw material rows), "
          f"and the one ludens-core wrote after the journal: {'byte-identical' if same_text else 'DIFFERENT'}")
    # Step 6a: the artifacts the page's importers made are the ones `ludens import` / `ludens bake` write.
    pa = json.loads(Path(f"{prefix}_assets.json").read_text())
    cli0, cli1 = cli_artifact(""), cli_artifact(pa["tuned"]["settings"])
    same_assets = pa["imported"]["artifact"] == cli0 and pa["tuned"]["artifact"] == cli1
    print(f"editor_web_check: hero.glb imported in the page {pa['imported']['artifact'][:16]}, by ludens-core import {cli0[:16]}; "
          f"with simplify_tris = 90 {pa['tuned']['artifact'][:16]} and {cli1[:16]}: {'same' if same_assets else 'DIFFERENT'}")
    fbx = cli_artifact("", MODEL_FBX, "model.fbx")
    same_fbx = pa["fbx"]["artifact"] == fbx
    print(f"editor_web_check: model.fbx imported in the page {pa['fbx']['artifact'][:16]}, by ludens-core import {fbx[:16]}: {'same' if same_fbx else 'DIFFERENT'}")
    return 0 if same and same_text and same_touch and same_assets and same_fbx else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
