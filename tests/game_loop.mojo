"""The engine's game loop (#126, game/game_loop.mojo): exact tick counts, interpolation at 60 .. 240 Hz displays,
pause and resume, slow motion, the max_steps debt, input edges across frames with 0 ticks, 2D history.
`pixi run -e wasm test-loop`."""
from game.game_loop import GameLoop, History2D, IntentLatch, PAUSE_DIALOG, PAUSE_MENU
from game.intent import Intent
from gameplay.flow import TICK_SIM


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


def pace(display_hz: Int, sim_hz: Int, mut still: Int, mut worst: Float64, mut hist: List[Int]) raises:
    """A body at 5 units/s for 2 s; the second second counted. still = frames whose drawn x does not move; worst =
    the largest |drawn step - ideal| / ideal."""
    var loop = GameLoop(sim_hz)
    var h = History2D()
    var x = 0.0
    h.capture(0, x, 0.0)
    var drawn = List[Float64]()
    hist = List[Int](length=4, fill=0)
    for _ in range(2 * display_hz):
        var n = loop.advance(1.0 / Float64(display_hz))
        hist[min(n, 3)] += 1
        for _ in range(n):
            x += 5.0 / Float64(sim_hz)
            h.capture(0, x, 0.0)
        drawn.append(h.x(0, loop.alpha()))
    var ideal = 5.0 / Float64(display_hz)
    still = 0
    worst = 0.0
    for i in range(display_hz, 2 * display_hz):
        var d = drawn[i] - drawn[i - 1]
        if d < ideal * 0.01:
            still += 1
        worst = max(worst, abs(d - ideal) / ideal)


def frame_dt(i: Int) -> Float64:
    """Uneven frame times between about 1/240 and 1/30 s, the same for every run."""
    var s = UInt64(i) * UInt64(6364136223846793005) + UInt64(1442695040888963407)
    return (4.0 + Float64(Int((s >> 33) % 300)) / 10.0) / 1000.0


def script_intent(i: Int) -> Intent:
    var it = Intent.idle()
    it.forward = 1.0 if (i // 17) % 2 == 0 else -0.5
    it.jump = i % 23 == 5
    it.look_dx = Float32(i % 7) - 3.0
    return it


def run_game(frames: Int, pause_at: Int, pause_frames: Int, mut ticks: Int, mut jumps: Int) raises -> UInt64:
    """A toy game whose state is a hash of every tick's input. Frames pause_at .. pause_at + pause_frames - 1 are spent
    paused (no input: the player is in a menu); the scripted frames resume afterwards."""
    var loop = GameLoop(60)
    var latch = IntentLatch()
    var h = UInt64(0xCBF29CE484222325)
    jumps = 0
    var played = 0
    var f = 0
    while played < frames:
        if f == pause_at and pause_frames > 0:
            loop.pause(PAUSE_MENU)
        if f == pause_at + pause_frames and pause_frames > 0:
            _ = loop.resume()
        var paused = pause_frames > 0 and f >= pause_at and f < pause_at + pause_frames
        var dt = frame_dt(f) if paused else frame_dt(played)
        if not paused:
            latch.frame(script_intent(played))
            played += 1
        for _ in range(loop.advance(dt)):
            var i = latch.tick()
            if i.jump:
                jumps += 1
            h = (h ^ UInt64(Int(i.forward * 4.0) + 8)) * UInt64(0x100000001B3)
            h = (h ^ UInt64(1 if i.jump else 0)) * UInt64(0x100000001B3)
            h = (h ^ UInt64(Int(i.look_dx) + 1000)) * UInt64(0x100000001B3)
        f += 1
    ticks = loop.ticks
    h = (h ^ UInt64(loop.acc)) * UInt64(0x100000001B3)
    return h


def main() raises:
    var ck = Check()
    print("game_loop")

    # exact counts
    var l = GameLoop(60)
    var total = 0
    for _ in range(144 * 60):
        total += l.advance(1.0 / 144.0)
    print("    one minute of 144 Hz frames at 60 Hz:", total, "ticks, acc", l.acc)
    ck.ok(total == 3599 and l.acc == 999769600, "1/144 s rounds to 6944444 ns: 60 s gives 3599 ticks + 0.99977 (32 us short)")
    var ln = GameLoop(60)
    var tn = 0
    for f in range(144 * 60):
        tn += ln.advance_ns((f + 1) * 1_000_000_000 // 144 - f * 1_000_000_000 // 144)
    ck.ok(tn == 3600 and ln.acc == 0, "advance_ns with whole-ns frame times summing to 60 s: exactly 3600 ticks, acc 0")
    var l2 = GameLoop(60)
    var t2 = 0
    for _ in range(600):
        t2 += l2.advance(1.0 / 60.0)
    ck.ok(t2 == 600, "60 Hz frames at 60 Hz: one tick each (600)")

    # pacing
    for d in [60, 120, 144, 165, 240]:
        var still = 0
        var worst = 0.0
        var hist = List[Int]()
        pace(d, 60, still, worst, hist)
        print("    display", d, "sim 60: frames with 0/1/2+ ticks", hist[0], hist[1], hist[2] + hist[3], "still", still,
              "worst step error", worst * 100.0, "%")
        ck.ok(still == 0 and worst < 0.01, "display " + String(d) + " Hz, 60 Hz step, interpolated: 0 still frames, step error < 1 %")
    var s1 = 0
    var w1 = 0.0
    var hh = List[Int]()
    pace(60, 144, s1, w1, hh)
    print("    display 60 sim 144: frames with 2/3+ ticks", hh[2], hh[3], "worst", w1 * 100.0, "%")
    ck.ok(s1 == 0 and w1 < 0.01, "display 60 Hz, 144 Hz step: 0 still frames, step error < 1 %")

    # input across frames with 0 ticks
    var loop = GameLoop(60)
    var latch = IntentLatch()
    var press = Intent.idle()
    press.jump = True
    latch.frame(press)
    var n0 = loop.advance(0.004)  # 4 ms: no tick yet
    ck.ok(n0 == 0 and latch.pending(), "press in a frame with 0 ticks: still pending")
    latch.frame(Intent.idle())
    var n1 = loop.advance(0.004)
    ck.ok(n1 == 0, "second 4 ms frame: 0 ticks")
    latch.frame(Intent.idle())
    var n2 = loop.advance(0.010)
    var got = latch.tick()
    ck.ok(n2 == 1 and got.jump, "the next tick sees the press made two frames earlier")
    var again = latch.tick()
    ck.ok(not again.jump, "the edge goes to one tick only")
    var la = IntentLatch()
    var look = Intent.idle()
    look.look_dx = 3.0
    la.frame(look)
    la.frame(look)
    ck.ok(Float64(la.tick().look_dx) == 6.0, "look deltas of two frames add up for the next tick")

    # pause
    var ta = 0
    var ja = 0
    var tb = 0
    var jb = 0
    var tc = 0
    var jc = 0
    var ha = run_game(900, 0, 0, ta, ja)
    var hb = run_game(900, 300, 120, tb, jb)
    var hc = run_game(900, 450, 7, tc, jc)
    print("    900 frames:", ta, "ticks,", ja, "jumps; hash", ha, "| paused 120 frames:", hb, "| paused 7:", hc)
    ck.ok(ha == hb and ta == tb and ja == jb, "pause 120 frames at frame 300, resume: same ticks, jumps and hash")
    ck.ok(ha == hc and ja == jc, "pause 7 frames at frame 450: same hash")
    ck.ok(ja > 30, "the script's jumps all arrive (" + String(ja) + ")")

    var p = GameLoop(60)
    _ = p.advance(0.010)
    var frozen = p.alpha()
    p.pause(PAUSE_MENU)
    p.pause(PAUSE_DIALOG)
    var none = 0
    for _ in range(30):
        none += p.advance(0.1)
    ck.ok(none == 0 and p.alpha() == frozen, "paused: no ticks, alpha frozen (30 frames of 100 ms)")
    p.step_once()
    ck.ok(p.advance(0.016) == 1 and p.advance(0.016) == 0, "step_once while paused: exactly one tick")
    ck.ok(p.resume() == PAUSE_DIALOG and not p.running(), "resume pops the dialog; the menu still pauses")
    _ = p.resume()
    ck.ok(p.running(), "both popped: running")
    var q = GameLoop(60)
    q.push_state(9, TICK_SIM)
    ck.ok(q.advance(1.0 / 60.0) == 1, "a state whose mask has TICK_SIM keeps ticking")
    var raised = False
    try:
        var e = GameLoop(60)
        _ = e.resume()
    except:
        raised = True
    ck.ok(raised, "resume with nothing paused raises")

    # slow motion and debt
    var sm = GameLoop(60)
    sm.set_time_scale(1, 2)
    var st = 0
    for _ in range(600):
        st += sm.advance(1.0 / 60.0)
    ck.ok(st == 300, "time scale 1/2: 600 frames of 1/60 s run 300 ticks")
    var dbt = GameLoop(60, 4)
    var dn = dbt.advance(0.5)
    ck.ok(dn == 4 and dbt.debt_dropped == 1 and dbt.alpha() < 1.0, "0.5 s frame, max_steps 4: 4 ticks, debt counted once, alpha < 1")
    var bad = False
    try:
        var e2 = GameLoop(60)
        _ = e2.advance(-1.0)
    except:
        bad = True
    ck.ok(bad, "negative frame time raises")

    # history
    var hi = History2D()
    hi.capture(0, 0.0, 0.0, 3.0)
    hi.capture(0, 10.0, 2.0, -3.0)
    ck.ok(hi.x(0, 0.5) == 5.0 and hi.y(0, 0.25) == 0.5, "lerp between the last two ticks")
    var mid = hi.angle(0, 0.5)
    ck.ok(abs(abs(mid) - 3.1415926535897931) < 0.15, "angle 3 -> -3 goes the short way through pi (" + String(mid) + ")")
    hi.teleport(0)
    hi.capture(0, 100.0, 0.0, 0.0)
    ck.ok(hi.x(0, 0.5) == 100.0, "teleport: no sliding from the old place")
    hi.capture(3, 7.0, 7.0)
    ck.ok(len(hi) == 4 and hi.x(3, 0.3) == 7.0, "a new slot starts with previous = current")

    print("game_loop:", ck.passed, "passed,", ck.failed, "failed")
    if ck.failed:
        raise Error("game_loop failed")
