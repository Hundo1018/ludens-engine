"""Input actions by intent (ludens-engine #117). Format and rules: `docs/input.md`. Standard library only.

A game reads *actions* (`jump`, `move`, `look`), never keys. An action map is a text asset:

    ludens-actions 1
    action jump button buffer_ms=100
    action move stick deadzone=0.2 curve=1.5
    action look look
    bind jump key:Space
    bind jump pad:b0
    bind move.up key:KeyW
    bind move.x pad:a0
    bind move.y -pad:a1

Kinds: `button` (held, pressed, released; optional `buffer_ms`), `stick` (a 2-D value, x to the right, y up or forward) and
`look` (a 2-D camera turn in pixels). Sources (`device:code`), by physical position, so an AZERTY board that sends the
code of the key at W's place moves the same as QWERTY:

    key:KeyW  key:Space  key:ArrowUp   keyboard, by DOM `KeyboardEvent.code` name
    mouse:0                            mouse button (0 left, 1 right, 2 middle)
    mouse:drag0                        look only: pointer movement while that button is held
    pad:b0  pad:a0                     any gamepad: button, axis (W3C standard mapping, y is down)
    vpad:b0  vpad:a0                   the on-screen pad, same numbering
    -pad:a1                            a leading `-` negates an axis

Slots: a button has `main`; a stick has `up down left right` (digital) and `x y` (analog); a look has `main`.

Wire format: a keyboard key is its GLFW code (`InputState` key), a mouse button its index, an axis an `AXIS` event
(`InputState.get_axis(device, axis)`), and a gamepad button `b` of device `d` the key code `PAD_BUTTON_BASE + PAD_BUTTON_STRIDE * d + b`
(so a button press is a key edge with `is_key_just_pressed`). Devices 0 to 2 are gamepads, 3 is the on-screen pad.

Analog values of a stick go through a radial dead zone and a response curve: with m = |v| (the stick's length, 0..1),
m <= deadzone gives 0, otherwise ((m - deadzone) / (1 - deadzone))^curve, in the direction of v. Digital keys give the
unit steps (-1, 0, 1) as they always did (two keys held is (1, 1), not normalised) and the larger of the digital and
the analog vector is used. `Rebinding`: `rebind` refuses a source another slot holds unless told to take it from there.
A profile (`ludens-profile 1`, `set <action>.<slot> <sources...>` rows) is the bindings a player changed; `load_profile`
puts them over the defaults."""
from std.math import sqrt, pow


enum ActionKind(Equatable, ImplicitlyCopyable, Writable):
    """What an action gives the game; `word()` is the word in an action file."""

    case button
    case stick
    case look

    def word(self) -> String:
        match self:
            case .button:
                return "button"
            case .stick:
                return "stick"
            case .look:
                return "look"


enum InputDevice(Equatable, ImplicitlyCopyable, Writable):
    """The device a source is on; `word()` is its word in a source."""

    case key
    case mouse
    case pad  # any real gamepad
    case vpad  # the on-screen pad

    def word(self) -> String:
        match self:
            case .key:
                return "key"
            case .mouse:
                return "mouse"
            case .pad:
                return "pad"
            case .vpad:
                return "vpad"

    def code(self) -> Int:
        match self:
            case .key:
                return 0
            case .mouse:
                return 1
            case .pad:
                return 2
            case .vpad:
                return 3

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .key
            case 1:
                return .mouse
            case 2:
                return .pad
            case 3:
                return .vpad
            case _:
                raise Error(String("input device ", code))


enum Slot(Equatable, ImplicitlyCopyable, Writable):
    """The part of an action a source feeds; `word()` is the word after the dot in `move.up`."""

    case main  # the only slot of a button and of a look
    case up
    case down
    case left
    case right
    case x
    case y

    def word(self) -> String:
        match self:
            case .main:
                return "main"
            case .up:
                return "up"
            case .down:
                return "down"
            case .left:
                return "left"
            case .right:
                return "right"
            case .x:
                return "x"
            case .y:
                return "y"

comptime MAX_KEYS = 512
comptime MAX_MOUSE = 8
comptime GAMEPADS = 3  # devices 0..2; device 3 is the on-screen pad
comptime VPAD_DEVICE = 3
comptime AXIS_DEVICES = 4
comptime MAX_AXES = 8
comptime PAD_BUTTON_BASE = 400
comptime PAD_BUTTON_STRIDE = 20  # buttons per device: 400 + 20 * 3 + 19 = 479 < MAX_KEYS
comptime BUTTON_AXIS_THRESHOLD = 0.5  # an axis bound to a button counts as held past this
comptime PROFILE_HEADER = "ludens-profile 1"
comptime MAP_HEADER = "ludens-actions 1"


enum Trigger(Equatable, ImplicitlyCopyable, Writable):
    """How a button action reads its sources; `word()` is the word in an action file."""

    case press  # down while held (the default)
    case hold  # down once held for hold_ms
    case double  # down from a second press within window_ms of the first, while that press is held
    case toggle  # each press flips down

    def word(self) -> String:
        match self:
            case .press:
                return "press"
            case .hold:
                return "hold"
            case .double:
                return "double"
            case .toggle:
                return "toggle"


comptime HOLD_MS_DEFAULT = 300.0
comptime WINDOW_MS_DEFAULT = 250.0
comptime FRAME_MS_DEFAULT = 1000.0 / 60.0


def trigger_of(name: String) -> Optional[Trigger]:
    """The trigger called `name`, or None."""
    for t in [Trigger.press, Trigger.hold, Trigger.double, Trigger.toggle]:
        if t.word() == name:
            return t
    return None


def kind_of(name: String) -> Optional[ActionKind]:
    """The kind of action called `name`, or None."""
    for k in [ActionKind.button, ActionKind.stick, ActionKind.look]:
        if k.word() == name:
            return k
    return None


def _on_off(v: String) raises -> Bool:
    if v == "on":
        return True
    if v == "off":
        return False
    raise Error("`" + v + "` is not on or off")


def _num(v: String) raises -> Float64:
    try:
        return Float64(v)
    except:
        raise Error("`" + v + "` is not a number")


def pad_button_key(device: Int, button: Int) -> Int:
    """The key code a gamepad (or on-screen pad) button is sent as."""
    return PAD_BUTTON_BASE + PAD_BUTTON_STRIDE * device + button


def key_code(name: String) -> Int:
    """The GLFW code of a DOM `KeyboardEvent.code` name, or -1. Same table as shell/web/keys.ts."""
    if name == "Space":
        return 32
    if name == "Escape":
        return 256
    if name == "Enter":
        return 257
    if name == "Tab":
        return 258
    if name == "Backspace":
        return 259
    if name == "ArrowRight":
        return 262
    if name == "ArrowLeft":
        return 263
    if name == "ArrowDown":
        return 264
    if name == "ArrowUp":
        return 265
    if name == "F2":
        return 291
    if name == "F5":
        return 294
    if name == "Delete":
        return 261
    if name == "Home":
        return 268
    if name == "End":
        return 269
    if name == "ShiftLeft":
        return 340
    if name == "ControlLeft":
        return 341
    if name == "AltLeft":
        return 342
    if name == "MetaLeft":
        return 343
    var b = name.as_bytes()
    if len(b) == 4 and name.startswith("Key") and Int(b[3]) >= 65 and Int(b[3]) <= 90:
        return Int(b[3])
    if len(b) == 6 and name.startswith("Digit") and Int(b[5]) >= 48 and Int(b[5]) <= 57:
        return Int(b[5])
    return -1


def key_name(code: Int) -> String:
    """The inverse of `key_code`; "" for a code with no name."""
    if code == 32:
        return "Space"
    if code == 256:
        return "Escape"
    if code == 257:
        return "Enter"
    if code == 258:
        return "Tab"
    if code == 259:
        return "Backspace"
    if code == 262:
        return "ArrowRight"
    if code == 263:
        return "ArrowLeft"
    if code == 264:
        return "ArrowDown"
    if code == 265:
        return "ArrowUp"
    if code == 291:
        return "F2"
    if code == 294:
        return "F5"
    if code == 261:
        return "Delete"
    if code == 268:
        return "Home"
    if code == 269:
        return "End"
    if code == 340:
        return "ShiftLeft"
    if code == 341:
        return "ControlLeft"
    if code == 342:
        return "AltLeft"
    if code == 343:
        return "MetaLeft"
    if code >= 65 and code <= 90:
        return "Key" + chr(code)
    if code >= 48 and code <= 57:
        return "Digit" + chr(code)
    return ""


def slot_of(kind: ActionKind, name: String) -> Optional[Slot]:
    """The slot called `name` on an action of `kind`, or None."""
    if kind != .stick:
        if name == "main":
            return Slot.main
        return None
    for s in [Slot.up, Slot.down, Slot.left, Slot.right, Slot.x, Slot.y]:
        if s.word() == name:
            return s
    return None


def _parse_int(s: String) -> Optional[Int]:
    """A non-negative decimal, or None."""
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > 6:
        return None
    var v = 0
    for i in range(len(b)):
        if Int(b[i]) < 48 or Int(b[i]) > 57:
            return None
        v = v * 10 + Int(b[i]) - 48
    return v


@fieldwise_init
struct Binding(Copyable, ImplicitlyCopyable, Movable):
    """One source: a device, a code (key code, mouse button, pad button or axis index), whether it is an axis (or a
    pointer drag), and the sign an axis is multiplied by."""
    var device: InputDevice
    var code: Int
    var analog: Bool
    var sign: Int

    def same_source(self, o: Binding) -> Bool:
        """The same physical control (a negated axis is the same control)."""
        return self.device == o.device and self.code == o.code and self.analog == o.analog

    def source(self) -> String:
        """The text form: `key:KeyW`, `-pad:a1`."""
        var s = String()
        if self.sign < 0:
            s += "-"
        if self.device == .key:
            return s + "key:" + key_name(self.code)
        if self.device == .mouse:
            return s + ("mouse:drag" if self.analog else "mouse:") + String(self.code)
        var dev = "pad:" if self.device == .pad else "vpad:"
        return s + dev + ("a" if self.analog else "b") + String(self.code)


def action_and_slot(text: String) -> Tuple[String, String]:
    """`<action>[.<slot>]` as its two names; the slot left out is `main`."""
    guard case .some(dot) = text.find(".") else:
        return (text, String("main"))
    return (String(text[byte=:dot]), String(text[byte = dot + 1 :]))


def parse_source(text: String) raises -> Binding:
    """`key:KeyW`, `mouse:0`, `mouse:drag0`, `pad:b0`, `pad:a1`, `vpad:b0`, with an optional leading `-`. Raises for anything else."""
    var s = text
    var sign = 1
    if s.startswith("-"):
        sign = -1
        var tail = String(s[byte=1:])
        s = tail
    guard case .some(colon) = s.find(":") else:
        raise Error("`" + text + "` is not a source: expected device:code, for example key:KeyW")
    var dev = String(s[byte=:colon])
    var rest = String(s[byte = colon + 1 :])
    if dev == "key":
        var c = key_code(rest)
        if c < 0:
            raise Error("`" + rest + "` is not a key name; use a DOM KeyboardEvent.code such as KeyW, Space, ArrowUp")
        if sign < 0:
            raise Error("`" + text + "`: only an axis can be negated")
        return Binding(InputDevice.key, c, False, 1)
    if dev == "mouse":
        if sign < 0:
            raise Error("`" + text + "`: only an axis can be negated")
        if rest.startswith("drag"):
            var d = _parse_int(String(rest[byte=4:])).or_else(MAX_MOUSE)
            if d >= MAX_MOUSE:
                raise Error("`" + text + "`: no such mouse button")
            return Binding(InputDevice.mouse, d, True, 1)
        var m = _parse_int(rest).or_else(MAX_MOUSE)
        if m >= MAX_MOUSE:
            raise Error("`" + text + "`: no such mouse button")
        return Binding(InputDevice.mouse, m, False, 1)
    if dev == "pad" or dev == "vpad":
        var device = InputDevice.pad if dev == "pad" else InputDevice.vpad
        if rest.byte_length() < 2:
            raise Error("`" + text + "`: expected b<number> (button) or a<number> (axis)")
        var kind = String(rest[byte=:1])
        var number = _parse_int(String(rest[byte=1:]))
        if kind == "b":
            var n = number.or_else(PAD_BUTTON_STRIDE)
            if n >= PAD_BUTTON_STRIDE:
                raise Error("`" + text + "`: a pad has buttons 0 to " + String(PAD_BUTTON_STRIDE - 1))
            if sign < 0:
                raise Error("`" + text + "`: only an axis can be negated")
            return Binding(device, n, False, 1)
        if kind == "a":
            var n = number.or_else(MAX_AXES)
            if n >= MAX_AXES:
                raise Error("`" + text + "`: a pad has axes 0 to " + String(MAX_AXES - 1))
            return Binding(device, n, True, sign)
        raise Error("`" + text + "`: expected b<number> (button) or a<number> (axis)")
    raise Error("`" + text + "`: unknown device `" + dev + "`; use key, mouse, pad or vpad")


@fieldwise_init
struct SlotBinding(Copyable, ImplicitlyCopyable, Movable):
    var slot: Slot
    var b: Binding


struct InputFrame(Copyable, Movable):
    """What the devices did this frame, with no device library in the way: `app/controls.read_frame` fills it from
    `InputState`, a test fills it by hand."""
    var down: List[Bool]  # key codes held (gamepad buttons included, as PAD_BUTTON_BASE codes)
    var edge: List[Bool]  # key codes that went down this frame
    var mouse_down: List[Bool]
    var mouse_edge: List[Bool]
    var axes: List[Float64]  # AXIS_DEVICES * MAX_AXES
    var mouse_dx: Float64  # the pointer's movement this frame; its first event ever places it and moves nothing (InputState)
    var mouse_dy: Float64
    var mouse_press_dx: List[Float64]  # per button that went down this frame: the part of mouse_dx from before the press
    var mouse_press_dy: List[Float64]
    var edge_ms: List[Float64]  # per key code: ms into the frame's window of its first press, -1 = none or no time sent
    var mouse_edge_ms: List[Float64]
    var dt_ms: Float64  # the frame's length: hold and double-press timers and input buffers advance by it

    def __init__(out self):
        self.down = List[Bool](length=MAX_KEYS, fill=False)
        self.edge = List[Bool](length=MAX_KEYS, fill=False)
        self.mouse_down = List[Bool](length=MAX_MOUSE, fill=False)
        self.mouse_edge = List[Bool](length=MAX_MOUSE, fill=False)
        self.axes = List[Float64](length=AXIS_DEVICES * MAX_AXES, fill=0.0)
        self.mouse_dx = 0.0
        self.mouse_dy = 0.0
        self.mouse_press_dx = List[Float64](length=MAX_MOUSE, fill=0.0)
        self.mouse_press_dy = List[Float64](length=MAX_MOUSE, fill=0.0)
        self.edge_ms = List[Float64](length=MAX_KEYS, fill=-1.0)
        self.mouse_edge_ms = List[Float64](length=MAX_MOUSE, fill=-1.0)
        self.dt_ms = FRAME_MS_DEFAULT

    def press(mut self, key: Int):
        """Held, and went down this frame."""
        if key >= 0 and key < MAX_KEYS:
            self.down[key] = True
            self.edge[key] = True

    def press_at(mut self, key: Int, ms: Float64):
        """Held, and went down `ms` into this frame's window of input."""
        if key >= 0 and key < MAX_KEYS:
            self.down[key] = True
            self.edge[key] = True
            self.edge_ms[key] = ms

    def hold(mut self, key: Int):
        """Held since an earlier frame."""
        if key >= 0 and key < MAX_KEYS:
            self.down[key] = True

    def tap(mut self, key: Int):
        """Down and up inside the frame: an edge, not held."""
        if key >= 0 and key < MAX_KEYS:
            self.edge[key] = True

    def set_axis(mut self, device: Int, axis: Int, v: Float64):
        if device >= 0 and device < AXIS_DEVICES and axis >= 0 and axis < MAX_AXES:
            self.axes[device * MAX_AXES + axis] = v

    def axis(self, device: Int, axis: Int) -> Float64:
        if device < 0 or device >= AXIS_DEVICES or axis < 0 or axis >= MAX_AXES:
            return 0.0
        return self.axes[device * MAX_AXES + axis]


struct Action(Copyable, Movable):
    var name: String
    var kind: ActionKind
    var deadzone: Float64  # stick only: fraction of full travel that reads as zero
    var curve: Float64  # stick only: exponent applied to the length after the dead zone (1 = linear)
    var buffer_ms: Float64  # button only: how long a press stays pending for the game
    var trigger: Trigger  # button only
    var trigger_default: Trigger
    var hold_ms: Float64  # trigger=hold: how long the button is held before the action is down
    var window_ms: Float64  # trigger=double: the longest gap between the two presses
    var press_at: Float64  # button bound to an axis: the value that presses it ...
    var release_at: Float64  # ... and the value under which it lets go (hysteresis)
    var invert_x: Bool  # look only
    var invert_y: Bool
    var sensitivity: Float64  # look only: pixels are multiplied by it
    var invert_x_default: Bool
    var invert_y_default: Bool
    var sensitivity_default: Float64
    var context: Int  # the context (index into ActionMap.contexts) the action belongs to
    var bindings: List[SlotBinding]
    var defaults: List[SlotBinding]
    # this frame
    var down: Bool
    var pressed: Bool
    var released: Bool
    var x: Float64
    var y: Float64
    var press_ms: Float64  # ms into the frame's window of the press (the earliest bound source's); 0 when no source sent a time; -1 = no press
    # trigger state
    var raw_was: Bool  # the sources were held last frame
    var timer_ms: Float64  # hold: time held; double: time since the first press
    var armed: Bool  # double: a first press is waiting for its second
    var latched: Bool  # held while blocked or since a context change: ignored until let go
    var toggled: Bool
    var second: Bool  # double: the second press is still held
    var buffer: InputBuffer

    def __init__(out self, name: String, kind: ActionKind):
        self.name = name
        self.kind = kind
        self.deadzone = 0.0
        self.curve = 1.0
        self.buffer_ms = 0.0
        self.trigger = Trigger.press
        self.trigger_default = Trigger.press
        self.hold_ms = HOLD_MS_DEFAULT
        self.window_ms = WINDOW_MS_DEFAULT
        self.press_at = BUTTON_AXIS_THRESHOLD
        self.release_at = BUTTON_AXIS_THRESHOLD
        self.invert_x = False
        self.invert_y = False
        self.sensitivity = 1.0
        self.invert_x_default = False
        self.invert_y_default = False
        self.sensitivity_default = 1.0
        self.context = 0
        self.bindings = List[SlotBinding]()
        self.defaults = List[SlotBinding]()
        self.down = False
        self.pressed = False
        self.released = False
        self.x = 0.0
        self.y = 0.0
        self.press_ms = -1.0
        self.raw_was = False
        self.timer_ms = 0.0
        self.armed = False
        self.latched = False
        self.toggled = False
        self.second = False
        self.buffer = InputBuffer()

    def clear_state(mut self):
        """Nothing held, no timer, no pending press: what an action is while a context blocks it."""
        self.down = False
        self.pressed = False
        self.released = False
        self.x = 0.0
        self.y = 0.0
        self.press_ms = -1.0
        self.timer_ms = 0.0
        self.armed = False
        self.toggled = False
        self.second = False
        self.buffer = InputBuffer()


@fieldwise_init
struct InputContext(Copyable, Movable):
    """A set of actions that are live together (`context menu over=gameplay block=move,look`). Pushed over others, it blocks the
    actions of the contexts under it that `block` names (`*` = all of them)."""
    var name: String
    var over: String  # the context that must be on the stack when this one is pushed ("" = any)
    var block: List[String]
    var block_all: Bool


def _set_attr(contexts: List[InputContext], mut a: Action, key: String, val: String, kind_name: String) raises:
    var kind = a.kind
    if key == "context":
        var c = -1
        for i in range(1, len(contexts)):
            if contexts[i].name == val:
                c = i
        if c < 1:
            raise Error("`" + val + "` is not a context defined above")
        a.context = c
    elif key == "deadzone" and kind == .stick:
        var f = _num(val)
        if f < 0.0 or f >= 1.0:
            raise Error("deadzone is 0 up to (not including) 1")
        a.deadzone = f
    elif key == "curve" and kind == .stick:
        var f = _num(val)
        if f <= 0.0:
            raise Error("curve is an exponent above 0")
        a.curve = f
    elif key == "buffer_ms" and kind == .button:
        var f = _num(val)
        if f < 0.0 or f > 1000.0:
            raise Error("buffer_ms is 0 to 1000")
        a.buffer_ms = f
    elif key == "trigger" and kind == .button:
        guard case .some(t) = trigger_of(val) else:
            raise Error("trigger is press, hold, double or toggle, not `" + val + "`")
        a.trigger = t
    elif key == "hold_ms" and kind == .button:
        var f = _num(val)
        if f < 0.0 or f > 10000.0:
            raise Error("hold_ms is 0 to 10000")
        a.hold_ms = f
    elif key == "window_ms" and kind == .button:
        var f = _num(val)
        if f <= 0.0 or f > 2000.0:
            raise Error("window_ms is above 0, up to 2000")
        a.window_ms = f
    elif (key == "press" or key == "release") and kind == .button:
        var f = _num(val)
        if f <= 0.0 or f >= 1.0:
            raise Error(key + " is an axis value above 0 and below 1")
        if key == "press":
            a.press_at = f
            if a.release_at > f:
                a.release_at = f
        else:
            if f > a.press_at:
                raise Error("release (" + val + ") must not be above press (" + String(a.press_at) + ")")
            a.release_at = f
    elif (key == "invert_x" or key == "invert_y") and kind == .look:
        if key == "invert_x":
            a.invert_x = _on_off(val)
        else:
            a.invert_y = _on_off(val)
    elif key == "sensitivity" and kind == .look:
        var f = _num(val)
        if f <= 0.0 or f > 20.0:
            raise Error("sensitivity is above 0, up to 20")
        a.sensitivity = f
    else:
        raise Error("`" + key + "` is not an attribute of a " + kind_name)


def shape_stick(x: Float64, y: Float64, deadzone: Float64, curve: Float64) -> Tuple[Float64, Float64]:
    """Radial dead zone and response curve of an analog vector (length 0..1 is full travel; longer is clamped to 1)."""
    var m = sqrt(x * x + y * y)
    if m <= deadzone or m == 0.0:
        return (0.0, 0.0)
    if m > 1.0:
        m = 1.0
    var span = 1.0 - deadzone
    var t = (m - deadzone) / span if span > 0.0 else 1.0
    var out = pow(t, curve) if curve != 1.0 else t
    var len = sqrt(x * x + y * y)
    return (x / len * out, y / len * out)


struct ActionMap(Copyable, Movable):
    var actions: List[Action]
    var key_labels: List[String]  # layout labels: "KeyW=Z" pairs a shell can fill from the keyboard layout map
    var _prev_axis_down: List[Bool]  # per action: the last frame's held state, for axis-bound buttons
    var contexts: List[InputContext]  # declared contexts; without `context` rows one implicit context ""
    var stack: List[Int]  # the live contexts, bottom first; the first declared one is always at the bottom

    def __init__(out self):
        self.actions = List[Action]()
        self.key_labels = List[String]()
        self._prev_axis_down = List[Bool]()
        self.contexts = List[InputContext]()
        self.contexts.append(InputContext("", "", List[String](), False))
        self.stack = List[Int]()
        self.stack.append(0)

    # ------------------------------------------------------------------ contexts
    def context_index(self, name: String) -> Optional[Int]:
        for i in range(len(self.contexts)):
            if self.contexts[i].name == name:
                return i
        return None

    def context(self) -> String:
        """The name of the context on top of the stack."""
        return self.contexts[self.stack[len(self.stack) - 1]].name

    def push_context(mut self, name: String) raises:
        """Make `name` live on top of the others. Raises for an unknown context, or when its `over` context is not on the stack.
        A button held at the push is ignored until it is let go, in every action, so the press that opened a menu does not also
        act in it."""
        guard case .some(c) = self.context_index(name) else:
            raise Error("no input context `" + name + "`")
        var over = self.contexts[c].over
        if over.byte_length() > 0:
            var oi = self.context_index(over)
            var found = False
            for k in range(len(self.stack)):
                if self.stack[k] == oi:
                    found = True
            if not found:
                raise Error("input context `" + name + "` goes over `" + over + "`, which is not live")
        self.stack.append(c)
        self._latch_held()

    def pop_context(mut self) -> Bool:
        """Take the top context off; False (and nothing changes) when only the bottom one is left."""
        if len(self.stack) <= 1:
            return False
        _ = self.stack.pop()
        self._latch_held()
        return True

    def _latch_held(mut self):
        for i in range(len(self.actions)):
            if self.actions[i].kind == .button and self.actions[i].raw_was:
                self.actions[i].latched = True

    def active(self, i: Int) -> Bool:
        """Action `i` is live: its context is on the stack and no context above it blocks it."""
        var ctx = self.actions[i].context
        var at = -1
        for k in range(len(self.stack)):
            if self.stack[k] == ctx:
                at = k
        if at < 0:
            return False
        for k in range(at + 1, len(self.stack)):
            ref c = self.contexts[self.stack[k]]
            if c.block_all:
                return False
            for b in range(len(c.block)):
                if c.block[b] == self.actions[i].name:
                    return False
        return True

    # ------------------------------------------------------------------ input buffer
    def take(mut self, name: String) -> Bool:
        """True once per press of a button action while its `buffer_ms` window is open (a press in an earlier frame still counts
        until the window ends); consumes it."""
        guard case .some(i) = self.index(name) else:
            return False
        return self.actions[i].buffer.take()

    def buffered(self, name: String) -> Bool:
        """A press of the action is pending in its buffer (what `take` would answer, without consuming it)."""
        guard case .some(i) = self.index(name) else:
            return False
        return self.actions[i].buffer.live()

    # ------------------------------------------------------------------ lookup
    def index(self, name: String) -> Optional[Int]:
        for i in range(len(self.actions)):
            if self.actions[i].name == name:
                return i
        return None

    def down(self, name: String) -> Bool:
        guard case .some(i) = self.index(name) else:
            return False
        return self.actions[i].down

    def pressed(self, name: String) -> Bool:
        guard case .some(i) = self.index(name) else:
            return False
        return self.actions[i].pressed

    def released(self, name: String) -> Bool:
        guard case .some(i) = self.index(name) else:
            return False
        return self.actions[i].released

    def x(self, name: String) -> Float64:
        guard case .some(i) = self.index(name) else:
            return 0.0
        return self.actions[i].x

    def y(self, name: String) -> Float64:
        guard case .some(i) = self.index(name) else:
            return 0.0
        return self.actions[i].y

    def buffer_ms(self, name: String) -> Float64:
        guard case .some(i) = self.index(name) else:
            return 0.0
        return self.actions[i].buffer_ms

    def press_ms(self, name: String) -> Float64:
        """When in this frame's window of input the action went down, in ms; -1 when it did not."""
        guard case .some(i) = self.index(name) else:
            return -1.0
        return self.actions[i].press_ms

    # ------------------------------------------------------------------ per frame
    def _held(self, b: Binding, f: InputFrame) -> Bool:
        if b.device == .key:
            return f.down[b.code]
        if b.device == .mouse:
            return f.mouse_down[b.code]
        var dev = 0 if b.device == .pad else VPAD_DEVICE
        if b.analog:
            return self._analog(b, f) > BUTTON_AXIS_THRESHOLD  # any gamepad, like a stick's axis
        return f.down[pad_button_key(dev, b.code)] or (b.device == .pad and _any_pad_button(f, b.code))

    def _edge(self, b: Binding, f: InputFrame) -> Bool:
        if b.device == .key:
            return f.edge[b.code]
        if b.device == .mouse:
            return f.mouse_edge[b.code]
        if b.analog:
            return False  # an axis edge needs last frame's value; `update` derives it from `down`
        var dev = 0 if b.device == .pad else VPAD_DEVICE
        if f.edge[pad_button_key(dev, b.code)]:
            return True
        if b.device == .pad:
            for d in range(1, GAMEPADS):
                if f.edge[pad_button_key(d, b.code)]:
                    return True
        return False

    def _edge_ms(self, b: Binding, f: InputFrame) -> Float64:
        """The time of a source's press this frame, -1 when it sent none."""
        if b.device == .key:
            return f.edge_ms[b.code] if f.edge[b.code] else -1.0
        if b.device == .mouse:
            return f.mouse_edge_ms[b.code] if f.mouse_edge[b.code] else -1.0
        if b.analog:
            return -1.0
        var best = -1.0
        var devs = GAMEPADS if b.device == .pad else 1
        for d in range(devs):
            var k = pad_button_key(d if b.device == .pad else VPAD_DEVICE, b.code)
            if f.edge[k] and f.edge_ms[k] >= 0.0 and (best < 0.0 or f.edge_ms[k] < best):
                best = f.edge_ms[k]
        return best

    def _analog(self, b: Binding, f: InputFrame) -> Float64:
        """The value of an axis binding: the largest in magnitude over the gamepads for `pad`, signed."""
        if b.device == .vpad:
            return Float64(b.sign) * f.axis(VPAD_DEVICE, b.code)
        var best = 0.0
        for d in range(GAMEPADS):
            var v = f.axis(d, b.code)
            if abs(v) > abs(best):
                best = v
        return Float64(b.sign) * best

    def update(mut self, f: InputFrame):
        """Evaluate every action against this frame's input."""
        while len(self._prev_axis_down) < len(self.actions):
            self._prev_axis_down.append(False)
        for i in range(len(self.actions)):
            var kind = self.actions[i].kind
            if kind == .button:
                var held = False
                var edge = False
                var axis_held = False
                var at = -1.0
                var axis_prev = self._prev_axis_down[i]
                for s in range(len(self.actions[i].bindings)):
                    var b = self.actions[i].bindings[s].b
                    if b.analog and b.device != .mouse:
                        # hysteresis: pressed past press_at, let go under release_at (both 0.5 by default)
                        var v = self._analog(b, f)
                        var on = v >= self.actions[i].release_at if axis_prev else v > self.actions[i].press_at
                        if axis_prev and self.actions[i].release_at == self.actions[i].press_at:
                            on = v > self.actions[i].press_at  # the single threshold of before: strictly above it
                        if on:
                            held = True
                            axis_held = True
                    elif self._held(b, f):
                        held = True
                    if self._edge(b, f):
                        edge = True
                        var t = self._edge_ms(b, f)
                        if t >= 0.0 and (at < 0.0 or t < at):
                            at = t
                var raw_was = self.actions[i].raw_was
                if axis_held and not axis_prev and not raw_was:
                    edge = True
                self._prev_axis_down[i] = axis_held
                self.actions[i].raw_was = held
                self._step_button(i, held, edge or (held and not raw_was), at, f.dt_ms)
            elif kind == .stick:
                var up = False
                var dn = False
                var lf = False
                var rt = False
                var ax = 0.0
                var ay = 0.0
                for s in range(len(self.actions[i].bindings)):
                    var sb = self.actions[i].bindings[s]
                    if sb.slot == .x:
                        var v = self._analog(sb.b, f)
                        if abs(v) > abs(ax):
                            ax = v
                    elif sb.slot == .y:
                        var v = self._analog(sb.b, f)
                        if abs(v) > abs(ay):
                            ay = v
                    elif self._held(sb.b, f):
                        if sb.slot == .up:
                            up = True
                        elif sb.slot == .down:
                            dn = True
                        elif sb.slot == .left:
                            lf = True
                        elif sb.slot == .right:
                            rt = True
                if not self.active(i):
                    self.actions[i].clear_state()
                    continue
                var dx = (1.0 if rt else 0.0) - (1.0 if lf else 0.0)
                var dy = (1.0 if up else 0.0) - (1.0 if dn else 0.0)
                var shaped = shape_stick(ax, ay, self.actions[i].deadzone, self.actions[i].curve)
                var dm = dx * dx + dy * dy
                var am = shaped[0] * shaped[0] + shaped[1] * shaped[1]
                if am > dm:
                    self.actions[i].x = shaped[0]
                    self.actions[i].y = shaped[1]
                else:
                    self.actions[i].x = dx
                    self.actions[i].y = dy
                self.actions[i].down = self.actions[i].x != 0.0 or self.actions[i].y != 0.0
                self.actions[i].pressed = False
                self.actions[i].released = False
            else:
                var drag = -1  # the held button that drags: one held since an earlier frame before one pressed in this one
                for s in range(len(self.actions[i].bindings)):
                    var b = self.actions[i].bindings[s].b
                    if b.device == .mouse and b.analog and f.mouse_down[b.code] and (drag < 0 or not f.mouse_edge[b.code]):
                        drag = b.code
                if drag >= 0 and self.active(i):
                    # what the pointer moved before the press (a tap far from the last one) is not part of the drag
                    var mx = f.mouse_dx - f.mouse_press_dx[drag]
                    var my = f.mouse_dy - f.mouse_press_dy[drag]
                    var sx = -self.actions[i].sensitivity if self.actions[i].invert_x else self.actions[i].sensitivity
                    var sy = -self.actions[i].sensitivity if self.actions[i].invert_y else self.actions[i].sensitivity
                    self.actions[i].x = mx * sx if sx != 1.0 else mx
                    self.actions[i].y = my * sy if sy != 1.0 else my
                else:
                    self.actions[i].x = 0.0
                    self.actions[i].y = 0.0

    def _step_button(mut self, i: Int, held: Bool, raw_pressed: Bool, at: Float64, dt_ms: Float64):
        """The trigger of button action `i`, from its sources' held state and press edge this frame."""
        var live = self.active(i)
        ref a = self.actions[i]
        var was = a.down
        a.buffer.age(dt_ms)
        if not live:
            a.clear_state()
            a.released = was
            a.latched = held  # a press made while blocked does not act once unblocked, until it is let go
            return
        if a.latched:
            if held:
                a.down = False
                a.pressed = False
                a.released = was
                a.x = 0.0
                a.press_ms = -1.0
                return
            a.latched = False
        var down = held
        var pressed = raw_pressed
        if a.trigger == .hold:
            if raw_pressed:
                a.timer_ms = 0.0
            elif held:
                a.timer_ms += dt_ms
            down = held and a.timer_ms >= a.hold_ms - 1e-6  # 12 frames of 1000 / 60 ms are 200 ms, not 199.99999
            pressed = down and not was
        elif a.trigger == .double:
            if a.armed:
                a.timer_ms += dt_ms
            pressed = False
            if raw_pressed:
                if a.armed and a.timer_ms <= a.window_ms:
                    pressed = True
                    a.armed = False
                    a.second = True
                else:
                    a.armed = True
                    a.timer_ms = 0.0
            elif a.armed and a.timer_ms > a.window_ms:
                a.armed = False
            if not held:
                a.second = False
            down = a.second
        elif a.trigger == .toggle:
            if raw_pressed:
                a.toggled = not a.toggled
            down = a.toggled
            pressed = down and not was
        a.down = down
        a.pressed = pressed
        a.released = was and not down
        a.x = 1.0 if down else 0.0
        if pressed:
            a.press_ms = (at if at >= 0.0 else 0.0) if raw_pressed else 0.0
            a.buffer.press(a.buffer_ms)
        else:
            a.press_ms = -1.0

    def release_all(mut self):
        """Focus was lost: nothing is held any more."""
        for i in range(len(self.actions)):
            self.actions[i].down = False
            self.actions[i].pressed = False
            self.actions[i].released = False
            self.actions[i].x = 0.0
            self.actions[i].y = 0.0
            self.actions[i].press_ms = -1.0
            self.actions[i].raw_was = False
            self.actions[i].timer_ms = 0.0
            self.actions[i].armed = False
            self.actions[i].second = False
            self.actions[i].latched = False

    # ------------------------------------------------------------------ parsing
    @staticmethod
    def parse(text: String) raises -> ActionMap:
        """Parse an action map. Every error names the line: `demo.actions:7: ...` (the caller prefixes the file name)."""
        var m = ActionMap()
        var lines = List(text.split("\n"))
        var first = True
        for n in range(len(lines)):
            var line = String(lines[n].strip())
            line = String(String(line[byte = : line.find("#").or_else(line.byte_length())]).strip())
            if line.byte_length() == 0:
                continue
            var ln = String(n + 1)
            if first:
                first = False
                if line != MAP_HEADER:
                    raise Error(ln + ": the first row must be `" + MAP_HEADER + "`")
                continue
            var w = List[String]()
            for p in line.split():
                w.append(String(p))
            if w[0] == "action":
                if len(w) < 3:
                    raise Error(ln + ": expected `action <name> <button|stick|look> [key=value ...]`")
                if m.index(w[1]) is not None:
                    raise Error(ln + ": action `" + w[1] + "` is defined twice")
                guard case .some(kind) = kind_of(w[2]) else:
                    raise Error(ln + ": the kind of `" + w[1] + "` is `" + w[2] + "`; use button, stick or look")
                var a = Action(w[1], kind)
                a.context = 0 if len(m.contexts) == 1 else 1  # the first declared context, else the implicit one
                for k in range(3, len(w)):
                    guard case .some(eq) = w[k].find("=") else:
                        raise Error(ln + ": `" + w[k] + "` is not key=value")
                    var key = String(w[k][byte=:eq])
                    var val = String(w[k][byte = eq + 1 :])
                    try:
                        _set_attr(m.contexts, a, key, val, w[2])
                    except e:
                        raise Error(ln + ": " + String(e))
                a.trigger_default = a.trigger
                a.invert_x_default = a.invert_x
                a.invert_y_default = a.invert_y
                a.sensitivity_default = a.sensitivity
                m.actions.append(a^)
            elif w[0] == "context":
                if len(w) < 2:
                    raise Error(ln + ": expected `context <name> [over=<context>] [block=<action>,...|*]`")
                if len(m.actions) > 0:
                    raise Error(ln + ": `context` rows come before the actions")
                if m.context_index(w[1]).or_else(0) >= 1:
                    raise Error(ln + ": context `" + w[1] + "` is defined twice")
                var c = InputContext(w[1], "", List[String](), False)
                for k in range(2, len(w)):
                    if w[k].startswith("over="):
                        c.over = String(w[k][byte=5:])
                        if m.context_index(c.over).or_else(0) < 1:
                            raise Error(ln + ": `" + c.over + "` is not a context defined above")
                    elif w[k].startswith("block="):
                        var list = String(w[k][byte=6:])
                        if list == "*":
                            c.block_all = True
                        else:
                            for nm in list.split(","):
                                c.block.append(String(nm))
                    else:
                        raise Error(ln + ": `" + w[k] + "` is not over=<context> or block=<actions>")
                m.contexts.append(c^)
                if len(m.contexts) == 2:
                    m.stack[0] = 1  # the first declared context is the bottom one
            elif w[0] == "bind":
                if len(w) != 3:
                    raise Error(ln + ": expected `bind <action>[.<slot>] <source>`")
                var an, sn = action_and_slot(w[1])
                guard case .some(ai) = m.index(an) else:
                    raise Error(ln + ": `" + an + "` is not an action; define it with `action` above")
                guard case .some(slot) = slot_of(m.actions[ai].kind, sn) else:
                    raise Error(ln + ": `" + sn + "` is not a slot of `" + an + "`")
                var b: Binding
                try:
                    b = parse_source(w[2])
                except e:
                    raise Error(ln + ": " + String(e))
                m._check_fits(ai, slot, b, ln)
                m.actions[ai].bindings.append(SlotBinding(slot, b))
            else:
                raise Error(ln + ": `" + w[0] + "` is not `context`, `action` or `bind`")
        if first:
            raise Error("empty: the first row must be `" + MAP_HEADER + "`")
        for c in range(1, len(m.contexts)):
            for b in range(len(m.contexts[c].block)):
                if m.index(m.contexts[c].block[b]) is None:
                    raise Error("context `" + m.contexts[c].name + "` blocks `" + m.contexts[c].block[b] + "`, which is not an action")
        for i in range(len(m.actions)):
            m.actions[i].defaults = m.actions[i].bindings.copy()
        return m^

    def _check_fits(self, ai: Int, slot: Slot, b: Binding, ln: String) raises:
        """A source must suit its slot: digital slots take buttons and keys, `x` / `y` take axes, `look` takes a drag, a
        button takes a digital source or an axis."""
        var kind = self.actions[ai].kind
        if kind == .stick:
            if (slot == .x or slot == .y) and not b.analog:
                raise Error(ln + ": slot `" + slot.word() + "` takes an axis (pad:a0), not `" + b.source() + "`")
            if slot != .x and slot != .y and b.analog:
                raise Error(ln + ": slot `" + slot.word() + "` takes a key or button, not `" + b.source() + "`")
        elif kind == .look:
            if not (b.device == .mouse and b.analog):
                raise Error(ln + ": a look action takes mouse:drag<n>, not `" + b.source() + "`")
        else:
            if b.device == .mouse and b.analog:
                raise Error(ln + ": mouse:drag is for a look action")

    # ------------------------------------------------------------------ rebinding
    def conflicts(self, action: String, slot: Slot, b: Binding) -> List[String]:
        """The `action.slot` names (other than `action.slot` itself) that already use the control `b`."""
        var out = List[String]()
        var ai = self.index(action)
        for i in range(len(self.actions)):
            for s in range(len(self.actions[i].bindings)):
                var sb = self.actions[i].bindings[s]
                if i == ai and sb.slot == slot:
                    continue
                if sb.b.same_source(b):
                    var nm = self.actions[i].name + "." + sb.slot.word()
                    var seen = False
                    for k in range(len(out)):
                        if out[k] == nm:
                            seen = True
                    if not seen:
                        out.append(nm)
        return out^

    def rebind(mut self, action: String, slot: Slot, b: Binding, take: Bool = False) raises -> List[String]:
        """Bind the control `b` to `action.slot`, replacing what that slot had on the same device. Returns the
        slots that already used `b`: with `take` False nothing changes and the list says why; with `take` True the
        control is removed from them and bound here. An empty list means the binding was applied (and nothing else changed)."""
        guard case .some(ai) = self.index(action) else:
            raise Error("no action `" + action + "`")
        self._check_fits(ai, slot, b, "rebind")
        var clash = self.conflicts(action, slot, b)
        if len(clash) > 0 and not take:
            return clash^
        for i in range(len(self.actions)):
            var kept = List[SlotBinding]()
            for s in range(len(self.actions[i].bindings)):
                var sb = self.actions[i].bindings[s]
                var drop = False
                if i == ai and sb.slot == slot and sb.b.device == b.device:
                    drop = True
                if sb.b.same_source(b) and not (i == ai and sb.slot == slot):
                    drop = True
                if not drop:
                    kept.append(sb)
            self.actions[i].bindings = kept^
        self.actions[ai].bindings.append(SlotBinding(slot, b))
        return List[String]()

    def reset(mut self):
        """Every action back to its default bindings."""
        for i in range(len(self.actions)):
            self.actions[i].bindings = self.actions[i].defaults.copy()

    # ------------------------------------------------------------------ profile
    def profile(self) -> String:
        """The slots whose bindings differ from the defaults, as a profile file. A map still on its defaults gives the header alone."""
        var out = String(PROFILE_HEADER) + "\n"
        for i in range(len(self.actions)):
            var slots = List[Slot]()
            for s in range(len(self.actions[i].bindings)):
                _add_slot(slots, self.actions[i].bindings[s].slot)
            for s in range(len(self.actions[i].defaults)):
                _add_slot(slots, self.actions[i].defaults[s].slot)
            for si in range(len(slots)):
                var now = _sources(self.actions[i].bindings, slots[si])
                var was = _sources(self.actions[i].defaults, slots[si])
                if now != was:
                    var line = "set " + self.actions[i].name + "." + slots[si].word()
                    for k in range(len(now)):
                        line += " " + now[k]
                    out += line + "\n"
        out += self.option_rows()
        return out^

    def option_rows(self) -> String:
        """The player's settings that differ from the map's: `set sprint.trigger toggle`, `set look.invert_y on`, `set look.sensitivity 1.5`."""
        var out = String()
        for i in range(len(self.actions)):
            ref a = self.actions[i]
            if a.trigger != a.trigger_default:
                out += "set " + a.name + ".trigger " + a.trigger.word() + "\n"
            if a.invert_x != a.invert_x_default:
                out += "set " + a.name + ".invert_x " + ("on" if a.invert_x else "off") + "\n"
            if a.invert_y != a.invert_y_default:
                out += "set " + a.name + ".invert_y " + ("on" if a.invert_y else "off") + "\n"
            if a.sensitivity != a.sensitivity_default:
                out += "set " + a.name + ".sensitivity " + String(a.sensitivity) + "\n"
        return out^

    def set_option(mut self, action: String, option: String, value: String) raises:
        """A player's setting on one action: `trigger` (press, hold, double, toggle), `toggle` (on = trigger toggle, off = the
        map's trigger), `invert_x` / `invert_y` (on, off), `sensitivity` (above 0, up to 20). Raises for anything else."""
        guard case .some(ai) = self.index(action) else:
            raise Error("no action `" + action + "`")
        var ctxs = self.contexts.copy()
        ref a = self.actions[ai]
        if option == "toggle" and a.kind == .button:
            a.trigger = Trigger.toggle if _on_off(value) else a.trigger_default
        elif option == "trigger" or option == "invert_x" or option == "invert_y" or option == "sensitivity":
            var kind_name = a.kind.word()
            _set_attr(ctxs, a, option, value, kind_name)
        else:
            raise Error("`" + option + "` is not a setting of `" + action + "`")
        a.toggled = False
        a.timer_ms = 0.0
        a.armed = False

    def reset_options(mut self):
        """Every player setting back to the map's."""
        for i in range(len(self.actions)):
            self.actions[i].trigger = self.actions[i].trigger_default
            self.actions[i].invert_x = self.actions[i].invert_x_default
            self.actions[i].invert_y = self.actions[i].invert_y_default
            self.actions[i].sensitivity = self.actions[i].sensitivity_default

    def load_profile(mut self, text: String) -> List[String]:
        """Put a profile over the current bindings. A row that is wrong (unknown action, slot or source) is skipped and named in
        the result; the rows before and after it still apply. Every good row is applied first and conflicts are looked for after:
        a profile saved after `rebind(..., take=True)` has a row that takes a control from a slot whose own row comes later, and
        the two rows are only consistent together. A control that two slots end up holding is given back: a slot the profile
        did not set wins over one it did, and of two profile rows the later loses (its slot returns to its bindings from before the
        load); the row is named in the result."""
        var problems = List[String]()
        var lines = List(text.split("\n"))
        var first = True
        var before = List[List[SlotBinding]]()
        for i in range(len(self.actions)):
            before.append(self.actions[i].bindings.copy())
        var set_action = List[Int]()  # the profile rows that were applied: action index, slot, line number
        var set_slot = List[Slot]()
        var set_line = List[String]()
        for n in range(len(lines)):
            var line = String(lines[n].strip())
            if line.byte_length() == 0 or line.startswith("#"):
                continue
            var ln = String(n + 1)
            if first:
                first = False
                if line != PROFILE_HEADER:
                    problems.append(ln + ": the first row must be `" + PROFILE_HEADER + "`")
                    return problems^
                continue
            var w = List[String]()
            for p in line.split():
                w.append(String(p))
            if w[0] != "set" or len(w) < 2:
                problems.append(ln + ": expected `set <action>.<slot> <sources...>`")
                continue
            var an, sn = action_and_slot(w[1])
            guard case .some(ai) = self.index(an) else:
                problems.append(ln + ": no action `" + an + "`")
                continue
            if sn == "trigger" or sn == "toggle" or sn == "invert_x" or sn == "invert_y" or sn == "sensitivity":
                if len(w) != 3:
                    problems.append(ln + ": expected `set " + an + "." + sn + " <value>`")
                    continue
                try:
                    self.set_option(an, sn, w[2])
                except e:
                    problems.append(ln + ": " + String(e))
                continue
            guard case .some(slot) = slot_of(self.actions[ai].kind, sn) else:
                problems.append(ln + ": no slot `" + sn + "` on `" + an + "`")
                continue
            var parsed = List[Binding]()
            var bad = False
            for k in range(2, len(w)):
                try:
                    var b = parse_source(w[k])
                    self._check_fits(ai, slot, b, ln)
                    parsed.append(b)
                except e:
                    problems.append(ln + ": " + String(e))
                    bad = True
                    break
            if bad:
                continue
            var kept = List[SlotBinding]()
            for s in range(len(self.actions[ai].bindings)):
                if self.actions[ai].bindings[s].slot != slot:
                    kept.append(self.actions[ai].bindings[s])
            for k in range(len(parsed)):
                kept.append(SlotBinding(slot, parsed[k]))
            self.actions[ai].bindings = kept^
            set_action.append(ai)
            set_slot.append(slot)
            set_line.append(ln)
        # give back what two slots hold at once (at most one pass per applied row: each pass reverts one row)
        for _ in range(len(set_action) + 1):
            var found = False
            var a1 = 0
            var s1 = Slot.main
            var a2 = 0
            var s2 = Slot.main
            var shared = String()
            for i in range(len(self.actions)):
                for x in range(len(self.actions[i].bindings)):
                    for j in range(i, len(self.actions)):
                        for y in range(len(self.actions[j].bindings)):
                            var bx = self.actions[i].bindings[x]
                            var by = self.actions[j].bindings[y]
                            if bx.slot == by.slot and i == j:
                                continue
                            if not found and bx.b.same_source(by.b):
                                found = True
                                a1 = i
                                s1 = bx.slot
                                a2 = j
                                s2 = by.slot
                                shared = bx.b.source()
            if not found:
                break
            var row1 = -1
            var row2 = -1
            for r in range(len(set_action)):
                if set_action[r] == a1 and set_slot[r] == s1:
                    row1 = r
                if set_action[r] == a2 and set_slot[r] == s2:
                    row2 = r
            var loser = row1 if row1 >= row2 else row2  # a slot the profile did not set (-1) never loses; of two rows the later does
            if loser < 0:
                break  # a conflict that was there before the load: not this profile's
            var la = set_action[loser]
            var ls = set_slot[loser]
            var other = self.actions[a2].name + "." + s2.word() if loser == row1 else self.actions[a1].name + "." + s1.word()
            problems.append(set_line[loser] + ": `" + shared + "` is already used by " + other)
            var back = List[SlotBinding]()
            for s in range(len(self.actions[la].bindings)):
                if self.actions[la].bindings[s].slot != ls:
                    back.append(self.actions[la].bindings[s])
            for s in range(len(before[la])):
                if before[la][s].slot == ls:
                    back.append(before[la][s])
            self.actions[la].bindings = back^
            set_action[loser] = -1  # this row is spent
        return problems^

    # ------------------------------------------------------------------ prompts
    def prompt_source(self, action: String, slot: Slot, device: InputDevice) -> String:
        """The text key of the label to show for `action.slot` on `device` , or
        "" when it has no binding there. The label text is in a string table (`game/input_strings.mojo`): `input.key.space`,
        `input.pad.b0`."""
        guard case .some(ai) = self.index(action) else:
            return ""
        for s in range(len(self.actions[ai].bindings)):
            var sb = self.actions[ai].bindings[s]
            if sb.slot == slot and sb.b.device == device:
                return label_key(sb.b)
        return ""

    def has_binding(self, action: String, slot: Slot, device: InputDevice) -> Bool:
        return self.prompt_source(action, slot, device).byte_length() > 0


def label_key(b: Binding) -> String:
    """The string-table key of a source's display name, e.g. `input.key.space`, `input.key.key_w`, `input.pad.b0`."""
    if b.device == .key:
        var n = key_name(b.code)
        var out = String()
        var bytes = n.as_bytes()
        for i in range(len(bytes)):
            var c = Int(bytes[i])
            if c >= 65 and c <= 90:
                if i > 0:
                    out += "_"
                out += chr(c + 32)
            else:
                out += chr(c)
        return "input.key." + out
    if b.device == .mouse:
        return "input.mouse." + ("drag" if b.analog else "b") + String(b.code)
    return "input." + b.device.word() + "." + ("a" if b.analog else "b") + String(b.code) + ("n" if b.sign < 0 else "")


def _any_pad_button(f: InputFrame, button: Int) -> Bool:
    for d in range(GAMEPADS):
        if f.down[pad_button_key(d, button)]:
            return True
    return False


def _add_slot(mut slots: List[Slot], s: Slot):
    for i in range(len(slots)):
        if slots[i] == s:
            return
    slots.append(s)


def _sources(bs: List[SlotBinding], slot: Slot) -> List[String]:
    """The sources bound to `slot`, in alphabetical order: the order they were added in is not part of what a profile says."""
    var out = List[String]()
    for i in range(len(bs)):
        if bs[i].slot == slot:
            out.append(bs[i].b.source())
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j - 1] > out[j]:
            var t = out[j - 1]
            out[j - 1] = out[j]
            out[j] = t
            j -= 1
    return out^


struct InputBuffer(Copyable, Movable):
    """A press that stays pending after the frame it came in, for `window_ms`, so a jump pressed 100 ms before landing
    still fires. The game owns one per buffered action: `press(window)` when `Intent.jump` arrives, `take()` at every
    point where the action could act (it clears the press and answers once), `age(dt_ms)` once per frame after that.
    With a window of 0 the press is pending for its own frame only."""
    var left_ms: Float64
    var fresh: Bool  # pressed in the frame being stepped

    def __init__(out self):
        self.left_ms = 0.0
        self.fresh = False

    def press(mut self, window_ms: Float64):
        self.left_ms = window_ms if window_ms > 0.0 else 0.0
        self.fresh = True

    def live(self) -> Bool:
        return self.fresh or self.left_ms > 0.0

    def age(mut self, dt_ms: Float64):
        self.fresh = False
        self.left_ms = self.left_ms - dt_ms if self.left_ms > dt_ms else 0.0

    def take(mut self) -> Bool:
        """True once per press, while it is pending."""
        if self.live():
            self.left_ms = 0.0
            self.fresh = False
            return True
        return False
