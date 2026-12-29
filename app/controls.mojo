"""Shell side of the controls: read `InputState` (filled by `app_input`) into the device-free `InputFrame`.

Which key does what is the action map's business (`game/action_map.mojo`, `game/data/demo.actions`): this file only
copies every key, mouse button and axis the frame saw. Gamepad and on-screen pad buttons arrive as key codes from
`PAD_BUTTON_BASE` up (shell/web/pad.ts), their sticks as `AXIS` events."""
from game.action_map import AXIS_DEVICES, InputFrame, MAX_AXES, MAX_KEYS, MAX_MOUSE
from game.game_input import PointerState
from wgpu.rendercanvas.input import InputState

comptime KEY_F2: Int32 = 291  # opens the game's overlay panel (GameMode.overlay)
comptime KEY_F3: Int32 = 292  # shows the frame-time overlay (app/perf_overlay.mojo)
comptime KEY_GRAVE: Int32 = 96  # ` opens and closes the in-game console (game/console.mojo; not in a release build)
comptime KEY_F8: Int32 = 297  # in photo mode: capture a PNG at the capture size (game/photo_camera.mojo)
comptime KEY_F9: Int32 = 298  # enters and leaves photo mode
comptime KEY_ENTER: Int32 = 257
comptime KEY_BACKSPACE: Int32 = 259
comptime KEY_E: Int32 = 69  # photo mode: up
comptime KEY_Q: Int32 = 81  # photo mode: down
comptime KEY_Z: Int32 = 90  # photo mode: zoom in (longer focal length)
comptime KEY_X: Int32 = 88  # photo mode: zoom out
comptime MOUSE_LEFT: Int32 = 0


def read_frame(input: InputState) -> InputFrame:
    var f = InputFrame()
    for k in range(MAX_KEYS):
        if input.is_key_pressed(Int32(k)):
            f.down[k] = True
        if input.is_key_just_pressed(Int32(k)):
            f.edge[k] = True
    for b in range(MAX_MOUSE):
        f.mouse_down[b] = input.is_mouse_button_pressed(Int32(b))
        f.mouse_edge[b] = input.is_mouse_button_just_pressed(Int32(b))
    for d in range(AXIS_DEVICES):
        for a in range(MAX_AXES):
            f.axes[d * MAX_AXES + a] = input.get_axis(Int32(d), Int32(a))
    f.mouse_dx = input.mouse_dx
    f.mouse_dy = input.mouse_dy
    return f^


comptime EV_KEY: Int32 = 1  # shell/web/keys.ts EV
comptime EV_MOUSE_BUTTON: Int32 = 2
comptime ACTION_UP: Int32 = 0  # shell/web/keys.ts ACTION
comptime ACTION_DOWN: Int32 = 1
comptime ACTION_CANCEL: Int32 = 3  # a press the platform took away (pointercancel): InputState sees an up, the frame a cancel


struct InputTimes(Movable):
    """When in the frame's window of input each key and mouse button first went down, in ms (-1 = not this frame, or the
    shell sent no time), and how far the pointer had moved in the frame when a button went down. `app_input` and
    `app_input_at` record them; the frame copies them into its `InputFrame` and clears them where the key edges end."""
    var key_ms: List[Float64]
    var mouse_ms: List[Float64]
    var mouse_cancel: List[Bool]  # per mouse button: its release this frame was a cancel
    var press_dx: List[Float64]  # per mouse button: the pointer's movement in this frame before its first press
    var press_dy: List[Float64]

    def __init__(out self):
        self.key_ms = List[Float64](length=MAX_KEYS, fill=-1.0)
        self.mouse_ms = List[Float64](length=MAX_MOUSE, fill=-1.0)
        self.mouse_cancel = List[Bool](length=MAX_MOUSE, fill=False)
        self.press_dx = List[Float64](length=MAX_MOUSE, fill=0.0)
        self.press_dy = List[Float64](length=MAX_MOUSE, fill=0.0)

    def record(mut self, kind: Int32, key: Int32, action: Int32, t_ms: Float64) -> Int32:
        """Note the event's time and a cancel; returns the action to give InputState (a cancel is an up there). A press keeps
        the time of the first down of the frame (a key pressed twice in one frame is one edge)."""
        var k = Int(key)
        if action == ACTION_CANCEL:
            if kind == EV_MOUSE_BUTTON and k >= 0 and k < MAX_MOUSE:
                self.mouse_cancel[k] = True
            return ACTION_UP
        if action != ACTION_DOWN or t_ms < 0.0:
            return action
        if kind == EV_KEY and k >= 0 and k < MAX_KEYS and self.key_ms[k] < 0.0:
            self.key_ms[k] = t_ms
        elif kind == EV_MOUSE_BUTTON and k >= 0 and k < MAX_MOUSE and self.mouse_ms[k] < 0.0:
            self.mouse_ms[k] = t_ms
        return action

    def note_press(mut self, input: InputState, kind: Int32, key: Int32, action: Int32):
        """Before `input` takes the event: a button that goes down, not held at any earlier time of this frame, starts its
        drag here, so what the pointer moved in the frame up to now (a tap far from the last one) is not the drag's."""
        var k = Int(key)
        if kind != EV_MOUSE_BUTTON or action != ACTION_DOWN or k < 0 or k >= MAX_MOUSE:
            return
        if input.is_mouse_button_pressed(key) or input.is_mouse_button_just_pressed(key) or input.is_mouse_button_just_released(key):
            return
        self.press_dx[k] = input.mouse_dx
        self.press_dy[k] = input.mouse_dy

    def earliest_ms(self) -> Float64:
        """The time of the frame's first press of any key or button, -1 when none came with a time."""
        var best = -1.0
        for k in range(MAX_KEYS):
            if self.key_ms[k] >= 0.0 and (best < 0.0 or self.key_ms[k] < best):
                best = self.key_ms[k]
        for b in range(MAX_MOUSE):
            if self.mouse_ms[b] >= 0.0 and (best < 0.0 or self.mouse_ms[b] < best):
                best = self.mouse_ms[b]
        return best

    def apply(self, mut f: InputFrame):
        for k in range(MAX_KEYS):
            f.edge_ms[k] = self.key_ms[k]
        for b in range(MAX_MOUSE):
            f.mouse_edge_ms[b] = self.mouse_ms[b]
            f.mouse_press_dx[b] = self.press_dx[b]
            f.mouse_press_dy[b] = self.press_dy[b]

    def clear(mut self):
        for k in range(MAX_KEYS):
            self.key_ms[k] = -1.0
        for b in range(MAX_MOUSE):
            self.mouse_ms[b] = -1.0
            self.mouse_cancel[b] = False
            self.press_dx[b] = 0.0
            self.press_dy[b] = 0.0


def pointer_state(input: InputState, width: Float64, height: Float64, times: InputTimes) -> PointerState:
    """The primary pointer (mouse button 0) of this frame, in canvas pixels."""
    var p = PointerState()
    p.x = input.mouse_x
    p.y = input.mouse_y
    p.width = width
    p.height = height
    p.down = input.is_mouse_button_pressed(MOUSE_LEFT)
    p.pressed = input.is_mouse_button_just_pressed(MOUSE_LEFT)
    p.released = input.is_mouse_button_just_released(MOUSE_LEFT)
    if p.pressed:
        p.press_ms = times.mouse_ms[0] if times.mouse_ms[0] >= 0.0 else 0.0
    p.cancelled = times.mouse_cancel[0]
    return p


def typed_text(input: InputState) -> String:
    """The characters of the keys that went down this frame, for the console's line editor: letters (lower case),
    digits, space, minus and full stop, in key-code order. Key codes are GLFW's (shell/web/keys.ts)."""
    var out = String()
    for k in range(32, 91):
        if not input.is_key_just_pressed(Int32(k)):
            continue
        if k >= 65 and k <= 90:
            out += chr(k + 32)
        elif (k >= 48 and k <= 57) or k == 32 or k == 45 or k == 46:
            out += chr(k)
    return out^
