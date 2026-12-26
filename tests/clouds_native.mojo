# tier: integration
# The cloud layer (app/clouds.mojo, issue #141 "clouds as a separate step"), on native wgpu (lavapipe), 320 x 180:
#   off        coverage 0, density 0, and a layer whose top is not above its base: the frame without the effect, pixel
#              for pixel.
#   cpu        the shader against cloud_pixel (the same march on the CPU in Float32) at 1 pixel in 25 of the frame, for
#              five cameras: below the layer looking up, inside it looking level (rays with d.y = 0 on the middle row),
#              inside it looking up, above it looking down, and far below with a long horizon.
#   coverage   0.2, 0.5, 0.8: the share of sky pixels the clouds change grows with it, as does the CPU's share of
#              covered points in the layer.
#   occlusion  a wall 30 m away in front of the clouds: its pixels are the frame without the effect, pixel for pixel.
#   wind       the frame at time 10 s with wind (100, 0) m/s against the frame at time 0 with the eye moved 1000 m
#              along x: the same within 1 level (the shapes move with the wind, the camera's view of them does not).
#   sun        the clouds looked at toward the sun and away from it: brighter toward it (the forward lobe).
#   cost       frame time at 1920 x 1080 with and without the effect (printed; lavapipe is a CPU rasteriser).
# `clouds_native --dump DIR` writes DIR/cloud_*.rgba (320 x 180; scripts/tier3_shots.py makes PNGs of them).
from std.math import sqrt
from std.sys import argv
from std.time import perf_counter_ns
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage, WGPUTextureHandle
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.device import Device
from wgpu.texture import Texture
from game.draw_item import DrawItem, MAT_COLOR
from game.camera_view import View
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from hud import Hud
from ui.draw import DrawList
from app.render3d import SceneRendererOf, DefaultPasses
from app.render_pass import RenderPass, AuxTarget
from app.post import PostEffect, NoPost
from app.gpu_mesh import cam_floats
from app.clouds import Clouds, CloudParams, cloud_pixel, coverage_share

comptime W: UInt32 = 320
comptime H: UInt32 = 180
comptime FAR = 200.0  # the camera's far plane (m); the clouds are past it, read where the depth is 1 (the sky)


def _v(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def view_at(eye: Vec3, fwd: Vec3, w: UInt32, h: UInt32) -> View:
    var aspect = Real(Float32(w) / Float32(h))
    return View(CameraPose(eye, look_rotation(fwd, _v(0, 1, 0)), 0.9, aspect, 0.1, FAR), aspect)


def read(device: Device, mut cap: FrameCapture, tex: WGPUTextureHandle, w: UInt32, h: UInt32) raises -> List[UInt8]:
    var req = cap.capture(device, tex)
    req.wait()
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(w))
    var out = List[UInt8]()
    for y in range(Int(h)):
        for x in range(Int(w) * 4):
            out.append(p.unsafe_offset(y * pitch + x)[])
    cap.unmap()
    return out^


struct Rig(Movable):
    var w: UInt32
    var h: UInt32
    var target: Texture
    var cap: FrameCapture
    var hud: Hud

    def __init__(out self, device: Device, format: UInt32, w: UInt32, h: UInt32) raises:
        self.w = w
        self.h = h
        self.target = device.create_texture(w, h, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="cloud_target")
        self.cap = FrameCapture(device, w, h)
        self.hud = Hud(device, format)
        var dl = DrawList()
        self.hud.set(dl, Float32(w), Float32(h))

    def __init__(out self, *, deinit move: Self):
        self.w = move.w
        self.h = move.h
        self.target = move.target^
        self.cap = move.cap^
        self.hud = move.hud^

    def shoot[F: PostEffect](mut self, device: Device, mut r: SceneRendererOf[DefaultPasses, F], v: View, wall: Bool = False) raises -> List[UInt8]:
        r.begin(v)
        if wall:
            r.push(DrawItem(0, _v(0.0, 100.0, -30.0), 0.0, 0.0, 0.0, 1.0, _v(20.0, 40.0, 1.0), _v(0.3, 0.2, 0.1), r.cube, -1, MAT_COLOR))
        r.draw(device, self.target.handle().raw, self.w, self.h, self.hud)
        return read(device, self.cap, self.target.handle().raw, self.w, self.h)


def diff(a: List[UInt8], b: List[UInt8]) -> Int:
    var n = 0
    for i in range(0, len(a), 4):
        if a[i] != b[i] or a[i + 1] != b[i + 1] or a[i + 2] != b[i + 2]:
            n += 1
    return n


def lum(p: List[UInt8], i: Int) -> Float64:
    return (Float64(Int(p[i])) + Float64(Int(p[i + 1])) + Float64(Int(p[i + 2]))) / 3.0


def dump(dir: String, name: String, p: List[UInt8]) raises:
    if dir.byte_length() == 0:
        return
    with open(dir + "/" + name + ".rgba", "w") as f:
        f.write_bytes(Span(p))


def set_params(mut r: SceneRendererOf[DefaultPasses, Clouds], c: CloudParams):
    r.cloud_coverage = c.coverage
    r.cloud_base = c.base
    r.cloud_top = c.top
    r.cloud_density = c.density
    r.cloud_scale = c.scale
    r.cloud_wind = SIMD[DType.float32, 2](c.wind_x, c.wind_z)
    r.cloud_far = c.far
    r.post_time = c.time


def against_cpu(v: View, c: CloudParams, plain: List[UInt8], lit: List[UInt8]) -> Tuple[Int, Int, Int]:
    """Largest channel difference, the count over 2 levels and the count of sampled pixels, GPU against cloud_pixel."""
    var cam = cam_floats(v)
    var sun = SIMD[DType.float32, 4](0.4, 1.0, 0.6, 0.0)
    sun = sun / Float32(sqrt(Float64(0.16 + 1.0 + 0.36)))
    var sun_color = SIMD[DType.float32, 4](0.6, 0.6, 0.6, 0.0)
    var amb = SIMD[DType.float32, 4](0.4, 0.4, 0.4, 0.0)
    var worst = 0
    var over = 0
    var n = 0
    for y in range(2, Int(H), 5):
        for x in range(2, Int(W), 5):
            var i = (y * Int(W) + x) * 4
            var colour = SIMD[DType.float32, 4](Float32(Int(plain[i])) / 255.0, Float32(Int(plain[i + 1])) / 255.0, Float32(Int(plain[i + 2])) / 255.0, 0.0)
            var o = cloud_pixel(c, cam, (Float32(x) + 0.5) / Float32(W), (Float32(y) + 0.5) / Float32(H), x, y, -1.0, sun, sun_color, amb, colour)
            var d = 0
            for k in range(3):
                var want = Int(min(max(o[k], Float32(0.0)), Float32(1.0)) * 255.0 + 0.5)
                d = max(d, abs(want - Int(lit[i + k])))
            worst = max(worst, d)
            if d > 2:
                over += 1
            n += 1
    return (worst, over, n)


def main() raises:
    var s = Suite("clouds_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var dir = String("")
    var cost = False
    var args = argv()
    for i in range(len(args)):
        if args[i] == "--dump" and i + 1 < len(args):
            dir = String(args[i + 1])
        if args[i] == "--cost":
            cost = True
    var rig = Rig(device, format, W, H)
    var plain_r = SceneRendererOf[DefaultPasses](device, format, view_at(_v(0, 100, 0), _v(0, 0.3, -1), W, H))
    var r = SceneRendererOf[DefaultPasses, Clouds](device, format, view_at(_v(0, 100, 0), _v(0, 0.3, -1), W, H))
    var base = CloudParams(0.5, 1500.0, 3500.0, 0.004, 4000.0, 0.0, 0.0, 40000.0, 0.0)

    # ---- off
    var up_view = view_at(_v(0, 100, 0), _v(0, 0.3, -1), W, H)
    var plain = rig.shoot(device, plain_r, up_view)
    for k in range(3):
        var c = base.copy()
        if k == 0:
            c.coverage = 0.0
        elif k == 1:
            c.density = 0.0
        else:
            c.top = c.base
        set_params(r, c)
        s.eqi(diff(rig.shoot(device, r, up_view), plain), 0, "off case " + String(k) + " (coverage 0 / density 0 / top = base): the frame without the effect")

    # ---- against the CPU, five cameras
    var cams = List[Tuple[Vec3, Vec3, String]]()
    cams.append((_v(0, 100, 0), _v(0, 0.3, -1), String("below, looking up")))
    cams.append((_v(0, 2500, 0), _v(0, 0, -1), String("inside, level")))
    cams.append((_v(0, 2000, 0), _v(0.3, 0.6, -1), String("inside, looking up")))
    cams.append((_v(0, 5000, 0), _v(0, -0.5, -1), String("above, looking down")))
    cams.append((_v(0, 2, 0), _v(0, 0.05, -1), String("on the ground, the horizon")))
    for cm in cams:
        var v = view_at(cm[0], cm[1], W, H)
        set_params(r, base)
        var p0 = rig.shoot(device, plain_r, v)
        var lit = rig.shoot(device, r, v)
        var res = against_cpu(v, base, p0, lit)
        print("cpu,", cm[2], ": largest difference", res[0], "levels; over 2 levels", res[1], "of", res[2], "pixels; pixels the clouds change", diff(p0, lit), "of", Int(W * H))
        s.check(res[1] * 100 <= res[2], "the shader against cloud_pixel, " + cm[2] + ": at most 1 % of the sampled pixels over 2 levels")
        s.check(diff(p0, lit) > 0, "the clouds change the frame, " + cm[2])
        dump(dir, "cloud_" + cm[2].replace(" ", "_").replace(",", ""), lit)

    # ---- coverage
    var last = -1
    var last_share = -1.0
    for cov in [Float32(0.2), Float32(0.5), Float32(0.8)]:
        var c = base.copy()
        c.coverage = cov
        set_params(r, c)
        var changed = diff(rig.shoot(device, r, up_view), plain)
        var share = coverage_share(c, 2200.0, 64)
        print("coverage", cov, ": sky pixels changed", changed, "of", Int(W * H), "; CPU share of covered points at 2200 m", share)
        s.check(changed > last and share > last_share, "coverage " + String(cov) + ": more pixels and more covered points than the coverage below")
        last = changed
        last_share = share

    # ---- occlusion
    set_params(r, base)
    var wall_v = view_at(_v(0, 100, 0), _v(0, 0.3, -1), W, H)
    var with_wall = rig.shoot(device, r, wall_v, True)
    var wall_plain = rig.shoot(device, plain_r, wall_v, True)
    var wall_px = 0
    var wall_diff = 0
    for i in range(0, len(with_wall), 4):
        if wall_plain[i] != plain[i] or wall_plain[i + 1] != plain[i + 1] or wall_plain[i + 2] != plain[i + 2]:
            wall_px += 1  # the wall covers this pixel
            if with_wall[i] != wall_plain[i] or with_wall[i + 1] != wall_plain[i + 1] or with_wall[i + 2] != wall_plain[i + 2]:
                wall_diff += 1
    print("occlusion: wall pixels", wall_px, "; changed by the clouds", wall_diff)
    s.check(wall_px > 1000, "the wall covers over 1000 pixels")
    s.eqi(wall_diff, 0, "the wall in front of the clouds hides them: 0 of its pixels change")

    # ---- wind
    var cw = base.copy()
    cw.wind_x = 100.0
    cw.time = 10.0
    set_params(r, cw)
    var moved = rig.shoot(device, r, up_view)
    set_params(r, base)
    var shifted = rig.shoot(device, r, view_at(_v(1000, 100, 0), _v(0, 0.3, -1), W, H))
    var worst_w = 0
    for i in range(len(moved)):
        worst_w = max(worst_w, abs(Int(moved[i]) - Int(shifted[i])))
    var still = rig.shoot(device, r, up_view)
    print("wind: time 10 s at 100 m/s against the eye 1000 m along x: largest difference", worst_w, "; against no wind, pixels that differ", diff(moved, still))
    s.check(worst_w <= 1, "wind moves the shapes by wind * time: the same frame as the eye moved the other way, within 1 level")
    s.check(diff(moved, still) > 1000, "wind changes the frame")

    # ---- sun: looking toward it against away from it, the mean of the pixels the clouds change
    var cs = base.copy()
    cs.coverage = 0.7
    set_params(r, cs)
    r.set_sun(device, _v(0.0, 0.35, -1.0), _v(1.0, 1.0, 1.0), 1.0)
    plain_r.set_sun(device, _v(0.0, 0.35, -1.0), _v(1.0, 1.0, 1.0), 1.0)
    var means = List[Float64]()
    for fwd in [_v(0, 0.35, -1), _v(0, 0.35, 1)]:
        var v = view_at(_v(0, 100, 0), fwd, W, H)
        var a = rig.shoot(device, plain_r, v)
        var b = rig.shoot(device, r, v)
        var sum = 0.0
        var n = 0
        for i in range(0, len(a), 4):
            if a[i] != b[i] or a[i + 1] != b[i + 1] or a[i + 2] != b[i + 2]:
                sum += lum(b, i)
                n += 1
        means.append(sum / Float64(max(n, 1)))
        dump(dir, "cloud_sun_toward" if len(means) == 1 else "cloud_sun_away", b)
    print("sun: mean of the cloud pixels toward the sun", means[0], "; away from it", means[1])
    s.check(means[0] > means[1] + 10.0, "clouds toward the sun are brighter than away from it by over 10 levels")

    if cost:
        var big = Rig(device, format, 1920, 1080)
        var bv = view_at(_v(0, 100, 0), _v(0, 0.3, -1), 1920, 1080)
        set_params(r, base)
        var times = List[Float64]()
        for on in [False, True]:
            for _ in range(2):
                if on:
                    _ = big.shoot(device, r, bv)
                else:
                    _ = big.shoot(device, plain_r, bv)
            var t = perf_counter_ns()
            for _ in range(5):
                if on:
                    _ = big.shoot(device, r, bv)
                else:
                    _ = big.shoot(device, plain_r, bv)
            times.append(Float64(perf_counter_ns() - t) / 5.0 / 1e6)
        print("| frame at 1920 x 1080 (lavapipe, wall clock incl. read-back) | ms |")
        print("|---|---:|")
        print("| no clouds |", times[0], "|")
        print("| clouds, coverage 0.5, 48 + 6 x 48 samples a pixel |", times[1], "|")
        print("| added by the clouds |", times[1] - times[0], "|")
    s.finish()
