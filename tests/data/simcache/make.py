"""Write the simulation-cache test files of tests/sim_cache_import.mojo with the real tools (ludens-engine #12).

The files are committed; run this only to make them again:

    pixi exec --spec openvdb --spec python=3.12 -- python tests/data/simcache/make.py vdb tests/data/simcache
    python3 -m venv /tmp/bpy && /tmp/bpy/bin/pip install bpy==5.3.1
    /tmp/bpy/bin/python -I tests/data/simcache/make.py abc tests/data/simcache
    /tmp/bpy/bin/python -I tests/data/simcache/make.py attributes tests/data/simcache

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

`attributes` (the same bpy) writes the files of tests/geometry_cache.mojo (ludens-engine #389):
  - attributes.abc: 4 frames: meshes with sharp and smooth edges, UV seams and colours, deformed, sheared, mirrored and
    moved; every kind of curve Blender has; two cameras, one with a parent, a changing lens and a lens shift; particles
    and a mesh with velocities. Two curves are changed to Alembic's cubic type, which Blender reads and does not write.
  - camera.abc: one moving camera and nothing else, 3 frames.
  - attributes.txt: what Blender reads back: normals, UVs and colours per face corner (face, vertex, value), velocities,
    evaluated curve points, cameras and where a point lands in their picture.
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


def attributes(out: str) -> None:
    import bpy
    from bpy_extras.object_utils import world_to_camera_view

    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene
    sc.frame_start, sc.frame_end, sc.render.fps = 1, 4, 24
    link = sc.collection.objects.link
    # a cylinder with smooth sides and sharp caps, UV seams, a second UV layer, colours, two materials, a parent that turns,
    # unequal scale, and a wave that deforms it every frame
    bpy.ops.object.empty_add(location=(1, 2, 0.5), rotation=(0.3, 0.2, 0.1)); par = bpy.context.object; par.name = "Turn"
    par.keyframe_insert("rotation_euler", frame=1); par.rotation_euler = (0.3, 0.2, 1.1); par.keyframe_insert("rotation_euler", frame=4)
    bpy.ops.mesh.primitive_cylinder_add(vertices=12, radius=1, depth=2); o = bpy.context.object; o.name = "Drum"
    bent = bpy.data.objects.new("Shear", None); link(bent); bent.parent = par; bent.scale = (1, 1.7, 0.8)
    o.parent = bent; o.scale = (1.5, 0.5, 2.0); o.rotation_euler = (0.4, 0, 0.7)
    me = o.data; me.shade_smooth()
    me.set_sharp_from_angle(angle=math.radians(40))
    me.uv_layers[0].name = "Main"; me.uv_layers.new(name="Lightmap")
    col = me.color_attributes.new("Paint", "FLOAT_COLOR", "CORNER")
    for i, c in enumerate(col.data): c.color = (i / len(col.data), 0.25, 1 - i / len(col.data), 0.5)
    for n in ("Red", "Blue"): me.materials.append(bpy.data.materials.new(n))
    for p in me.polygons: p.material_index = p.index % 2
    w = o.modifiers.new("wave", "WAVE"); w.height = 0.4; w.use_normal = False
    # smooth everywhere, mirrored by a negative scale, colours per vertex
    bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=2, radius=1, location=(-3, 0, 1)); s = bpy.context.object; s.name = "Mirror"
    s.scale = (-1, 1, 2); s.data.shade_smooth()
    col = s.data.color_attributes.new("Tint", "FLOAT_COLOR", "POINT")
    for i, c in enumerate(col.data): c.color = (0.5, i / len(col.data), 0, 1)
    # mirrored with sharp edges, so that the file has its normals
    bpy.ops.mesh.primitive_cone_add(vertices=7, radius1=1, radius2=0.4, depth=1.5, location=(-6, 1, 0), rotation=(0.5, 0.3, 0)); q = bpy.context.object; q.name = "MirrorSharp"
    q.scale = (1, -2, 0.5); q.data.shade_smooth(); q.data.set_sharp_from_angle(angle=math.radians(40))
    bpy.ops.mesh.primitive_cube_add(size=1, location=(0, -3, 0)); bpy.context.object.name = "Flat"
    m = bpy.data.meshes.new("Bare"); m.from_pydata([(0,0,0),(1,0,0),(1,1,0),(0,1,0),(2,0,1)], [], [(0,1,2,3),(1,4,2)]); link(bpy.data.objects.new("Bare", m))
    def bez(name, pts, cyc):
        cd = bpy.data.curves.new(name, "CURVE"); cd.dimensions = "3D"; cd.resolution_u = 8
        for poly in pts:
            sp = cd.splines.new("BEZIER"); sp.bezier_points.add(len(poly) - 1); sp.use_cyclic_u = cyc; sp.resolution_u = 8
            for b, (p, l, r) in zip(sp.bezier_points, poly, strict=True):
                b.handle_left_type = b.handle_right_type = "FREE"; b.co = p; b.handle_left = l; b.handle_right = r
        ob = bpy.data.objects.new(name, cd); link(ob); return ob
    P = [((0,0,0),(-1,0,0),(1,0,1)),((2,1,0),(1,2,0),(3,0,0)),((4,0,2),(4,1,3),(4,-1,1))]
    b = bez("Bez", [P], False); b.rotation_euler = (0.2, 0.1, 0.5); b.scale = (1, 2, 0.5)
    # Blender's importer puts the first point's left handle opposite its right one, whatever the file says: give it that one
    bez("Loop", [[((0, 0, 0), (-1, 0, -1), (1, 0, 1)), *P[1:]]], True)
    def nurbs(name, n, cyc, endp, weight=None, order=4):
        cd = bpy.data.curves.new(name, "CURVE"); cd.dimensions = "3D"
        sp = cd.splines.new("NURBS"); sp.points.add(n - 1)
        for i, p in enumerate(sp.points): p.co = (i * 0.7, math.sin(i * 1.3), math.cos(i), weight[i] if weight else 1)
        sp.order_u = order; sp.use_cyclic_u = cyc; sp.use_endpoint_u = endp; sp.resolution_u = 8
        link(bpy.data.objects.new(name, cd))
    nurbs("Nurb", 7, False, True); nurbs("NurbOpen", 7, False, False); nurbs("NurbLoop", 7, True, False)
    nurbs("NurbW", 6, False, True, [1, 2, 0.5, 1, 3, 1]); nurbs("Nurb3", 6, False, False, None, 3); nurbs("NurbLoop5", 8, True, False, [1, 2, 0.5, 1, 3, 1, 1, 2], 5)
    # hair curves: Catmull-Rom
    hc = bpy.data.hair_curves.new("Hair"); hc.add_curves([4, 6, 2])
    for i, a in enumerate(hc.attributes["position"].data): a.vector = (0.3 * i, math.sin(i), 0.1 * i * i)
    for a in hc.attributes.new("resolution", "INT", "CURVE").data: a.value = 8
    hc.set_types(type="CATMULL_ROM"); link(bpy.data.objects.new("Hair", hc))
    # cameras
    cd = bpy.data.cameras.new("Shot"); c = bpy.data.objects.new("Shot", cd); link(c); c.parent = par
    c.location = (5, -6, 3); c.rotation_euler = (1.1, 0, 0.6); cd.sensor_width = 24; cd.sensor_height = 14; cd.shift_x = 0.1; cd.clip_start = 0.2; cd.clip_end = 300
    cd.lens = 35; cd.keyframe_insert("lens", frame=1); cd.lens = 85; cd.keyframe_insert("lens", frame=4)
    cd.dof.use_dof = True; cd.dof.focus_distance = 7; cd.dof.aperture_fstop = 1.8
    c2 = bpy.data.objects.new("Still", bpy.data.cameras.new("Still")); link(c2); c2.scale = (2, 2, 2); c2.location = (0, 0, 9)
    l = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN")); link(l)
    bpy.ops.mesh.primitive_plane_add(size=2, location=(-3, 4, 1)); e = bpy.context.object; e.name = "Emitter"
    e.modifiers.new("particles", "PARTICLE_SYSTEM"); ps = e.particle_systems[0].settings
    ps.count = 20; ps.frame_start, ps.frame_end = 1, 3; ps.lifetime = 50; ps.normal_factor = 2.0; e.rotation_euler = (0, 0, 0.6); e.scale = (1, 3, 1)
    # a mesh with a velocity attribute
    bpy.ops.mesh.primitive_grid_add(x_subdivisions=2, y_subdivisions=2, size=2, location=(0, 5, 0)); g = bpy.context.object; g.name = "Blob"; g.rotation_euler = (0, 0, 0.5)
    v = g.data.attributes.new("velocity", "FLOAT_VECTOR", "POINT")
    for i, a in enumerate(v.data): a.vector = (i, 1, -i)
    for fr in range(1, 5): sc.frame_set(fr)
    path = out + "/attributes.abc"
    bpy.ops.wm.alembic_export(filepath=path, start=1, end=4, export_particles=True, export_hair=False, face_sets=True, uvs=True, normals=True, vcolors=True)
    # Blender writes Catmull-Rom hair as type 1 (linear) and a cubic B-spline as type 2 (its own order). Change the type byte
    # of the hair, and of one open order-4 curve, to 0 (cubic), which is how other tools write them. Blender reads both.
    # Curves with the same four bytes share one data block, so the second gets a block of its own at the end of the file.
    data = bytearray(open(path, "rb").read())
    def block(four: bytes) -> int:
        at = 0
        while (at := data.find((20).to_bytes(8, "little"), at)) >= 0 and data[at + 24 : at + 28] != four: at += 1
        assert at >= 0
        return at
    data[block(bytes([1, 0, 3, 3])) + 24] = 0
    shared = block(bytes([2, 0, 2, 2]))
    own = len(data)
    data += data[shared : shared + 24] + bytes([0, 0, 2, 2])
    use = data.find((shared | 1 << 63).to_bytes(8, "little"))
    data[use : use + 8] = (own | 1 << 63).to_bytes(8, "little")
    open(path, "wb").write(data)

    # what Blender reads back, in world space and Y-up axes
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.wm.alembic_import(filepath=path)
    sc = bpy.context.scene
    sc.render.resolution_x, sc.render.resolution_y = 1600, 900
    ng = bpy.data.node_groups.new("curve points", "GeometryNodeTree")
    for way in ("INPUT", "OUTPUT"): ng.interface.new_socket("Geometry", in_out=way, socket_type="NodeSocketGeometry")
    a, b, m = (ng.nodes.new(n) for n in ("NodeGroupInput", "NodeGroupOutput", "GeometryNodeCurveToMesh"))
    ng.links.new(a.outputs[0], m.inputs[0]); ng.links.new(m.outputs[0], b.inputs[0])
    for o in sc.objects:
        if o.type == "CURVES": o.modifiers.new("points", "NODES").node_group = ng
    # Blender pulls the ends of an open cubic B-spline (type 0) to its first and last vertex. Alembic's basis, and USD's
    # reader of it, start at the first four vertices instead, as Blender itself does for type 2: evaluate it that way.
    pulled = [o for o in sc.objects if o.type == "CURVES" and "knots_mode" in o.data.attributes and o.data.attributes["knots_mode"].data[0].value == 1]
    assert len(pulled) == 1 and pulled[0].data.attributes["nurbs_order"].data[0].value == 4, [o.name for o in pulled]
    pulled[0].data.attributes["knots_mode"].data[0].value = 0
    print("cubic B-spline:", pulled[0].name)
    lines = []
    def put(kind, name, frame, count, rows): lines.append(" ".join([kind, name, str(frame), str(count)] + [f"{x:.9g}" for r in rows for x in r]))
    def up(v): return (v[0], v[2], -v[1])
    for fr in range(1, 5):
        sc.frame_set(fr)
        dg = bpy.context.evaluated_depsgraph_get()
        for o in sorted(sc.objects, key=lambda o: o.name):
            ev = o.evaluated_get(dg)
            mw = ev.matrix_world
            if o.type == "MESH":
                me = ev.to_mesh()
                n3 = mw.to_3x3().inverted().transposed()
                loops = [(float(f.index), float(me.loops[i].vertex_index), i) for f in me.polygons for i in f.loop_indices]
                put("normals", o.name, fr - 1, len(loops), [(f, v, *up((n3 @ me.corner_normals[i].vector).normalized())) for f, v, i in loops])
                if me.uv_layers: put("uvs", o.name, fr - 1, len(loops), [(f, v, *me.uv_layers[0].uv[i].vector) for f, v, i in loops])
                # Blender keeps the file's numbers in bytes that it calls sRGB: color_srgb is the file's number again
                for c in me.color_attributes: put("colours", o.name, fr - 1, len(loops), [(f, v, *c.data[i].color_srgb) for f, v, i in loops])
                if "velocity" in me.attributes: put("velocities", o.name, fr - 1, len(me.vertices), [up(mw.to_3x3() @ x.vector) for x in me.attributes["velocity"].data])
                ev.to_mesh_clear()
            elif o.type == "POINTCLOUD":
                put("velocities", o.name, fr - 1, len(ev.data.points), [up(mw.to_3x3() @ x.vector) for x in ev.data.attributes["velocity"].data])
            elif o.type == "CURVES":
                gs = ev.evaluated_geometry()
                put("curve", o.name, fr - 1, len(gs.mesh.vertices), [up(mw @ v.co) for v in gs.mesh.vertices])
            elif o.type == "CAMERA":
                c = ev.data
                r = mw.to_3x3().normalized()
                back, top = r.col[2], r.col[1]
                row = [*up(mw.translation), *up(-back), *up(top), c.lens, c.sensor_width, c.sensor_height, c.shift_x * c.sensor_width, c.shift_y * c.sensor_width, c.dof.focus_distance, c.dof.aperture_fstop, c.clip_start, c.clip_end]
                # where a point 5 m ahead, 0.7 right and 0.4 up is in a 1600 x 900 picture without the lens shift (0 .. 1, from the bottom left)
                p = mw.translation - 5 * back + 0.7 * r.col[0] + 0.4 * top
                keep, c.shift_x = c.shift_x, 0.0
                spot = world_to_camera_view(sc, ev, p)
                c.shift_x = keep
                put("camera", o.name, fr - 1, 1, [row, [*up(p), spot.x, spot.y]])
    # a file with nothing but a camera that moves
    bpy.ops.wm.read_factory_settings(use_empty=True)
    c = bpy.data.objects.new("Lone", bpy.data.cameras.new("Lone"))
    bpy.context.scene.collection.objects.link(c)
    for fr in (1, 3):
        c.location = (fr, 0, 2)
        c.keyframe_insert("location", frame=fr)
    bpy.ops.wm.alembic_export(filepath=out + "/camera.abc", start=1, end=3)
    open(out + "/attributes.txt", "w").write("\n".join(lines) + "\n")


if __name__ == "__main__":
    {"vdb": vdb, "abc": abc, "attributes": attributes}[sys.argv[1]](sys.argv[2])
