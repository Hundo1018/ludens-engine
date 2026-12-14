"""The action map -> what a game reads: `GameInput` (every action by name, the pointer) and the demo's `Intent`. Knows no
device and no window, so a test can drive it.

`app/controls.read_frame` fills an `InputFrame` from the shell's `InputState`; `Controls.poll_input` evaluates the action map
(`game/action_map.mojo`; a game's own map from `GameMode.actions_text`, else the demo's `game/data/demo.actions`) and copies
every action into a `GameInput` (game/game_input.mojo), with the demo game's `Intent` read from the actions `move`, `look`,
`jump`, `pause`, `restart` (zero when the map has none of them). Rebinding, profiles and prompts are on `Controls.actions`."""
from game.action_map import ActionMap, InputFrame
from game.demo_actions import DEMO_ACTIONS_TEXT
from game.game_input import ActionState, GameInput, PointerState
from game.intent import Intent
from geometry.vec import Real


struct Controls(Movable):
    var actions: ActionMap

    def __init__(out self) raises:
        self.actions = ActionMap.parse(DEMO_ACTIONS_TEXT)

    def __init__(out self, var actions: ActionMap):
        self.actions = actions^

    @staticmethod
    def for_game(text: String) raises -> Controls:
        """The controls of a game's action map text (`GameMode.actions_text`); "" means the demo map."""
        if text.byte_length() == 0:
            return Controls()
        return Controls(ActionMap.parse(text))

    def intent(self) -> Intent:
        """The demo game's actions of the last `update`, as an `Intent`."""
        return Intent(
            Real(self.actions.y("move")),
            Real(self.actions.x("move")),
            Real(self.actions.x("look")),
            Real(self.actions.y("look")),
            self.actions.pressed("jump"),
            self.actions.pressed("pause"),
            self.actions.pressed("restart"),
            Real(self.actions.buffer_ms("jump")),
        )

    def poll(mut self, f: InputFrame) -> Intent:
        self.actions.update(f)
        return self.intent()

    def poll_input(mut self, f: InputFrame, pointer: PointerState) -> GameInput:
        """Evaluate the map against this frame and copy every action, the pointer and the `Intent` into a `GameInput`."""
        self.actions.update(f)
        return self.snapshot(pointer)

    def snapshot(self, pointer: PointerState) -> GameInput:
        """The actions as the last `update` left them, without evaluating the map again."""
        var g = GameInput()
        for i in range(len(self.actions.actions)):
            ref a = self.actions.actions[i]
            g.actions.append(ActionState(a.name, a.kind, a.down, a.pressed, a.released, a.x, a.y, a.buffer_ms, a.press_ms, a.buffer.live(), 1 if a.pressed else 0))
        g.pointer = pointer
        g.intent = self.intent()
        g.context = self.actions.context()
        return g^

    def apply(mut self, input: GameInput) raises:
        """What the game asked back in its step: consume the buffered presses it took, then change contexts in the order asked.
        Raises for an unknown context (after the presses are consumed)."""
        for name in input.taken:
            _ = self.actions.take(name)
        for r in input.requests:
            if r == "pop":
                _ = self.actions.pop_context()
            else:
                self.actions.push_context(String(r[byte=5:]))
