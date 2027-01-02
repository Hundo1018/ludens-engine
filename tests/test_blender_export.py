#!/usr/bin/env python3
"""The Blender add-on (#153, scripts/blender/ludens_export) in a real Blender, and its files against Blender's own .glb of the scene.

    pixi run -e wasm test-blender-export -- --blender <a Python with `pip install bpy==5.3.1`>

The add-on's .zip passes Blender's own validator, is installed, and exports the scene of tests/data/fbx (children of a
stretched parent, a mirror, one mesh twice, a character with two clips) through tests/blender_export_driver.py. Checked:
  - the files place the same triangles and pose the same character as tests/data/fbx/scene.glb; one file per object stands at
    the origin; `ludens import` takes all of them, and `convert_glb.py` and the rules agree with the add-on;
  - a broken rule (name, triangles, picture size, alpha, colours) stops the export, names rule and value, and leaves the old files;
  - what cannot be exported says why; the scene, selection and mode stay as they were."""
import argparse
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "tests/data/fbx"
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "scripts/assets"), str(ROOT / "scripts/blender")]
import build_addon  # noqa: E402
import convert_glb  # noqa: E402
import mesh_compare  # noqa: E402
import validate  # noqa: E402

results: list[bool] = []


def check(cond, label: str) -> None:
    results.append(bool(cond))
    if not cond:
        print("FAIL " + label)


def character(path: Path) -> dict:
    """An .lcharacter as convert_glb.convert_doc gives it."""
    head, blobs, _ = convert_glb.read_back(path)
    f = {k: list(convert_glb._floats(blobs[k])) for k in (1, 2, 3, 5, 7, 8, 10)}
    return {**head, "rows": {"positions": f[1], "normals": f[2], "uv": f[3], "weights": f[5], "joints": list(convert_glb._floats(blobs[4], "H")), "indices": list(convert_glb._floats(blobs[6], "I"))},
            "ibm": f[7], "rest": f[8], "root_transform": f[10], "joint_parents": list(convert_glb._floats(blobs[9], "i")),
            "clips": [{**c, "values": list(convert_glb._floats(blobs[c["kind"]]))} for c in head["clips"]]}


def run_blender(python: str, tmp: Path) -> dict:
    addon = build_addon.build(tmp / "ludens_export.zip")
    check(addon.read_bytes() == build_addon.build(tmp / "again.zip").read_bytes(), "the .zip is the same when built twice")
    tool = subprocess.run([python, "-c", "import bpy, pathlib; print(pathlib.Path(bpy.utils.resource_path('LOCAL')) / 'scripts/addons_core/bl_pkg/cli/blender_ext.py')"],
                          capture_output=True, text=True, check=True).stdout.split()[-1]
    r = subprocess.run([python, tool, "validate", str(addon)], capture_output=True, text=True, check=False)
    check(r.returncode == 0, f"Blender's validator takes the add-on: {r.stdout}{r.stderr}")
    for d in ("strict/inner", "picture", "game/assets", "user"):
        (tmp / d).mkdir(parents=True)
    (tmp / "strict/asset_rules.toml").write_text("[mesh]\nmax_triangles = 50\n")
    (tmp / "strict/inner/ludens.toml").write_text("")
    (tmp / "picture/asset_rules.toml").write_text("[texture]\nmultiple_of = 4\nrequire_alpha = true\nmax_colors = 1\n")
    (tmp / "game/ludens.toml").write_text('scene = "world.scene"\n')
    (tmp / "game/assets/props.glb.import").write_text("simplify_tris = 20")
    r = subprocess.run([python, str(ROOT / "tests/blender_export_driver.py"), str(addon), str(tmp)], capture_output=True, text=True, check=False,
                       env={**os.environ, "BLENDER_USER_RESOURCES": str(tmp / "user")})
    if r.returncode or not (tmp / "results.json").exists():
        sys.exit(f"test_blender_export: the driver failed\n{r.stdout[-3000:]}{r.stderr[-3000:]}")
    return json.loads((tmp / "results.json").read_text(encoding="utf-8"))


def answers(got: dict, tmp: Path) -> None:
    check(got["installed"], "the add-on is there after installing")
    check(got["gone after disabling"], "and gone after disabling")
    for case, r in got.items():
        if isinstance(r, dict):
            check(r["untouched"], f"{case}: the scene is as it was")
    done = {"whole scene": ["Rig.lcharacter", "props.glb", "props.glb.import"], "whole scene again": ["Rig.lcharacter", "props.glb", "props.glb.import"],
            "one per object": ["Base.glb", "Base.glb.import", "Mirror.glb", "Mirror.glb.import", "Rig.lcharacter", "Twin.glb", "Twin.glb.import"],
            "selected": ["Rig.lcharacter", "two.glb", "two.glb.import"], "modifier": ["row.glb", "row.glb.import"]}
    for case, files in done.items():
        check(got[case]["answer"] == ["FINISHED"] and sorted(got[case]["files"]) == files, f"{case}: {got[case]}")
    refused = {"bad name": ["props.glb: node `石 \"quoted\"` breaks rule name.pattern", "no asset_rules.toml found"],
               "nothing selected": ["nothing to export"],
               "too many triangles": ["Rig.lcharacter: mesh `Strip` has 96 triangles, rule mesh.max_triangles = 50", "strict/asset_rules.toml"],
               "picture": ["image `opaque` is 4 x 2, rule texture.multiple_of = 4", "rule texture.require_alpha = true", "image `opaque` has 2 colours, rule texture.max_colors = 1"],
               "picture with alpha": ["image `half` has 2 colours, rule texture.max_colors = 1"],
               "two meshes on one armature": ["armature `Rig` moves 2 meshes (Hat, Strip)"], "same file twice": ["Base.glb, base.glb"], "edit mode": ["leave Edit or Pose mode"]}
    for case, words in refused.items():
        check(got[case]["answer"] == "error" and all(w in got[case]["error"] for w in words), f"{case}: {got[case]}")
        check(not any(f.endswith((".part", ".lcharacter", ".import")) for f in got[case]["files"]), f"{case} writes nothing: {got[case]['files']}")
    check("require_alpha" not in got["picture with alpha"]["error"] and "multiple_of" not in got["picture with alpha"]["error"], f"a 4 x 4 picture with alpha breaks only max_colors: {got['picture with alpha']}")
    check((tmp / "named/props.glb").read_bytes() == b"old", "a refused export leaves the old file")
    check((tmp / "game/assets/props.glb.import").read_text() == "simplify_tris = 20\nnodes = apply\n", "settings that were there stay")
    check(got["rules of the folder above are another project's"]["answer"] == ["FINISHED"], "the search for rules ends at the project's root")
    check(got["command"] == 0 and got["command files"] == ["Rig.lcharacter", "level.glb", "level.glb.import"] and got["command on broken rules"] == 1, "the command line does the same")


def same_as_blender(tmp: Path) -> None:
    want = convert_glb.read_glb(DATA / "scene.glb")
    out, worst = mesh_compare.compare_scene(want, convert_glb.read_glb(tmp / "game/assets/props.glb"))
    check(not out, f"props.glb against Blender's own export: {out}")
    more, far = mesh_compare.compare_character(convert_glb.convert_doc(*want, 30), character(tmp / "game/assets/Rig.lcharacter"))
    check(not more and far["moved"] > 1, f"Rig.lcharacter against Blender's own export: {more} {far}")
    print("  against Blender's own .glb: " + ", ".join(f"{k} {v:.2g}" for k, v in (worst | far).items()))
    for first, second in (("game", "split"), ("game", "selected")):
        a, b = (tmp / (d + ("/assets" if d == "game" else "")) / "Rig.lcharacter" for d in (first, second))
        check(a.read_bytes() == b.read_bytes(), f"the same character from `{second}`")
    # one per object: the shape of the whole scene's Twin and Mirror, moved by where the object stood (glTF axes)
    for name, at in (("Twin", (0.0, 0.0, 5.0)), ("Mirror", (-3.0, 0.0, 0.0)), ("Base", (1.0, 0.5, -2.0))):
        alone = mesh_compare.triangles(*convert_glb.read_glb(tmp / f"split/{name}.glb"))
        placed = {m: [tuple((*(x + o for x, o in zip(c[:3], at, strict=True)), *c[3:]) for c in t) for t in ts] for m, ts in alone.items()}
        whole = mesh_compare.triangles(*want)
        missing = sum(mesh_compare._pair(ts, whole.get(m, []), mesh_compare._turns, {}) for m, ts in placed.items())
        check(alone and missing == 0, f"{name}.glb stands at the origin: {missing} triangles elsewhere")
    row = mesh_compare.triangles(*convert_glb.read_glb(tmp / "modifier/row.glb"))
    check(sum(map(len, row.values())) == 20, f"the array modifier is applied: {sum(map(len, row.values()))} triangles of 20")
    rules = validate.load_rules(None)
    broken = [e for f in (tmp / "game/assets").glob("*.glb") for e in validate.check_file(f, rules)]
    check(not broken, f"the repository's own check agrees: {broken}")


def imported(tmp: Path) -> None:
    project = tmp / "fresh"
    subprocess.run([sys.executable, str(ROOT / "scripts/ludens.py"), "new", str(project)], capture_output=True, check=True)
    (project / "assets").mkdir(exist_ok=True)
    sources = [*(tmp / "game/assets").iterdir(), *(f for f in (tmp / "split").iterdir() if f.suffix != ".lcharacter")]
    for f in sources:
        (project / "assets" / f.name).write_bytes(f.read_bytes())
    r = subprocess.run([sys.executable, str(ROOT / "scripts/ludens.py"), "--project", str(project), "import"], capture_output=True, text=True, check=False)
    models = sum(f.suffix in (".glb", ".lcharacter") for f in sources)
    check(r.returncode == 0 and f"{models} imported" in r.stdout, f"ludens import takes all {models} files: {r.stdout}{r.stderr}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--blender", default=os.environ.get("LUDENS_BPY_PYTHON"), help="a Python that can `import bpy`; also $LUDENS_BPY_PYTHON")
    a = ap.parse_args()
    if not a.blender:
        sys.exit("test_blender_export: --blender <python with bpy> is needed (pip install bpy==5.3.1 in an environment of its own)")
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        got = run_blender(a.blender, tmp)
        answers(got, tmp)
        same_as_blender(tmp)
        imported(tmp)
    print(f"test_blender_export: {sum(results)}/{len(results)} checks passed")
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
