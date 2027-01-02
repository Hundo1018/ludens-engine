"""Runs inside Blender for tests/test_blender_export.py (#153): installs the add-on's .zip the way a person does, exports the scene of
scripts/assets/gen_fbx_fixtures.py in every way the add-on offers, and writes what happened to OUT/results.json.

    <python with bpy> tests/blender_export_driver.py ludens_export.zip OUT      with BLENDER_USER_RESOURCES an empty directory"""
import json
import sys
from pathlib import Path

import bpy

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts/assets"))
import gen_fbx_fixtures  # noqa: E402

addon, out = Path(sys.argv[-2]).resolve(), Path(sys.argv[-1]).resolve()
results: dict = {}


def state() -> list:
    """What an export must leave as it was."""
    return [[ob.name, ob.select_get(), [round(x, 7) for row in ob.matrix_world for x in row]] for ob in bpy.context.scene.objects] + [
        sorted(bpy.data.images.keys()), sorted(bpy.data.meshes.keys()), str(bpy.context.view_layer.objects.active), bpy.context.scene.frame_current]


def export(case: str, path: str, **settings) -> None:
    target = out / path
    before = state()
    try:
        answer, error = bpy.ops.export_scene.ludens(filepath=str(target), **settings), ""
    except RuntimeError as e:
        answer, error = "error", str(e)
    files = {p.name: p.stat().st_size for p in target.parent.iterdir()} if target.parent.exists() else {}
    results[case] = {"answer": sorted(answer) if isinstance(answer, set) else answer, "error": error, "files": files, "untouched": before == state()}


def select(*names: str) -> None:
    for ob in bpy.context.scene.objects:
        ob.select_set(ob.name in names)


def main() -> None:
    gen_fbx_fixtures.build()  # first: it starts from factory settings, which turn add-ons off
    bpy.ops.extensions.package_install_files(filepath=str(addon), repo="user_default", enable_on_install=True)
    results["installed"] = "ludens" in dir(bpy.ops.export_scene)
    objects = bpy.data.objects
    (out / "named").mkdir(parents=True)
    (out / "named/props.glb").write_bytes(b"old")
    export("bad name", "named/props.glb")
    objects['石 "quoted"'].name = "marker"
    export("whole scene", "game/assets/props.glb")
    export("whole scene again", "game/assets/props.glb")
    export("one per object", "split/any.glb", split="OBJECT")
    select("Mirror", "Rig")
    export("selected", "selected/two.glb", scope="SELECTED")
    select()
    export("nothing selected", "none/none.glb", scope="SELECTED")
    export("too many triangles", "strict/props.glb")
    export("rules of the folder above are another project's", "strict/inner/assets/props.glb")

    picture = bpy.data.images.new("opaque", 4, 2, alpha=False)
    picture.pixels[:] = [0.2, 0.4, 0.6, 1.0] * 7 + [0.2, 0.4, 0.7, 1.0]
    picture.pack()
    stone = bpy.data.materials["Stone"]
    stone.use_nodes = True
    tex = stone.node_tree.nodes.new("ShaderNodeTexImage")
    tex.image = picture
    shader = next(n for n in stone.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    stone.node_tree.links.new(tex.outputs["Color"], shader.inputs["Base Color"])
    export("picture", "picture/props.glb")
    half = bpy.data.images.new("half", 4, 4, alpha=True)
    half.pixels[:] = [0.2, 0.4, 0.6, 1.0] * 15 + [0.2, 0.4, 0.6, 0.5]
    half.pack()
    tex.image = half
    stone.node_tree.links.new(tex.outputs["Alpha"], shader.inputs["Alpha"])
    export("picture with alpha", "picture/props.glb")

    row = objects["Mirror"].modifiers.new("Row", "ARRAY")
    row.count = 5
    select("Mirror")
    export("modifier", "modifier/row.glb", scope="SELECTED")
    second = objects["Strip"].copy()
    second.data = second.data.copy()
    second.name = "Hat"
    bpy.context.scene.collection.objects.link(second)
    export("two meshes on one armature", "two/two.glb")
    bpy.data.objects.remove(second)
    objects["Twin"].name = "base"
    export("same file twice", "twice/x.glb", split="OBJECT")
    objects["base"].name = "Twin"
    bpy.context.view_layer.objects.active = objects["Base"]
    bpy.ops.object.mode_set(mode="EDIT")
    export("edit mode", "edit/x.glb")
    bpy.ops.object.mode_set(mode="OBJECT")

    package = next(m for n, m in sys.modules.items() if n.endswith(".ludens_export"))
    results["command"] = package.command([str(out / "command"), "--name", "level"])
    results["command files"] = sorted(p.name for p in (out / "command").iterdir())
    results["command on broken rules"] = package.command([str(out / "strict"), "--name", "level"])
    bpy.ops.preferences.addon_disable(module=package.__name__)
    results["gone after disabling"] = "ludens" not in dir(bpy.ops.export_scene)
    (out / "results.json").write_text(json.dumps(results, ensure_ascii=False, indent=1), encoding="utf-8")


if __name__ == "__main__":
    main()
