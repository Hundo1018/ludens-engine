"""The shell's input path with the real device struct: events into wgpu's `InputState`, `app/controls.read_frame` into
`InputFrame`, `game/controls` into an `Intent`, frame by frame as `App.frame` does it. Native only: `pixi run -e wasm test-game`."""
from controls import ACTION_CANCEL, InputTimes, pointer_state, read_frame
from game.controls import Controls
from game.intent import Intent
from wgpu.rendercanvas.glfw import MojoInputEvent
from wgpu.rendercanvas.input import InputState

comptime KEY: Int32 = 1
comptime BUTTON: Int32 = 2
comptime CURSOR: Int32 = 3
comptime UP: Int32 = 0
comptime DOWN: Int32 = 1
comptime AXIS: Int32 = 5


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


def frame(mut ctl: Controls, mut input: InputState) -> Intent:
    """One app frame: read the intent, then end the frame."""
    var i = ctl.poll(read_frame(input))
    input.begin_frame()
    return i


struct Shell(Movable):
    """A fresh app's input as `app_input` and `App.frame` handle it: every event through `InputTimes` into `InputState`."""
    var input: InputState
    var times: InputTimes
    var ctl: Controls

    def __init__(out self) raises:
        self.input = InputState()
        self.times = InputTimes()
        self.ctl = Controls()

    def send(mut self, kind: Int32, action: Int32, x: Float64, y: Float64):
        """A left button or cursor event."""
        self.times.note_press(self.input, kind, 0, action)
        var act = self.times.record(kind, 0, action, -1.0)
        self.input.process_event(MojoInputEvent(kind, 0, act, 0, x, y))

    def frame(mut self) raises -> Intent:
        var f = read_frame(self.input)
        self.times.apply(f)
        var i = self.ctl.poll(f)
        self.input.begin_frame()
        self.times.clear()
        return i


def test_first_look(mut c: Check) raises:
    """#379: the first look drag of a touch screen, in the event order of the shells' virtual cursor (shell/web/pad.ts
    `LookDrag`, `look` in shell/native/w2c_android.c): the cursor where it is, the press, then the moves."""
    var s = Shell()
    var sum = 0.0
    var first = 0.0
    s.send(CURSOR, 0, 0.0, 0.0)
    s.send(BUTTON, DOWN, 0.0, 0.0)
    for k in range(1, 6):
        s.send(CURSOR, 0, 30.0 * Float64(k), 0.0)
        var i = s.frame()
        if k == 1:
            first = Float64(i.look_dx)
        sum += Float64(i.look_dx)
    c.ok(first == 30.0 and sum == 150.0, "the first drag, 5 moves of 30 px in 5 frames: 30 in the first, 150 in all (got " + String(first) + ", " + String(sum) + ")")
    s.send(BUTTON, UP, 150.0, 0.0)
    _ = s.frame()

    # a tap far from where the drag ended (app.ts `tap`): the cursor jumps there before the press, that is not a drag
    s.send(CURSOR, 0, 700.0, 400.0)
    s.send(BUTTON, DOWN, 700.0, 400.0)
    var t = s.frame()
    c.ok(t.look_dx == 0 and t.look_dy == 0, "a tap elsewhere does not turn the camera (got " + String(t.look_dx) + ", " + String(t.look_dy) + ")")
    s.send(CURSOR, 0, 704.0, 397.0)
    t = s.frame()
    c.ok(t.look_dx == 4 and t.look_dy == -3, "moving on with the button held does")
    s.send(BUTTON, UP, 704.0, 397.0)
    _ = s.frame()

    # everything in one slow frame: motion before the press is not the drag's, motion after it is
    s.send(CURSOR, 0, 804.0, 397.0)
    s.send(BUTTON, DOWN, 804.0, 397.0)
    s.send(CURSOR, 0, 809.0, 390.0)
    s.send(CURSOR, 0, 810.0, 380.0)
    t = s.frame()
    c.ok(t.look_dx == 6 and t.look_dy == -17, "100 px to a point, press, 6 px on, in one frame: the turn is 6 (got " + String(t.look_dx) + ")")
    # let go and pressed again inside one frame: the button counts as held from the first press
    s.send(CURSOR, 0, 812.0, 380.0)
    s.send(BUTTON, UP, 812.0, 380.0)
    s.send(BUTTON, DOWN, 812.0, 380.0)
    s.send(CURSOR, 0, 815.0, 380.0)
    t = s.frame()
    c.ok(t.look_dx == 5, "a drag lifted and pressed again within a frame keeps all its motion (got " + String(t.look_dx) + ")")


def main() raises:
    var c = Check()
    test_first_look(c)
    var input = InputState()
    var ctl = Controls()

    input.process_event(MojoInputEvent(KEY, 87, DOWN, 0, 0.0, 0.0))  # W
    input.process_event(MojoInputEvent(KEY, 262, DOWN, 0, 0.0, 0.0))  # arrow right
    var i = frame(ctl, input)
    c.ok(i.forward == 1 and i.right == 1, "W and the right arrow: forward and right")
    i = frame(ctl, input)
    c.ok(i.forward == 1 and i.right == 1, "held keys stay held on the next frame")

    input.process_event(MojoInputEvent(KEY, 32, DOWN, 0, 0.0, 0.0))  # Space
    i = frame(ctl, input)
    var again = frame(ctl, input)
    c.ok(i.jump and not again.jump, "Space is one jump, on one frame, while it stays held")
    input.process_event(MojoInputEvent(KEY, 32, DOWN, 0, 0.0, 0.0))
    input.process_event(MojoInputEvent(KEY, 32, UP, 0, 0.0, 0.0))
    i = frame(ctl, input)
    c.ok(i.jump, "a press and release inside one frame still jumps (a touch tap)")

    input.process_event(MojoInputEvent(KEY, 256, DOWN, 0, 0.0, 0.0))  # Esc
    input.process_event(MojoInputEvent(KEY, 82, DOWN, 0, 0.0, 0.0))  # R
    i = frame(ctl, input)
    c.ok(i.pause and i.restart, "Esc pauses, R restarts")

    # the pointer: its first event places it, a drag with the left button turns the camera
    input.process_event(MojoInputEvent(BUTTON, 0, DOWN, 0, 500.0, 300.0))
    input.process_event(MojoInputEvent(CURSOR, 0, 0, 0, 500.0, 300.0))
    i = frame(ctl, input)
    c.ok(i.look_dx == 0 and i.look_dy == 0, "the pointer's first event is not a camera turn")
    input.process_event(MojoInputEvent(CURSOR, 0, 0, 0, 503.0, 300.0))
    _ = frame(ctl, input)
    input.process_event(MojoInputEvent(CURSOR, 0, 0, 0, 515.0, 296.0))
    i = frame(ctl, input)
    c.ok(i.look_dx == 12 and i.look_dy == -4, "a drag with the left button held turns the camera by its pixels")
    input.process_event(MojoInputEvent(BUTTON, 0, UP, 0, 515.0, 296.0))
    input.process_event(MojoInputEvent(CURSOR, 0, 0, 0, 600.0, 296.0))
    i = frame(ctl, input)
    c.ok(i.look_dx == 0, "moving the pointer with no button held does not")

    # a gamepad: AXIS events (device 0, left stick) and button 0 as key code 400 (PAD_BUTTON_BASE)
    input.process_event(MojoInputEvent(KEY, 87, UP, 0, 0.0, 0.0))  # let go of W and the right arrow from above
    input.process_event(MojoInputEvent(KEY, 262, UP, 0, 0.0, 0.0))
    input.process_event(MojoInputEvent(AXIS, 0, 0, 0, 0.6, 0.0))
    i = frame(ctl, input)
    c.ok(abs(Float64(i.right) - 0.5) < 1.0e-6 and i.forward == 0, "AXIS events: stick x = 0.6 gives right 0.5 ((0.6 - 0.2) / 0.8, dead zone 0.2)")
    input.process_event(MojoInputEvent(AXIS, 0, 0, 0, 0.0, 0.0))
    input.process_event(MojoInputEvent(AXIS, 1, 0, 0, -1.0, 0.0))
    i = frame(ctl, input)
    c.ok(i.right == 0 and abs(Float64(i.forward) - 1.0) < 1.0e-6, "stick up (y = -1) is forward 1")
    input.process_event(MojoInputEvent(AXIS, 1, 0, 0, 0.0, 0.0))
    input.process_event(MojoInputEvent(KEY, 400, DOWN, 0, 0.0, 0.0))  # gamepad 0, button 0
    i = frame(ctl, input)
    c.ok(i.jump, "a gamepad button sent as key code 400 jumps")
    input.process_event(MojoInputEvent(KEY, 400, UP, 0, 0.0, 0.0))
    input.process_event(MojoInputEvent(AXIS, 0, 3, 0, -1.0, 0.0))  # axis 0 of device 3, the on-screen pad
    i = frame(ctl, input)
    c.ok(i.right == -1, "the on-screen pad's stick (device 3) moves left")
    input.process_event(MojoInputEvent(AXIS, 0, 3, 0, 0.0, 0.0))

    # focus is lost while W is held: the key-up never arrives
    input.release_all()
    i = frame(ctl, input)
    c.ok(i.forward == 0 and i.right == 0 and not i.jump, "after a focus loss nothing is held")

    # a pointer cancel (#203) through the host's event path: InputState sees an up, the frame sees a cancel, the next frame none
    var times = InputTimes()
    var pin = InputState()
    pin.process_event(MojoInputEvent(CURSOR, 0, 0, 0, 100.0, 50.0))
    pin.process_event(MojoInputEvent(BUTTON, 0, times.record(BUTTON, 0, DOWN, 4.0), 0, 100.0, 50.0))
    var p0 = pointer_state(pin, 200.0, 100.0, times)
    c.ok(p0.pressed and p0.down and p0.press_ms == 4.0 and p0.nx() == 0.5 and p0.ny() == 0.5, "mouse down at (100, 50) of 200 x 100, 4 ms in")
    pin.begin_frame()
    times.clear()
    var act = times.record(BUTTON, 0, ACTION_CANCEL, 9.0)
    pin.process_event(MojoInputEvent(BUTTON, 0, act, 0, 100.0, 50.0))
    var p1 = pointer_state(pin, 200.0, 100.0, times)
    c.ok(act == UP and p1.released and not p1.down and p1.cancelled, "cancel: released, not held, and marked cancelled")
    pin.begin_frame()
    times.clear()
    c.ok(not pointer_state(pin, 200.0, 100.0, times).cancelled, "the mark lasts one frame")

    print("input_path:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("input_path: " + String(c.failed) + " checks failed")
