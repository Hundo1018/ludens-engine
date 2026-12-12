# tier: integration
"""The shell's frame loop (game/loop.mojo `FrameLoop` on game/game_loop.mojo `GameLoop`, ludens-engine #126). Native
only: `pixi run -e wasm test-game`.

1. The demo moved onto the loop without changing a bit: its hashes after 600 frames at six display rates (and the run
   `scripts/game_same.py` compares) equal the ones recorded on main d3a110e before the move, through `step` and
   through `FrameLoop.advance`.
2. A key that goes down in a frame with no tick reaches the next tick, once.
3. Pausing the loop for N frames and resuming gives the same hash as not pausing; `step_once` runs one tick.
4. Interpolation: a body at constant speed, 60 Hz step, drawn at 60 / 120 / 144 / 165 / 240 Hz: no frame without
   motion and a worst step error below 1 %; a snap is drawn where it lands.
5. max_steps caps a long frame and counts the dropped time.
6. In the background (a hidden tab, #126): no tick and no step whatever the frame time (0, 1 h, NaN); the first frame
   back runs at most one tick even after 1 h away; a menu pause pushed before or during the background is still there
   after it; pausing or resuming twice is harmless; a hidden spell between frames leaves the hash as if it never
   happened; a game without ticks gets at most 1/60 s on its first step back."""
from game.demo_mode import DemoMode
from game.draw_item import DrawItem
from game.intent import Intent
from game.game_loop import IntentLatch, PAUSE_DIALOG, PAUSE_MENU
from game.loop import FrameLoop
from game.mode import GameMode
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from ui.draw import DrawList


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


struct Mover(GameMode):
    """A body moving at `speed` m/s along x, one tick at a time, on the loop's own clock; counts the jumps its ticks saw."""
    var x: Float64
    var speed: Float64
    var hz: Float64
    var jumps_seen: Int
    var jump_ticks: List[Int]
    var ticks: Int
    var snap: Bool

    def __init__(out self, hz: Float64 = 60.0):
        self.x = 0.0
        self.speed = 5.0
        self.hz = hz
        self.jumps_seen = 0
        self.jump_ticks = List[Int]()
        self.ticks = 0
        self.snap = False

    @staticmethod
    def create() raises -> Self:
        return Self()

    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        raise Error("Mover runs on FrameLoop only")

    def tick_dt(self) -> Float64:
        return 1.0 / self.hz

    def fixed_tick(mut self, intent: Intent) raises:
        if intent.jump:
            self.jumps_seen += 1
            self.jump_ticks.append(self.ticks)
        self.x += self.speed / self.hz
        self.ticks += 1

    def teleport(mut self, x: Float64):
        self.x = x
        self.snap = True

    def snapped(mut self) -> Bool:
        var s = self.snap
        self.snap = False
        return s

    def scene(mut self) raises -> List[DrawItem]:
        var out = List[DrawItem]()
        out.append(DrawItem(1, Vec3(Real(self.x), 0, 0, 0), 0.0, 0.0, 0.0, 1.0, Vec3(0.5, 0, 0, 0), Vec3(1, 1, 1, 0)))
        return out^

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(Real(self.x), 2, 5, 0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.78, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return UInt64(self.ticks)


struct Stepper(GameMode):
    """A game without ticks (`tick_dt` 0): `step` gets the frame time; records how many steps ran and the largest dt."""
    var steps: Int
    var max_dt: Float64
    var last_dt: Float64

    def __init__(out self):
        self.steps = 0
        self.max_dt = 0.0
        self.last_dt = 0.0

    @staticmethod
    def create() raises -> Self:
        return Self()

    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        self.steps += 1
        self.last_dt = frame_dt
        self.max_dt = max(self.max_dt, frame_dt)

    def tick_dt(self) -> Float64:
        return 0.0

    def scene(mut self) raises -> List[DrawItem]:
        return List[DrawItem]()

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(0, 2, 5, 0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.78, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return UInt64(self.steps)


def background(mut c: Check) raises:
    # hidden: frames of 0, 1/144, 1 h and NaN seconds run nothing and raise nothing; jump presses are not kept for later
    var m = Mover()
    var lp = FrameLoop()
    for _ in range(30):
        _ = lp.advance(m, Intent.idle(), 1.0 / 144.0)
    var t0 = m.ticks
    lp.background_pause()
    var ran = 0
    var frames = [0.0, 1.0 / 144.0, 3600.0, Float64.MAX, Float64(0.0) / Float64(0.0), -1.0]
    for i in range(1000):
        ran += lp.advance(m, Intent(0, 0, 0, 0, True, False, False), frames[i % len(frames)])
    c.ok(ran == 0 and m.ticks == t0 and m.jumps_seen == 0, "background: 1000 frames (0 s .. 1 h, NaN, -1 s): no tick, no raise, no jump kept")
    c.ok(lp.background_resume(), "background_resume reports it was in the background")
    var dropped = lp.debt_dropped()
    var first = lp.advance(m, Intent.idle(), 3600.0)  # a stale clock: the whole hour as one frame
    c.ok(first <= 1 and lp.debt_dropped() == dropped, "first frame back after 1 h: " + String(first) + " tick (<= 1), no debt dropped")
    var next = lp.advance(m, Intent.idle(), 1.0)  # later frames are not cut: a 1 s hitch still runs max_steps
    c.ok(next == 8, "the cut is one frame only: the next 1 s frame runs 8 ticks (" + String(next) + ")")
    c.ok(not lp.background_resume(), "a second resume does nothing")
    var fresh = FrameLoop()
    c.ok(not fresh.background_resume(), "resume without a pause does nothing")
    fresh.background_pause()
    fresh.background_pause()
    c.ok(fresh.background_resume() and not fresh.background, "paused twice, one resume runs again (a flag, not a stack)")

    # a menu pause pushed before, and one pushed while hidden, are both still there after the background
    var g = Mover()
    var lg = FrameLoop()
    lg.pause(PAUSE_MENU)
    lg.background_pause()
    lg.pause(PAUSE_DIALOG)
    _ = lg.background_resume()
    var held = 0
    for _ in range(10):
        held += lg.advance(g, Intent.idle(), 1.0 / 60.0)
    c.ok(held == 0 and lg.paused(), "menu and dialog pauses kept across the background: no ticks")
    _ = lg.resume()
    _ = lg.resume()
    c.ok(lg.advance(g, Intent.idle(), 1.0 / 60.0) == 1, "after popping both, ticks run")
    lg.background_pause()
    lg.step_once()
    c.ok(lg.advance(g, Intent.idle(), 1.0 / 60.0) == 0, "step_once does not run in the background")

    # a hidden spell between two frames leaves the hash as if it never happened (demo, own clock, 144 Hz frames)
    var a = DemoMode()
    var la = FrameLoop()
    for f in range(300):
        _ = la.advance(a, Intent(1, 0.5, 0, 0, f == 30 or f == 200, False, False), 1.0 / 144.0)
    var b = DemoMode()
    var lb = FrameLoop()
    for f in range(150):
        _ = lb.advance(b, Intent(1, 0.5, 0, 0, f == 30, False, False), 1.0 / 144.0)
    lb.background_pause()
    for _ in range(500):
        _ = lb.advance(b, Intent(-1, -1, 9, 9, True, True, True), 0.25)
    _ = lb.background_resume()
    for f in range(150, 300):
        _ = lb.advance(b, Intent(1, 0.5, 0, 0, f == 200, False, False), 1.0 / 144.0)
    c.ok(a.hash() == b.hash(), "500 hidden frames of 0.25 s between frames 150 and 151: same demo hash as none")
    var d = DemoMode()
    var ld = FrameLoop()
    for _ in range(30):
        _ = ld.advance(d, Intent.idle(), 1.0 / 144.0)
    ld.background_pause()
    _ = ld.advance(d, Intent.idle(), 10.0)
    var dt0 = d.tick
    _ = ld.background_resume()
    _ = ld.advance(d, Intent.idle(), 600.0)
    c.ok(d.tick - dt0 <= 1, "demo (own clock) first frame back after 600 s: " + String(d.tick - dt0) + " tick (<= 1)")

    # a game without ticks: no step while hidden, at most 1/60 s on the first step back, the frame time after that
    var st = Stepper()
    var ls = FrameLoop()
    _ = ls.advance(st, Intent.idle(), 0.05)
    ls.background_pause()
    for _ in range(100):
        _ = ls.advance(st, Intent.idle(), 0.1)
    c.ok(st.steps == 1, "game without ticks: no step in the background (" + String(st.steps) + " step)")
    _ = ls.background_resume()
    _ = ls.advance(st, Intent.idle(), 0.1)
    c.ok(st.steps == 2 and st.last_dt <= 1.0 / 60.0 + 1e-12, "its first step back gets " + String(st.last_dt) + " s (<= 1/60)")
    _ = ls.advance(st, Intent.idle(), 0.1)
    c.ok(st.last_dt == 0.1, "and the step after gets the frame time again")


def demo_intent(f: Int) -> Intent:
    return Intent(0.7, 1, 3, 0, f % 97 == 10, f == 200 or f == 260, False, 120)


def demo_by_step(hz: Int) raises -> UInt64:
    var m = DemoMode()
    for f in range(600):
        m.step(demo_intent(f), 1.0 / Float64(hz))
    return m.hash()


def demo_by_loop(hz: Int) raises -> UInt64:
    var m = DemoMode()
    var lp = FrameLoop()
    for f in range(600):
        _ = lp.advance(m, demo_intent(f), 1.0 / Float64(hz))
        _ = lp.items(m)  # drawing reads, never writes
        _ = lp.camera(m)
    return m.hash()


def pace(display_hz: Int, mut c: Check) raises -> Tuple[Int, Float64]:
    """(frames that do not move, worst step error) over the second second, drawn through the loop."""
    var m = Mover()
    var lp = FrameLoop()
    var xs = List[Float64]()
    var cams = List[Float64]()
    var frames = 2 * display_hz
    for _ in range(frames):
        _ = lp.advance(m, Intent.idle(), 1.0 / Float64(display_hz))
        xs.append(Float64(lp.items(m)[0].pos[0]))
        cams.append(Float64(lp.camera(m).position[0]))
    var ideal = 5.0 / Float64(display_hz)
    var still = 0
    var err = Float64(0)
    for i in range(display_hz, frames):
        var d = xs[i] - xs[i - 1]
        if d < ideal * 0.01:
            still += 1
        err = max(err, abs(d - ideal) / ideal)
        err = max(err, abs((cams[i] - cams[i - 1]) - ideal) / ideal)
    print("pace display", display_hz, "sim 60 still", still, "of", display_hz, "worst_step_error", err)
    return (still, err)


def main() raises:
    var c = Check()

    # 1. recorded on main d3a110e (DemoMode.step with its own ticks_due loop) before the move
    c.ok(demo_by_step(60) == UInt64(9940675386291307844), "demo hash unchanged via step, 60 Hz frames")
    var want = List[UInt64]()
    want.append(9940675386291307844)
    want.append(12813567853394316733)
    want.append(886453942746092243)
    want.append(15142616498814721915)
    want.append(645383725825566266)
    want.append(18117445613397088528)
    var rates = [60, 120, 144, 165, 240, 30]
    for i in range(len(rates)):
        c.ok(demo_by_step(rates[i]) == want[i], "demo hash unchanged via step at " + String(rates[i]) + " Hz frames")
        c.ok(demo_by_loop(rates[i]) == want[i], "demo hash unchanged via FrameLoop.advance at " + String(rates[i]) + " Hz frames")
    var g = DemoMode()
    for f in range(240):
        g.step(Intent(0, 1, 0, 0, f == 10, False, False), 1.0 / 60.0)
    c.ok(g.hash() == UInt64(15441556404982879535), "the game_same run (app/game_parity.mojo) hash unchanged")

    # 2. a jump pressed in a frame with 0 ticks (144 Hz display, 60 Hz step) is seen by the next tick, once
    var m = Mover()
    var lp = FrameLoop()
    var zero_tick_presses = 0
    for f in range(288):
        var jump = f % 7 == 3
        var n = lp.advance(m, Intent(0, 0, 0, 0, jump, False, False), 1.0 / 144.0)
        if jump and n == 0:
            zero_tick_presses += 1
    c.ok(zero_tick_presses > 0, "some presses fell in frames with no tick (" + String(zero_tick_presses) + ")")
    c.ok(m.jumps_seen == 288 // 7 + (1 if 288 % 7 > 3 else 0), "every press reached a tick: " + String(m.jumps_seen))
    var latch = IntentLatch()
    latch.frame(Intent(0, 0, 1, 0, True, False, False))
    latch.frame(Intent(1, 0, 2, 0, False, False, False))
    var first = latch.tick()
    var second = latch.tick()
    c.ok(first.jump and first.forward == 1 and first.look_dx == 3, "latch: edge kept, latest axis, look deltas summed")
    c.ok(not second.jump and second.forward == 1 and second.look_dx == 0, "latch: a second tick in the frame gets no edge")

    # 3. pausing N frames then resuming = not pausing (demo, 144 Hz frames, walking)
    var a = DemoMode()
    var la = FrameLoop()
    for f in range(300):
        _ = la.advance(a, Intent(1, 0.5, 0, 0, f == 30, False, False), 1.0 / 144.0)
    var b = DemoMode()
    var lb = FrameLoop()
    for f in range(150):
        _ = lb.advance(b, Intent(1, 0.5, 0, 0, f == 30, False, False), 1.0 / 144.0)
    lb.pause(PAUSE_MENU)
    var during = 0
    for _ in range(47):
        during += lb.advance(b, Intent(1, 0.5, 0, 0, True, False, False), 1.0 / 144.0)
    _ = lb.resume()
    for f in range(150, 300):
        _ = lb.advance(b, Intent(1, 0.5, 0, 0, f == 30, False, False), 1.0 / 144.0)
    c.ok(during == 0, "no ticks while paused")
    c.ok(a.hash() == b.hash(), "paused 47 frames then resumed: same hash as not pausing")
    var st = Mover()
    var lst = FrameLoop()
    for _ in range(30):
        _ = lst.advance(st, Intent.idle(), 1.0 / 144.0)
    lst.pause(PAUSE_MENU)
    var before = st.ticks
    var held = 0
    for _ in range(20):
        held += lst.advance(st, Intent.idle(), 1.0 / 144.0)
    lst.step_once()
    var one = lst.advance(st, Intent.idle(), 1.0 / 144.0)
    var after = lst.advance(st, Intent.idle(), 1.0 / 144.0)
    c.ok(held == 0 and one == 1 and after == 0 and st.ticks == before + 1, "paused: step_once runs exactly one tick")
    var sd = DemoMode()
    var lsd = FrameLoop()
    for _ in range(30):
        _ = lsd.advance(sd, Intent.idle(), 1.0 / 144.0)
    lsd.pause(PAUSE_MENU)
    var t0 = sd.tick
    lsd.step_once()
    var one_d = lsd.advance(sd, Intent.idle(), 1.0 / 144.0)
    c.ok(one_d == 1 and sd.tick == t0 + 1, "paused demo (own clock): step_once runs one tick")

    # 4. interpolation at five display rates
    for hz in [60, 120, 144, 165, 240]:
        var r = pace(hz, c)
        c.ok(r[0] == 0 and r[1] < 0.01, String(hz) + " Hz display, 60 Hz step: no still frame, step error < 1 %")
    var t = Mover()
    var lt = FrameLoop()
    for _ in range(10):
        _ = lt.advance(t, Intent.idle(), 1.0 / 144.0)
    t.teleport(100.0)
    _ = lt.advance(t, Intent.idle(), 1.0 / 144.0)
    _ = lt.advance(t, Intent.idle(), 1.0 / 144.0)
    var drawn = Float64(lt.items(t)[0].pos[0])
    c.ok(abs(drawn - t.x) < 1e-6, "after a teleport the item is drawn where it is, not smeared: " + String(drawn))
    var off = Mover()
    var lo = FrameLoop()
    lo.interpolate = False
    for _ in range(5):
        _ = lo.advance(off, Intent.idle(), 1.0 / 144.0)
    c.ok(abs(Float64(lo.items(off)[0].pos[0]) - off.x) < 1e-6, "interpolate = False draws the latest tick")

    # 5. a 1 s frame runs max_steps ticks and drops the rest, once
    var s = Mover()
    var ls = FrameLoop(max_steps=8)
    var n = ls.advance(s, Intent.idle(), 1.0)
    c.ok(n == 8 and ls.debt_dropped() == 1 and ls.alpha == 0.0, "1 s frame: 8 ticks, debt counted once, alpha 0")

    # 6. background (#126)
    background(c)

    print("frame_loop:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed:
        raise Error("frame_loop: " + String(c.failed) + " failed")
