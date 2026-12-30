# tier: integration
# 3D line segments (#314) on native wgpu (lavapipe in CI), 320 x 180, read back. The CPU side is tests/lines.mojo.
#   - widths of 1, 2 and 8 px at 2 m and at 200 m, horizontal, vertical and at 45 degrees, single-sample and 4 x MSAA
#   - tested / ghost / on_top behind, in front of and lying in a cube's face
#   - ends behind the camera, on the eye, past the far plane; a point; a frame with no line is the frame without the pass
#   - the 2D scene's camera, orthographic views, post stages with a fixed scene size, more segments than the first buffer
#   - the frame time per number of segments (lavapipe: a CPU rasteriser, not GPU times)
from std.sys import argv
from std.time import perf_counter_ns
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.device import Device
from game.camera_view import View
from game.draw_item import DrawItem
from game.lines import LineDepth, LineList, Rgba, flat_view
from game.scene2d import Scene2D
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from hud import Hud
from ui.draw import DrawList
from app.render3d import SceneRendererOf, DefaultPasses, CLEAR
from app.debug_lights import draw_lights
from app.lights import PointLight, sun_shadow_vp
from app.mesh_pass import RenderCaps
from app.render_pass import Then
from app.shadow_pass import ShadowPass
from app.post_fx import Fxaa

comptime W = 320
comptime H = 180
comptime RED = Rgba(1.0, 0.0, 0.0, 1.0)


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def camera(ortho: Bool = False) -> View:
    """On the origin, looking along -z, 90 degrees high: at z = -d the picture is 2 d high."""
    var pose = CameraPose(v3(0, 0, 0), Quat.identity(), Real(1.5707963267948966), Real(W) / Real(H), 0.1, 1000.0)
    if ortho:
        return View.orthographic(pose, 2.0, Real(W) / Real(H))
    return View(pose, Real(W) / Real(H))


struct Rig(Movable):
    var device: Device
    var cap: FrameCapture
    var target: Texture
    var hud: Hud

    def __init__(out self) raises:
        self.device = Instance().request_adapter().request_device()
        self.cap = FrameCapture(self.device, W, H)
        self.target = self.device.create_texture(
            W, H, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="lines_test",
        )
        self.hud = Hud(self.device, WGPUTextureFormat.RGBA8Unorm)

    def shot(mut self, list: LineList, view: View, cube: Bool = False, samples: Int = 1, var flat: Optional[View] = None) raises -> List[UInt8]:
        var caps = RenderCaps.default()
        caps.samples = samples
        var r = SceneRendererOf[DefaultPasses](self.device, WGPUTextureFormat.RGBA8Unorm, view, 2, caps)
        r.begin(view)
        if cube:  # its near face is the square |x|, |y| <= 1 at z = -4
            r.push(DrawItem(0, v3(0, 0, -5), 0.0, 0.0, 0.0, 1.0, v3(1, 1, 1), v3(0.2, 0.2, 0.8)))
        r.set_lines(self.device, list, flat^)
        r.draw(self.device, self.target.handle().raw, W, H, self.hud)
        return self.read()

    def read(mut self) raises -> List[UInt8]:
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


def share(shot: List[UInt8], bare: List[UInt8], x: Int, y: Int) -> Float64:
    """How much of a red line covers the pixel, 0 .. 1, from the green channel (the line has none)."""
    var o = (y * W + x) * 4 + 1
    return 1.0 - Float64(shot[o]) / Float64(bare[o])


def across(shot: List[UInt8], bare: List[UInt8], at: Int, vertical_line: Bool) -> Float64:
    """The line's width: the covered pixels of the row (or column) `at`."""
    var n = 0.0
    if vertical_line:
        for x in range(W):
            n += share(shot, bare, x, at)
    else:
        for y in range(H):
            n += share(shot, bare, at, y)
    return n


def equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    return a == b


def red(shot: List[UInt8], bare: List[UInt8], x: Int, y: Int) -> Bool:
    return share(shot, bare, x, y) > 0.95


def test_depth(mut s: Suite, mut rig: Rig) raises:
    """A horizontal line through the middle of the picture; the cube's face covers x 137 .. 182 (|x| <= 1 at 4 m)."""
    var bare = rig.shot(LineList(), camera(), True)
    for samples in [1, 4]:
        for mode in [LineDepth.tested, LineDepth.ghost, LineDepth.on_top]:
            var name = ", samples " + String(samples) + ", mode " + String(mode.code())
            var l = LineList()
            l.line(v3(-6, 0, -8), v3(6, 0, -8), RED, 6.0, mode)  # behind the cube
            var got = rig.shot(l, camera(), True, samples)
            var inside = share(got, bare, W // 2, H // 2)
            var want = 0.0 if mode == .tested else (0.25 if mode == .ghost else 1.0)
            s.check(red(got, bare, 110, H // 2) and abs(inside - want) < 0.02, "behind a cube: " + String(inside) + name)
            l.clear()
            l.line(v3(-6, 0, -3), v3(6, 0, -3), RED, 6.0, mode)
            got = rig.shot(l, camera(), True, samples)
            s.check(red(got, bare, W // 2, H // 2), "in front of it" + name)
            l.clear()
            l.line(v3(-0.9, 0.4, -4), v3(0.9, -0.4, -4), RED, 4.0, mode)
            got = rig.shot(l, camera(), True, samples)
            var whole = True
            for i in range(-8, 9):
                var p = v3(Float64(i) * 0.1, Float64(i) * -0.0444444, -4)
                var at = camera().screen(p, W, H)
                whole = whole and red(got, bare, Int(at[0]), Int(at[1]))
            s.check(whole, "lying in its face" + name)
        # the three modes in one list, half transparent, in the order that is not the buffer's
        var half = RED
        half[3] = 0.5
        var l = LineList()
        l.line(v3(-6, 0.6, -8), v3(6, 0.6, -8), half, 6.0, .on_top)
        l.line(v3(-6, 0, -3), v3(6, 0, -3), half, 6.0, .ghost)
        l.line(v3(-6, -0.6, -8), v3(6, -0.6, -8), half, 6.0, .tested)
        var got = rig.shot(l, camera(), True, samples)
        var top = Int(camera().screen(v3(0, 0.6, -8), W, H)[1])
        var low = Int(camera().screen(v3(0, -0.6, -8), W, H)[1])
        var shares = [share(got, bare, W // 2, top), share(got, bare, W // 2, H // 2), share(got, bare, W // 2, low), share(got, bare, 110, low)]
        s.check(abs(shares[0] - 0.5) < 0.02 and abs(shares[1] - 0.5) < 0.02 and shares[2] < 0.01 and abs(shares[3] - 0.5) < 0.02,
                "three modes in one list, each drawn once: " + String(shares[0]) + " " + String(shares[1]) + " " + String(shares[2]) + " " + String(shares[3]))


def test_floor(mut s: Suite, mut rig: Rig) raises:
    """Lines on a floor seen at a slant keep their width: the floor is the top of a cube of 200 m, 2 m below the eye."""
    def floor(l: LineList, mut rig: Rig) raises -> List[UInt8]:
        var r = SceneRendererOf[DefaultPasses](rig.device, WGPUTextureFormat.RGBA8Unorm, camera())
        r.begin(camera())
        r.push(DrawItem(0, v3(0, -102, 0), 0.0, 0.0, 0.0, 100.0, v3(1, 1, 1), v3(0.6, 0.6, 0.6)))
        r.set_lines(rig.device, l)
        r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
        return rig.read()

    var bare = floor(LineList(), rig)
    for at in [[5.0, 2.0], [10.0, 2.0], [5.0, 4.0]]:
        for mode in [LineDepth.tested, LineDepth.ghost]:
            var l = LineList()
            l.line(v3(-at[0], -2, -at[0]), v3(at[0], -2, -at[0]), RED, Float32(at[1]), mode)
            var got = across(floor(l, rig), bare, W // 2, False)
            s.check(abs(got - at[1]) < 0.3, String(at[1]) + " px on a floor at " + String(at[0]) + " m: " + String(got))


def test_edges(mut s: Suite, mut rig: Rig) raises:
    var bare = rig.shot(LineList(), camera())
    var l = LineList()
    l.line(v3(0.5, 0, 5), v3(0.5, 0, -5), RED, 4.0)  # from behind the camera to in front of it
    var got = rig.shot(l, camera())
    var y = H // 2
    s.check(red(got, bare, W - 2, y) and red(got, bare, 200, y) and share(got, bare, W // 2 + 2, y) < 0.05 and share(got, bare, 20, y) < 0.05,
            "a line from behind the camera leaves the picture on its own side")
    l.clear()
    l.line(v3(6, 2, 5), v3(-2, -1.2, -5), RED, 4.0)  # slanted: what is in front stays where it was
    got = rig.shot(l, camera())
    var there = True
    for i in range(11):
        var t = 0.8 + 0.02 * Float64(i)
        var at = camera().screen(v3(6 - 8 * t, 2 - 3.2 * t, 5 - 10 * t), W, H)
        there = there and red(got, bare, Int(at[0]), Int(at[1]))
    s.check(there, "a slanted line from behind the camera keeps its direction")
    l.clear()
    l.line(v3(0.5, 0, 5), v3(-0.5, 0.2, 3), RED, 4.0)
    l.line(v3(1, 1, 0.0), v3(-1, 1, 0.0), RED, 4.0)  # through the plane of the eye
    l.line(v3(0, 0, -2000), v3(500, 0, -3000), RED, 4.0)
    s.check(equal(rig.shot(l, camera()), bare), "behind the camera, beside the eye and past the far plane: not one byte")
    l.clear()
    l.line(v3(0, 0, 0), v3(0, 0, -5), RED, 4.0)  # out of the eye, straight ahead: a dot
    got = rig.shot(l, camera())
    s.check(red(got, bare, W // 2, y) and share(got, bare, W // 2 + 6, y) < 0.01, "along the view: a dot")
    l.clear()
    l.line(v3(0, 0, -5), v3(0, 0, -5), RED, 10.0)
    got = rig.shot(l, camera())
    var area = 0.0
    for q in range(H):
        for x in range(W):
            area += share(got, bare, x, q)
    s.check(abs(area - 78.54) < 3.0, "a point is a disc of its width: " + String(area) + " px")
    l.clear()
    l.line(v3(1e5, 1e5, -1), v3(-1e5, -1e5, -1), RED, 4.0)
    got = rig.shot(l, camera())
    s.check(red(got, bare, W // 2, y), "ends 280 km apart, 1 m away")
    l.clear()
    l.polyline([v3(-2, 0, -5), v3(0, 0, -5), v3(0, 2, -5)], RED, 12.0)
    got = rig.shot(l, camera())
    s.check(share(got, bare, W // 2 + 2, y + 2) > 0.9, "a corner is closed")
    # 5000 lines, more than the buffer starts with: the last one is there
    l.clear()
    for _ in range(4999):
        l.line(v3(3, 3, -5), v3(3.1, 3, -5), RED)
    l.line(v3(-6, 0, -8), v3(6, 0, -8), RED, 6.0)
    got = rig.shot(l, camera())
    s.check(red(got, bare, W // 2, y), "5000 segments")


def test_views(mut s: Suite, mut rig: Rig) raises:
    var view = camera(True)  # 4 m high
    var bare = rig.shot(LineList(), view, True)
    var l = LineList()
    l.line(v3(-1.5, 0.5, -4), v3(1.5, 0.5, -4), RED, 4.0)  # in the cube's face
    l.line(v3(-3, -0.5, -900), v3(3, -0.5, -900), RED, 4.0)
    var got = rig.shot(l, view, True)
    var a = view.screen(v3(0, 0.5, -4), W, H)
    var b = view.screen(v3(0, -0.5, -900), W, H)
    var c = view.screen(v3(-2, -0.5, -900), W, H)
    s.check(red(got, bare, Int(a[0]), Int(a[1])), "orthographic: in the cube's face")
    s.check(not red(got, bare, Int(b[0]), Int(b[1])) and red(got, bare, Int(c[0]), Int(c[1])), "and behind the cube")
    s.check(abs(across(got, bare, Int(c[0]), False) - 4.0) < 0.3, "4 px wide 900 m away")
    # the 2D scene's camera, over a 3D scene: the cube does not hide it
    var flat = Scene2D()
    flat.cam_x = 100.0
    flat.cam_y = 50.0
    flat.half_height = 9.0
    l.clear()
    l.flat = True
    l.line(v3(84, 50, 0), v3(116, 50, 0), RED, 4.0)
    got = rig.shot(l, camera(), True, flat=flat_view(flat, Real(W) / Real(H)))
    bare = rig.shot(LineList(), camera(), True)
    s.check(red(got, bare, W // 2, H // 2) and red(got, bare, 2, H // 2) and abs(across(got, bare, 20, False) - 4.0) < 0.3, "a 2D scene's line, in its units")


def test_stages(mut s: Suite, mut rig: Rig) raises:
    """One renderer over several frames: no pass until the first line, and the frame of before once they are gone."""
    var r = SceneRendererOf[DefaultPasses, Fxaa](rig.device, WGPUTextureFormat.RGBA8Unorm, camera())
    var l = LineList()

    r.begin(camera())
    r.set_lines(rig.device, l)
    r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
    var first = rig.read()
    var draws = r.counts.draws
    s.check(r.lines is None, "no line, no pass and no GPU resource")
    l.line(v3(-6, 0, -8), v3(6, 0, -8), RED, 6.0, LineDepth.ghost)
    r.set_lines(rig.device, l)
    r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
    var second = rig.read()
    s.check(red(second, first, W // 2, H // 2) and r.counts.draws == draws + 2, "through a post stage, counted as 2 draws")
    l.clear()
    r.set_lines(rig.device, l)
    r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
    s.check(equal(rig.read(), first) and r.counts.draws == draws, "gone again: the same bytes as before")


def test_lights(mut s: Suite, mut rig: Rig) raises:
    """`debug lights`: the volumes the renderer drew its shadows with."""
    var r = SceneRendererOf[Then[DefaultPasses, ShadowPass]](rig.device, WGPUTextureFormat.RGBA8Unorm, camera())
    var l = LineList()
    draw_lights(l, r.res)
    s.check(l.empty(), "no shadow, no volume")
    r.set_shadow(rig.device, sun_shadow_vp(v3(0.4, 1, 0.6), v3(0, 0, -5), 20.0, 60.0), True)
    r.set_sun_cascades(rig.device, 3)
    r.set_shadow_atlas(rig.device, 1024)
    r.set_lights(rig.device, [PointLight(v3(0, 2, -5), 8.0, v3(1, 1, 1), 1.0, True)])
    r.begin(camera())
    r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
    draw_lights(l, r.res)
    s.check(len(l.lines) == 12 * (3 + 6), "three cascades and a point light's six sides: " + String(len(l.lines)))
    var far = 0.0
    for i in range(36, len(l.lines)):
        far = max(far, abs(Float64(l.lines[i].b[0])))
    s.check(abs(far - 8.0) < 0.5, "the point light's volumes end at its range: " + String(far))


def test_cost(mut rig: Rig) raises:
    """Milliseconds per frame over the empty frame, upload and drawing, waited for."""
    var r = SceneRendererOf[DefaultPasses](rig.device, WGPUTextureFormat.RGBA8Unorm, camera())
    var base = 0.0
    for n in [0, 1000, 10000, 65536]:
        var l = LineList()
        for i in range(n):
            var x = Float64(i % 256) / 16.0 - 8.0
            var y = Float64(i // 256) / 16.0 - 8.0
            l.line(v3(x, y, -10), v3(x + 0.06, y + 0.03, -10), RED, 1.5)
        var best = 1e9
        var cpu = 1e9
        for _ in range(7):
            var t0 = perf_counter_ns()
            r.begin(camera())
            r.set_lines(rig.device, l)
            var t1 = perf_counter_ns()
            r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
            _ = rig.read()
            best = min(best, Float64(perf_counter_ns() - t0) / 1e6)
            cpu = min(cpu, Float64(t1 - t0) / 1e6)
        if n == 0:
            base = best
        print("cost:", n, "segments:", best - base, "ms over the empty frame, of it set_lines", cpu, "ms")


def main() raises:
    var s = Suite("lines_native")
    var rig = Rig()
    var none = LineList()
    var bare = rig.shot(none, camera())
    for samples in [1, 4]:
        for width in [1.0, 2.0, 8.0]:
            for d in [2.0, 200.0]:
                var row = LineList()
                row.line(v3(-d / 2, 0.013 * d, -d), v3(d / 2, 0.013 * d, -d), RED, Float32(width))
                var got = across(rig.shot(row, camera(), samples=samples), bare, W // 2, False)
                var col = LineList()
                col.line(v3(0.007 * d, -d / 2, -d), v3(0.007 * d, d / 2, -d), RED, Float32(width))
                var got2 = across(rig.shot(col, camera(), samples=samples), bare, H // 2, True)
                var slant = LineList()
                slant.line(v3(-d / 2, -d / 2, -d), v3(d / 2, d / 2, -d), RED, Float32(width))
                var got3 = across(rig.shot(slant, camera(), samples=samples), bare, H // 2, True) / 1.41421356
                print("width", width, "at", d, "m, samples", samples, ":", got, got2, got3)
                s.check(abs(got - width) < 0.3 and abs(got2 - width) < 0.3 and abs(got3 - width) < 0.3, "width " + String(width) + " at " + String(d))
    test_depth(s, rig)
    test_floor(s, rig)
    test_edges(s, rig)
    test_views(s, rig)
    test_stages(s, rig)
    test_lights(s, rig)
    test_cost(rig)
    s.finish()
