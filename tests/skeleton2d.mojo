"""2D skeletons (#218, game/skeleton2d.mojo): the .lskel reader against the converter's sample
(scripts/assets/convert_dragonbones.py --selftest --keep build/skel_selftest), setup pose, world transforms, sprites,
timelines (linear, stepped, Bezier, colour, image swap, a rotation through 180 degrees), the player's loops and
crossfades, mirroring and y-sorting; meshes (scripts/assets/convert_spine.py --selftest --keep build/skel_selftest
writes hero_mesh.lskel): the v2 reader, plain and weighted skinning, the sprites and mesh vertices a mesh slot
gives, the mesh draw in SpriteBatch; deform timelines (.lskel v3: per-influence offsets, linear and Bezier keys,
blending). `pixi run -e wasm test-2d` runs the converters first."""
from game.skeleton2d import (
    Mesh2D, Pose2D, Root2D, SkelPlayer, SkeletonData, World2D, bezier_ease, blend, parse_lskel, push_skeleton,
    push_sprites, sample, setup_pose, skin, skin_pose, world,
)
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import DrawLayers, MESH_FLOATS, Sprite, SpriteBatch, SpriteMeshes, draw_order

comptime PI = 3.141592653589793


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def near(a: Float64, b: Float64, tol: Float64 = 1e-6) -> Bool:
    return abs(a - b) <= tol


def wrap(a: Float64) -> Float64:
    var r = a
    while r > PI:
        r -= 2.0 * PI
    while r <= -PI:
        r += 2.0 * PI
    return r


def read_file(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def atlas() -> SpriteAtlas:
    var a = SpriteAtlas(64, 64)
    _ = a.add_frame("hero/body", AtlasFrame(0, 0, 16, 32, 8, 16, 100))
    _ = a.add_frame("hero/arm", AtlasFrame(16, 0, 8, 8, 4, 4, 100))
    _ = a.add_frame("hero/fist", AtlasFrame(24, 0, 8, 8, 0, 4, 100))  # pivot on the left edge
    _ = a.add_frame("hero/plain", AtlasFrame(32, 8, 8, 8, 4, 4, 100))
    return a^


def main() raises:
    var ck = Check()
    print("skeleton2d")
    var d = parse_lskel(read_file("build/skel_selftest/hero.lskel"))
    ck.ok(len(d.bones) == 3 and len(d.slots) == 2 and len(d.attachments) == 3 and len(d.anims) == 2, "reader: 3 bones, 2 slots, 3 attachments, 2 animations")
    ck.ok(d.bones[0].name == "root" and d.bones[2].parent == 1 and near(d.bones[2].rot, -PI / 6.0, 1e-12), "bones parent-first; arm at -30 degrees (y up, counter-clockwise)")
    ck.ok(d.anims[0].plays == 0 and d.anims[1].plays == 1 and d.anims[1].duration == 1250, "idle loops; wave plays once, 30 frames at 24 fps = 1250 ms")
    var at = atlas()
    var missing = SpriteAtlas(8, 8)
    var raised = False
    try:
        d.bind(missing, 0)
    except:
        raised = True
    ck.ok(raised, "bind against an atlas without the frames raises")
    d.bind(at, 1)
    var bad = List[UInt8]()
    bad.append(1)
    var bad_raised = False
    try:
        _ = parse_lskel(bad)
    except:
        bad_raised = True
    ck.ok(bad_raised, "bad magic raises")

    # setup pose
    var p = setup_pose(d)
    var w = World2D()
    var root = Root2D(0.0, 0.0, 1.0, False)
    world(d, p, root, w)
    ck.ok(near(w.x[1], 0.0) and near(w.y[1], 2.5), "body bone at (0, 2.5): 40 px up at 16 ppu")
    ck.ok(near(w.x[2], 0.625) and near(w.y[2], 3.75) and near(w.rot[2], -PI / 6.0), "arm bone at (0.625, 3.75), -30 degrees")
    var sp = List[Sprite]()
    var n = push_sprites(d, at, p, w, root, 16.0, 1, 0, 100, sp)
    ck.ok(n == 2 and sp[0].id == 100 and sp[1].id == 101 and sp[0].atlas == 1, "two sprites, ids id_base + slot, the bound atlas")
    ck.ok(near(sp[0].x, 0.0) and near(sp[0].y, 3.125), "body image centre 10 px above its bone: (0, 3.125)")
    var ex = 0.625 + 0.5 * 0.8660254037844387
    var ey = 3.75 - 0.25
    ck.ok(near(sp[1].x, ex, 1e-6) and near(sp[1].y, ey, 1e-6) and near(sp[1].angle, -PI / 6.0, 1e-6), "arm image 8 px along the rotated arm")
    ck.ok(near(Float64(sp[1].a), 0.8, 1e-6) and sp[1].use_sort_y and sp[1].sort_y == 0.0, "slot alpha 0.8; parts sort by the root's y")

    # timelines
    var q = setup_pose(d)
    sample(d, 0, 500.0, q)
    ck.ok(near(q.y[1], 2.75) and near(q.sx[1], 1.05) and near(q.sy[1], 0.95), "idle at 500 ms: body up 4 px, scale 1.05 x 0.95 (linear keys)")
    ck.ok(near(Float64(q.a[1]), 0.4, 1e-6), "idle at 500 ms: arm alpha 40 % (colour key as a multiplier of the setup 80 %)")
    sample(d, 0, 250.0, q)
    ck.ok(near(q.y[1], 2.5 + 0.125, 1e-6), "idle at 250 ms: symmetric Bezier at the midpoint gives half the move")
    ck.ok(near(bezier_ease(0.25, 0.5, 0.0, 0.5, 1.0), 0.1058925430, 1e-8) and near(bezier_ease(0.3, 0.3, 0.3, 0.7, 0.7), 0.3, 1e-8), "Bezier ease: ease-in-out at 0.25; a straight control line is linear")
    sample(d, 0, 900.0, q)
    ck.ok(near(q.y[1], 2.5 + 0.25 * (1.0 - 400.0 / 500.0), 1e-6), "idle at 900 ms: linear back toward the setup")
    sample(d, 1, 208.5, q)
    ck.ok(near(q.rot[2], -PI / 6.0 - PI, 1e-9), "wave halfway from 170 to -170 degrees: through 180, the short way (not through 0)")
    sample(d, 1, 625.0, q)
    ck.ok(q.attachment[1] == 2, "wave at 625 ms: the stepped image swap to the fist")
    sample(d, 1, 624.0, q)
    ck.ok(q.attachment[1] == 1, "wave at 624 ms: still the arm image")
    var sp2 = List[Sprite]()
    world(d, q, root, w)
    _ = push_sprites(d, at, q, w, root, 16.0, 1, 0, 0, sp2)
    ck.ok(sp2[1].frame == 1, "the sprite shows the attachment's atlas frame")

    # player
    var pl = SkelPlayer(0, 60)
    for _ in range(60):
        pl.tick()
    ck.ok(pl.time_ms(d, 0, pl.ticks) == 0.0 and pl.time_ms(d, 0, 30) == 500.0, "idle loops: 60 ticks = 1000 ms wraps to 0; 30 ticks = 500 ms")
    var once = SkelPlayer(1, 60)
    for _ in range(74):
        once.tick()
    ck.ok(not once.done(d), "wave: not done after 74 ticks (1233 ms)")
    once.tick()
    ck.ok(once.done(d) and once.time_ms(d, 1, 200) == 1250.0, "wave: done at 75 ticks, held at its end")
    var fade = SkelPlayer(0, 60)
    fade.play(1, 10)
    for _ in range(5):
        fade.tick()
    var out = setup_pose(d)
    var sa = setup_pose(d)
    var sb = setup_pose(d)
    fade.pose(d, out, sa, sb)
    var a_pose = setup_pose(d)
    var b_pose = setup_pose(d)
    sample(d, 0, fade.time_ms(d, 0, 5), a_pose)
    sample(d, 1, fade.time_ms(d, 1, 5), b_pose)
    ck.ok(near(out.rot[2], a_pose.rot[2] + wrap(b_pose.rot[2] - a_pose.rot[2]) * 0.5, 1e-12), "crossfade 10 ticks: halfway after 5")
    for _ in range(5):
        fade.tick()
    ck.ok(fade.prev_anim == -1, "crossfade over after 10 ticks")

    # mirroring and sorting
    var mp = setup_pose(d)
    var mw = World2D()
    var mroot = Root2D(10.0, 0.0, 1.0, True)
    world(d, mp, mroot, mw)
    var ms = List[Sprite]()
    _ = push_sprites(d, at, mp, mw, mroot, 16.0, 1, 0, 0, ms)
    ck.ok(near(ms[1].x, 10.0 - ex, 1e-6) and near(ms[1].angle, PI / 6.0, 1e-6) and ms[1].flip_x, "flip_x: mirrored about the root, angle negated, image flipped")
    var layers = DrawLayers.standard()  # layer 1 "world" is y-sorted
    var all = List[Sprite]()
    _ = push_sprites(d, at, mp, mw, Root2D(0.0, -1.0, 1.0, False), 16.0, 1, 0, 0, all)  # front (lower y)
    _ = push_sprites(d, at, mp, mw, Root2D(0.0, 5.0, 1.0, False), 16.0, 1, 0, 10, all)  # behind
    var o = draw_order(all, layers)
    ck.ok(all[o[0]].id == 10 and all[o[1]].id == 11 and all[o[2]].id == 0 and all[o[3]].id == 1, "y-sorted layer: the skeleton behind first, each in slot order")

    # meshes (.lskel v2 from convert_spine.py's mesh sample: the arm is a 4-vertex mesh, "hero/plain" a plain one)
    var md = parse_lskel(read_file("build/skel_selftest/hero_mesh.lskel"))
    md.bind(at, 1)
    ck.ok(len(md.meshes) == 2 and md.attachments[1].mesh == 0 and md.meshes[0].vertex_count() == 4 and len(md.meshes[0].tris) == 6, "v2 reader: two meshes; the arm attachment draws as mesh 0, 4 vertices, 2 triangles")
    ck.ok(md.meshes[0].start[4] - md.meshes[0].start[3] == 2 and md.meshes[0].bone[md.meshes[0].start[3]] == 2, "the last arm vertex has two influences, the first on the arm bone")
    var mpose = setup_pose(md)
    var mwld = World2D()
    world(md, mpose, root, mwld)
    var xs = List[Float64]()
    var ys = List[Float64]()
    var plain = -1
    for i in range(len(md.attachments)):
        if md.attachments[i].name == "hero/plain":
            plain = i
    skin(md, md.meshes[md.attachments[plain].mesh], mwld, root, xs, ys)
    ck.ok(near(xs[0], 0.96650635, 1e-6) and near(ys[0], 3.84150635, 1e-6), "plain mesh: (4, 4) px in the arm bone at (0.9665, 3.8415), the region image's top-left corner")
    skin(md, md.meshes[0], mwld, root, xs, ys)
    ck.ok(near(xs[3], 0.79575317, 1e-6) and near(ys[3], 3.45424683, 1e-6), "weighted vertex: half arm (4, -4), half body (14, 16) = (0.7958, 3.4542)")
    mpose.rot[2] += PI / 2.0
    world(md, mpose, root, mwld)
    var xs2 = List[Float64]()
    var ys2 = List[Float64]()
    skin(md, md.meshes[0], mwld, root, xs2, ys2)
    var dx_arm = (xs2[0] - xs[0]) * (xs2[0] - xs[0]) + (ys2[0] - ys[0]) * (ys2[0] - ys[0])
    var dx_half = (xs2[3] - xs[3]) * (xs2[3] - xs[3]) + (ys2[3] - ys[3]) * (ys2[3] - ys[3])
    ck.ok(dx_arm > 0.01 and dx_half > 0.0 and dx_half < dx_arm, "arm turned 90 degrees: the shoulder vertex (half on the body) moves less than an arm-only one")
    mpose.rot[2] -= PI / 2.0
    world(md, mpose, root, mwld)
    var msp = List[Sprite]()
    var mm = SpriteMeshes()
    var added = push_skeleton(md, at, mpose, mwld, root, 16.0, 1, 0, 100, msp, mm)
    ck.ok(added == 2 and msp[0].mesh == -1 and msp[1].mesh == 0 and msp[1].id == 101 and len(mm) == 1 and mm.count[0] == 6, "push_skeleton: the body image and the arm mesh (6 vertices) in slot order")
    ck.ok(near(Float64(mm.verts[0]), xs[0], 1e-6) and mm.verts[2] == Float32(16.0 / 64.0) and mm.verts[3] == Float32(0.0) and mm.verts[4 * 2 + 2] == Float32(24.0 / 64.0) and mm.verts[4 * 2 + 3] == Float32(8.0 / 64.0), "mesh vertices carry atlas coordinates across the arm frame (16..24, 0..8 of 64)")
    var nreg = List[Sprite]()
    ck.ok(push_sprites(md, at, mpose, mwld, root, 16.0, 1, 0, 0, nreg) == 1, "push_sprites skips the mesh slot")
    var mlayers = DrawLayers.standard()
    mlayers.set_parallax(1, 0.5, 0.5)
    var batch = SpriteBatch()
    var atl = List[SpriteAtlas]()
    atl.append(atlas())
    atl.append(atlas())
    batch.build(msp, mlayers, atl, 2.0, 0.0, 16.0, False, mm)
    ck.ok(len(batch.draws) == 2 and not batch.draws[0].mesh and batch.draws[1].mesh and batch.draws[1].first == 0 and batch.draws[1].count == 6 and batch.record_count() == 1, "SpriteBatch: one quad draw, then one mesh draw of 6 vertices")
    ck.ok(near(Float64(batch.mesh_verts[0]), xs[0] + 1.0, 1e-5) and near(Float64(batch.mesh_verts[7]), 0.8, 1e-6) and batch.mesh_vertex_count() == 6, "parallax 0.5 with the camera at x = 2 moves the mesh by 1, like a sprite; the slot alpha 0.8 in the vertex")
    var mfl = List[Sprite]()
    var mmf = SpriteMeshes()
    var froot = Root2D(10.0, 0.0, 1.0, True)
    world(md, mpose, froot, mwld)
    _ = push_skeleton(md, at, mpose, mwld, froot, 16.0, 1, 0, 0, mfl, mmf)
    ck.ok(near(Float64(mmf.verts[0]), 10.0 - xs[0], 1e-5), "flip_x mirrors the mesh about the root")
    # deform (.lskel v3): animation "bend" pushes the arm mesh's tip vertices up 4 px (in the arm bone, turned -30
    # degrees) and moves the plain mesh's last vertex 8 px along the arm at t = 0, back to 0 at t = 1000
    ck.ok(len(md.deform_at) == 3 and md.deform_at[1] == 10 and md.deform_at[2] == 18 and len(mpose.deform) == 18, "deform offsets: 2 per influence, 10 for the arm mesh (5 influences), 8 for the plain one")
    var bend = md.anim_index("bend")
    var dp = setup_pose(md)
    var bx = List[Float64]()
    var by = List[Float64]()
    var s30 = 0.5
    var c30 = 0.8660254037844386
    sample(md, bend, 500.0, dp)
    skin_pose(md, 0, dp, mwld, root, bx, by)
    ck.ok(near(bx[1] - xs[1], 0.25 * s30, 1e-6) and near(by[1] - ys[1], 0.25 * c30, 1e-6) and near(bx[0], xs[0], 1e-12) and near(bx[3], xs[3], 1e-12), "t = 500: arm vertex 1 moved 4 px along the arm bone's y (0.125, 0.2165); vertices 0 and 3 unchanged")
    sample(md, bend, 250.0, dp)
    skin_pose(md, 0, dp, mwld, root, bx, by)
    ck.ok(near(by[2] - ys[2], 0.125 * c30, 1e-6), "t = 250: halfway on the linear key, 2 px")
    sample(md, bend, 750.0, dp)
    skin_pose(md, 0, dp, mwld, root, bx, by)
    ck.ok(near(by[2] - ys[2], 0.25 * c30 * (1.0 - bezier_ease(0.5, 0.2, 0.25, 0.8, 1.0)), 1e-6), "t = 750: the Bezier key's curve (4.x times turned into fractions)")
    var pm = md.attachments[plain].mesh
    sample(md, bend, 500.0, dp)
    var px = List[Float64]()
    var py = List[Float64]()
    skin_pose(md, pm, dp, mwld, root, px, py)
    var sx0 = List[Float64]()
    var sy0 = List[Float64]()
    skin(md, md.meshes[pm], mwld, root, sx0, sy0)
    ck.ok(near(px[3] - sx0[3], 0.25 * c30, 1e-6) and near(py[3] - sy0[3], -0.25 * s30, 1e-6), "plain mesh (3.8 / 4.0 layout): vertex 3 4 px along the arm bone's x at t = 500")
    var d0 = setup_pose(md)
    var d1 = setup_pose(md)
    var dmix = setup_pose(md)
    sample(md, bend, 500.0, d1)
    blend(d0, d1, 0.25, dmix)
    ck.ok(near(dmix.deform[3], 0.25 * d1.deform[3], 1e-12) and near(d1.deform[3], 0.25, 1e-9), "blend: deform offsets mix like positions")
    var dsp = List[Sprite]()
    var dmm = SpriteMeshes()
    _ = push_skeleton(md, at, d1, mwld, root, 16.0, 1, 0, 0, dsp, dmm)
    ck.ok(near(Float64(dmm.verts[4 * 1 + 1]), ys[1] + 0.25 * c30, 1e-5), "push_skeleton draws the deformed mesh")
    # the DragonBones form of the same sample (convert_dragonbones.py --selftest --keep): weighted by bind poses, ffd
    var dbm = parse_lskel(read_file("build/skel_selftest/hero_mesh_db.lskel"))
    dbm.bind(at, 1)
    var dbp = setup_pose(dbm)
    sample(dbm, dbm.anim_index("bend"), 750.0, dbp)
    var dbw = World2D()
    world(dbm, dbp, root, dbw)
    var gx = List[Float64]()
    var gy = List[Float64]()
    skin_pose(dbm, 0, dbp, dbw, root, gx, gy)
    sample(md, bend, 750.0, dp)
    skin_pose(md, 0, dp, mwld, root, bx, by)
    var worst = 0.0
    for k in range(4):
        worst = max(worst, abs(gx[k] - bx[k]), abs(gy[k] - by[k]))
    ck.ok(worst < 1e-6, String("DragonBones mesh + ffd at t = 750 skins to the Spine sample's vertices (worst ") + String(worst) + ")")
    var bad_mesh = Mesh2D(99)
    var mesh_raised = False
    try:
        md.add_mesh(bad_mesh^)
    except:
        mesh_raised = True
    ck.ok(mesh_raised, "add_mesh with an attachment out of range raises")

    print("skeleton2d:", ck.passed, "passed,", ck.failed, "failed")
    if ck.failed:
        raise Error("skeleton2d failed")
