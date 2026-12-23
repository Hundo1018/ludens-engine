"""A game's own actions (#209): `GameMode.actions_text` names them, `step_input` reads them by name with the pointer and the
time of each press, and a game that implements only `step` still gets the demo's `Intent`. Native only: `pixi run -e wasm test-game`."""
from game.action_map import InputFrame, key_code, pad_button_key
from game.controls import Controls
from game.draw_item import DrawItem
from game.game_input import GameInput, PointerState
from game.intent import Intent
from game.mode import GameMode
from geometry.quat import Quat
from geometry.vec import Vec3
from procedural.camera_math import CameraPose
from ui.draw import DrawList

comptime BRAWL_ACTIONS = """ludens-actions 1
action move stick deadzone=0.2
action attack button buffer_ms=120
action interact button
bind move.up key:KeyW
bind move.x pad:a0
bind attack key:KeyJ
bind attack mouse:0
bind attack pad:b2
bind interact key:KeyE
bind interact pad:b0
"""


struct Brawl(GameMode):
    """A game with its own actions: counts attack and interact presses, keeps the time of the last attack and the last click."""
    var attacks: Int
    var interacts: Int
    var held_frames: Int
    var last_attack_ms: Float64
    var click_x: Float64
    var click_y: Float64
    var forward: Float64

    def __init__(out self):
        self.attacks = 0
        self.interacts = 0
        self.held_frames = 0
        self.last_attack_ms = -1.0
        self.click_x = -1.0
        self.click_y = -1.0
        self.forward = 0.0

    @staticmethod
    def create() raises -> Self:
        return Self()

    def actions_text(self) -> String:
        return BRAWL_ACTIONS

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        if input.pressed("attack"):
            self.attacks += 1
            self.last_attack_ms = input.press_ms("attack")
        if input.down("attack"):
            self.held_frames += 1
        if input.pressed("interact"):
            self.interacts += 1
        if input.pointer.pressed:
            self.click_x = input.pointer.nx()
            self.click_y = input.pointer.ny()
        self.forward = input.y("move")

    def scene(mut self) raises -> List[DrawItem]:
        return List[DrawItem]()

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(0.0, 0.0, 0.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.0, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return UInt64(self.attacks * 1000 + self.interacts)


struct OldStyle(GameMode):
    """A game written before #209: only `step(intent, ...)`."""
    var jumps: Int
    var forward: Float64

    def __init__(out self):
        self.jumps = 0
        self.forward = 0.0

    @staticmethod
    def create() raises -> Self:
        return Self()

    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        if intent.jump:
            self.jumps += 1
        self.forward = Float64(intent.forward)

    def scene(mut self) raises -> List[DrawItem]:
        return List[DrawItem]()

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(0.0, 0.0, 0.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.0, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return UInt64(self.jumps)


struct Neither(GameMode):
    """Implements neither `step` nor `step_input`: the host must fail loudly, not run a game that ignores its input."""

    def __init__(out self):
        pass

    @staticmethod
    def create() raises -> Self:
        return Self()

    def scene(mut self) raises -> List[DrawItem]:
        return List[DrawItem]()

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(0.0, 0.0, 0.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.0, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return 0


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


def frame[M: GameMode](mut ctl: Controls, mut game: M, f: InputFrame, pointer: PointerState) raises:
    var input = ctl.poll_input(f, pointer)
    game.step_input(input, 1.0 / 60.0)
    ctl.apply(input)


def main() raises:
    var c = Check()
    var g = Brawl.create()
    var ctl = Controls.for_game(g.actions_text())
    c.ok(ctl.actions.index("attack") is not None and ctl.actions.index("jump") is None, "the game's map replaces the demo's: attack is there, jump is not")
    var none = PointerState()

    # a scripted sequence: J down (7.5 ms into the frame), J held, J up, E and the pad's A in one frame, a gamepad attack
    var f1 = InputFrame()
    f1.press_at(key_code("KeyJ"), 7.5)
    frame(ctl, g, f1, none)
    c.ok(g.attacks == 1 and g.last_attack_ms == 7.5, "J down: one attack, pressed 7.5 ms into the frame (" + String(g.last_attack_ms) + ")")
    var f2 = InputFrame()
    f2.hold(key_code("KeyJ"))
    frame(ctl, g, f2, none)
    c.ok(g.attacks == 1 and g.held_frames == 2, "J held: no second edge, held for 2 frames")
    frame(ctl, g, InputFrame(), none)
    c.ok(g.attacks == 1 and g.held_frames == 2, "J up: nothing")
    var f4 = InputFrame()
    f4.press(key_code("KeyE"))
    f4.press(pad_button_key(0, 0))
    frame(ctl, g, f4, none)
    c.ok(g.interacts == 1, "E and the pad's A in the same frame: one interact edge")
    var f5 = InputFrame()
    f5.press_at(pad_button_key(1, 2), 3.0)
    f5.press_at(key_code("KeyJ"), 11.0)
    frame(ctl, g, f5, none)
    c.ok(g.attacks == 2 and g.last_attack_ms == 3.0, "two sources in one frame: one attack, the earlier time (" + String(g.last_attack_ms) + ")")
    var f6 = InputFrame()
    f6.press(pad_button_key(0, 2))
    frame(ctl, g, InputFrame(), none)
    frame(ctl, g, f6, none)
    c.ok(g.attacks == 3 and g.last_attack_ms == 0.0, "a press with no time reads 0 ms, not -1")

    # the pointer: a click at (480, 135) on a 960 x 540 canvas, bound to attack as mouse:0
    var p = PointerState()
    p.x = 480.0
    p.y = 135.0
    p.width = 960.0
    p.height = 540.0
    p.down = True
    p.pressed = True
    p.press_ms = 4.0
    var f7 = InputFrame()
    f7.mouse_down[0] = True
    f7.mouse_edge[0] = True
    f7.mouse_edge_ms[0] = 4.0
    frame(ctl, g, InputFrame(), none)
    frame(ctl, g, f7, p)
    c.ok(g.click_x == 0.5 and g.click_y == 0.25, "the click reaches step at (0.5, 0.25) of the canvas")
    c.ok(g.attacks == 4 and g.last_attack_ms == 4.0, "and mouse:0 is an attack at 4 ms")

    var f8 = InputFrame()
    f8.set_axis(0, 0, 0.1)
    f8.hold(key_code("KeyW"))
    frame(ctl, g, f8, none)
    c.ok(g.forward == 1.0, "a stick of the game's own: W gives forward 1")

    # an `Intent` game behind the default `step_input`, with the demo map
    var old = OldStyle.create()
    var demo = Controls.for_game(old.actions_text())
    c.ok(demo.actions.index("jump") is not None, "no actions_text: the demo map")
    var j = InputFrame()
    j.press(key_code("Space"))
    j.hold(key_code("KeyW"))
    frame(demo, old, j, none)
    c.ok(old.jumps == 1 and old.forward == 1.0, "a game with only step gets Intent.jump and Intent.forward through step_input")
    var snap = demo.snapshot(none)
    c.ok(snap.pressed("jump") and snap.intent.jump, "the snapshot carries both the named action and the Intent")
    var scripted = GameInput.from_intent(Intent(0, 0, 0, 0, True, False, False))
    old.step_input(scripted, 1.0 / 60.0)
    c.ok(old.jumps == 2, "GameInput.from_intent (the batch runner) still jumps")

    var n = Neither.create()
    var raised = False
    try:
        var empty = GameInput()
        n.step_input(empty, 1.0 / 60.0)
    except:
        raised = True
    c.ok(raised, "a game with neither step nor step_input raises on its first frame")

    print("game_input:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("game_input: " + String(c.failed) + " checks failed")
