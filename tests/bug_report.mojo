# tier: integration
"""One-key bug reports (ludens-engine #156): game/bug_report.mojo with the demo game.

- A 1 500-frame run of the demo game with varied input, frame times from 0 to 100 ms and console commands; a report with a
  600-frame window and snapshots every 120 frames, written to bytes, read back and replayed into a fresh game: the same
  hash. The same with the whole session kept.
- `ProbeMode`, a game on the engine's loop whose hash takes in every field of every `GameInput`: 40 runs of random input
  (rebinds in the middle, touches, contexts, buffered presses, a pause, slow motion, a background) reproduce, reported at a
  random frame. The same game without saves reproduces from its start.
- The report keeps the screenshot, settings, log lines and the note byte for byte.
- A flipped byte, a truncated file and a foreign file are refused.
- Sizes and the time to write, read and replay, measured.
- Playtest: three recorded sessions of the demo game (positions every 30 ticks, a "death" where the ball lands from a
  jump, a feedback prompt after each session's end) written as telemetry batches to build/playtest/; the task then runs
  scripts/heatmap.py on them and compares its totals with build/playtest/expect.json.
`pixi run -e wasm test-bug-report`."""
from std.time import perf_counter_ns
from game.action_map import ActionKind
from game.bug_report import BugRecorder, decode_report, last_frame, reproduce, resumed, run_line, suspended
from game.console import CommandSpec, ConsoleLine
from game.demo_mode import DemoMode
from game.draw_item import DrawItem
from game.game_input import ActionState, GameInput
from game.intent import Intent
from game.loop import FrameLoop
from game.feedback import FeedbackPrompts
from game.mode import GameMode
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from platform.save_store import FNV_BASIS, fnv1a64, get_uint, put_uint
from platform.telemetry import Telemetry, Recorded, install_id_from
from platform.transport import NET_OK, poll_bytes
from platform.transport_memory import MemoryPipe
from procedural.camera_math import CameraPose
from ui.draw import DrawList
from ui.gesture import TouchEvent, TouchPhase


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


def _dt(t: Int) -> Float64:
    """Frame times as a browser gives them: around 60 Hz, now and then 144 Hz, 0 or a 100 ms hitch."""
    if t % 211 == 7:
        return 0.1
    if t % 97 == 3:
        return 0.0
    return 1.0 / 144.0 if (t // 200) % 2 == 1 else (16.0 + Float64((t * 7) % 13) / 10.0) / 1000.0


def _run(window: Int, every: Int, frames: Int, mut c: Check, label: String) raises -> List[UInt8]:
    var game = DemoMode.create()
    _ = game.reset(7, "arena")
    var loop = FrameLoop()
    var rec = BugRecorder(window=window, snapshot_every=every)
    rec.restart(7, "arena")
    var spent = 0
    for t in range(frames):
        var input = GameInput.from_intent(_intent(t))
        var lines = List[ConsoleLine]()
        if t == 1100 or t == 1201:
            var l = ConsoleLine("spawn", List[String](), t, True)
            _ = game.run_command(l)
            lines.append(l^)
        var t0 = perf_counter_ns()
        rec.before_frame(game, loop, input, _dt(t), lines)
        spent += Int(perf_counter_ns() - t0)
        _ = loop.advance_input(game, input, _dt(t))
    var shot = List[UInt8]()
    for i in range(1000):
        shot.append(UInt8(i % 251))
    var settings = List[UInt8]()
    settings.append(3)
    settings.append(9)
    var t0 = perf_counter_ns()
    var r = rec.report(game, "test-build-1", shot^, settings^, "line one\nline two", "fell through the floor near the pillar")
    var b = r.encode()
    var t1 = perf_counter_ns()
    var back = decode_report(b)
    var t2 = perf_counter_ns()
    var fresh = DemoMode.create()
    var fresh_loop = FrameLoop()
    var h = reproduce(fresh, fresh_loop, back)
    var t3 = perf_counter_ns()
    c.ok(h == r.hash and h == game.hash(), label + ": replay reaches the same hash")
    c.ok(fresh_loop.alpha == loop.alpha, label + ": the loop is at the same fraction of a tick")
    c.ok(back.end_frame == frames and back.start_frame == r.start_frame and back.frame_count == frames - r.start_frame, label + ": frames")
    c.ok(window == 0 or (back.frame_count >= window and back.frame_count < window + 2 * every), label + ": the window is kept, not much more")
    c.ok(back.note == "fell through the floor near the pillar" and back.log == "line one\nline two" and back.build_id == "test-build-1", label + ": text fields")
    c.ok(len(back.screenshot) == 1000 and back.screenshot[999] == UInt8(999 % 251) and len(back.settings) == 2, label + ": screenshot and settings")
    print("bug_report:", label, "start frame", r.start_frame, "frames", r.frame_count, "snapshot", len(r.snapshot), "bytes, file",
          len(b), "bytes, kept", rec.kept_bytes(), "bytes; record", spent // frames, "ns a frame, write", (t1 - t0) // 1000, "us, read", (t2 - t1) // 1000, "us, replay", (t3 - t2) // 1000, "us; hash", h)
    return b^


struct Rng:
    var s: UInt64

    def __init__(out self, seed: Int):
        self.s = UInt64(seed) * 0x9E3779B97F4A7C15 + 1

    def below(mut self, n: Int) -> Int:
        self.s ^= self.s << 13
        self.s ^= self.s >> 7
        self.s ^= self.s << 17
        return Int((self.s >> 8) % UInt64(n))


struct ProbeMode[saves: Bool](GameMode):
    """A game on the engine's 60 Hz loop that folds everything it is given into its hash."""
    var h: UInt64
    var paused: Bool
    var speed: Float64  # a console variable: in no save, kept by a reset
    var broken: Bool

    def __init__(out self):
        self.speed = 1.0
        self.broken = False
        self.h = FNV_BASIS
        self.paused = False

    @staticmethod
    def create() raises -> Self:
        return Self()

    def fold(mut self, text: String):
        var b = List[UInt8](text.as_bytes())
        self.h = fnv1a64(b, 0, len(b), self.h)

    def tick_dt(self) -> Float64:
        return 1.0 / 60.0

    def begin_frame(mut self, intent: Intent, frame_dt: Float64) raises -> Bool:
        self.fold("frame " + String(frame_dt) + " " + String(intent.look_dx))
        if intent.pause:
            self.paused = not self.paused
        return not self.paused

    def fixed_tick_input(mut self, mut input: GameInput) raises:
        if self.broken:
            raise Error("the floor is gone")
        var t = String("tick ") + input.context + String(self.speed)
        for a in input.actions:
            t += " " + a.name + String(a.down) + String(a.pressed) + String(a.released) + String(a.x) + " " + String(a.y)
            t += " " + String(a.buffer_ms) + " " + String(a.press_ms) + String(a.buffered) + String(a.presses)
        ref p = input.pointer
        t += " " + String(p.x) + " " + String(p.y) + " " + String(p.width) + " " + String(p.height) + String(p.down)
        t += String(p.pressed) + String(p.released) + String(p.cancelled) + String(p.press_ms)
        ref i = input.intent
        t += " " + String(i.forward) + " " + String(i.right) + " " + String(i.look_dx) + " " + String(i.look_dy)
        t += String(i.jump) + String(i.pause) + String(i.restart) + String(i.jump_buffer_ms)
        t += " " + String(input.audio.played) + " " + String(input.audio.rate) + " " + String(input.audio.latency_us) + String(input.audio.valid)
        for e in input.touches:
            t += " " + String(e.id) + "," + String(e.phase.code()) + "," + String(e.x) + "," + String(e.y) + "," + String(e.t_ms)
        t += " " + String(input.touch_ms)
        if input.take("jump"):
            t += " took"
            input.push_context("menu")
        self.fold(t)

    def scene(mut self) raises -> List[DrawItem]:
        return List[DrawItem]()

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(0, 0, 0, 0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.0, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return self.h ^ UInt64(1 if self.paused else 0)

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        self.h = FNV_BASIS ^ seed
        self.paused = False
        self.fold(scene)
        return True

    def run_command(mut self, line: ConsoleLine) raises -> String:
        if line.name == "speed":
            self.speed = line.number(0)
            return String()
        if line.name == "break":
            self.broken = True
            return String()
        if line.name == "bad":
            raise Error("refused")
        self.fold("command " + line.text() + String(line.cheat))
        return String()

    def on_suspend(mut self, reason: Int) -> Bool:
        self.fold("suspend " + String(reason))
        return False

    def on_resume(mut self, hidden_ms: Float64):
        self.fold("resume " + String(hidden_ms))

    def console_commands(self) -> List[CommandSpec]:
        return [CommandSpec("warp", "", 0, 9), CommandSpec("bad", "", 0, 9), CommandSpec.cvar("speed", False, 1.0, 0.0, 1000.0)]

    def save_version(self) -> Int:
        return 1 if Self.saves else 0

    def save_state(self) raises -> List[UInt8]:
        var out = List[UInt8]()
        put_uint(out, self.h, 8)
        out.append(UInt8(1 if self.paused else 0))
        return out^

    def load_state(mut self, data: List[UInt8]) raises -> Bool:
        self.h = get_uint(data, 0, 8)
        self.paused = data[8] != 0
        return True


def _random_input(mut rng: Rng, prev: GameInput, rebound: Bool) -> GameInput:
    """Mostly the frame before again, as real input is, with a change here and there."""
    var g = GameInput()
    var names: List[String] = ["jump", "move", "look", "attack", "use"]
    for i in range(5 if not rebound else 3):
        var a = ActionState(names[i], ActionKind.stick if i == 1 else (ActionKind.look if i == 2 else ActionKind.button), False, False, False, 0.0, 0.0,
                            100.0 + Float64(i) + (50.0 if rebound else 0.0), -1.0, False, 0)
        if rng.below(4) == 0:
            a.down = rng.below(2) == 0
            a.pressed = rng.below(2) == 0
            a.released = rng.below(2) == 0
            a.buffered = rng.below(2) == 0
            a.x = Float64(rng.below(2001) - 1000) / 1000.0
            a.y = Float64(rng.below(2001) - 1000) / 7.0
            a.press_ms = Float64(rng.below(170)) / 10.0 if a.pressed else -1.0
            a.presses = 1 if a.pressed else 0
        g.actions.append(a)
    g.pointer = prev.pointer
    g.pointer.pressed = False
    g.pointer.released = False
    g.pointer.cancelled = False
    g.pointer.press_ms = -1.0
    if rng.below(3) == 0:
        g.pointer.x = Float64(rng.below(19200)) / 10.0 - 5.0
        g.pointer.width = 1920.0
        g.pointer.height = 1080.0
        g.pointer.pressed = rng.below(3) == 0
        g.pointer.down = g.pointer.pressed or rng.below(3) == 0
        g.pointer.press_ms = 3.25 if g.pointer.pressed else -1.0
        g.pointer.released = rng.below(3) == 0
        g.pointer.cancelled = g.pointer.released and rng.below(2) == 0
    g.intent = prev.intent
    g.intent.look_dx = Real(rng.below(3) - 1)
    g.intent.pause = rng.below(120) == 0
    g.intent.jump = rng.below(9) == 0
    g.intent.restart = rng.below(50) == 0
    if rng.below(10) == 0:
        g.intent.forward = Real(rng.below(3) - 1)
        g.intent.jump_buffer_ms = Real(rng.below(3) * 60)
    g.context = prev.context
    if rng.below(40) == 0:
        g.context = "menu" if prev.context == "" else ""
    g.audio.valid = rng.below(5) != 0
    g.audio.played = prev.audio.played + rng.below(3) * 400
    g.touch_ms = prev.touch_ms + rng.below(3) * 8
    for _ in range(rng.below(30) - 25):
        var phase = [TouchPhase.up, TouchPhase.down, TouchPhase.move, TouchPhase.cancel][rng.below(4)]
        g.touches.append(TouchEvent(rng.below(100000) - 50, phase, Float32(rng.below(9999)) / 7, Float32(rng.below(999)), g.touch_ms))
    return g^


def _probe[saves: Bool](mut c: Check, label: String) raises:
    var good = 0
    var from_middle = 0
    for run in range(40):
        var rng = Rng(run + 1)
        var game = ProbeMode[saves].create()
        var loop = FrameLoop()
        var rec = BugRecorder(window=[0, 1, 60, 200][run % 4], snapshot_every=[1, 7, 60, 500][(run // 4) % 4])
        if run % 3 != 0:
            _ = game.reset(UInt64(run), "s")
            rec.restart(UInt64(run), "s")
        if run % 5 == 0:
            loop.clock.set_time_scale(1, 3)
        var prev = GameInput()
        var frames = 1 + rng.below(900)
        for t in range(frames):
            var input = _random_input(rng, prev, (t // 150) % 2 == 1)
            prev = input.copy()
            var lines = List[ConsoleLine]()
            if rng.below(30) == 0:
                var args: List[String] = ["1", "x"]
                var l = ConsoleLine("bad" if rng.below(3) == 0 else "warp", args^, t, rng.below(2) == 0)
                try:
                    _ = game.run_command(l)
                except:
                    pass
                lines.append(l^)
            if rng.below(150) == 0:
                var v: List[String] = [String(rng.below(1000))]
                var l = ConsoleLine("speed", v^, t, False)
                _ = game.run_command(l)
                lines.append(l^)
            if run % 4 == 1 and t == frames // 2:  # the player starts over; a variable set before stays set
                lines.clear()
                _ = game.reset(UInt64(t), "again")
                loop = FrameLoop()
                rec.restart(UInt64(t), "again")
            if rng.below(200) == 0:
                loop.background_pause()
                _ = game.on_suspend(1)
                lines.append(suspended(1))
                _ = loop.background_resume()
                var away = Float64(rng.below(1000000)) / 7.0
                game.on_resume(away)
                lines.append(resumed(away))
            var dt = Float64(rng.below(400)) / 10000.0
            rec.before_frame(game, loop, input, dt, lines)
            _ = loop.advance_input(game, input, dt)
        var tail = List[ConsoleLine]()
        if run % 2 == 0:  # the key is pressed after the page came back and before its next frame
            _ = game.on_suspend(2)
            game.on_resume(12.5)
            tail.append(suspended(2))
            tail.append(resumed(12.5))
        var r = decode_report(rec.report(game, "b", List[UInt8](), List[UInt8](), "", "", tail).encode())
        var fresh = ProbeMode[saves].create()
        var fresh_loop = FrameLoop()
        if reproduce(fresh, fresh_loop, r) == game.hash():
            good += 1
        else:
            print("    run", run, "differs: frames", r.start_frame, "..", r.end_frame)
        from_middle += 1 if r.start_frame > 0 else 0
    c.ok(good == 40, label + ": 40 random runs reproduce, got " + String(good))
    c.ok(from_middle > 10 if saves else from_middle == 0, label + ": " + String(from_middle) + " of them from a snapshot in the middle")


def _failed(mut c: Check) raises:
    """A step that raises: the report stops before that frame, and the frame fails again."""
    var game = ProbeMode[True].create()
    var loop = FrameLoop()
    var rec = BugRecorder(window=50, snapshot_every=20)
    _ = game.reset(3, "s")
    rec.restart(3, "s")
    var before = UInt64(0)
    var error = String()
    for t in range(200):
        var input = GameInput()
        input.pointer.x = Float64(t)
        var lines = List[ConsoleLine]()
        before = game.hash()
        if t == 137:
            lines.append(ConsoleLine("break", List[String](), t, False))
            _ = game.run_command(lines[0])
        rec.before_frame(game, loop, input, 0.02, lines)
        try:
            _ = loop.advance_input(game, input, 0.02)
        except e:
            error = String(e)
            break
    var r = decode_report(rec.report_failed(error, "b", List[UInt8](), List[UInt8](), "", "").encode())
    var fresh = ProbeMode[True].create()
    var fresh_loop = FrameLoop()
    var got = UInt64(0)
    try:
        got = reproduce(fresh, fresh_loop, r)
    except e:
        print("reproduce:", e)
    c.ok(got == before and r.end_frame == 138 and r.error == "the floor is gone", "a failed frame: the report stops before it")
    var f = last_frame(r)
    for l in f.commands:
        run_line(fresh, l)
    var again = String()
    try:
        _ = fresh_loop.advance_input(fresh, f.input, f.dt)
    except e:
        again = String(e)
    c.ok(again == error, "and stepping it fails the same way: " + again)
    r.frame_count = 0
    r.frames.clear()
    c.ok(_refused(r.encode()), "a failure without a frame is refused")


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


def _refused(b: List[UInt8]) -> Bool:
    try:
        _ = decode_report(b)
    except:
        return True
    return False


def main() raises:
    var c = Check()
    _playtest(c)
    var b = _run(600, 120, 1500, c, "window 600")
    _ = _run(0, 600, 1500, c, "whole session")
    # a different end state must not match: replay one frame less
    _probe[True](c, "a game on the loop")
    _probe[False](c, "a game without saves")
    _failed(c)
    var r = decode_report(b)
    r.frame_count -= 1
    var fresh = DemoMode.create()
    var fresh_loop = FrameLoop()
    c.ok(reproduce(fresh, fresh_loop, r) != r.hash, "one frame short gives another hash")
    c.ok(_refused(r.encode()), "a report whose frames do not fill their bytes is refused")
    r.frame_count += 2
    c.ok(_refused(r.encode()), "a report with a frame too many is refused")
    r = decode_report(b)
    r.frames[0] = 0  # the first frame no longer names its action map
    r.frames[1] = 0
    c.ok(_refused(r.encode()), "a first frame without an action map is refused")
    var late = BugRecorder()
    late.frame = 5
    var probe = ProbeMode[False]()
    late.before_frame(probe, fresh_loop, GameInput(), 0.016, List[ConsoleLine]())
    var none = False
    try:
        _ = late.report(probe, "b", List[UInt8](), List[UInt8](), "", "")
    except:
        none = True
    c.ok(none, "a game without saves is not recorded from the middle")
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
