"""app/assets.mojo (issue #12) on the synthetic files scripts/test_asset_formats.py writes to build/asset_fixtures/ (run it
through that script, which converts them first).

tiny.lcharacter: two joints, the root under a non-joint parent at y 0.5 (the root transform), the child 1 m above the
root; clip 100 turns the child 90 degrees about z over 31 frames, clip 101 is still. A vertex at (0, 2, 0) bound to the
child goes to root_transform * p = (0, 2.5, 0) at rest and at frame 0, and to (-1, 1.5, 0) at frame 30.
tiny.ltexture: 8 x 8 with levels 8, 4, 2, 1."""
from harness.runner import Suite
from std.math import atan2, sqrt
from app.assets import parse_character, parse_ltexture, pose_palette_frame, pose_palette_clip, pose_palette_blend, pose_palette_at, rest_palette


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _apply(pal: List[Float32], joint: Int, x: Float32, y: Float32, z: Float32) -> List[Float32]:
    """The joint's palette matrix (16 floats, column-major) applied to the point (x, y, z, 1)."""
    var out = List[Float32]()
    var o = 16 * joint
    for r in range(3):
        out.append(pal[o + r] * x + pal[o + 4 + r] * y + pal[o + 8 + r] * z + pal[o + 12 + r])
    return out^


def _near(p: List[Float32], x: Float32, y: Float32, z: Float32) -> Bool:
    return abs(p[0] - x) < 1e-5 and abs(p[1] - y) < 1e-5 and abs(p[2] - z) < 1e-5


def main() raises:
    var s = Suite("asset_formats")
    var b = _read("build/asset_fixtures/tiny.lcharacter")
    var c = parse_character(b, 100)
    s.check(len(c.positions) == 12 and len(c.indices) == 6 and c.joint_count == 2, "4 vertices, 6 indices, 2 joints")
    s.check(c.frames == 31 and c.fps == 30 and len(c.motion) == 1, "clip 100 has 31 frames at 30 fps; one motion clip (101)")
    s.check(c.parents[0] == -1 and c.parents[1] == 0, "parents -1, 0")
    s.check(c.joints[8] == 1 and c.weights[8] == 1.0, "vertex 2 is bound to the child with weight 1")

    var rest = rest_palette(c)
    var r = _apply(rest, 1, 0, 2, 0)
    s.check(_near(r, 0, 2.5, 0), "rest: (0, 2, 0) -> root_transform * p = (0, 2.5, 0) (" + String(r[0]) + ", " + String(r[1]) + ")")
    var f0 = _apply(pose_palette_frame(c, 0), 1, 0, 2, 0)
    s.check(_near(f0, 0, 2.5, 0), "frame 0 (child not turned) is the rest pose")
    var f30 = _apply(pose_palette_frame(c, 30), 1, 0, 2, 0)
    s.check(_near(f30, -1, 1.5, 0), "frame 30 (child turned 90 deg about z): (-1, 1.5, 0) (" + String(f30[0]) + ", " + String(f30[1]) + ")")
    var still = _apply(pose_palette_clip(c, c.motion[0], 30), 1, 0, 2, 0)
    s.check(_near(still, 0, 2.5, 0), "the still clip (101) at frame 30 is the rest pose")

    # ludens-playground #146: a fractional frame blends the two clip frames around it. The child's tip (0, 2, 0) turns
    # about the child's pivot, drawn at (0, 1.5, 0); its angle there is the mean of the two frames' angles and its
    # distance stays 1 (the rotation is normalized, not a shrunken lerp)
    for fr in range(30):
        var pa = _apply(pose_palette_frame(c, fr), 1, 0, 2, 0)
        var pb = _apply(pose_palette_frame(c, fr + 1), 1, 0, 2, 0)
        var pm = _apply(pose_palette_blend(c, c.clip, Float64(fr) + 0.5), 1, 0, 2, 0)
        var ang_a = atan2(Float64(-pa[0]), Float64(pa[1] - 1.5))
        var ang_b = atan2(Float64(-pb[0]), Float64(pb[1] - 1.5))
        var ang_m = atan2(Float64(-pm[0]), Float64(pm[1] - 1.5))
        var r = sqrt(Float64(pm[0]) * Float64(pm[0]) + Float64(pm[1] - 1.5) * Float64(pm[1] - 1.5))
        if fr == 0 or fr == 14 or fr == 29:
            s.almost(ang_m, (ang_a + ang_b) / 2.0, "frame " + String(fr) + ".5: the angle is the two frames' mean", tol=1e-4)
            s.almost(r, 1.0, "frame " + String(fr) + ".5: the tip stays 1 m from the pivot", tol=1e-5)
        s.check(ang_m > min(ang_a, ang_b) - 1e-6 and ang_m < max(ang_a, ang_b) + 1e-6, "frame " + String(fr) + ".5 lies between frames " + String(fr) + " and " + String(fr + 1))
    var whole = pose_palette_blend(c, c.clip, 12.0)
    var exact = pose_palette_frame(c, 12)
    var same = len(whole) == len(exact)
    for i in range(len(exact)):
        same = same and whole[i] == exact[i]
    s.check(same, "a whole frame is pose_palette_frame's palette bit for bit")
    # past the last frame the clip loops: frame 30.5 blends frame 30 (90 deg) with frame 0 (0 deg)
    var wrap = _apply(pose_palette_blend(c, c.clip, 30.5), 1, 0, 2, 0)
    s.almost(atan2(Float64(-wrap[0]), Float64(wrap[1] - 1.5)), 0.25 * 3.141592653589793, "frame 30.5 blends the last frame with the first (45 deg)", tol=1e-4)
    # pose_palette_at: clock 0.5 s at 30 fps is frame 15; clock 1.55 s is frame 46.5, looped to 15.5
    var at15 = pose_palette_at(c, 0.5)
    var f15 = pose_palette_frame(c, 15)
    var same15 = True
    for i in range(len(f15)):
        same15 = same15 and abs(at15[i] - f15[i]) < 1e-6
    s.check(same15, "pose_palette_at(0.5 s) is frame 15")
    var at_loop = _apply(pose_palette_at(c, 1.55), 1, 0, 2, 0)
    var at_mid = _apply(pose_palette_blend(c, c.clip, 15.5), 1, 0, 2, 0)
    s.check(_near(at_loop, at_mid[0], at_mid[1], at_mid[2]), "pose_palette_at loops: 1.55 s is frame 15.5")
    var neg = False
    try:
        _ = pose_palette_blend(c, c.clip, 31.0)
    except:
        neg = True
    s.check(neg, "a fractional frame past the clip raises")

    var bad = False
    try:
        _ = pose_palette_frame(c, 31)
    except:
        bad = True
    s.check(bad, "a frame past the clip raises")

    var t = parse_ltexture(_read("build/asset_fixtures/tiny.ltexture"))
    s.check(len(t) == 4 and len(t[0]) == 256 and len(t[1]) == 64 and len(t[2]) == 16 and len(t[3]) == 4,
            "ltexture: 4 levels of 8x8, 4x4, 2x2, 1x1 rgba8")

    var wrong = False
    try:
        _ = parse_ltexture(b)
    except:
        wrong = True
    s.check(wrong, "an .lcharacter is refused as an .ltexture (bad magic)")
    var cut = List[UInt8]()
    for i in range(40):
        cut.append(b[i])
    var short = False
    try:
        _ = parse_character(cut, 100)
    except:
        short = True
    s.check(short, "a truncated .lcharacter raises")
    # the directory entry of motion clip 101 claims more bytes than the file has: an error, not "no motion clips"
    var over = b.copy()
    var count = Int(over[8]) | (Int(over[9]) << 8)
    var patched = False
    for i in range(count):
        var at = 12 + 12 * i
        if Int(over[at]) == 101 and Int(over[at + 1]) == 0:
            over[at + 10] = UInt8(255)  # byte 2 of the length: + 16 MB
            patched = True
    var corrupt = False
    try:
        _ = parse_character(over, 100)
    except:
        corrupt = True
    s.check(patched and corrupt, "a motion clip whose length runs past the file raises (it used to end the clip list silently)")
    s.finish()
