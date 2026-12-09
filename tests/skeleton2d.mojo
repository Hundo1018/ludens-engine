"""2D skeletons (#218, game/skeleton2d.mojo): the .lskel reader against the converter's sample
(scripts/assets/convert_dragonbones.py --selftest --keep build/skel_selftest), setup pose, world transforms, sprites,
timelines (linear, stepped, Bezier, colour, image swap, a rotation through 180 degrees), the player's loops and
crossfades, mirroring and y-sorting. `pixi run -e wasm test-2d` runs the converter first."""
from game.skeleton2d import (
    Pose2D, Root2D, SkelPlayer, SkeletonData, World2D, bezier_ease, blend, parse_lskel, push_sprites, sample,
    setup_pose, world,
)
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import DrawLayers, Sprite, draw_order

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

    print("skeleton2d:", ck.passed, "passed,", ck.failed, "failed")
    if ck.failed:
        raise Error("skeleton2d failed")
