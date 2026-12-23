"""What a game reads each frame: every action of its own action map by name, the pointer, and `Intent` for the demo.

`GameMode.step_input(input, frame_dt)` receives one (game/mode.mojo); `game/controls.mojo` `Controls.poll_input` builds it from
the action map (`game/action_map.mojo`) the game named with `GameMode.actions_text`. A test builds one by hand with `set_*`.

    if input.pressed("attack"): ...            # went down this frame
    if input.down("block"): ...                # held
    var mx = input.x("move")                   # a stick's x, a look's pixels, a button's 0 / 1
    var at = input.press_ms("attack")          # when in this frame's window it went down, ms; -1 = no time known
    var p = input.pointer                      # canvas pixels (origin top-left) and 0..1 coordinates

`press_ms` is measured from the start of the window of input this frame consumes (the previous frame's start): a rhythm game
compares it with its beat, an input buffer subtracts it from its window. Sources with no event time (an axis crossing its
threshold, a gamepad polled once per frame without one) give 0 for a press the frame saw."""
from game.action_map import ActionKind
from game.rhythm import AudioClock
from game.intent import Intent
from ui.gesture import TouchEvent


@fieldwise_init
struct ActionState(Copyable, ImplicitlyCopyable, Movable):
    """One action of the map as this frame left it."""
    var name: String
    var kind: ActionKind
    var down: Bool
    var pressed: Bool
    var released: Bool
    var x: Float64
    var y: Float64
    var buffer_ms: Float64  # the action's `buffer_ms` attribute
    var press_ms: Float64  # ms into the frame's window of the press; -1 when it did not go down this frame
    var buffered: Bool  # a press is pending in the action's buffer (`buffer_ms`): what `GameInput.take` answers
    var presses: Int  # times it went down since the previous tick (game/game_loop.mojo `InputLatch`); 0 or 1 in a frame


struct PointerState(Copyable, ImplicitlyCopyable, Movable):
    """The primary pointer (the mouse, or a touch the shell sends as the mouse) in canvas pixels, origin top-left."""
    var x: Float64
    var y: Float64
    var width: Float64  # the canvas, in pixels
    var height: Float64
    var down: Bool  # the primary button is held
    var pressed: Bool  # went down this frame
    var released: Bool  # went up this frame
    var press_ms: Float64  # ms into the frame's window of the press; -1 when it did not go down this frame
    var cancelled: Bool  # this frame's release was the platform's (pointercancel), not the player's: do not treat it as a click

    def __init__(out self):
        self.cancelled = False
        self.x = 0.0
        self.y = 0.0
        self.width = 0.0
        self.height = 0.0
        self.down = False
        self.pressed = False
        self.released = False
        self.press_ms = -1.0

    def nx(self) -> Float64:
        """x over the canvas width: 0 at the left edge, 1 at the right; 0 when the size is not known."""
        return self.x / self.width if self.width > 0.0 else 0.0

    def ny(self) -> Float64:
        """y over the canvas height: 0 at the top, 1 at the bottom; 0 when the size is not known."""
        return self.y / self.height if self.height > 0.0 else 0.0


struct GameInput(Copyable, Movable):
    var actions: List[ActionState]
    var pointer: PointerState
    var intent: Intent  # the demo game's reading of the same frame (`move`, `look`, `jump`, `pause`, `restart`)
    var context: String  # the input context on top (docs/input.md "Contexts"); "" when the map declares none
    var taken: List[String]  # actions whose buffered press the game took this frame; the host consumes them after the step
    var requests: List[String]  # context changes asked for this frame, in order: "push <name>" or "pop"; applied after the step
    var audio: AudioClock  # what the audio output has played (game/rhythm.mojo); `valid` is False without audio
    var touches: List[TouchEvent]  # raw finger events of this frame, in order, on the game clock (game/touch.mojo); empty
    # unless the game asked for raw touches (`GameMode.touch_input`)
    var touch_ms: Int  # the game clock at the end of this frame, ms (for `GestureRecognizer.tick`)

    def __init__(out self):
        self.actions = List[ActionState]()
        self.pointer = PointerState()
        self.intent = Intent.idle()
        self.context = String()
        self.taken = List[String]()
        self.requests = List[String]()
        self.audio = AudioClock()
        self.touches = List[TouchEvent]()
        self.touch_ms = 0

    # ------------------------------------------------------------------ what the game asks back
    def take(mut self, name: String) -> Bool:
        """True once per buffered press (`buffer_ms`) while its window is open, also in a frame after the press; consumes it.
        Call it where the action can happen (a jump on landing)."""
        guard case .some(i) = self.index(name) else:
            return False
        if not self.actions[i].buffered:
            return False
        self.actions[i].buffered = False
        self.taken.append(name)
        return True

    def push_context(mut self, name: String):
        """Make the input context `name` live on top from the next frame (a menu over gameplay). An unknown name is an error
        the host raises after the step."""
        self.requests.append("push " + name)

    def pop_context(mut self):
        """Take the top input context off from the next frame."""
        self.requests.append("pop")

    @staticmethod
    def from_intent(intent: Intent) -> GameInput:
        """An input with no named actions and no pointer, carrying only `intent` (the batch runner, `Intent`-based tests)."""
        var g = GameInput()
        g.intent = intent
        return g^

    def index(self, name: String) -> Optional[Int]:
        for i in range(len(self.actions)):
            if self.actions[i].name == name:
                return i
        return None

    def has(self, name: String) -> Bool:
        return self.index(name) is not None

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

    def axis(self, name: String) -> Float64:
        """A one-dimensional reading: a button's 0 / 1, a stick's or a look's x."""
        return self.x(name)

    def buffer_ms(self, name: String) -> Float64:
        guard case .some(i) = self.index(name) else:
            return 0.0
        return self.actions[i].buffer_ms

    def presses(self, name: String) -> Int:
        """How many times `name` went down since the previous tick: more than 1 when presses faster than the tick rate
        waited for one tick (a button mashed at 20 Hz against a 10 Hz step); `pressed` is then true once."""
        guard case .some(i) = self.index(name) else:
            return 0
        return self.actions[i].presses

    def press_ms(self, name: String) -> Float64:
        guard case .some(i) = self.index(name) else:
            return -1.0
        return self.actions[i].press_ms

    # ------------------------------------------------------------------ building one by hand (tests)
    def set_button(mut self, name: String, down: Bool, pressed: Bool, released: Bool = False, press_ms: Float64 = -1.0):
        var i = self._slot(name, .button)
        self.actions[i].down = down
        self.actions[i].pressed = pressed
        self.actions[i].released = released
        self.actions[i].x = 1.0 if down else 0.0
        self.actions[i].press_ms = press_ms if pressed else -1.0
        self.actions[i].presses = 1 if pressed else 0

    def set_buffered(mut self, name: String, pending: Bool):
        var i = self._slot(name, .button)
        self.actions[i].buffered = pending

    def set_axes(mut self, name: String, x: Float64, y: Float64):
        var i = self._slot(name, .stick)
        self.actions[i].x = x
        self.actions[i].y = y
        self.actions[i].down = x != 0.0 or y != 0.0

    def _slot(mut self, name: String, kind: ActionKind) -> Int:
        if case .some(i) = self.index(name):
            return i
        self.actions.append(ActionState(name, kind, False, False, False, 0.0, 0.0, 0.0, -1.0, False, 0))
        return len(self.actions) - 1
