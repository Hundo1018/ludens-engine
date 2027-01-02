#!/usr/bin/env python3
"""Make tests/data/fbx (#153): one Blender scene as .glb and as .fbx with the settings people export with.

    python3 scripts/assets/gen_fbx_fixtures.py OUT_DIR      needs Blender as a module (`pip install bpy==5.3.1`, GPL, only used here)

The scene holds what goes wrong between formats: children of a non-uniformly scaled parent, a mirrored object, one mesh
placed twice, two materials on one mesh, hard and smooth edges, five-sided faces, a name with quotes and no Latin letters,
a skinned strip with a bone no vertex follows, two clips (one scales a bone).

  scene.glb, scene.fbx, scene_baked.fbx     polygons as modelled; `baked` applies the axis change to the vertices
  tri.glb, tri.fbx, tri_zup.fbx, tri_cm.fbx, tri_units.fbx
                                            cut into triangles first, so both exporters have the same ones; Z up, centimetres
                                            in the file, the unit in the file's header
  embedded.fbx, embedded.png                tri with a picture inside the file"""
import math
import struct
import sys
import zlib
from pathlib import Path

import bpy  # before bmesh, which only exists once Blender runs

import bmesh  # isort: skip

CUBE = [(-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1), (-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)]
CUBE_FACES = [(0, 3, 2, 1), (4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)]
BONES = ("root", "mid", "tip", "side")


def add(name: str, data):
    ob = bpy.data.objects.new(name, data)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def mesh(name: str, verts, faces, mats, face_mats=None, smooth=None):
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    for m in mats:
        me.materials.append(m)
    layer = me.uv_layers.new(name="UVMap")
    for p in me.polygons:
        if face_mats:
            p.material_index = face_mats[p.index]
        p.use_smooth = bool(smooth and smooth(p))
        for li in p.loop_indices:
            v = me.vertices[me.loops[li].vertex_index].co
            layer.data[li].uv = (v.x * 0.25 + 0.5 + 0.1 * p.index, v.y * 0.25 + 0.3 * v.z)
    return add(name, me)


def props(stone, moss) -> None:
    base = mesh("Base", CUBE, CUBE_FACES, (stone, moss), [0, 1, 0, 1, 0, 1])
    base.location, base.rotation_euler, base.scale = (1, 2, 0.5), (0.3, -0.4, 1.1), (1.5, 0.5, 2)
    n = 5
    verts = [(math.cos(2 * math.pi * i / n), math.sin(2 * math.pi * i / n), z) for z in (0, 1.4) for i in range(n)]
    faces = [tuple(range(n - 1, -1, -1)), tuple(range(n, 2 * n))] + [(i, (i + 1) % n, n + (i + 1) % n, n + i) for i in range(n)]
    prism = mesh("Prism", verts, faces, (moss,), smooth=lambda p: p.index > 1)
    prism.parent = base
    prism.location, prism.rotation_euler = (0, 0, 1.2), (0, 0.2, 0.7)
    mirror = mesh("Mirror", [(0, 0, 0), (2, 0, 0), (0, 1, 0), (0, 0, 0.5)], [(0, 2, 1), (0, 1, 3), (1, 2, 3), (2, 0, 3)], (stone,))
    mirror.scale, mirror.location, mirror.rotation_euler = (-1, 1, 1), (-3, 0, 0), (0, 0, 0.5)
    twin = add("Twin", base.data)
    twin.location, twin.scale = (0, -5, 0), (0.3, 0.3, 0.3)
    add('石 "quoted"', None).location = (9, 9, 9)


def character(stone) -> None:
    data = bpy.data.armatures.new("Rig")
    rig = add("Rig", data)
    rig.location = (4, 0, 0)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")
    last = None
    for i, name in enumerate(BONES[:3]):
        b = data.edit_bones.new(name)
        b.head, b.tail, b.parent = (0, 0.1 * i, i), (0, 0.1 * (i + 1), i + 1), last
        last = b
    side = data.edit_bones.new("side")
    side.head, side.tail, side.parent = (0, 0.1, 1), (0.7, 0.1, 1.1), data.edit_bones["mid"]
    bpy.ops.object.mode_set(mode="OBJECT")
    verts = [(x, y, r / 4) for r in range(13) for x, y in ((-0.3, -0.2), (0.3, -0.2), (0.3, 0.2), (-0.3, 0.2))]
    faces = [(4 * r + k, 4 * r + (k + 1) % 4, 4 * r + 4 + (k + 1) % 4, 4 * r + 4 + k) for r in range(12) for k in range(4)]
    strip = mesh("Strip", verts, faces, (stone,), smooth=lambda _: True)
    strip.parent = rig
    strip.modifiers.new("Armature", "ARMATURE").object = rig
    groups = {name: strip.vertex_groups.new(name=name) for name in BONES[:3]}
    for i, (_, _, z) in enumerate(verts):
        w = {"root": max(0, 1 - z), "mid": max(0, 1 - abs(z - 1.2)), "tip": max(0, z - 1.5)}
        for name, x in w.items():
            if x > 0:
                groups[name].add([i], x / sum(w.values()), "REPLACE")
    clips = {"Wave": [(0, {}), (15, {"mid": {"r": (0.9, 0, 0.2)}, "tip": {"r": (0.5, 0.3, 0)}}), (30, {})],
             "Hop": [(0, {}), (10, {"root": {"t": (0, 0.6, 0), "s": (1, 1.3, 1)}}), (20, {"side": {"r": (0, 0, 1)}})]}
    anim = rig.animation_data_create()
    made = []
    for name, keys in clips.items():
        anim.action = bpy.data.actions.new(name)
        made.append(anim.action)
        for frame, pose in keys:
            set_pose(rig, pose)
            for bone in BONES:
                for path in ("rotation_euler", "location", "scale"):
                    rig.pose.bones[bone].keyframe_insert(path, frame=frame)
        anim.action = None
    set_pose(rig, {})
    for action in made:
        track = anim.nla_tracks.new()
        track.name = action.name
        track.strips.new(action.name, 0, action)


def set_pose(rig, pose: dict) -> None:
    for bone in BONES:
        pb, want = rig.pose.bones[bone], pose.get(bone, {})
        pb.rotation_mode = "XYZ"
        pb.rotation_euler, pb.location, pb.scale = want.get("r", (0, 0, 0)), want.get("t", (0, 0, 0)), want.get("s", (1, 1, 1))


def png(width: int, height: int) -> bytes:
    rows = b"".join(b"\0" + bytes(c for x in range(width) for c in (x * 60, y * 120, 200)) for y in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def save_glb(path: Path) -> None:
    bpy.ops.export_scene.gltf(filepath=str(path), export_format="GLB", export_animation_mode="ACTIONS", export_force_sampling=True)


def save_fbx(path: Path, **settings) -> None:
    bpy.ops.export_scene.fbx(filepath=str(path), add_leaf_bones=False, bake_anim_use_all_actions=True, bake_anim_use_nla_strips=False,
                             bake_anim_simplify_factor=0, mesh_smooth_type="FACE", **settings)


def build() -> None:
    """The scene, in an empty Blender file."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps = 30
    scene.frame_start, scene.frame_end = 0, 30
    stone, moss = bpy.data.materials.new("Stone"), bpy.data.materials.new("Moss")
    props(stone, moss)
    character(stone)
    scene.frame_set(0)


def main() -> None:
    out = Path(sys.argv[-1])
    out.mkdir(parents=True, exist_ok=True)
    build()
    save_glb(out / "scene.glb")
    save_fbx(out / "scene.fbx")
    save_fbx(out / "scene_baked.fbx", bake_space_transform=True)
    for me in bpy.data.meshes:
        bm = bmesh.new()
        bm.from_mesh(me)
        bmesh.ops.triangulate(bm, faces=bm.faces[:])
        bm.to_mesh(me)
        bm.free()
    save_glb(out / "tri.glb")
    save_fbx(out / "tri.fbx")
    save_fbx(out / "tri_zup.fbx", axis_forward="Y", axis_up="Z")
    save_fbx(out / "tri_cm.fbx", apply_scale_options="FBX_SCALE_ALL")
    save_fbx(out / "tri_units.fbx", apply_unit_scale=False, apply_scale_options="FBX_SCALE_UNITS")
    (out / "embedded.png").write_bytes(png(4, 2))
    stone = bpy.data.materials["Stone"]
    stone.use_nodes = True
    tex = stone.node_tree.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(str(out / "embedded.png"))
    bsdf = next(n for n in stone.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    stone.node_tree.links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
    save_fbx(out / "embedded.fbx", path_mode="COPY", embed_textures=True)


if __name__ == "__main__":
    main()
