# tier: integration
# An environment photo on a real device (#313; app/render_res.mojo set_env_map): lavapipe in CI. The photo is a sphere of six
# colours, brighter than white, one round each axis, so every number expected here comes from the photo and not from the renderer.
#   - the sky behind a MAT_SKY item is the photo along the view, through the tone curve, in six directions and off to the side
#   - a mirror ball shows what is behind the camera, a rougher one the level prefiltered for its roughness, a white matte one
#     the ambient light
#   - without the linear workflow the sky is the photo cut at white
#   - the photo is dropped by set_environment, reset_environment and a new photo of another size, and leaves nothing behind
#   - a `Look`: set once, uploaded once, kept by a restart, sent again to a new renderer, refused when damaged
from std.math import cos, pi, sin, sqrt
from harness.runner import Suite
from wgpu import Instance, WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.device import Device
from wgpu.texture import Texture
from app.lights import sh_lit, sky_environment
from app.look_apply import LookApplied, look_fits
from app.render3d import DefaultPasses, SceneRendererOf
from game.camera_view import View
from game.draw_item import DrawItem, MAT_COLOR, MAT_PBR, MAT_SKY
from game.env_map import EnvMap, env_map, rgb9e5_value
from game.hdr_image import HdrImage
from game.look import Atmosphere, Look
from geometry.vec import Real, Vec3, dot, normalize
from hud import Hud
from procedural.camera_math import CameraPose, look_rotation

comptime W = 160
comptime H = 90
comptime R = SceneRendererOf[DefaultPasses]
comptime EXPOSURE: Float32 = 0.35


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def light_along(d: Vec3) -> Vec3:
    """The photo: a lobe of its own colour round each axis over a dim ground."""
    var out = v3(0.05, 0.05, 0.05)
    var cols: List[Vec3] = [v3(6, 0.5, 0.2), v3(0.2, 3, 3), v3(1, 2, 9), v3(0.9, 0.5, 0.1), v3(0.1, 4, 0.3), v3(2, 0.2, 2)]
    for a in range(3):
        var x = d[a]
        var c = cols[2 * a if x > 0 else 2 * a + 1]
        out += c * (x * x * x * x)
    return out


def photo() raises -> EnvMap:
    var w = 256
    var px = List[Float32](capacity=w * w // 2 * 3)
    for y in range(w // 2):
        var th = (Float64(y) + 0.5) / Float64(w // 2) * pi
        for x in range(w):
            var ph = ((Float64(x) + 0.5) / Float64(w) - 0.5) * 2.0 * pi
            var c = light_along(v3(sin(th) * sin(ph), cos(th), -sin(th) * cos(ph)))
            for k in range(3):
                px.append(Float32(c[k]))
    return env_map(HdrImage(w, w // 2, px^), 64)


def shown(c: Vec3, exposure: Float32 = EXPOSURE) -> Vec3:
    """The tone curve of app/textures.mojo atmo_out, 0 .. 255."""
    var out = v3(0, 0, 0)
    for k in range(3):
        var x = Float64(c[k]) * Float64(exposure)
        var t = min(max((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0), 1.0)
        out[k] = Real(t ** (1.0 / 2.2) * 255.0)
    return out


def off(a: Vec3, b: Vec3) -> Float64:
    return max(max(abs(Float64(a[0] - b[0])), abs(Float64(a[1] - b[1]))), abs(Float64(a[2] - b[2])))


def differ(a: List[UInt8], b: List[UInt8]) -> Int:
    var n = 0
    for i in range(len(a)):
        n += 1 if a[i] != b[i] else 0
    return n


struct Rig(Movable):
    var device: Device
    var cap: FrameCapture
    var target: Texture
    var hud: Hud

    def __init__(out self) raises:
        self.device = Instance().request_adapter().request_device()
        self.cap = FrameCapture(self.device, W, H)
        self.target = self.device.create_texture(
            W, H, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="env_map_test",
        )
        self.hud = Hud(self.device, WGPUTextureFormat.RGBA8Unorm)

    def make(self) raises -> R:
        return R(self.device, WGPUTextureFormat.RGBA8Unorm, look_at(v3(0, 0, -1)), UInt32(2))

    def frame(mut self, mut r: R, to: Vec3, ball: Optional[DrawItem] = None) raises -> List[UInt8]:
        """From the origin along `to`: the sky, and `ball` in the middle."""
        r.begin(look_at(to))
        r.push(DrawItem(1, v3(0, 0, 0), 0.0, 0.0, 0.0, 1.0, v3(80, 80, 80), v3(1, 1, 1), 1, material=MAT_SKY, layer=0))
        if ball:
            r.push(ball.value().copy())
        r.draw(self.device, self.target.handle().raw, W, H, self.hud)
        var req = self.cap.capture(self.device, self.target.handle().raw)
        req.wait()
        var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
        var pitch = Int(padded_row_pitch(W))
        var out = List[UInt8](capacity=W * H * 4)
        for y in range(H):
            for x in range(W * 4):
                out.append(px.unsafe_offset(y * pitch + x)[])
        self.cap.unmap()
        return out^


def up_of(to: Vec3) -> Vec3:
    return v3(0, 0, 1) if abs(to[1]) > 0.9 else v3(0, 1, 0)


def look_at(to: Vec3) -> View:
    return View(CameraPose(v3(0, 0, 0), look_rotation(to, up_of(to)), 1.0, 1.78, 0.1, 200.0), W / H)


def middle(px: List[UInt8]) -> Vec3:
    """The mean of the four pixels round the picture's centre, whose directions average to the view's own."""
    return (pixel(px) + pixel(px, W // 2 - 1) + pixel(px, W // 2, H // 2 - 1) + pixel(px, W // 2 - 1, H // 2 - 1)) * Real(0.25)


def pixel(px: List[UInt8], x: Int = W // 2, y: Int = H // 2) -> Vec3:
    var o = (y * W + x) * 4
    return v3(Float64(Int(px[o])), Float64(Int(px[o + 1])), Float64(Int(px[o + 2])))


def ball(to: Vec3, rough: Float32, metal: Float32) -> DrawItem:
    return DrawItem(0, to * Real(4.0), 0.0, 0.0, 0.0, 1.0, v3(2, 2, 2), v3(1, 1, 1), 1, material=MAT_PBR, roughness=rough, metallic=metal)


def prefiltered(e: EnvMap, face: Int, level: Int) -> Vec3:
    """The four middle texels of a face's level."""
    var n = e.size >> level
    var out = v3(0, 0, 0)
    for k in range(4):
        var o = ((face * n + n // 2 - k // 2) * n + n // 2 - k % 2) * 4
        ref l = e.levels[level]
        out += rgb9e5_value(UInt32(l[o]) | UInt32(l[o + 1]) << 8 | UInt32(l[o + 2]) << 16 | UInt32(l[o + 3]) << 24) * 0.25
    return out


def test_picture(mut s: Suite, mut rig: Rig) raises:
    var e = photo()
    var r = rig.make()
    r.set_atmosphere(rig.device, v3(0.2, 0.3, 0.6), v3(0.7, 0.6, 0.5), 0.0, EXPOSURE, False, True, 0.5)
    r.set_sun(rig.device, v3(0, 1, 0), v3(1, 1, 1), 0.0)
    var bytes = r.res.texture_bytes()
    r.set_env_map(rig.device, e)
    s.eqi(r.res.texture_bytes() - bytes, 129024, "a cube of 64 with three levels: 4 bytes a texel")
    var dirs: List[Vec3] = [v3(1, 0, 0), v3(-1, 0, 0), v3(0, 1, 0), v3(0, -1, 0), v3(0, 0, 1), v3(0, 0, -1)]
    var sky = 0.0
    var side = 0.0
    var mirror = 0.0
    var rough = 0.0
    var matte = 0.0
    for f in range(6):
        var to = dirs[f]
        var px = rig.frame(r, to)
        sky = max(sky, off(middle(px), shown(light_along(to))))
        # off to the side: the direction through a pixel, from the view itself
        for at in [Tuple(20, 10), Tuple(140, 70), Tuple(100, 80)]:
            var d = through(look_at(to), at[0], at[1])
            side = max(side, off(pixel(px, at[0], at[1]), shown(light_along(d))))
        mirror = max(mirror, off(middle(rig.frame(r, to, ball(to, 0.0, 1.0))), shown(light_along(-to))))
        var back = f ^ 1
        # 0.5 is level 1 of 0 .. 2; the weight is env_brdf's for f0 = 1 seen straight on
        rough = max(rough, off(middle(rig.frame(r, to, ball(to, 0.5, 1.0))), shown(prefiltered(e, back, 1) * Real(brdf(1.0, 0.5)))))
        var want = prefiltered(e, back, 2) * Real(1.0 + brdf(0.04, 1.0))
        matte = max(matte, off(middle(rig.frame(r, to, ball(to, 1.0, 0.0))), shown(want)))
    print("levels of 255 off at most: sky", sky, "off centre", side, "mirror", mirror, "rough 0.5", rough, "matte", matte)
    s.check(sky < 2.5 and side < 4.0, "the sky is the photo, in six directions and beside them")
    s.check(mirror < 3.0, "a mirror ball shows what is behind the camera")
    s.check(rough < 4.0, "a rough one the level of its roughness")
    s.check(matte < 4.0, "a white matte one the ambient light")

    r.set_atmosphere(rig.device, v3(0.2, 0.3, 0.6), v3(0.7, 0.6, 0.5), 0.0, 1.0, False, False, 0.5)
    var c = light_along(v3(0, -1, 0))
    var cut = v3(0, 0, 0)
    for k in range(3):
        cut[k] = Real(min(Float64(c[k]), 1.0) ** (1.0 / 2.2) * 255.0)
    s.check(off(pixel(rig.frame(r, v3(0, -1, 0))), cut) < 2.5, "without the linear workflow: the photo cut at white")


def through(v: View, x: Int, y: Int) -> Vec3:
    """The world direction of a pixel's centre."""
    return v.unproject(Real(x) + 0.5, Real(y) + 0.5, W, H).dir


def brdf(f0: Float64, rough: Float64) -> Float64:
    """env_brdf (app/wgsl.mojo) seen straight on."""
    var rx = 1.0 - rough
    var ry = 0.0425 - 0.0275 * rough
    var rz = 1.04 - 0.572 * rough
    var rw = -0.04 + 0.022 * rough
    var a = min(rx * rx, 2.0 ** -9.28) * rx + ry
    return f0 * (-1.04 * a + rz) + 1.04 * a + rw


def sunny() -> HdrImage:
    """A blue sky, a dark ground and a sun four pixels wide that gives most of the light: what nine harmonics cannot hold."""
    var px = List[Float32](capacity=128 * 64 * 3)
    for y in range(64):
        for x in range(128):
            var sun = abs(x - 40) < 2 and abs(y - 16) < 2
            var c = v3(900, 800, 600) if sun else (v3(0.25, 0.45, 0.9) if y < 32 else v3(0.12, 0.1, 0.08))
            for k in range(3):
                px.append(Float32(c[k]))
    return HdrImage(128, 64, px^)


def integral(im: HdrImage, n: Vec3, v: Vec3, rough: Float64) -> Vec3:
    """What a surface sends toward v, summed over every pixel of the photo: rough 0, a white matte one; else a white metal,
    GGX with Smith's shadowing (Heitz 2014) and no Fresnel."""
    var a2 = rough ** 4.0
    var out = v3(0, 0, 0)
    var nv = Float64(dot(n, v))
    for y in range(im.height):
        var th = (Float64(y) + 0.5) / Float64(im.height) * pi
        var dw = sin(th) * pi / Float64(im.height) * 2.0 * pi / Float64(im.width)
        for x in range(im.width):
            var ph = ((Float64(x) + 0.5) / Float64(im.width) - 0.5) * 2.0 * pi
            var l = v3(sin(th) * sin(ph), cos(th), -sin(th) * cos(ph))
            var nl = Float64(dot(n, l))
            if nl <= 0.0:
                continue
            var k = nl / pi
            if rough > 0.0:
                var nh = Float64(dot(n, normalize(l + v)))
                var d = nh * nh * (a2 - 1.0) + 1.0
                var g = 2.0 * nl * nv / (nl * sqrt(a2 + (1.0 - a2) * nv * nv) + nv * sqrt(a2 + (1.0 - a2) * nl * nl))
                k = a2 / (pi * d * d) * g / (4.0 * nv)
            var o = (y * im.width + x) * 3
            out += v3(Float64(im.rgb[o]), Float64(im.rgb[o + 1]), Float64(im.rgb[o + 2])) * Real(k * dw)
    return out


def test_sun(mut s: Suite, mut rig: Rig) raises:
    var im = sunny()
    var r = rig.make()
    r.set_atmosphere(rig.device, v3(0.2, 0.3, 0.6), v3(0.7, 0.6, 0.5), 0.0, 0.25, False, True, 0.5)
    r.set_sun(rig.device, v3(0, 1, 0), v3(1, 1, 1), 0.0)
    var e = env_map(im, 64)
    r.set_env_map(rig.device, e)
    var to = v3(0, 0, -1)
    var matte = rig.frame(r, to, DrawItem(0, to * Real(4.0), 0.0, 0.0, 0.0, 1.0, v3(2, 2, 2), v3(1, 1, 1), 1, material=MAT_COLOR))
    var pbr = rig.frame(r, to, ball(to, 1.0, 0.0))
    save(matte, "build/env_matte.ppm")
    var worst = 0.0
    var nine = 0.0
    for y in range(24, 68, 3):
        for x in [70, 80, 90]:
            var hit = normal_at(look_at(to), to * Real(4.0), x, y)
            if hit[3] < 0.3:
                continue
            var want = integral(im, v3(Float64(hit[0]), Float64(hit[1]), Float64(hit[2])), hit, 0.0)
            worst = max(worst, off(pixel(matte, x, y), shown(want, 0.25)))
            nine = max(nine, off(shown(sh_lit(e.env.sh, v3(Float64(hit[0]), Float64(hit[1]), Float64(hit[2]))), 0.25), shown(want, 0.25)))
            worst = max(worst, off(pixel(pbr, x, y), shown(want * Real(1.0 + brdf(0.04, 1.0)), 0.25)) - 6.0)  # its thin reflection is an approximation
    s.check(worst < 13.0, "matte balls under a small sun, lit and turned away: " + String(worst) + " of 255 from the integral over the photo (nine harmonics: " + String(nine) + ")")
    print("matte", worst, "with harmonics", nine)
    for rough in [0.5, 0.75, 1.0]:
        var metal = rig.frame(r, to, ball(to, Float32(rough), 1.0))
        var sum = 0.0
        var top = 0.0
        var n = 0
        for y in range(20, 72, 3):
            for x in range(56, 106, 6):
                var hit = normal_at(look_at(to), to * Real(4.0), x, y)
                if hit[3] < 0.2:
                    continue
                var v = -look_at(to).unproject(Real(x) + 0.5, Real(y) + 0.5, W, H).dir
                var gap = off(pixel(metal, x, y), shown(integral(im, v3(Float64(hit[0]), Float64(hit[1]), Float64(hit[2])), v, rough), 0.25))
                sum += gap
                top = max(top, gap)
                n += 1
        print("metal of roughness", rough, "of 255 from the integral: mean", sum / Float64(n), "worst", top, "points", n)
        s.check(sum / Float64(n) < 17.0, "metal of roughness " + String(rough) + ", to its rim")


def normal_at(v: View, centre: Vec3, x: Int, y: Int) -> Vec3:
    """The normal of the ball of radius 1 under a pixel, and in the fourth place its cosine toward the eye (0: no ball there)."""
    var ray = v.unproject(Real(x) + 0.5, Real(y) + 0.5, W, H)
    var b = dot(centre, ray.dir)
    var h = b * b - dot(centre, centre) + 1.0
    if h <= 0:
        return Vec3(0)
    var n = ray.dir * (b - sqrt(h)) - centre
    n[3] = -dot(n, ray.dir)
    return n


def save(px: List[UInt8], path: String) raises:
    var out = List[UInt8](capacity=W * H * 3)
    for i in range(0, len(px), 4):
        for c in range(3):
            out.append(px[i + c])
    with open(path, "w") as f:
        f.write("P6 " + String(W) + " " + String(H) + " 255\n")
        f.write_bytes(out)


def test_dropped(mut s: Suite, mut rig: Rig) raises:
    var sky = sky_environment(v3(0.3, 0.5, 0.9), v3(0.7, 0.7, 0.7), v3(0.2, 0.15, 0.1))
    var to = v3(0, 0, -1)
    var shiny = ball(to, 0.2, 1.0)
    var never = rig.make()
    never.set_environment(rig.device, sky)
    var want = rig.frame(never, to, shiny.copy())
    var bytes = never.res.texture_bytes()
    var r = rig.make()
    r.set_env_map(rig.device, photo())
    var first = rig.frame(r, to, shiny.copy())
    s.check(differ(first, want) > 10000, "the photo is another picture than the colours")
    var smooth = env_map(HdrImage(64, 32, List[Float32](length=64 * 32 * 3, fill=0.5)), 128)
    r.set_env_map(rig.device, smooth)
    var grey = rig.frame(r, to)
    s.check(off(pixel(grey), pixel(grey, 3, 3)) < 1.5 and r.res.env_map_size == 128, "a second photo of another size replaces it")
    r.set_environment(rig.device, sky)
    s.eqi(differ(rig.frame(r, to, shiny.copy()), want), 0, "set_environment drops it: the bytes of a renderer that never had one")
    s.eqi(r.res.texture_bytes(), bytes, "and its memory")
    r.set_env_map(rig.device, photo())
    s.eqi(differ(rig.frame(r, to, shiny.copy()), first), 0, "the first photo again: the first bytes")
    r.res.reset_environment(rig.device)
    var bare = rig.make()
    s.eqi(differ(rig.frame(r, to, shiny.copy()), rig.frame(bare, to, shiny.copy())), 0, "reset_environment: as a new renderer")


def test_look(mut s: Suite, mut rig: Rig) raises:
    var to = v3(0, 0, -1)
    var shiny = ball(to, 0.2, 1.0)
    var look = Look()
    look.set_atmosphere(Atmosphere(v3(0.2, 0.3, 0.6), v3(0.7, 0.6, 0.5), 0.0, EXPOSURE))
    look.set_env_map(photo())
    var r = rig.make()
    var on = LookApplied()
    on.apply(r, rig.device, look)
    var first = rig.frame(r, to, shiny.copy())
    s.check(off(pixel(first, 5, 5), shown(light_along(through(look_at(to), 5, 5)))) < 4.0, "one call of a game: the photo is its sky")
    var sent = on.uploads
    on.apply(r, rig.device, look)
    s.eqi(on.uploads, sent, "sent once")
    var bad = 0
    for k in range(4):
        var e = photo()
        if k == 0:
            _ = e.levels.pop()
        elif k == 1:
            _ = e.levels[1].pop()
        elif k == 2:
            e.env.sh[3] = Float32(0) / Float32(0)
        else:
            e.size = 256
        try:
            look.set_env_map(e^)
        except:
            bad += 1
    s.eqi(bad, 4, "a damaged one is refused")
    look.restart()
    look.fresh = False
    look.set_atmosphere(Atmosphere(v3(0.2, 0.3, 0.6), v3(0.7, 0.6, 0.5), 0.0, EXPOSURE))
    s.check(look_fits(r, look, on), "a restart keeps it")
    on.apply(r, rig.device, look)
    s.eqi(differ(rig.frame(r, to, shiny.copy()), first), 0, "and the picture")
    var r2 = rig.make()
    var on2 = LookApplied()
    on2.apply(r2, rig.device, look)
    s.eqi(differ(rig.frame(r2, to, shiny.copy()), first), 0, "a new renderer gets it again")
    look.set_environment(sky_environment(v3(0.3, 0.5, 0.9), v3(0.7, 0.7, 0.7), v3(0.2, 0.15, 0.1)))
    on.apply(r, rig.device, look)
    s.check(not look.env_map and r.res.env_map_size == 0, "colours instead: the photo is gone from the look and the renderer")
    look.restart()
    s.check(not look.environment and not look_fits(r, look, on), "colours do not survive a restart: build the renderer again")


def main() raises:
    var s = Suite("env_map_native")
    var rig = Rig()
    test_picture(s, rig)
    test_sun(s, rig)
    test_dropped(s, rig)
    test_look(s, rig)
    s.finish()
