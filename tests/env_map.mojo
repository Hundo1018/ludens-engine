# tier: unit
"""An environment photo (#313): the `.hdr` reader's three line forms and what it refuses, the cube's directions, the
ambient light and the blur against integrals written out here, and the `.lenv` file."""
from std.math import cos, pi, sin, sqrt
from std.time import perf_counter_ns
from harness.runner import Suite
from app.env_probe import face_axes
from app.lights import equirect_environment, sh_lit
from game.env_map import EnvMap, Vec3, cube_dir, env_levels, env_map, parse_lenv, rgb9e5, rgb9e5_value
from game.hdr_image import HdrImage, read_hdr


def near(a: Float32, b: Float32, rel: Float32 = 0.01) -> Bool:
    return abs(a - b) <= rel * max(abs(a), abs(b)) + 1e-6


def text(t: String) -> List[UInt8]:
    return List[UInt8](t.as_bytes())


def file(size: String, body: List[UInt8], extra: String = "") -> List[UInt8]:
    var out = text("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n" + extra + "\n" + size + "\n")
    out.extend(body.copy())
    return out^


def refused(b: List[UInt8]) -> Bool:
    try:
        _ = read_hdr(b)
        return False
    except:
        return True


def test_hdr(mut s: Suite) raises:
    # 9 x 2: the first line all (128, 64, 0) at exponent 129 = (1, .5, 0), the second its last pixel at 2^3 times that
    var flat = List[UInt8]()
    for i in range(18):
        var px: List[UInt8] = [128, 64, 0, UInt8(132 if i == 17 else 129)]
        flat.extend(px^)
    var im = read_hdr(file("-Y 2 +X 9", flat))
    s.check(im.width == 9 and im.height == 2 and im.rgb[0] == 1.0 and im.rgb[1] == 0.5 and im.rgb[2] == 0.0 and im.rgb[51] == 8.0, "plain pixels")
    var old: List[UInt8] = [128, 64, 0, 129, 1, 1, 1, 8, 128, 64, 0, 129, 1, 1, 1, 7, 128, 64, 0, 132]
    s.check(read_hdr(file("-Y 2 +X 9", old)).rgb == im.rgb, "the old run lengths")
    # one pixel, 88 more, then 2 * 256 more: a second run in a row counts in steps of 256
    var long: List[UInt8] = [128, 64, 0, 129, 1, 1, 1, 88, 1, 1, 1, 2, 7, 7, 7, 129]
    var ok = False
    try:
        var l = read_hdr(file("-Y 1 +X 602", long))
        ok = l.rgb[600 * 3] == l.rgb[0] and l.rgb[601 * 3] != l.rgb[0]
    except e:
        print(e)
    s.check(ok, "an old run longer than 255 pixels")
    var new: List[UInt8] = [
        2, 2, 0, 9, 137, 128, 137, 64, 137, 0, 137, 129, 2, 2, 0, 9, 137, 128, 137, 64, 137, 0, 136, 129, 1, 132,
    ]
    s.check(read_hdr(file("-Y 2 +X 9", new)).rgb == im.rgb, "the new ones, runs and single bytes")
    s.check(read_hdr(file("-Y 2 +X 9", flat, "EXPOSURE=2.0\nEXPOSURE= 4\n")).rgb[0] == 0.125, "two exposures are divided out")
    s.check(read_hdr(file("+Y 2 -X 9", flat)).rgb[0] == 8.0, "bottom-up and right-to-left: the last pixel is the first")
    var bad = 0
    var tries = 0
    for size in ["-Y 0 +X 9", "-Y 2 +X 0", "-Y -2 +X 9", "-Y 99999 +X 9", "-Y 2 +X x", "-Y 2", "+X 9 -Y 2", "-Y 16384 +X 16384", ""]:
        tries += 1
        bad += 1 if refused(file(String(size), flat)) else 0
    for n in range(len(new)):  # cut anywhere
        tries += 1
        bad += 1 if refused(file("-Y 2 +X 9", List[UInt8](Span(new)[0:n]))) else 0
    for b in [
        text(""), text("#?"), text("#?RADIANCE"), text("BM not a picture at all"), file("-Y 2 +X 9", flat, "EXPOSURE=0\n"), file("-Y 2 +X 9", flat, "EXPOSURE=nan\n"),
        text("#?RADIANCE\nFORMAT=32-bit_rle_xyze\n\n-Y 2 +X 9\n"),
        file("-Y 1 +X 9", [UInt8(1), 1, 1, 9, 0, 0, 0, 0]), file("-Y 1 +X 9", [UInt8(2), 2, 0, 9, 255, 1, 1, 1, 1]), file("-Y 1 +X 9", [UInt8(2), 2, 0, 8, 136, 1, 1, 1, 1]),
        file("-Y 1 +X 9", [UInt8(2), 2, 0, 9, 0, 1, 1, 1, 1]),
    ]:
        tries += 1
        bad += 1 if refused(b) else 0
    s.eqi(bad, tries, "damaged files, every one refused")


def test_texel(mut s: Suite) raises:
    var worst = Float32(0)
    for i in range(400):
        var v = Float32(2.0 ** (Float64(i) / 13.0 - 14.5))
        if v > 65408.0:
            break
        worst = max(worst, abs(rgb9e5_value(rgb9e5(Vec3(v, v * 0.7, 0, 0)))[0] - v) / v)
    s.check(worst <= 0.002, "a brightness survives RGB9E5 to 1 part in 512: " + String(worst))
    s.check(rgb9e5_value(rgb9e5(Vec3(1e9, 0, 0, 0)))[0] == 65408.0, "brighter than the format: its largest")
    s.check(rgb9e5(Vec3(-1, Float32(0) / Float32(0), 0, 0)) & 0x7FFFFFF == 0, "negative and NaN: black")


def flat_picture(w: Int, c: Vec3) -> HdrImage:
    var px = List[Float32](capacity=w * w // 2 * 3)
    for _ in range(w * w // 2):
        for k in range(3):
            px.append(c[k])
    return HdrImage(w, w // 2, px^)


def texel(e: EnvMap, m: Int, f: Int, x: Int, y: Int) -> Vec3:
    var n = e.size >> m
    var o = ((f * n + y) * n + x) * 4
    ref l = e.levels[m]
    return rgb9e5_value(UInt32(l[o]) | UInt32(l[o + 1]) << 8 | UInt32(l[o + 2]) << 16 | UInt32(l[o + 3]) << 24)


def room() -> HdrImage:
    """A picture with something everywhere: a blue sky, a brown ground, a lamp of 400 at one side and a dark door."""
    var w = 256
    var px = List[Float32]()
    for y in range(w // 2):
        for x in range(w):
            var c = Vec3(0.3, 0.5, 0.9, 0) if y < 64 else Vec3(0.3, 0.2, 0.1, 0)
            if abs(x - 200) < 4 and abs(y - 40) < 4:
                c = Vec3(400, 300, 200, 0)
            if abs(x - 60) < 12 and abs(y - 64) < 20:
                c = Vec3(0, 0, 0, 0)
            for k in range(3):
                px.append(c[k])
    return HdrImage(w, w // 2, px^)


def along(im: HdrImage, x: Int, y: Int) -> Vec3:
    var th = (Float64(y) + 0.5) / Float64(im.height) * pi
    var ph = ((Float64(x) + 0.5) / Float64(im.width) - 0.5) * 2.0 * pi  # 0 at the middle column, -z, growing toward +x
    return Vec3(Float32(sin(th) * sin(ph)), Float32(cos(th)), Float32(-sin(th) * cos(ph)), 0)


def reference(im: HdrImage, n: Vec3, rough: Float64) -> Vec3:
    """The split sum's first half over every pixel of the picture: D(h) (n.l) light over D(h) (n.l), with v = n; the
    density of l is D (n.h) / (4 v.h) = D / 4."""
    var a2 = rough ** 4.0
    var sum = Vec3(0)
    var w = 0.0
    for y in range(im.height):
        var dw = sin((Float64(y) + 0.5) / Float64(im.height) * pi)
        for x in range(im.width):
            var l = along(im, x, y)
            var nl = Float64(n[0] * l[0] + n[1] * l[1] + n[2] * l[2])
            if nl <= 0.0:
                continue
            var nh2 = (1.0 + nl) * 0.5
            var d = nh2 * (a2 - 1.0) + 1.0
            var k = a2 / (d * d) * nl * dw
            var o = (y * im.width + x) * 3
            sum += Vec3(im.rgb[o], im.rgb[o + 1], im.rgb[o + 2], 0) * Float32(k)
            w += k
    return sum / Float32(w)


def unit(d: Vec3) -> Vec3:
    return d / sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])


def test_cube(mut s: Suite) raises:
    var same = True
    for f in range(6):
        var ax = face_axes(f)
        var d = cube_dir(f, 0.25, -0.5)
        for k in range(3):
            same = same and abs(d[k] - Float32(ax[0][k] + ax[1][k] * 0.25 - ax[2][k] * 0.5)) < 1e-6
    s.check(same, "the faces lie as the probe's (app/env_probe.mojo)")

    var c = Vec3(0.25, 2.0, 700.0, 0)
    var e = env_map(flat_picture(64, c), 64)
    var worst = Float32(0)
    for m in range(len(e.levels)):
        var n = 64 >> m
        for f in range(6):
            for i in range(n * n):
                var t = texel(e, m, f, i % n, i // n)
                worst = max(worst, abs(t[2] - 700.0) / 700.0)
    s.check(worst < 0.002, "one colour everywhere stays that colour at every level: " + String(worst))
    var lit = sh_lit(e.env.sh, Vec3(0, 1, 0, 0))
    s.check(near(Float32(lit[1]), 2.0, 0.001) and near(Float32(lit[2]), 700.0, 0.001), "and is its ambient light")

    # one bright pixel: the cube is brightest along its direction, on every face
    var found = 0
    for f in range(6):
        var im = flat_picture(256, Vec3(0))
        var want = unit(cube_dir(f, 0.3, 0.4))
        var best = Float32(-2)
        var at = 0
        for i in range(im.width * im.height):
            var d = along(im, i % im.width, i // im.width)
            var dot = d[0] * want[0] + d[1] * want[1] + d[2] * want[2]
            if dot > best:
                best = dot
                at = i
        im.rgb[3 * at] = 1000.0
        var one = env_map(im, 64)
        var top = Float32(0)
        var dir = Vec3(0)
        for g in range(6):
            for i in range(64 * 64):
                var t = texel(one, 0, g, i % 64, i // 64)[0]
                if t > top:
                    top = t
                    dir = unit(cube_dir(g, 2 * (Float32(i % 64) + 0.5) / 64 - 1, 1 - 2 * (Float32(i // 64) + 0.5) / 64))
        found += 1 if dir[0] * want[0] + dir[1] * want[1] + dir[2] * want[2] > 0.9992 else 0
    s.eqi(found, 6, "a bright pixel lands where it was, within 2.3 degrees, on each face")


def test_light(mut s: Suite) raises:
    var im = room()
    var t0 = perf_counter_ns()
    var e = env_map(im, 128)
    print("a 128 cube of 256 x 128:", Float64(perf_counter_ns() - t0) / 1e6, "ms")
    # the picture as equirect_environment wants it: column 0 toward +x turning toward +z
    var px = List[Float32]()
    for y in range(im.height):
        for x in range(im.width):
            var o = (y * im.width + (x + im.width * 3 // 4) % im.width) * 3
            for k in range(3):
                px.append(im.rgb[o + k])
    var direct = equirect_environment(px, im.width, im.height)
    var worst = Float32(0)
    for f in range(6):
        var n = unit(cube_dir(f, 0.2, 0.3))
        var a = sh_lit(e.env.sh, n)
        var b = sh_lit(direct.sh, n)
        for k in range(3):
            worst = max(worst, abs(Float32(a[k] - b[k])) / max(Float32(b[k]), 0.05))
    s.check(worst < 0.01, "the ambient light against the picture integrated directly: " + String(worst * 100) + " % at most")
    var n = env_levels(128)
    for m in range(1, n):
        var rough = Float64(m) / Float64(n - 1)
        var side = 128 >> m
        var off = 0.0
        var all = 0.0
        for i in range(24):
            var f = i % 6
            var x = (i * 7 + 1) % side
            var y = (i * 5 + 2) % side
            var d = unit(cube_dir(f, 2 * (Float32(x) + 0.5) / Float32(side) - 1, 1 - 2 * (Float32(y) + 0.5) / Float32(side)))
            var want = reference(im, d, rough)
            var got = texel(e, m, f, x, y)
            off += Float64(abs(got[1] - want[1]))
            all += Float64(want[1])
        print("roughness", rough, off / all * 100.0, "% off")
        s.check(off / all < 0.05, "roughness " + String(rough) + ": " + String(off / all * 100.0) + " % from the full integral")
    var cut = env_map(im, 64, 0.0, 1.0)
    var top = Float32(0)
    for i in range(6 * 64 * 64):
        top = max(top, texel(cut, 0, i // 4096, i % 64, (i // 64) % 64)[0])
    s.check(top <= 1.0, "a limit of 1 cuts the lamp")


def test_file(mut s: Suite) raises:
    var e = env_map(room(), 64)
    var b = e.bytes()
    var back = parse_lenv(b)
    s.check(back.size == 64 and back.levels == e.levels and back.env.sh == e.env.sh and back.env.ground == e.env.ground, "the file reads back: " + String(len(b)) + " bytes")
    var bad = 0
    var cases = List[List[UInt8]]()
    for n in [0, 3, 159, 160, len(b) - 1]:
        cases.append(List[UInt8](Span(b)[0:n]))
    var more = b.copy()
    more.append(0)
    cases.append(more^)
    for at in [0, 4, 8, 11, 12, 19]:  # magic, version, size, size near 2^32, levels, a harmonic made NaN
        var d = b.copy()
        d[at] = 255
        if at == 19:
            d[18] = 255
        cases.append(d^)
    for c in cases:
        try:
            _ = parse_lenv(c)
        except:
            bad += 1
    s.eqi(bad, len(cases), "damaged files are refused")
    var wrong = 0
    for k in range(6):
        try:
            if k == 0:
                _ = env_map(HdrImage(64, 64, List[Float32](length=64 * 64 * 3, fill=1)), 64)
            elif k == 1:
                _ = env_map(room(), 33)
            elif k == 2:
                _ = env_map(room(), 32)
            elif k == 3:
                _ = env_map(room(), 2048)
            elif k == 4:
                _ = env_map(room(), 64, 0.0, 0.0)
            else:
                _ = env_map(room(), 64, Float64(0) / Float64(0))
        except:
            wrong += 1
    s.eqi(wrong, 6, "not a panorama, a wrong size, limit or turn")


def main() raises:
    var s = Suite("env_map")
    test_hdr(s)
    test_texel(s)
    test_cube(s)
    test_light(s)
    test_file(s)
    s.finish()
