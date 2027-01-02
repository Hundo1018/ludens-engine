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
   happened; a game without ticks gets at most 1/60 s on its first step back.
7. Named actions through `InputLatch` (#209): a game on ticks that reads `attack`, `aim` (a look), `block` and the pointer
   in `fixed_tick_input` sees every press and release once, in the first tick after the frame, at 144 / 240 / 1000 Hz
   displays over 60 and 30 Hz steps; a tap shorter than a tick; two presses waiting for one tick; a 1 s frame with 8
   ticks; look deltas summed; a pause drops waiting edges; `take` in the first tick is not offered again in the second
   and reaches the host; a map that gains an action between frames; the same input twice gives the same record."""
from game.demo_mode import DemoMode
from game.draw_item import DrawItem
from game.intent import Intent
from game.action_map import ActionKind
from game.game_input import GameInput
from game.game_loop import InputLatch, IntentLatch, PAUSE_DIALOG, PAUSE_MENU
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


struct Actor(GameMode):
    """A game on ticks that reads its own actions: records every edge a tick saw as "tick:what" strings."""
    var hz: Float64
    var ticks: Int
    var log: List[String]
    var attacks: Int
    var releases: Int
    var clicks: Int
    var presses: Int  # summed GameInput.presses
    var aim_x: Float64
    var take_first: Bool  # take the buffered `block` in every tick that offers it

    def __init__(out self, hz: Float64 = 60.0):
        self.hz = hz
        self.ticks = 0
        self.log = List[String]()
        self.attacks = 0
        self.releases = 0
        self.clicks = 0
        self.presses = 0
        self.aim_x = 0.0
        self.take_first = False

    @staticmethod
    def create() raises -> Self:
        return Self()

    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        raise Error("Actor runs on FrameLoop only")

    def tick_dt(self) -> Float64:
        return 1.0 / self.hz

    def fixed_tick_input(mut self, mut input: GameInput) raises:
        if input.pressed("attack"):
            self.attacks += 1
            self.log.append(String(self.ticks) + ":attack@" + String(input.press_ms("attack")))
        if input.released("attack"):
            self.releases += 1
            self.log.append(String(self.ticks) + ":release")
        if input.pointer.pressed:
            self.clicks += 1
            self.log.append(String(self.ticks) + ":click")
        self.aim_x += input.x("aim")
        self.presses += input.presses("attack")
        if self.take_first and input.take("block"):
            self.log.append(String(self.ticks) + ":block")
        self.ticks += 1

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
        return UInt64(self.ticks)


def feed[M: GameMode](mut lp: FrameLoop, mut m: M, var g: GameInput, dt: Float64) raises -> Int:
    return lp.advance_input(m, g, dt)


def frame_input(attack_down: Bool, attack_pressed: Bool, attack_released: Bool, ms: Float64, aim: Float64) -> GameInput:
    var g = GameInput()
    g.set_button("attack", attack_down, attack_pressed, attack_released, ms)
    g.set_axes("aim", aim, 0.0)
    g.actions[g.index("aim").value()].kind = ActionKind.look
    return g^


def named_rates(display_hz: Int, step_hz: Float64, mut c: Check) raises:
    # press on frame f % 5 == 1, release on f % 5 == 3, 1 px of aim every frame: every edge reaches exactly one tick
    var m = Actor(step_hz)
    var lp = FrameLoop()
    var frames = display_hz * 3
    var presses = 0
    var releases = 0
    var zero = 0
    var aim = 0.0
    for f in range(frames):
        var p = f % 5 == 1
        var r = f % 5 == 3
        var down = f % 5 == 1 or f % 5 == 2
        if p:
            presses += 1
        if r:
            releases += 1
        var g = frame_input(down, p, r, Float64(f % 7), 1.0)
        aim += 1.0
        var n = lp.advance_input(m, g, 1.0 / Float64(display_hz))
        if p and n == 0:
            zero += 1
    # edges still waiting after the last frame: one more frame with a tick takes them
    var tail = frame_input(False, False, False, -1.0, 0.0)
    _ = lp.advance_input(m, tail, 1.0)
    var label = String(display_hz) + " Hz display, " + String(Int(step_hz)) + " Hz step: "
    if step_hz < Float64(display_hz):
        c.ok(zero > 0, label + "some presses fell in frames with no tick (" + String(zero) + " of " + String(presses) + ")")
    c.ok(m.presses == presses, label + "every press counted once: " + String(m.presses) + " of " + String(presses))
    if Float64(display_hz) / 5.0 <= step_hz:  # at most one press per tick: one edge each
        c.ok(m.attacks == presses and m.releases == releases, label + "every press and release is its own tick edge: " + String(m.attacks) + " / " + String(m.releases))
    else:  # presses faster than ticks merge into one edge per tick; none is lost
        c.ok(m.attacks < presses and m.attacks > 0 and m.releases == m.attacks, label + String(presses) + " presses merged into " + String(m.attacks) + " tick edges, counted in presses()")
    c.ok(abs(m.aim_x - aim) < 1e-9, label + "look deltas summed, none lost or doubled: " + String(m.aim_x) + " of " + String(aim))


def named_actions(mut c: Check) raises:
    named_rates(144, 60.0, c)
    named_rates(240, 60.0, c)
    named_rates(240, 30.0, c)
    named_rates(1000, 60.0, c)
    named_rates(60, 60.0, c)
    named_rates(30, 60.0, c)

    # a tap shorter than a tick: press and release in two frames with no tick between (240 Hz display, 30 Hz step)
    var t = Actor(30.0)
    var lt = FrameLoop()
    _ = feed(lt, t, frame_input(False, False, False, -1.0, 0.0), 1.5 / 30.0)  # one tick, half a tick owed
    var n1 = feed(lt, t, frame_input(True, True, False, 2.5, 0.0), 1.0 / 240.0)
    var n2 = feed(lt, t, frame_input(False, False, True, -1.0, 0.0), 1.0 / 240.0)
    c.ok(n1 == 0 and n2 == 0 and t.attacks == 0, "tap: press and release in frames with no tick, nothing ran yet")
    var n3 = feed(lt, t, frame_input(False, False, False, -1.0, 0.0), 1.0 / 30.0)
    c.ok(n3 == 1 and t.attacks == 1 and t.releases == 1, "tap: the next tick sees both the press and the release")
    c.ok(len(t.log) == 2 and t.log[0] == "1:attack@2.5", "tap: the press keeps the ms its frame measured: " + (t.log[0] if len(t.log) else String("none")))

    # two presses waiting for one tick: one edge, the first press's time
    var w = Actor(30.0)
    var lw = FrameLoop()
    _ = feed(lw, w, frame_input(False, False, False, -1.0, 0.0), 1.5 / 30.0)
    _ = feed(lw, w, frame_input(True, True, False, 1.0, 0.0), 1.0 / 240.0)
    _ = feed(lw, w, frame_input(False, False, True, -1.0, 0.0), 1.0 / 240.0)
    _ = feed(lw, w, frame_input(True, True, False, 3.0, 0.0), 1.0 / 240.0)
    _ = feed(lw, w, frame_input(True, False, False, -1.0, 0.0), 1.0 / 30.0)
    c.ok(w.attacks == 1 and w.presses == 2 and len(w.log) > 0 and w.log[0] == "1:attack@1.0", "two presses before one tick: one edge with the first press's ms, presses() = 2")

    # a 1 s frame runs 8 ticks: the edge and the summed look go to the first only
    var b = Actor(60.0)
    var lb = FrameLoop(max_steps=8)
    var nb = feed(lb, b, frame_input(True, True, False, 0.0, 7.0), 1.0)
    c.ok(nb == 8 and b.attacks == 1 and b.log[0] == "0:attack@0.0" and b.aim_x == 7.0, "1 s frame, 8 ticks: one edge, in the first tick; look 7 px once")

    # a pause drops what waits: a press made while paused does not fire after resume
    var pz = Actor(60.0)
    var lz = FrameLoop()
    _ = feed(lz, pz, frame_input(False, False, False, -1.0, 0.0), 1.0 / 60.0)
    lz.pause(PAUSE_MENU)
    for _ in range(5):
        _ = feed(lz, pz, frame_input(True, True, False, 0.0, 3.0), 1.0 / 60.0)
    _ = lz.resume()
    _ = feed(lz, pz, frame_input(True, False, False, -1.0, 0.0), 1.0 / 60.0)
    c.ok(pz.attacks == 0 and pz.aim_x == 0.0, "presses and look made while paused are dropped, not fired after resume")

    # take: the first tick takes the buffered press, the second tick of the frame is not offered it, the host gets it once
    var k = Actor(60.0)
    k.take_first = True
    var lk = FrameLoop()
    var gk = frame_input(False, False, False, -1.0, 0.0)
    gk.set_button("block", True, True, False, 0.0)
    gk.set_buffered("block", True)
    var nk = lk.advance_input(k, gk, 2.5 / 60.0)
    var blocks = 0
    for e in k.log:
        if e.endswith(":block"):
            blocks += 1
    c.ok(nk == 2 and blocks == 1 and len(gk.taken) == 1 and gk.taken[0] == "block", "take in tick 1 of 2: once, and the host sees it in input.taken")

    # the pointer's press is latched like an action
    var pt = Actor(30.0)
    var lpt = FrameLoop()
    _ = feed(lpt, pt, frame_input(False, False, False, -1.0, 0.0), 1.5 / 30.0)
    var gp = frame_input(False, False, False, -1.0, 0.0)
    gp.pointer.pressed = True
    gp.pointer.down = True
    var np = lpt.advance_input(pt, gp, 1.0 / 240.0)
    _ = feed(lpt, pt, frame_input(False, False, False, -1.0, 0.0), 1.0 / 30.0)
    c.ok(np == 0 and pt.clicks == 1, "a click in a frame with no tick reaches the next tick")

    # the map gains an action between frames (a context pushed): no edge is misattributed
    var mg = Actor(30.0)
    var lmg = FrameLoop()
    _ = feed(lmg, mg, frame_input(False, False, False, -1.0, 0.0), 1.5 / 30.0)
    var g1 = GameInput()
    g1.set_button("block", True, True, False, 0.0)
    _ = lmg.advance_input(mg, g1, 1.0 / 240.0)
    _ = feed(lmg, mg, frame_input(True, True, False, 4.0, 0.0), 1.0 / 30.0)
    c.ok(mg.attacks == 1 and mg.log[0] == "1:attack@4.0", "an action that appears in a later frame gets its own edge only")

    # the same input twice gives the same record (144 Hz, 60 Hz step, 3 s)
    var r1 = Actor(60.0)
    var r2 = Actor(60.0)
    var l1 = FrameLoop()
    var l2 = FrameLoop()
    for f in range(432):
        var a = frame_input(f % 9 < 4, f % 9 == 0, f % 9 == 4, Float64(f % 11) * 0.5, Float64(f % 3))
        var b2 = frame_input(f % 9 < 4, f % 9 == 0, f % 9 == 4, Float64(f % 11) * 0.5, Float64(f % 3))
        _ = l1.advance_input(r1, a, 1.0 / 144.0)
        _ = l2.advance_input(r2, b2, 1.0 / 144.0)
    var same = len(r1.log) == len(r2.log) and len(r1.log) > 0
    if same:
        for i in range(len(r1.log)):
            same = same and r1.log[i] == r2.log[i]
    c.ok(same, "same input twice: same " + String(len(r1.log)) + "-entry record")

    # the latch alone, no loop
    var latch = InputLatch()
    latch.frame(frame_input(True, True, False, 5.0, 2.0))
    latch.frame(frame_input(True, False, False, -1.0, 3.0))
    c.ok(latch.pending(), "latch: an edge waits")
    var first = latch.tick()
    var second = latch.tick()
    c.ok(first.pressed("attack") and first.press_ms("attack") == 5.0 and first.x("aim") == 5.0 and first.down("attack"), "latch: edge and its ms kept, look summed, down latest")
    c.ok(not second.pressed("attack") and second.press_ms("attack") == -1.0 and second.x("aim") == 0.0 and second.down("attack"), "latch: a second tick gets no edge and no look, still down")
    c.ok(not latch.pending(), "latch: nothing waits after a tick")


def background(mut c: Check) raises:
    # hidden: frames of 0, 1/144, 1 h and NaN seconds run nothing and raise nothing; jump presses are not kept for later
    var m = Mover()
    var lp = FrameLoop()
    for _ in range(30):
        _ = lp.advance(m, Intent.idle(), 1.0 / 144.0)
    var t0 = m.ticks
    lp.background_pause()
    var ran = 0
    var frames = [0.0, 1.0 / 144.0, 3600.0, Float64.max, Float64(0.0) / Float64(0.0), -1.0]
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

    # 1. step and FrameLoop.advance give one hash per frame rate. The values were recorded on main d3a110e (DemoMode.step
    # with its own ticks_due loop) and recorded again when deps.lock moved to ludens-core 9380b32 (#326: core 17.100 and
    # 17.19 change simulation results) past core #296 (17.46: the variational spin step)
    # and past core #352 (contacts of the shapes at their real size); step and advance were equal
    # at every rate before and after. Recorded once more when every build got `--fp-mode contract=off`: the older values
    # needed a CPU with fused multiply-add; a build for plain x86-64 gives these as well.
    c.ok(demo_by_step(60) == UInt64(6936528113776231230), "demo hash unchanged via step, 60 Hz frames")
    var want = List[UInt64]()
    want.append(6936528113776231230)
    want.append(10378868617521033845)
    want.append(7743917278809833657)
    want.append(4736202368633404239)
    want.append(16544555511770996278)
    want.append(17980279887686872078)
    var rates = [60, 120, 144, 165, 240, 30]
    for i in range(len(rates)):
        var by_step = demo_by_step(rates[i])
        var by_loop = demo_by_loop(rates[i])
        c.ok(by_step == want[i], "demo hash unchanged via step at " + String(rates[i]) + " Hz frames: " + String(by_step))
        c.ok(by_loop == want[i], "demo hash unchanged via FrameLoop.advance at " + String(rates[i]) + " Hz frames: " + String(by_loop))
    var g = DemoMode()
    for f in range(240):
        g.step(Intent(0, 1, 0, 0, f == 10, False, False), 1.0 / 60.0)
    c.ok(g.hash() == UInt64(219682089638451376), "the game_same run (app/game_parity.mojo) hash unchanged: " + String(g.hash()))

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

    # 7. named actions through the latch (#209)
    named_actions(c)

    print("frame_loop:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed:
        raise Error("frame_loop: " + String(c.failed) + " failed")
