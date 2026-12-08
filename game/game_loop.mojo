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

2D interpolation: `History2D` keeps the previous and current tick's x, y and angle per slot. New slots and slots
marked with `teleport` start with previous = current, so a spawn or a teleport does not slide across the screen for
one frame. Angles take the shorter way round.

Standard library, ludens-core gameplay/flow.mojo and game/intent.mojo."""
from std.math import isfinite, pi

from game.intent import Intent
from gameplay.flow import FlowStack, TICK_SIM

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
