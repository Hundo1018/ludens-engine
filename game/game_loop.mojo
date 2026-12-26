"""The engine's fixed-step game loop (#126): how many ticks a display frame runs, the interpolation fraction, pause
states, slow motion, the input a frame hands to its ticks, and 2D interpolation history.

A game keeps one `GameLoop` and, once per display frame:

```mojo
latch.frame(intent)                          # sample input every frame, ticks or not
for _ in range(loop.advance(frame_dt)):      # 0, 1 or more fixed ticks
    var i = latch.tick()                     # edges go to the first tick that runs
    ...game logic, physics_tick()...
    hist.capture(slot, x, y, angle)          # 2D; 3D: ludens-core gameplay/interpolation.mojo PoseHistory
var a = loop.alpha()                         # draw hist.x(slot, a), ... between the last two ticks
```

Time: `advance` turns the frame time into whole nanoseconds and adds frame_ns * tick_hz * num / den to an integer
accumulator, where one tick is 10^9 units. After the rounding to whole nanoseconds (at most 0.5 ns per frame: one
minute of 1/144 s frames is 32 us short, 3599 ticks and 0.9998 of the next) everything is integer, so the same frame
times give the same ticks and `alpha` on native and wasm64 and nothing drifts further. `advance_ns` takes whole
nanoseconds and skips the rounding. At most `max_steps` ticks run in one frame; time still owed after that is dropped
once (the fraction is kept, so `alpha` stays continuous) and counted in `debt_dropped`, as ludens-core's FixedLoop
does (audit E22).

Pause: a stack of states (ludens-core gameplay/flow.mojo `FlowStack`, `push(id, mask)`). Ticks run when the stack is
empty or its top state has `TICK_SIM`. While they do not run, `advance` neither accumulates time nor returns ticks,
so `alpha` is frozen (the picture holds still), no debt builds up, and the first frame after `resume` continues from
the same fraction: pausing for N frames and resuming runs the same ticks as not pausing (tests/game_loop.mojo).
`step_once()` runs one tick on the next `advance` while paused (frame-by-frame debugging, photo mode).

Slow motion: `set_time_scale(num, den)`; 1/2 runs ticks half as often, still whole ticks of the same length, so a
replay of the same frame times gives the same state.

Input: `IntentLatch` collects a frame's `Intent`. Button edges (jump, pause, restart) stay until a tick takes them,
so a press in a frame with 0 ticks reaches the next tick and a frame with 2 ticks gives the edge to the first only.
Look deltas add up the same way. Stick values are the latest frame's.

`InputLatch` does the same for a whole `GameInput` (#209): every named action's pressed / released edge, the pointer's
pressed / released / cancelled edges, look actions' deltas and raw touches wait for a tick and go to the first tick only;
`down`, stick values, the pointer position, the context and the audio clock are the latest frame's. A press keeps the
`press_ms` of the frame that saw it (ms into that frame's window, game/game_input.mojo); when two presses of one action
wait for the same tick, the first one's time is kept and `GameInput.presses` counts them. A press and its release in one waiting stretch arrive together
(`pressed` and `released` both true, `down` false): a tap shorter than a tick is not lost. What a tick takes
(`GameInput.take`) is marked not buffered for the later ticks of the frame, and the frame's `taken` / `requests` collect
every tick's, so the host applies them once after the frame.

2D interpolation: `History2D` keeps the previous and current tick's x, y and angle per slot. New slots and slots
marked with `teleport` start with previous = current, so a spawn or a teleport does not slide across the screen for
one frame. Angles take the shorter way round.

Standard library, ludens-core gameplay/flow.mojo, game/intent.mojo, game/game_input.mojo, game/action_map.mojo and
ui/gesture.mojo."""
from std.math import isfinite, pi

from game.action_map import ActionKind
from game.game_input import GameInput
from game.intent import Intent
from gameplay.flow import FlowStack, TICK_SIM
from ui.gesture import TouchEvent

comptime ONE_TICK = 1_000_000_000  # accumulator units per tick: ns * tick_hz
comptime PAUSE_MENU = 1  # suggested FlowStack ids; a game may use its own
comptime PAUSE_DIALOG = 2
comptime PAUSE_PHOTO = 3


struct GameLoop(Movable):
    var tick_hz: Int
    var max_steps: Int
    var acc: Int  # owed time, ns * tick_hz; one tick = ONE_TICK
    var scale_num: Int
    var scale_den: Int
    var scale_rem: Int  # remainder of the time-scale division, carried to the next frame
    var flow: FlowStack
    var single_steps: Int  # ticks requested by step_once while paused
    var ticks: Int  # ticks run since the start
    var frames: Int  # advance calls
    var debt_dropped: Int  # frames that hit max_steps with time still owed

    def __init__(out self, tick_hz: Int = 60, max_steps: Int = 8) raises:
        if tick_hz <= 0 or tick_hz > 100_000:
            raise Error("GameLoop: tick_hz must be 1 .. 100000")
        if max_steps <= 0:
            raise Error("GameLoop: max_steps must be > 0")
        self.tick_hz = tick_hz
        self.max_steps = max_steps
        self.acc = 0
        self.scale_num = 1
        self.scale_den = 1
        self.scale_rem = 0
        self.flow = FlowStack()
        self.single_steps = 0
        self.ticks = 0
        self.frames = 0
        self.debt_dropped = 0

    def dt(self) -> Float64:
        """One tick in seconds."""
        return 1.0 / Float64(self.tick_hz)

    def running(self) -> Bool:
        """True when ticks run: no pause state, or the top state ticks the simulation."""
        return self.flow.depth() == 0 or self.flow.ticks(TICK_SIM)

    def pause(mut self, id: Int = PAUSE_MENU):
        """Push a state that stops ticks (a menu, a dialog, photo mode)."""
        self.flow.push(id, 0)

    def push_state(mut self, id: Int, mask: Int):
        """Push a state with its own FlowStack mask; ticks run when the mask has TICK_SIM."""
        self.flow.push(id, mask)

    def resume(mut self) raises -> Int:
        """Pop the top state and return its id; raises when nothing is paused."""
        return self.flow.pop().id

    def step_once(mut self):
        """While paused: the next `advance` runs one tick."""
        self.single_steps += 1

    def set_time_scale(mut self, num: Int, den: Int) raises:
        """Game time runs at num / den of wall time (1/2: slow motion, 0/1: frozen with ticks still 'running')."""
        if num < 0 or den <= 0:
            raise Error("GameLoop.set_time_scale: num >= 0 and den > 0")
        self.scale_num = num
        self.scale_den = den
        self.scale_rem = 0

    def advance(mut self, frame_dt: Float64) raises -> Int:
        """The number of fixed ticks this display frame runs, for `frame_dt` seconds of wall time."""
        if not isfinite(frame_dt) or frame_dt < 0.0 or frame_dt > 3600.0:
            raise Error("GameLoop.advance: frame_dt must be finite and 0 .. 3600 s")
        return self.advance_ns(Int(frame_dt * 1e9 + 0.5))

    def advance_ns(mut self, ns: Int) raises -> Int:
        """`advance` for a frame of `ns` whole nanoseconds."""
        if ns < 0:
            raise Error("GameLoop.advance_ns: ns must be >= 0")
        self.frames += 1
        if not self.running():
            if self.single_steps > 0:
                self.single_steps -= 1
                self.ticks += 1
                return 1
            return 0
        self.single_steps = 0
        var add = ns * self.tick_hz * self.scale_num + self.scale_rem
        self.scale_rem = add % self.scale_den
        self.acc += add // self.scale_den
        var n = 0
        while self.acc >= ONE_TICK and n < self.max_steps:
            self.acc -= ONE_TICK
            n += 1
        if self.acc >= ONE_TICK:
            self.acc = self.acc % ONE_TICK
            self.debt_dropped += 1
        self.ticks += n
        return n

    def alpha(self) -> Float64:
        """How far the display is between the last tick and the next, in [0, 1): draw prev + (cur - prev) * alpha."""
        return Float64(self.acc) / Float64(ONE_TICK)


struct IntentLatch(Copyable, Movable):
    """A display frame's input, held until a tick takes it."""

    var latest: Intent  # sticks, jump_buffer_ms: the last frame's
    var jump: Bool
    var pause: Bool
    var restart: Bool
    var look_dx: Float64
    var look_dy: Float64

    def __init__(out self):
        self.latest = Intent.idle()
        self.jump = False
        self.pause = False
        self.restart = False
        self.look_dx = 0.0
        self.look_dy = 0.0

    def frame(mut self, i: Intent):
        """Once per display frame, before its ticks."""
        self.latest = i
        self.jump = self.jump or i.jump
        self.pause = self.pause or i.pause
        self.restart = self.restart or i.restart
        self.look_dx += Float64(i.look_dx)
        self.look_dy += Float64(i.look_dy)

    def pending(self) -> Bool:
        """An edge or a look delta waits for a tick."""
        return self.jump or self.pause or self.restart or self.look_dx != 0.0 or self.look_dy != 0.0

    def tick(mut self) -> Intent:
        """The input for one tick: the latest sticks, the edges and look deltas no tick has taken yet."""
        var out = self.latest
        out.jump = self.jump
        out.pause = self.pause
        out.restart = self.restart
        out.look_dx = type_of(out.look_dx)(self.look_dx)
        out.look_dy = type_of(out.look_dy)(self.look_dy)
        self.jump = False
        self.pause = False
        self.restart = False
        self.look_dx = 0.0
        self.look_dy = 0.0
        return out


def _wrap_angle(a: Float64) -> Float64:
    """a moved into (-pi, pi]."""
    var t = 2.0 * pi
    var r = a - t * Float64(Int((a + pi) / t))
    if r <= -pi:
        r += t
    elif r > pi:
        r -= t
    return r


struct History2D(Movable, Sized):
    """The previous and current tick's (x, y, angle) per slot, for drawing between ticks."""

    var px: List[Float64]
    var py: List[Float64]
    var pa: List[Float64]
    var cx: List[Float64]
    var cy: List[Float64]
    var ca: List[Float64]
    var fresh: List[Bool]  # the next capture writes previous = current

    def __init__(out self):
        self.px = List[Float64]()
        self.py = List[Float64]()
        self.pa = List[Float64]()
        self.cx = List[Float64]()
        self.cy = List[Float64]()
        self.ca = List[Float64]()
        self.fresh = List[Bool]()

    def __len__(self) -> Int:
        return len(self.cx)

    def capture(mut self, i: Int, x: Float64, y: Float64, angle: Float64 = 0.0):
        """Once per tick per live slot, after the tick. A slot past the end is added (and its earlier unseen slots
        start fresh at 0)."""
        while len(self.cx) <= i:
            self.px.append(0.0)
            self.py.append(0.0)
            self.pa.append(0.0)
            self.cx.append(0.0)
            self.cy.append(0.0)
            self.ca.append(0.0)
            self.fresh.append(True)
        if self.fresh[i]:
            self.px[i] = x
            self.py[i] = y
            self.pa[i] = angle
            self.fresh[i] = False
        else:
            self.px[i] = self.cx[i]
            self.py[i] = self.cy[i]
            self.pa[i] = self.ca[i]
        self.cx[i] = x
        self.cy[i] = y
        self.ca[i] = angle

    def teleport(mut self, i: Int):
        """The slot's next capture is a jump (a teleport, a respawn, a reused slot): no sliding to it."""
        if i < len(self.fresh):
            self.fresh[i] = True

    def x(self, i: Int, alpha: Float64) -> Float64:
        return self.px[i] + (self.cx[i] - self.px[i]) * alpha

    def y(self, i: Int, alpha: Float64) -> Float64:
        return self.py[i] + (self.cy[i] - self.py[i]) * alpha

    def angle(self, i: Int, alpha: Float64) -> Float64:
        """The shorter way from the previous angle to the current one."""
        return self.pa[i] + _wrap_angle(self.ca[i] - self.pa[i]) * alpha


struct InputLatch(Copyable, Movable):
    """A display frame's `GameInput`, held until a tick takes it (#209): the named-action version of `IntentLatch`."""

    var latest: GameInput  # down, sticks, pointer position, context, audio: the last frame's
    var pressed: List[Bool]  # per action of `latest`, by index: an edge no tick has taken yet
    var released: List[Bool]
    var press_ms: List[Float64]  # the first waiting press's ms into its frame's window; -1 = none
    var presses: List[Int]  # presses waiting, counted (a mash faster than the tick rate)
    var look_x: List[Float64]  # summed look deltas (ActionKind.look) no tick has taken
    var look_y: List[Float64]
    var p_pressed: Bool  # the pointer's waiting edges
    var p_released: Bool
    var p_cancelled: Bool
    var p_press_ms: Float64
    var touches: List[TouchEvent]
    var intent: IntentLatch
    var taken: List[String]  # every tick's `take` since the last `frame`, for the host
    var requests: List[String]

    def __init__(out self):
        self.latest = GameInput()
        self.pressed = List[Bool]()
        self.released = List[Bool]()
        self.press_ms = List[Float64]()
        self.presses = List[Int]()
        self.look_x = List[Float64]()
        self.look_y = List[Float64]()
        self.p_pressed = False
        self.p_released = False
        self.p_cancelled = False
        self.p_press_ms = -1.0
        self.touches = List[TouchEvent]()
        self.intent = IntentLatch()
        self.taken = List[String]()
        self.requests = List[String]()

    def _slot(mut self, name: String) -> Optional[Int]:
        """The latch's index of action `name`; None when the map has no such action."""
        for i in range(len(self.latest.actions)):
            if self.latest.actions[i].name == name:
                return i
        return None

    def frame(mut self, input: GameInput):
        """Once per display frame, before its ticks."""
        var old = self.latest.copy()
        var pressed = List[Bool]()
        var released = List[Bool]()
        var press_ms = List[Float64]()
        var presses = List[Int]()
        var look_x = List[Float64]()
        var look_y = List[Float64]()
        for a in input.actions:
            var was = old.index(a.name)  # the same action in the previous frame (maps can change between frames)
            var j = was.or_else(0)
            var wp = was and self.pressed[j]
            var wr = was and self.released[j]
            var wms = self.press_ms[j] if was else -1.0
            if a.pressed and not wp:
                wms = a.press_ms
            pressed.append(wp or a.pressed)
            released.append(wr or a.released)
            press_ms.append(wms)
            presses.append((self.presses[j] if was else 0) + (1 if a.pressed else 0))
            var lx = self.look_x[j] if was else 0.0
            var ly = self.look_y[j] if was else 0.0
            if a.kind == ActionKind.look:
                lx += a.x
                ly += a.y
            look_x.append(lx)
            look_y.append(ly)
        self.latest = input.copy()
        self.latest.taken = List[String]()
        self.latest.requests = List[String]()
        self.latest.touches = List[TouchEvent]()
        self.pressed = pressed^
        self.released = released^
        self.press_ms = press_ms^
        self.presses = presses^
        self.look_x = look_x^
        self.look_y = look_y^
        var p = input.pointer
        if p.pressed and not self.p_pressed:
            self.p_press_ms = p.press_ms
        self.p_pressed = self.p_pressed or p.pressed
        self.p_released = self.p_released or p.released
        self.p_cancelled = self.p_cancelled or p.cancelled
        for t in input.touches:
            self.touches.append(t)
        self.intent.frame(input.intent)
        self.taken = List[String]()
        self.requests = List[String]()

    def pending(self) -> Bool:
        """An edge, a look delta or a touch waits for a tick."""
        if self.intent.pending() or self.p_pressed or self.p_released or len(self.touches) > 0:
            return True
        for i in range(len(self.pressed)):
            if self.pressed[i] or self.released[i] or self.look_x[i] != 0.0 or self.look_y[i] != 0.0:
                return True
        return False

    def tick(mut self) -> GameInput:
        """The input for one tick: the latest state with the edges, look deltas and touches no tick has taken yet."""
        var out = self.latest.copy()
        for i in range(len(out.actions)):
            out.actions[i].pressed = self.pressed[i]
            out.actions[i].released = self.released[i]
            out.actions[i].press_ms = self.press_ms[i] if self.pressed[i] else -1.0
            out.actions[i].presses = self.presses[i]
            if out.actions[i].kind == ActionKind.look:
                out.actions[i].x = self.look_x[i]
                out.actions[i].y = self.look_y[i]
                out.actions[i].down = self.look_x[i] != 0.0 or self.look_y[i] != 0.0
            self.pressed[i] = False
            self.released[i] = False
            self.press_ms[i] = -1.0
            self.presses[i] = 0
            self.look_x[i] = 0.0
            self.look_y[i] = 0.0
        out.pointer.pressed = self.p_pressed
        out.pointer.released = self.p_released
        out.pointer.cancelled = self.p_cancelled
        out.pointer.press_ms = self.p_press_ms if self.p_pressed else -1.0
        self.p_pressed = False
        self.p_released = False
        self.p_cancelled = False
        self.p_press_ms = -1.0
        out.touches = self.touches^
        self.touches = List[TouchEvent]()
        out.intent = self.intent.tick()
        return out^

    def after_tick(mut self, input: GameInput):
        """Collect what the tick's game did to `input` (`take`, `push_context` / `pop_context`): a taken buffer stays taken
        for the frame's later ticks, and the host gets every tick's list from `taken` / `requests`."""
        for name in input.taken:
            if case .some(i) = self._slot(name):
                self.latest.actions[i].buffered = False
            self.taken.append(name)
        for r in input.requests:
            self.requests.append(r)
