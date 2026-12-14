"""Write the simulation-cache test files of tests/sim_cache_import.mojo with the real tools (ludens-engine #12).

The files are committed; run this only to make them again:

    pixi exec --spec openvdb --spec python=3.12 -- python tests/data/simcache/make.py vdb tests/data/simcache
    python3 -m venv /tmp/bpy && /tmp/bpy/bin/pip install bpy==5.3.1
    /tmp/bpy/bin/python -I tests/data/simcache/make.py abc tests/data/simcache

`vdb` writes with OpenVDB's Python module (conda-forge `openvdb`, 13.1 when these were made):
  - sphere.vdb: a narrow-band level set (FloatGrid, `createLevelSetSphere`), the library's default compression.
  - smoke.vdb: three grids in the order a smoke cache has them: `velocity` (Vec3SGrid) first, then `density` and
    `temperature` (FloatGrid), with a voxel size of 0.25.
  - half.vdb: one FloatGrid saved as 16-bit floats (`saveFloatAsHalf`), which the reader rejects by name.
  - vdb_reference.txt: what OpenVDB reads back: per grid its active voxel count and active voxel bounding box (index
    space), for the test to compare against.

`abc` exports with Blender's Alembic exporter (bpy):
  - scene.abc: frames 1 to 12 at 24 fps: a scaled and rotated cube (`Crate`), an 8 x 8 grid deformed by a wave
    modifier (`Flag`, positions change every frame), an icosphere whose transform moves (`Ball`), a poly curve
    (`Rope`) and a particle system of 40 particles (`Emitter`, exported as points).
  - monkey.abc: Suzanne, one frame, nothing else.
  - reference.txt: what Blender's own Alembic importer reads back from scene.abc and monkey.abc, per object and frame:
    its kind (mesh, pointcloud, curves), vertex count, face count (curve count for curves) and the world-space positions in the file's Y-up axes (Blender imports Z-up and this
    script turns them back), for the test to compare against.
"""
import math
import sys


def vdb(out: str) -> None:
    try:
        import openvdb as v
    except ImportError:
        import pyopenvdb as v
    ls = v.createLevelSetSphere(radius=1.0, center=(0.0, 0.5, 0.0), voxelSize=0.1, halfWidth=3.0)
    ls.name = "sphere"
    v.write(out + "/sphere.vdb", grids=[ls])
    vel = v.Vec3SGrid()
    vel.name = "velocity"
    den = v.FloatGrid()
    den.name = "density"
    tem = v.FloatGrid()
    tem.name = "temperature"
    va, da, ta = vel.getAccessor(), den.getAccessor(), tem.getAccessor()
    for x in range(-8, 8):
        for y in range(0, 12):
            for z in range(-8, 8):
                if x * x + z * z < 40 - 2 * y:
                    da.setValueOn((x, y, z), 0.5 + 0.03 * y)
                    ta.setValueOn((x, y, z), 300.0 + 2.0 * y)
                    va.setValueOn((x, y, z), (0.1 * z, 1.0, -0.1 * x))
    for g in (vel, den, tem):
        g.transform = v.createLinearTransform(voxelSize=0.25)
    v.write(out + "/smoke.vdb", grids=[vel, den, tem])
    half = den.deepCopy()
    half.name = "density_half"
    half.saveFloatAsHalf = True
    v.write(out + "/half.vdb", grids=[half])
    with open(out + "/vdb_reference.txt", "w") as f:
        for name in ("sphere", "smoke"):
            for g in v.readAllGridMetadata(out + f"/{name}.vdb"):
                full = v.read(out + f"/{name}.vdb", g.name)
                lo, hi = full.evalActiveVoxelBoundingBox()
                f.write(f"{name}.vdb {g.name} {full.activeVoxelCount()} {' '.join(map(str, lo))} {' '.join(map(str, hi))}\n")


def abc(out: str) -> None:
    import bpy

    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene
    sc.frame_start, sc.frame_end = 1, 12
    sc.render.fps = 24
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(1, 2, 3), rotation=(0.2, 0, math.radians(30)))
    c = bpy.context.object
    c.name = "Crate"
    c.scale = (2, 1, 0.5)
    bpy.ops.mesh.primitive_grid_add(x_subdivisions=8, y_subdivisions=8, size=4, location=(0, 0, 0))
    g = bpy.context.object
    g.name = "Flag"
    w = g.modifiers.new("wave", "WAVE")
    w.height = 0.3
    bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=1, radius=0.5, location=(0, 0, 0))
    s = bpy.context.object
    s.name = "Ball"
    s.keyframe_insert("location", frame=1)
    s.location = (0, 0, 5)
    s.keyframe_insert("location", frame=12)
    cd = bpy.data.curves.new("Rope", "CURVE")
    cd.dimensions = "3D"
    sp = cd.splines.new("POLY")
    sp.points.add(4)
    for i, p in enumerate(sp.points):
        p.co = (i * 0.5, math.sin(i), 0.2 * i, 1)
    sc.collection.objects.link(bpy.data.objects.new("Rope", cd))
    bpy.ops.mesh.primitive_plane_add(size=2, location=(-3, 0, 1))
    e = bpy.context.object
    e.name = "Emitter"
    e.modifiers.new("particles", "PARTICLE_SYSTEM")
    ps = e.particle_systems[0].settings
    ps.count = 40
    ps.frame_start, ps.frame_end = 1, 6
    ps.lifetime = 50
    ps.emit_from = "FACE"
    ps.normal_factor = 2.0
    for fr in range(1, 13):
        sc.frame_set(fr)
    bpy.ops.wm.alembic_export(filepath=out + "/scene.abc", start=1, end=12, export_particles=True, export_hair=False)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.mesh.primitive_monkey_add()
    bpy.ops.wm.alembic_export(filepath=out + "/monkey.abc", start=1, end=1)
    ref = []
    for name, frames in (("scene.abc", range(1, 13)), ("monkey.abc", range(1, 2))):
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.ops.wm.alembic_import(filepath=out + "/" + name)
        sc = bpy.context.scene
        for fr in frames:
            sc.frame_set(fr)
            dg = bpy.context.evaluated_depsgraph_get()
            for ob in sorted(sc.objects, key=lambda o: o.name):
                ev = ob.evaluated_get(dg)
                mw = ev.matrix_world
                if ob.type == "MESH":
                    me = ev.to_mesh()
                    pts = [mw @ vv.co for vv in me.vertices]
                    faces = len(me.polygons)
                    ev.to_mesh_clear()
                elif ob.type in ("POINTCLOUD", "CURVES"):
                    pts = [mw @ a.vector for a in ev.data.attributes["position"].data]
                    faces = len(ev.data.curves) if ob.type == "CURVES" else 0
                else:
                    continue
                ref.append(f"{name} {ob.type.lower()} {ob.name} {fr - frames.start} {len(pts)} {faces} "
                           + " ".join(f"{p.x:.9g} {p.z:.9g} {-p.y:.9g}" for p in pts))
    with open(out + "/reference.txt", "w") as f:
        f.write("\n".join(ref) + "\n")


if __name__ == "__main__":
    {"vdb": vdb, "abc": abc}[sys.argv[1]](sys.argv[2])
