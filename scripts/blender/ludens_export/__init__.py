"""Blender add-on: export to a Ludens project (#153, docs/blender-export.md).

File > Export > Ludens, or without a window `blender FILE.blend --command ludens_export OUT_DIR`. Objects become a .glb beside
a `.glb.import` that places them as in the scene; every armature with a skinned mesh becomes an .lcharacter with its actions as
clips. Before anything is written, the files go through the rules of the project (`asset_rules.toml` above the folder, or the
defaults): one broken rule and the export stops, naming the rule and the value, with the old files untouched.

`convert_glb.py` and `validate.py` beside this file are the engine's own scripts (scripts/assets), copied in by
scripts/blender/build_addon.py, so that Blender and `ludens import` hold a file to the same rules."""
import argparse
import json
import os
import shutil
import struct
import tempfile
from pathlib import Path

import bpy
from bpy.props import EnumProperty, IntProperty, StringProperty
from bpy_extras.io_utils import ExportHelper

from . import convert_glb, validate

SCOPES = (("SELECTED", "Selected Objects", "Only what is selected, with its children"), ("COLLECTION", "Active Collection", "Everything in the active collection"),
          ("SCENE", "Scene", "Every visible object of the scene"))
SPLITS = (("ONE", "One File", "All objects in one file, placed as in the scene"),
          ("OBJECT", "One per Object", "A file for every object without a parent, with its children, at the origin"))
SHOWN = {"MESH", "CURVE", "SURFACE", "META", "FONT"}


class ExportError(Exception):
    """What stops an export: one line each."""


# ------------------------------------------------------------------ the rules' view of a picture, by Blender (it has no Pillow)


def _with_image(data: bytes, read):
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "image"
        path.write_bytes(data)
        image = bpy.data.images.load(str(path))
        try:
            return read(image)
        finally:
            bpy.data.images.remove(image)


def _image_facts(data: bytes, max_colors: int) -> tuple[str, bool, int, int]:
    import numpy as np

    def read(image):
        pixels = np.empty(len(image.pixels), dtype=np.float32)
        image.pixels.foreach_get(pixels)
        rgba = np.rint(pixels * 255).astype(np.uint8).reshape(-1, image.channels)
        has_alpha = image.depth in (16, 32, 64, 128)
        lowest = int(rgba[:, 3].min()) if image.channels == 4 else 255
        return f"{image.depth} bits", has_alpha, lowest, len(np.unique(rgba, axis=0)) if max_colors > 0 else 0

    return _with_image(data, read)


validate._image_size = lambda data: _with_image(data, lambda image: tuple(image.size))
validate._image_facts = _image_facts


# ------------------------------------------------------------------ which objects go into which file


def _with_children(objects) -> list:
    out = {}
    for ob in objects:
        out[ob.name] = ob
        out.update((c.name, c) for c in ob.children_recursive)
    return list(out.values())


def _scope(context, scope: str) -> list:
    if scope == "SELECTED":
        found = _with_children(context.selected_objects)
    elif scope == "COLLECTION":
        found = list(context.collection.all_objects)
    else:
        found = list(context.scene.objects)
    return [ob for ob in found if ob.visible_get()]


def _armature_of(ob):
    """The armature that moves a mesh, or None."""
    if ob.type != "MESH":
        return None
    for m in ob.modifiers:
        if m.type == "ARMATURE" and m.object:
            return m.object
    return ob.parent if ob.parent and ob.parent.type == "ARMATURE" and ob.parent_type == "ARMATURE" else None


def file_name(name: str) -> str:
    """An object's name as a file name: what the asset list of a project accepts."""
    return "".join(c if c.isascii() and (c.isalnum() or c in "_-.") else "_" for c in name).strip(".") or "_"


def plan(objects: list, name: str, split: str) -> list[tuple[str, str, list, bool]]:
    """(file name, `model` or `character`, the objects in it, whether the file's top object stands at the origin)."""
    rigs: dict = {}
    for ob in objects:
        arm = _armature_of(ob)
        if arm:
            rigs.setdefault(arm, []).append(ob)
    out = []
    for arm, skins in rigs.items():
        if len(skins) > 1:
            raise ExportError(f"armature `{arm.name}` moves {len(skins)} meshes ({', '.join(sorted(m.name for m in skins))}); a character is one mesh: join them (Ctrl+J)")
        out.append((file_name(arm.name) + ".lcharacter", "character", [arm, *skins], False))
    taken = {ob for arm, skins in rigs.items() for ob in (arm, *skins)}
    rest = [ob for ob in objects if ob not in taken]
    if split == "ONE":
        if any(ob.type in SHOWN for ob in rest):
            out.append((name + ".glb", "model", rest, False))
    else:
        tops = [ob for ob in rest if ob.parent not in rest]
        for top in tops:
            group = [ob for ob in _with_children([top]) if ob in rest]
            if any(ob.type in SHOWN for ob in group):
                out.append((file_name(top.name) + ".glb", "model", group, True))
    if not out:
        raise ExportError("nothing to export: no visible mesh among the chosen objects")
    names = [f.lower() for f, *_ in out]
    twice = sorted({f for f, *_ in out if names.count(f.lower()) > 1})
    if twice:
        raise ExportError(f"two objects would be written to the same file: {', '.join(twice)}; rename one")
    return out


# ------------------------------------------------------------------ writing


def _write_glb(context, path: Path, objects: list, at_origin: bool) -> None:
    layer = context.view_layer
    chosen, active = [ob for ob in layer.objects if ob.select_get()], layer.objects.active
    try:
        for ob in chosen:
            ob.select_set(False)
        for ob in objects:
            ob.select_set(True)
        bpy.ops.export_scene.gltf(filepath=str(path), export_format="GLB", use_selection=True, export_apply=True, export_animation_mode="ACTIONS",
                                  export_force_sampling=True, export_anim_slide_to_zero=True)
    finally:
        for ob in objects:
            ob.select_set(False)
        for ob in chosen:
            ob.select_set(True)
        layer.objects.active = active
    if at_origin:  # in the file, so that the scene and its animation stay as they are
        gltf, binchunk = convert_glb.read_glb(path)
        for n in gltf["scenes"][gltf.get("scene", 0)]["nodes"]:
            gltf["nodes"][n].pop("translation", None)
        text = json.dumps(gltf, separators=(",", ":")).encode()
        text += b" " * (-len(text) % 4)
        path.write_bytes(struct.pack("<5I", convert_glb.MAGIC_GLTF, 2, 28 + len(text) + len(binchunk), len(text), convert_glb.CHUNK_JSON) + text
                         + struct.pack("<2I", len(binchunk), convert_glb.CHUNK_BIN) + binchunk)


def _rules_for(folder: Path) -> tuple[dict, Path | None]:
    for d in (folder, *folder.parents):
        if (d / "asset_rules.toml").exists():
            return validate.load_rules(d / "asset_rules.toml"), d / "asset_rules.toml"
        if (d / "ludens.toml").exists():
            break  # the project's root: rules further up are another project's
    return validate.load_rules(None), None


def _settings(path: Path) -> str:
    """The text of `<model>.glb.import`: what is there stays, `nodes = apply` is added unless the file says something of its own."""
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    if any(line.split("#")[0].split("=")[0].strip() == "nodes" for line in text.splitlines()):
        return text
    return text + ("\n" if text and not text.endswith("\n") else "") + "nodes = apply\n"


def export(context, folder: Path, name: str, scope: str = "SCENE", split: str = "ONE", fps: int = 30) -> list[Path]:
    """Write the chosen objects to `folder`; returns the files. Raises ExportError and writes nothing when a rule is broken."""
    if context.mode != "OBJECT":
        raise ExportError("leave Edit or Pose mode first (Tab)")
    folder = folder.resolve()
    rules, source = _rules_for(folder)
    files = plan(_scope(context, scope), name, split)
    broken, made = [], []
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        for file, kind, objects, at_origin in files:
            glb = tmp / (file if kind == "model" else file + ".glb")
            _write_glb(context, glb, objects, at_origin)
            stem = file.rsplit(".", 1)[0]
            broken += validate.check_name(f"{file}: file", stem, rules)
            broken += [file + e[len(glb.name):] if e.startswith(glb.name) else e for e in validate.check_glb(glb, rules)]
            if kind == "character":
                convert_glb.write(tmp / file, convert_glb.convert(glb, fps))
            else:
                (tmp / (file + ".import")).write_text(_settings(folder / (file + ".import")), encoding="utf-8")
                made.append(file + ".import")
            made.append(file)
        if broken:
            raise ExportError("\n".join([*broken, f"{len(broken)} broken rules, nothing written (rules: {source or 'the defaults, no asset_rules.toml found'})"]))
        folder.mkdir(parents=True, exist_ok=True)
        for file in made:  # beside the target first, then renamed: a reader never sees half a file
            part = folder / (file + ".part")
            shutil.copyfile(tmp / file, part)
            os.replace(part, folder / file)
    return [folder / file for file in sorted(made)]


# ------------------------------------------------------------------ Blender's side


class EXPORT_SCENE_OT_ludens(bpy.types.Operator, ExportHelper):
    """Write models (.glb) and characters (.lcharacter) for a Ludens project, checked by its asset rules"""

    bl_idname = "export_scene.ludens"
    bl_label = "Export Ludens"
    bl_options = {"PRESET"}
    filename_ext = ".glb"
    filter_glob: StringProperty(default="*.glb;*.lcharacter", options={"HIDDEN"})
    scope: EnumProperty(name="Objects", items=SCOPES, default="SCENE")
    split: EnumProperty(name="Files", items=SPLITS, default="ONE")
    fps: IntProperty(name="Clip Rate", description="Samples per second of a character's clips", default=30, min=1, max=240)

    def execute(self, context):
        path = Path(bpy.path.abspath(self.filepath))
        try:
            files = export(context, path.parent, path.stem, self.scope, self.split, self.fps)
        except ExportError as e:
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        self.report({"INFO"}, f"Ludens: {', '.join(f.name for f in files)}")
        return {"FINISHED"}


def command(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="blender FILE.blend --command ludens_export", description="Export the open file to a Ludens project, checked by its asset rules.")
    ap.add_argument("folder", type=Path, help="usually the project's assets/")
    ap.add_argument("--name", help="name of the .glb with --split one; default: the .blend file's name")
    ap.add_argument("--split", choices=("one", "object"), default="one")
    ap.add_argument("--fps", type=int, default=30)
    a = ap.parse_args(argv)
    try:
        files = export(bpy.context, a.folder, a.name or Path(bpy.data.filepath or "scene").stem, "SCENE", a.split.upper(), a.fps)
    except ExportError as e:
        print(f"ludens_export: {e}")
        return 1
    print(f"ludens_export: {' '.join(map(str, files))}")
    return 0


def _menu(self, _context) -> None:
    self.layout.operator(EXPORT_SCENE_OT_ludens.bl_idname, text="Ludens (.glb, .lcharacter)")


_commands: list = []


def register() -> None:
    bpy.utils.register_class(EXPORT_SCENE_OT_ludens)
    bpy.types.TOPBAR_MT_file_export.append(_menu)
    _commands.append(bpy.utils.register_cli_command("ludens_export", command))


def unregister() -> None:
    while _commands:
        bpy.utils.unregister_cli_command(_commands.pop())
    bpy.types.TOPBAR_MT_file_export.remove(_menu)
    bpy.utils.unregister_class(EXPORT_SCENE_OT_ludens)
