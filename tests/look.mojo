# tier: unit
"""What a game may put into a `Look` (#321, game/look.mojo), without a GPU: what the setters refuse, that a refused setting
leaves the old one, which lights are left out, and what lasts from frame to frame."""
from harness.runner import Suite
from app.assets import parse_ltexture
from app.lights import AreaLight, DirLight, Environment, PointLight, SpotLight, uniform_environment
from app.photometry import Exposure, LightUnit
from game.look import Atmosphere, ContactShadow, Look
from geometry.vec import Real, Vec3

comptime NAN: Float32 = Float32(0.0) / Float32(0.0)
comptime INF: Float32 = Float32(1.0) / Float32(0.0)


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def levels(n: Int = 9) -> List[List[UInt8]]:
    var out = List[List[UInt8]]()
    for k in range(n):
        out.append(List[UInt8](length=4 * (256 >> k) * (256 >> k), fill=UInt8(k)))
    return out^


def lamp(x: Float64) -> PointLight:
    return PointLight(v3(x, 1, 0), 5.0, v3(1, 1, 1), 1.0)


def test_lights(mut s: Suite) raises:
    var l = Look()
    l.check_lights()
    s.check(len(l.points) == 0 and l.dropped == 0, "no light, none dropped")
    for i in range(20):
        l.points.append(lamp(Float64(i)))
    l.points[3].range = 0.0
    l.points[5].pos = v3(1, 1, 1) * Real(INF)
    l.points[7].intensity = NAN
    l.points[8].intensity = -1.0
    l.points[9].kelvin = 100.0
    l.points[10].ies = 0
    l.points[11].units = LightUnit.lux
    l.check_lights()
    s.eqi(len(l.points), 13, "seven bad ones out of twenty are left out")
    s.eqi(l.dropped, 7, "and counted")
    s.check(Float64(l.points[3].pos[0]) == 4.0 and Float64(l.points[12].pos[0]) == 19.0, "the others keep their order")
    l.begin_frame()
    s.check(len(l.points) == 0 and l.dropped == 0, "a new frame starts with no light")
    for i in range(1000):
        l.points.append(lamp(Float64(i)))
        l.spots.append(SpotLight(v3(0, 1, 0), v3(0, -1, 0), 5.0, 0.1, 0.5, v3(1, 1, 1), 1.0))
        l.dirs.append(DirLight(v3(0, 1, 0), v3(1, 1, 1), 1.0))
        l.areas.append(AreaLight(v3(0, 1, 0), v3(1, 0, 0), v3(0, 0, 1), v3(1, 1, 1), 1.0))
    l.check_lights()
    s.check(len(l.points) == 16 and len(l.spots) == 8 and len(l.dirs) == 4 and len(l.areas) == 4, "1000 of each: 16, 8, 4, 4 stay")
    s.eqi(l.dropped, 4000 - 32, "the rest is counted")
    s.check(Float64(l.points[15].pos[0]) == 15.0, "the first ones")
    l.begin_frame()
    l.spots.append(SpotLight(v3(0, 1, 0), v3(0, 0, 0), 5.0, 0.1, 0.5, v3(1, 1, 1), 1.0))
    l.spots.append(SpotLight(v3(0, 1, 0), v3(0, -1, 0), 5.0, 0.5, 0.5, v3(1, 1, 1), 1.0))
    l.spots.append(SpotLight(v3(0, 1, 0), v3(0, -1, 0), 5.0, 0.1, 1.5, v3(1, 1, 1), 1.0))
    l.spots.append(SpotLight(v3(0, 1, 0), v3(0, -1, 0), 5.0, 0.1, 0.5, v3(1, 1, 1), 1.0, cookie=2))
    l.dirs.append(DirLight(v3(0, 1, 0), v3(1, 1, 1), 1.0, half_extent=NAN))
    l.areas.append(AreaLight(v3(0, 1, 0), v3(0, 0, 0), v3(0, 0, 1), v3(1, 1, 1), 1.0))
    l.areas.append(AreaLight(v3(0, 1, 0), v3(1, 0, 0), v3(0, 0, 1), v3(1, 1, 1), 1.0, shadow_range=0.05))
    l.areas.append(AreaLight(v3(0, 1, 0), v3(1, 0, 0), v3(0, 0, 1), v3(1, 1, 1), 1.0, units=LightUnit.candela))
    l.check_lights()
    s.eqi(l.dropped, 8, "no direction, an empty or too wide cone, a cookie nobody set, NaN box, flat panel, no reach, wrong unit")
    l.set_cookie(2, List[UInt8](length=262144, fill=255))
    l.begin_frame()
    l.spots.append(SpotLight(v3(0, 1, 0), v3(0, -1, 0), 5.0, 0.1, 0.5, v3(1, 1, 1), 1.0, cookie=2))
    l.check_lights()
    s.eqi(len(l.spots), 1, "the cookie once it is set")


def bad_setting(mut l: Look, k: Int) -> Bool:
    try:
        if k == 0:
            l.set_texture(0, levels())
        elif k == 1:
            l.set_texture(64, levels())
        elif k == 2:
            l.set_texture(2, levels(8))
        elif k == 3:
            var lv = levels()
            _ = lv[8].pop()
            l.set_texture(2, lv^)
        elif k == 4:
            l.set_lut(16, List[UInt8](length=16 * 16 * 16 * 4 - 1, fill=0))
        elif k == 5:
            l.set_lut(1, List[UInt8](length=4, fill=0))
        elif k == 6:
            l.set_lut(65, List[UInt8](length=65 * 65 * 65 * 4, fill=0))
        elif k == 7:
            l.set_sun(DirLight(v3(0, 0, 0), v3(1, 1, 1), 1.0))
        elif k == 8:
            l.set_sun(DirLight(v3(0, 1, 0), v3(1, 1, 1), NAN))
        elif k == 9:
            l.set_sun(DirLight(v3(0, 1, 0), v3(1, 1, 1), 1.0, cookie=1))
        elif k == 10:
            l.set_atmosphere(Atmosphere(v3(0, 0, 0), v3(0, 0, 0), -0.1))
        elif k == 11:
            l.set_atmosphere(Atmosphere(v3(0, 0, 0), v3(0, 0, 0), 0.1, 0.0))
        elif k == 12:
            l.set_environment(Environment(List[Float32](length=26, fill=0), v3(0, 0, 0), v3(0, 0, 0), v3(0, 0, 0)))
        elif k == 13:
            l.set_environment(Environment(List[Float32](length=27, fill=NAN), v3(0, 0, 0), v3(0, 0, 0), v3(0, 0, 0)))
        elif k == 14:
            l.shadow_box(v3(0, 0, 0), 0.0, 10.0)
        elif k == 15:
            l.shadow_cascades(5)
        elif k == 16:
            l.shadow_cascades(resolution=1000)
        elif k == 17:
            l.set_shadow_atlas(3000)
        elif k == 18:
            l.set_samples(2)
        elif k == 19:
            l.set_contact_shadow(ContactShadow(steps=65))
        elif k == 20:
            l.set_cookie(8, List[UInt8](length=262144, fill=0))
        elif k == 21:
            l.set_cookie(0, List[UInt8](length=262143, fill=0))
        elif k == 22:
            l.set_exposure(Exposure(0.0, 0.01, 100.0))
        return False
    except:
        return True


def test_settings(mut s: Suite) raises:
    var l = Look()
    s.eqi(l.texture_layers(), 2, "two texture layers of the renderer's own")
    l.set_texture(5, levels())
    l.set_texture(5, levels())
    s.check(l.texture_layers() == 6 and len(l.textures) == 1 and l.textures[0].rev == 2, "layer 5 set twice: six layers, one entry, the later revision")

    var small = parse_ltexture(open("assets/starter/grid_orange.ltexture", "r").read_bytes())
    var first = small[0].copy()
    l.set_texture(4, small^)
    var kept = l.textures[1].levels.copy()
    var same = len(kept) == 9 and len(kept[0]) == 256 * 256 * 4 and len(kept[1]) == len(first)
    for y in range(256):
        for x in range(256):
            for c in range(4):
                same = same and kept[0][(y * 256 + x) * 4 + c] == first[((y // 2) * 128 + x // 2) * 4 + c]
    s.check(same, "the starter pack's 128 x 128 grid: its texels twice each way as the first level, its own chain under it")
    l.set_texture(3, [[UInt8(9), UInt8(8), UInt8(7), UInt8(255)]])
    s.check(len(l.textures[2].levels[0]) == 256 * 256 * 4 and l.textures[2].levels[0][262140] == 9, "one texel fills a layer")

    var rev = l.rev
    for k in range(23):
        s.check(bad_setting(l, k), "bad setting " + String(k) + " is refused")
    s.eqi(l.rev, rev, "none of them left a trace")
    s.check(not l.sun and not l.atmosphere and not l.environment and l.lut_size == 0 and l.samples == 1 and not l.contact, "every setting is as it was")
    l.set_sun(DirLight(v3(0, 1, 0), v3(1, 1, 1), 2.0))
    l.set_environment(uniform_environment(v3(0.2, 0.2, 0.2)))
    l.shadow_box(v3(0, 0, 0), 10.0, 20.0)
    l.shadow_cascades(4)
    s.check(l.shadow.cascades and not l.shadow.box, "cascades take the box's place")
    l.shadow_box(v3(0, 0, 0), 10.0, 20.0)
    s.check(l.shadow.box and not l.shadow.cascades, "and the box theirs")
    l.particles_dt = 0.5
    l.post.bloom_intensity = 2.0
    l.begin_frame()
    s.check(l.sun and l.environment and l.shadow.box and l.post.bloom_intensity == 2.0 and l.particles_dt == 0.0, "settings last over a frame, the particles' step does not")


def bad_file(b: List[UInt8]) -> Bool:
    try:
        _ = parse_ltexture(b)
        return False
    except:
        return True


def test_files(mut s: Suite) raises:
    var good = open("assets/starter/grid_orange.ltexture", "r").read_bytes()
    s.check(not bad_file(good), "the starter pack's texture reads")
    var refused = 0
    for at in [0, 8, 9, 10, 11, 12, 15, 16, 19]:  # magic, width, height, levels: 0 and 255 in each
        for v in [0, 255]:
            var b = good.copy()
            b[at] = UInt8(v)
            if b[at] != good[at] and bad_file(b):
                refused += 1
            elif b[at] == good[at]:
                refused += 1
    s.eqi(refused, 18, "a damaged header is refused, sizes near 2^32 too")
    var cut = 0
    for n in [0, 4, 19, 20, 21, 1000, len(good) - 1]:
        var b = good.copy()
        b.resize(n, 0)
        cut += 1 if bad_file(b) else 0
    s.eqi(cut, 7, "a file cut short is refused, wherever")


def test_restart(mut s: Suite) raises:
    var l = Look()
    s.check(l.fresh, "an empty Look says so")
    l.fresh = False
    l.set_texture(2, levels())
    l.set_sun(DirLight(v3(0, 1, 0), v3(1, 1, 1), 2.0))
    l.set_atmosphere(Atmosphere(v3(0, 0, 1), v3(1, 1, 1)))
    l.post.bloom_intensity = 3.0
    l.post_user = SIMD[DType.float32, 4](1, 2, 3, 4)
    l.points.append(lamp(0))
    var rev = l.rev
    l.restart()
    s.check(l.fresh and not l.sun and not l.atmosphere and not l.post_user and len(l.points) == 0 and l.post.bloom_intensity != 3.0, "a restart: nothing the game set is left")
    s.check(len(l.textures) == 1 and l.rev == rev, "but its textures, and the revisions go on")
    l.set_sun(DirLight(v3(0, 1, 0), v3(1, 1, 1), 2.0))
    s.check(l.sun_rev > rev, "the next sun is new to a renderer")
    rev = l.rev
    l = Look()  # what a game may do inside `look`
    l.set_sun(DirLight(v3(1, 0, 0), v3(1, 1, 1), 2.0))
    l.set_texture(1, levels())
    l.after(rev)
    s.check(l.sun_rev > rev and l.textures[0].rev > rev and l.rev == rev + 2, "a new Look put in its place counts on from the old one")


def main() raises:
    var s = Suite("look")
    test_lights(s)
    test_settings(s)
    test_files(s)
    test_restart(s)
    s.finish()
