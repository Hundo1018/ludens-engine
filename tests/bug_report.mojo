# tier: integration
"""One-key bug reports (ludens-engine #156): game/bug_report.mojo with the demo game.

- A 1 500-tick run with varied input; a report with a 600-tick window and snapshots every 120 ticks, written to bytes,
  read back and replayed into a fresh game: the same hash at the same tick. The same with the whole session kept.
- The report keeps the screenshot, settings, log lines and the note byte for byte.
- A flipped byte, a truncated file and a foreign file are refused.
- Sizes and the time to write, read and replay, measured.
- Playtest: three recorded sessions of the demo game (positions every 30 ticks, a "death" where the ball lands from a
  jump, a feedback prompt after each session's end) written as telemetry batches to build/playtest/; the task then runs
  scripts/heatmap.py on them and compares its totals with build/playtest/expect.json.
`pixi run -e wasm test-bug-report`."""
from std.time import perf_counter_ns
from game.bug_report import BugRecorder, BugReport, decode_report, reproduce
from game.demo_mode import DemoMode
from game.intent import Intent
from game.feedback import FeedbackPrompts
from game.mode import GameMode
from geometry.vec import Real
from platform.telemetry import Telemetry, Recorded, install_id_from
from platform.transport import NET_OK, poll_bytes
from platform.transport_memory import MemoryPipe


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def _intent(t: Int) -> Intent:
    var fw = Real(1) if (t // 90) % 3 != 2 else Real(-1)
    var rt = Real(0.5) if (t // 45) % 2 == 0 else Real(-0.25)
    return Intent(fw, rt, Real((t * 37) % 11 - 5), Real(0), t % 73 == 5, False, False, Real(100))


def _run(window: Int, every: Int, ticks: Int, mut c: Check, label: String) raises -> List[UInt8]:
    var game = DemoMode.create()
    _ = game.reset(7, "arena")
    var rec = BugRecorder(window=window, snapshot_every=every)
    for t in range(ticks):
        var it = _intent(t)
        rec.before_step(game, it, t)
        game.step(it, 1.0 / 60.0)
    var shot = List[UInt8]()
    for i in range(1000):
        shot.append(UInt8(i % 251))
    var settings = List[UInt8]()
    settings.append(3)
    settings.append(9)
    var t0 = perf_counter_ns()
    var r = rec.report(game, ticks, "test-build-1", 7, "arena", shot^, settings^, "line one\nline two", "fell through the floor near the pillar")
    var b = r.encode()
    var t1 = perf_counter_ns()
    var back = decode_report(b)
    var t2 = perf_counter_ns()
    var fresh = DemoMode.create()
    var h = reproduce(fresh, back, 1.0 / 60.0)
    var t3 = perf_counter_ns()
    c.ok(h == r.hash, label + ": replay reaches the same hash")
    c.ok(back.end_tick == ticks and back.start_tick == r.start_tick and len(back.intents) == ticks - r.start_tick, label + ": ticks")
    c.ok(back.note == "fell through the floor near the pillar" and back.log == "line one\nline two" and back.build_id == "test-build-1", label + ": text fields")
    c.ok(len(back.screenshot) == 1000 and back.screenshot[999] == UInt8(999 % 251) and len(back.settings) == 2, label + ": screenshot and settings")
    print("bug_report:", label, "start tick", r.start_tick, "intents", len(r.intents), "snapshot", len(r.snapshot), "bytes, file",
          len(b), "bytes; write", (t1 - t0) // 1000, "us, read", (t2 - t1) // 1000, "us, replay", (t3 - t2) // 1000, "us; hash", h)
    return b^


comptime EV_SESSION_END = 1


def _playtest(mut c: Check) raises:
    var samples = 0
    var deaths = 0
    var answers = List[Int]()
    var files = 0
    for session in range(3):
        var game = DemoMode.create()
        _ = game.reset(UInt64(session + 1), "arena")
        var tel = Telemetry("test-build-1", UInt64(1000 + session))
        _ = tel.grant(install_id_from(UInt64(0x1234 + session), UInt64(0x5678)))
        var fb = FeedbackPrompts()
        var rate = fb.add("fb.fun", 5, EV_SESSION_END)
        tel.level_start(0, 0, 1)
        for t in range(1, 1201):
            var it = _intent(t + session * 31)
            game.step(it, 1.0 / 60.0)
            var p = game.world.state(game.ball).pos
            var x = Int(Float64(p[0]) * 1000.0)
            var y = Int(Float64(p[1]) * 1000.0)
            var z = Int(Float64(p[2]) * 1000.0)
            if t % 30 == 0:
                if tel.position(t, t * 1000 // 60, 1, x, y, z) == Recorded.queued:
                    samples += 1
            if t % 73 == 40:  # where a jump comes down, as a stand-in for a death
                if tel.death(t, t * 1000 // 60, 1, 2, x, y, z) == Recorded.queued:
                    deaths += 1
        fb.on_event(EV_SESSION_END)
        var id = fb.due(1200)
        c.ok(id == rate and fb.due(1201) is None, "one prompt at the session end, and only one open")
        var pick = (session * 2) % 5
        _ = fb.answer(id.value(), pick, 1200, 20000, tel)
        answers.append(pick)
        fb.on_event(EV_SESSION_END)
        c.ok(fb.due(1300) is None, "a prompt is asked once a session")
        var pipe = MemoryPipe()
        var a = pipe.end(0)
        var rx = pipe.end(1)
        c.ok(tel.flush(a, max_batches=100) == NET_OK and tel.pending() == 0, "flush every event")
        var buf = List[UInt8](length=70 * 1024, fill=0)
        while True:
            var n = poll_bytes(rx, buf)
            if n <= 0:
                break
            var b = List[UInt8](buf[:n])
            with open("build/playtest/s" + String(session) + "_" + String(files) + ".ltel", "w") as f:
                f.write_bytes(Span(b))
            files += 1
    with open("build/playtest/expect.json", "w") as f:
        f.write('{"position_samples": ' + String(samples) + ', "deaths": ' + String(deaths) + ', "sessions": 3, "feedback": {"0": {"0": 1, "2": 1, "4": 1}}}\n')
    print("bug_report: playtest: 3 sessions,", samples, "position samples,", deaths, "deaths,", files, "batch files")


def main() raises:
    var c = Check()
    _playtest(c)
    var b = _run(600, 120, 1500, c, "window 600")
    _ = _run(0, 600, 1500, c, "whole session")
    # a different end state must not match: replay one tick less
    var r = decode_report(b)
    _ = r.intents.pop()
    var fresh = DemoMode.create()
    c.ok(reproduce(fresh, r, 1.0 / 60.0) != decode_report(b).hash, "one tick short gives another hash")
    var flipped = b.copy()
    flipped[40] ^= 1
    var e1 = False
    try:
        _ = decode_report(flipped)
    except:
        e1 = True
    c.ok(e1, "a flipped byte is refused")
    var cut = List[UInt8](b[: len(b) - 20])
    var e2 = False
    try:
        _ = decode_report(cut)
    except:
        e2 = True
    c.ok(e2, "a truncated file is refused")
    var e3 = False
    try:
        _ = decode_report(List[UInt8](length=64, fill=0))
    except:
        e3 = True
    c.ok(e3, "a foreign file is refused")
    print("bug_report: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("bug_report: " + String(c.failed) + " checks failed")
