# tier: integration
# A game's `Look` on a real device (#321, game/look.mojo, app/look_apply.mojo): lavapipe in CI, 320 x 180, read back.
#   - a `Look` nobody wrote to: the bytes of a renderer that never saw one, and not one upload
#   - every item of the example game (app/shell_look) changes the picture; without it, something else is drawn
#   - what lasts is uploaded once, a new renderer gets all of it again and draws the same bytes
#   - what is taken back (lights, the sun, shadows, contact shadows) is gone from the picture
#   - texture layers and samples: the renderer says it no longer fits; the particles are back in the game's hands after a draw
#   - the milliseconds `apply` adds to a frame
from std.time import perf_counter_ns
from harness.runner import Suite
from wgpu import Instance, WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.device import Device
from wgpu.texture import Texture
from app.lights import DirLight, PointLight
from app.look_apply import LookApplied, look_caps, look_fits, step_particles
from app.render3d import DefaultPasses, SceneRendererOf
from app.shell_look.look_mode import ITEMS, LookMode, v3
from app.shell_look.shell_game import ShellPasses, ShellPost
from app.textures import box_levels
from game.camera_view import View
from game.env_map import EnvMap, parse_lenv
from game.intent import Intent
from game.look import ContactShadow, Look
from game.sound_out import SoundOut
from hud import Hud

comptime W = 320
comptime H = 180
comptime GAME_HASH: UInt64 = 10147181573180664063  # scripts/look_web.mjs compares the page with the same number
comptime R = SceneRendererOf[ShellPasses, ShellPost]


def wall() raises -> List[List[UInt8]]:
    """A painted wall: blue and sand squares."""
    var base = List[UInt8](capacity=262144)
    for y in range(256):
        for x in range(256):
            var on = (x // 32 + y // 32) % 2 == 0
            for c in [UInt8(190) if on else UInt8(50), UInt8(170) if on else UInt8(80), UInt8(130) if on else UInt8(120), UInt8(255)]:
                base.append(c)
    return box_levels(base)


def sky() raises -> EnvMap:
    return parse_lenv(open("tests/data/look_sky.lenv", "r").read_bytes())


struct Rig(Movable):
    var device: Device
    var cap: FrameCapture
    var target: Texture
    var hud: Hud

    def __init__(out self) raises:
        self.device = Instance().request_adapter().request_device()
        self.cap = FrameCapture(self.device, W, H)
        self.target = self.device.create_texture(
            W, H, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="look_test",
        )
        self.hud = Hud(self.device, WGPUTextureFormat.RGBA8Unorm)

    def make(self, look: Look, m: LookMode) raises -> R:
        return R(self.device, WGPUTextureFormat.RGBA8Unorm, View(m.camera(), W / H), UInt32(look.texture_layers()), look_caps(look))

    def frame(mut self, mut m: LookMode, mut look: Look, mut r: R, mut on: LookApplied) raises -> List[UInt8]:
        """What the host does with a game's frame (app/main.mojo `_draw_mode`)."""
        var view = View(m.camera(), W / H)
        step_particles(look, view)
        r.begin(view)
        on.apply(r, self.device, look)
        if look.post_user:
            r.post_user = look.post_user.value()
        for it in m.scene():
            r.push(it)
        r.passes.swap_particles(look.particles)
        r.draw(self.device, self.target.handle().raw, W, H, self.hud)
        r.passes.swap_particles(look.particles)
        return self.read()

    def read(mut self) raises -> List[UInt8]:
        """The target's pixels, RGBA."""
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

    def play(mut self, scene: String, frames: Int = 40) raises -> List[UInt8]:
        """The example game's picture after `frames` steps with `scene`'s items left out."""
        var m = LookMode.create()
        _ = m.reset(0, scene)
        m.wall = wall()
        m.sky = sky()
        var look = Look()
        for _ in range(frames):
            m.step(Intent.idle(), 1.0 / 60.0)
        look.begin_frame()
        m.look(look)
        look.check_lights()
        for _ in range(frames):  # the particles of those steps, one step each
            look.particles_dt = 1.0 / 60.0
            step_particles(look, View(m.camera(), W / H))
        var r = self.make(look, m)
        var on = LookApplied()
        return self.frame(m, look, r, on)


def save(px: List[UInt8], path: String) raises:
    var out = List[UInt8](capacity=W * H * 3)
    for i in range(0, len(px), 4):
        for c in range(3):
            out.append(px[i + c])
    with open(path, "w") as f:
        f.write("P6 " + String(W) + " " + String(H) + " 255\n")
        f.write_bytes(out)


def differ(a: List[UInt8], b: List[UInt8], by: Int = 2) -> Int:
    """Pixels with a channel more than `by` levels apart."""
    var n = 0
    for i in range(0, len(a), 4):
        for c in range(3):
            if abs(Int(a[i + c]) - Int(b[i + c])) > by:
                n += 1
                break
    return n


def test_items(mut s: Suite, mut rig: Rig) raises:
    var full = rig.play("all")
    save(full, "build/look_all.ppm")
    save(rig.play("none"), "build/look_none.ppm")
    s.eqi(differ(full, rig.play("all"), 0), 0, "the example twice: the same bytes")
    for part in ITEMS.split(","):
        var item = String(part)
        var n: Int
        if item == "cascades":  # the box, when it is there, is what the sun's shadow uses
            n = differ(rig.play("-box"), rig.play("-box,-cascades"))
        elif item == "environment":  # the photo, when it is there, is the environment
            n = differ(rig.play("-photo"), rig.play("-photo,-environment"))
        else:
            n = differ(full, rig.play("-" + item))
        s.check(n > 20, "without " + item + ": " + String(n) + " of 57600 pixels change")
    s.check(differ(full, rig.play("none")) > 30000, "without all of it: another picture")


def test_untouched(mut s: Suite, mut rig: Rig) raises:
    var m = LookMode.create()
    var look = Look()
    var on = LookApplied()
    var r = rig.make(look, m)
    var with_ = rig.frame(m, look, r, on)
    s.eqi(on.uploads, 0, "a look nobody wrote to uploads nothing")
    var plain = R(rig.device, WGPUTextureFormat.RGBA8Unorm, View(m.camera(), W / H))
    plain.begin(View(m.camera(), W / H))
    for it in m.scene():
        plain.push(it)
    plain.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
    var req = rig.cap.capture(rig.device, rig.target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var bad = 0
    for y in range(H):
        for x in range(W * 4):
            if px.unsafe_offset(y * pitch + x)[] != with_[y * W * 4 + x]:
                bad += 1
    rig.cap.unmap()
    s.eqi(bad, 0, "and draws the bytes of a renderer that never saw one")


def test_lasting(mut s: Suite, mut rig: Rig) raises:
    var m = LookMode.create()
    m.wall = wall()
    m.step(Intent.idle(), 1.0 / 60.0)
    var look = Look()
    look.begin_frame()
    m.look(look)
    look.check_lights()
    s.eqi(look.dropped, 5, "21 point lights: five are left out")
    var on = LookApplied()
    var r = rig.make(look, m)
    var first = rig.frame(m, look, r, on)
    var sent = on.uploads
    var again = rig.frame(m, look, r, on)
    s.eqi(on.uploads - sent, 4, "the second frame sends the four light lists only (the first: " + String(sent) + ")")
    s.eqi(differ(first, again, 0), 0, "and draws the same bytes")
    var r2 = rig.make(look, m)
    var on2 = LookApplied()
    s.eqi(differ(first, rig.frame(m, look, r2, on2), 0), 0, "a renderer built anew (a lost device) gets everything again")
    s.check(look.particles.live_total > 0 and r.passes.second.second.system.live_total == 0, "the particles are the game's again after the draw")

    # taken back
    look.begin_frame()
    var dark = rig.frame(m, look, r, on)
    s.check(differ(first, dark) > 5000 and len(r.res.points) == 0 and len(r.res.spots) == 0, "no lights this frame: none are left in the renderer")
    sent = on.uploads
    _ = rig.frame(m, look, r, on)
    s.eqi(on.uploads, sent, "and nothing more is sent")
    look.no_sun_shadow()
    look.set_contact_shadow(None)
    var lit = rig.frame(m, look, r, on)
    s.check(differ(dark, lit) > 200 and not r.res.shadow_on and not r.res.contact_on, "the shadows go: " + String(differ(dark, lit)) + " pixels")
    look.sun = None
    s.check(differ(lit, rig.frame(m, look, r, on)) > 5000 and not r.res.sun_set, "the sun goes: the renderer's own is back")
    look.shadow_cascades(4)
    _ = rig.frame(m, look, r, on)
    s.check(r.res.casc_count == 4 and r.res.shadow_on, "cascades after no shadow")
    look.shadow_box(v3(0, 0, 0), 10.0, 20.0)
    _ = rig.frame(m, look, r, on)
    s.check(r.res.casc_count == 0 and r.res.shadow_on, "a box after cascades")
    look.shadow_cascades(4)
    _ = rig.frame(m, look, r, on)
    s.check(r.res.casc_count == 4, "the same cascades after the box")

    # what the renderer was built for
    s.check(look_fits(r, look, on), "the renderer fits")
    look.set_texture(1, wall())
    s.check(look_fits(r, look, on), "a layer it has")
    look.set_texture(3, wall())
    s.check(not look_fits(r, look, on), "a layer more than it has: build it again")
    var r3 = rig.make(look, m)
    s.check(look_fits(r3, look, LookApplied()), "which then fits")
    look.set_samples(1)
    s.check(not look_fits(r3, look, LookApplied()), "another sample count: again")


def test_taken_back(mut s: Suite, mut rig: Rig) raises:
    """What a renderer cannot forget (a sky, a LUT, ..): it is built again, and the picture is that of a game that never set it."""
    var m = LookMode.create()
    m.wall = wall()
    _ = m.reset(0, "none")
    var bare = Look()
    bare.begin_frame()
    m.look(bare)
    var r0 = rig.make(bare, m)
    var on0 = LookApplied()
    var plain = rig.frame(m, bare, r0, on0)
    _ = m.reset(0, "all")
    var look = Look()
    look.set_texture(3, wall())
    look.begin_frame()
    m.look(look)
    look.check_lights()
    var r = rig.make(look, m)
    var on = LookApplied()
    _ = rig.frame(m, look, r, on)
    s.check(look_fits(r, look, on), "the renderer fits what it holds")
    for k in range(7):
        _ = m.reset(0, "all")
        var less = Look()
        less.set_texture(3, wall())
        m.wall = wall()
        m.look(less)
        if k == 0:
            less.atmosphere = None
        elif k == 1:
            less.environment = None
        elif k == 2:
            less.lut_size = 0
        elif k == 3:
            less.shadow_atlas = 0
        elif k == 4:
            _ = less.textures.pop()  # the highest layer stays: the renderer has room, but holds one more
        elif k == 5:
            less.cookies.clear()
        else:
            less.ies.clear()
        s.check(not look_fits(r, less, on), "taken back " + String(k) + ": build it again")
    look.restart()
    look.textures.clear()
    _ = m.reset(0, "none")
    look.begin_frame()
    m.look(look)
    s.check(not look_fits(r, look, on), "a restart into a bare scene: build it again")
    var r2 = rig.make(look, m)
    var on2 = LookApplied()
    s.eqi(differ(plain, rig.frame(m, look, r2, on2), 0), 0, "and nothing of the old scene is in its picture")


def test_bad_post(mut s: Suite, mut rig: Rig) raises:
    var m = LookMode.create()
    var look = Look()
    look.post.bloom_intensity = 0.5
    var r = rig.make(look, m)
    var on = LookApplied()
    var good = rig.frame(m, look, r, on)
    var nan = Float32(0.0) / Float32(0.0)
    look.post.bloom_intensity = nan
    look.post.bloom_threshold = Float32(1.0) / Float32(0.0)
    look.post.ssr_thickness = nan
    look.post.streak_tint = v3(0.1, Float64(nan), 0.3)
    s.eqi(differ(good, rig.frame(m, look, r, on), 0), 0, "post numbers that are not finite: the last good ones stay, the same bytes")


def test_no_shadow_pass(mut s: Suite, mut rig: Rig) raises:
    """A build without a ShadowPass that asks for shadows is drawn lit, not black."""
    comptime Q = SceneRendererOf[DefaultPasses, ShellPost]
    var m = LookMode.create()
    var out = List[List[UInt8]]()
    for k in range(2):
        var look = Look()
        look.set_sun(DirLight(v3(0.5, 0.6, 0.45), v3(1.0, 0.72, 0.5), 1.1, shadow=k == 1))
        look.points.append(PointLight(v3(0, 1.5, 0), 6.0, v3(1.0, 0.5, 0.2), 2.0, shadow=k == 1))
        if k == 1:
            look.shadow_box(v3(0, 0, -2), 14.0, 30.0)
            look.set_shadow_atlas(1024)
            look.set_contact_shadow(ContactShadow())
        var view = View(m.camera(), W / H)
        var r = Q(rig.device, WGPUTextureFormat.RGBA8Unorm, view, UInt32(look.texture_layers()), look_caps(look))
        var on = LookApplied()
        r.begin(view)
        on.apply(r, rig.device, look)
        for it in m.scene():
            r.push(it)
        r.draw(rig.device, rig.target.handle().raw, W, H, rig.hud)
        out.append(rig.read())
        s.check(on.told == (k == 1), "it is said once" if k == 1 else "nothing to say")
    s.eqi(differ(out[0], out[1], 0), 0, "shadows asked for without a ShadowPass: the bytes of no shadows")


def test_same_game(mut s: Suite) raises:
    """The game's hash after the 61 steps scripts/look_web.mjs takes in the page (wasm64) is the one it prints there."""
    var m = LookMode.create()
    _ = m.reset(0, "all")
    var look = Look()
    var out = SoundOut()
    for _ in range(61):
        m.step(Intent.idle(), 1.0 / 60.0)
        look.begin_frame()
        m.look(look)
        m.sound(out)
    s.check(m.hash() == GAME_HASH, "61 steps: hash " + String(m.hash()) + ", as in the page")


def test_post_defaults(mut s: Suite, mut rig: Rig) raises:
    """`PostLook()` is the renderer's own start: every number of the Frame uniform."""
    var m = LookMode.create()
    var look = Look()
    var r = rig.make(look, m)
    var view = View(m.camera(), W / H)
    var before = r._post_frame(view, W, H)
    var on = LookApplied()
    on.apply(r, rig.device, look)
    var after = r._post_frame(view, W, H)
    s.check(before == after and len(before) > 80, "the look's numbers start at the renderer's: " + String(len(before)) + " floats")
    s.check(r.lens_sensor == 0.024 and r.lens_max_coc == 24.0, "the lens too")
    look.post.time = 3.5
    look.post.ssr_thickness = 0.7
    look.post.cloud_far = 1234.0
    look.post.streak_tint = v3(0.1, 0.2, 0.3)
    on.apply(r, rig.device, look)
    var f = r._post_frame(view, W, H)
    var changed = 0
    for i in range(len(f)):
        if f[i] != after[i]:
            changed += 1
    s.eqi(changed, 6, "six floats set, six changed")


def cost_of_hooks() raises:
    """What the example's own hooks and the host's checks take a frame, without the renderer."""
    var m = LookMode.create()
    m.wall = wall()
    var look = Look()
    var out = SoundOut()
    var view = View(m.camera(), W / H)
    var spent = List[Int](length=4, fill=0)
    var n = 2000
    for i in range(n + 200):
        m.step(Intent.idle(), 1.0 / 60.0)
        var t0 = perf_counter_ns()
        look.begin_frame()
        m.look(look)
        look.fresh = False
        var t1 = perf_counter_ns()
        look.check_lights()
        var t2 = perf_counter_ns()
        step_particles(look, view)
        var t3 = perf_counter_ns()
        m.sound(out)
        var t4 = perf_counter_ns()
        if i >= 200:  # the particles have reached their number by then
            spent[0] += Int(t1 - t0)
            spent[1] += Int(t2 - t1)
            spent[2] += Int(t3 - t2)
            spent[3] += Int(t4 - t3)
    var line = String("hooks, CPU microseconds a frame:")
    for k in range(4):
        line += " " + String(["look", "check_lights", "particles", "sound"][k]) + " " + String(Float64(spent[k]) / 1000.0 / Float64(n))
    print(line, " live particles", look.particles.live_total)


def cost(mut rig: Rig) raises:
    var m = LookMode.create()
    m.wall = wall()
    var look = Look()
    look.begin_frame()
    m.look(look)
    look.check_lights()
    var r = rig.make(look, m)
    var on = LookApplied()
    _ = rig.frame(m, look, r, on)
    var idle = Look()
    var r2 = rig.make(idle, m)
    var on2 = LookApplied()
    _ = rig.frame(m, idle, r2, on2)
    var n = 500
    var t0 = perf_counter_ns()
    for _ in range(n):
        on2.apply(r2, rig.device, idle)
    var t1 = perf_counter_ns()
    for _ in range(n):
        on.apply(r, rig.device, look)
    var t2 = perf_counter_ns()
    print("apply, CPU microseconds a frame: nothing set", Float64(t1 - t0) / 1000.0 / Float64(n), " the example game", Float64(t2 - t1) / 1000.0 / Float64(n))


def main() raises:
    var s = Suite("look_native")
    var rig = Rig()
    test_untouched(s, rig)
    test_post_defaults(s, rig)
    test_items(s, rig)
    test_lasting(s, rig)
    test_taken_back(s, rig)
    test_bad_post(s, rig)
    test_no_shadow_pass(s, rig)
    test_same_game(s)
    cost(rig)
    cost_of_hooks()
    s.finish()
