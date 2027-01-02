"""Raw touches into the editor module (ludens-engine #10, step 2 of the A2 plan): natively, no GPU.

The shared script tests/data/touch/editor_gestures.txt (taps, a long press, a drag, pinches, a tap down and up inside one
frame, a reused finger id, a cancelled drag, ten fingers and an eleventh, events no touch screen sends) goes through
`TouchQueue` (what `app_touch` fills) frame by frame into `EditorMode.step_input`, as the shell does. Checked: the
gestures, the camera they move, the refusals, and that the result does not depend on when inside a frame each event
came or on the events a real touch screen cannot send. The gestures and camera are written to
build/editor_touch_native.json, which scripts/touch_check.py compares with the wasm64 module under node, wasm2c and
Chrome. `pixi run -e wasm test-editor`."""
from editor.editor_mode import EditorMode
from game.game_input import GameInput
from game.touch import MAX_QUEUED, TouchQueue, parse_touch_script, ScriptedTouch
from ui.gesture import TouchPhase

comptime SCRIPT = "tests/data/touch/editor_gestures.txt"
comptime FRAME_MS = 1000.0 / 60.0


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


struct Run(Movable):
    var mode: EditorMode
    var queue: TouchQueue

    def __init__(out self) raises:
        self.mode = EditorMode.create()
        self.queue = TouchQueue()

    def frame(mut self) raises:
        var input = GameInput()
        input.touches = self.queue.frame(FRAME_MS)
        input.touch_ms = self.queue.now_ms()
        self.mode.step_input(input, FRAME_MS / 1000.0)


def play(script: List[ScriptedTouch], skip_raw_text: String = "", zero_times: Bool = False, frames: Int = 240) raises -> Run:
    """Replay `script`; with `zero_times` every event is at the start of its frame."""
    var r = Run()
    var k = 0
    for f in range(frames):
        while k < len(script) and script[k].frame == f:
            var t = script[k]
            r.queue.record(t.id, t.phase, t.x, t.y, 0.0 if zero_times else t.t_ms)
            k += 1
        r.frame()
    return r^


def gestures(r: Run) -> String:
    var s = String()
    for g in r.mode.gesture_log:
        s += g + "\n"
    return s


def kinds(r: Run) -> String:
    var s = String()
    for g in r.mode.gesture_log:
        var name = String(List(g.split(" "))[0])
        if (name != "drag" and name != "pinch") or not s.endswith(name + " "):  # a run of drag or pinch lines is one
            s += name + " "
    return s


def without_raw(text: String) -> String:
    var out = String()
    for line in text.split("\n"):
        if not String(line.strip()).endswith(" raw"):
            out += String(line) + "\n"
    return out


def main() raises:
    var c = Check()
    var text: String
    with open(SCRIPT, "r") as f:
        text = f.read()
    var script = parse_touch_script(text)
    c.ok(len(script) == 70, "the script has " + String(len(script)) + " events")

    var r = play(script)
    var got = kinds(r)
    print(gestures(r))
    var want = String(
        "tap long_press drag_start drag drag_end pinch_start pinch pinch_end tap tap tap drag_start drag drag_end "
        "pinch_start pinch pinch_end tap pinch_start pinch pinch_end "
    )
    c.ok(got == want, "the gestures in order (" + got + ")")
    c.ok(r.mode.cam_yaw < 0.6 and r.mode.cam_pitch > 0.35, "the one-finger drags turned the camera (yaw " + String(r.mode.cam_yaw) + ", pitch " + String(r.mode.cam_pitch) + ")")
    c.ok(r.mode.cam_dist > 22.0, "the last pinch closed the fingers: the camera moved away (" + String(r.mode.cam_dist) + ")")
    c.ok(r.mode.gestures.fingers() == 0, "every finger is up at the end")
    c.ok(r.mode.gestures.refused == 5, "refused by the recognizer: the 11th finger and its lift, a second down, a move and a lift of an id not down (" + String(r.mode.gestures.refused) + ")")
    c.ok(r.queue.refused == 1, "refused by the queue: the phase that does not exist (" + String(r.queue.refused) + ")")
    c.ok(r.mode.gesture_log[0] == "tap 145.0 155.0", "the first tap is where its finger lifted (" + r.mode.gesture_log[0] + ")")

    var again = play(script)
    c.ok(gestures(again) == gestures(r) and again.mode.state() == r.mode.state(), "the same script twice: the same gestures and state")

    var zero = play(script, zero_times=True)
    c.ok(gestures(zero) == gestures(r), "every event at the start of its frame: the same gestures")

    var screen = play(parse_touch_script(without_raw(text)))
    c.ok(gestures(screen) == gestures(r), "without the events no touch screen sends: the same gestures")
    c.ok(screen.mode.touch_report() == r.mode.touch_report().replace('"refused":5', '"refused":2'), "and the same camera, bit for bit")

    # a frame with more events than the queue keeps: the newest are dropped and counted, the frame still runs
    var flood = Run()
    flood.queue.record(0, TouchPhase.down, 10, 10, 0)
    for i in range(MAX_QUEUED + 50):
        flood.queue.record(0, TouchPhase.move, Float64(10 + i % 7), 10, 0)
    flood.frame()
    c.ok(flood.queue.dropped == 51, "a frame of " + String(MAX_QUEUED + 51) + " events: 51 dropped (" + String(flood.queue.dropped) + ")")
    flood.queue.release_all()
    flood.frame()
    c.ok(flood.mode.gestures.fingers() == 0, "focus lost: the finger still down is cancelled")
    flood.queue.record(1, TouchPhase.down, Float64(1e308) * 10, 10, 0)
    flood.queue.record(1, TouchPhase.down, 10, 10, Float64(0) / Float64(0))
    c.ok(flood.queue.refused == 2, "a position or time that is not finite is refused (" + String(flood.queue.refused) + ")")

    # what scripts/touch_check.py compares with the wasm64 runs
    with open("build/editor_touch_native.json", "w") as out:
        out.write(r.mode.touch_report())
    print("native touch report:", r.mode.touch_report())

    print("editor_touch:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("editor_touch: " + String(c.failed) + " checks failed")
