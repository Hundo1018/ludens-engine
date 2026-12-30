"""The shell's side of the engine loop (ludens-engine #126): the host calls `FrameLoop.advance(game, intent, frame_dt)`
once per display frame and draws `FrameLoop.items(game)` with `FrameLoop.camera(game)`, so a game writes one tick
instead of its own accumulator loop. The clock, the pause stack and the input latch are game/game_loop.mojo's
`GameLoop` and `InputLatch`; this module adds the `GameMode` calls and 3D interpolation of the drawn scene.

A game opts in by returning its step from `GameMode.tick_dt` (0, the default, keeps the old contract: the loop calls
`GameMode.step` once a frame and draws the latest state). For a game that opts in, each display frame is:

1. `begin_frame(intent, frame_dt)`: what does not wait for a tick (a camera turn, the pause key). False = the game is
   paused: no ticks run and its clock does not move.
2. the ticks due: `ticks_due(frame_dt)` when the game keeps its own clock (a world whose saved state holds the
   accumulator, such as `EmbedWorld.ticks_due`), else `GameLoop.advance` (integer accumulator, `max_steps`, debt
   counted in `debt_dropped`).
3. `fixed_tick_input(input)` per tick (its default calls `fixed_tick(input.intent)`), with `InputLatch.tick()`: a key
   or a named action that went down (or up) in a frame with no tick reaches the next tick, and only that one (#209).
4. `end_frame(frame_dt)`.

Drawing: `items(game)` and `camera(game)` interpolate between the last two ticks with `alpha`, so motion is smooth on
displays faster than the step (144 Hz against a 60 Hz step: `scripts/frame_pacing.py`). Positions lerp, rotations
nlerp. An item is blended only when the previous tick had an item of the same kind and mesh at the same index, and
nothing is blended after `GameMode.snapped` (restart, load, teleport) until two ticks have run again. The camera keeps
the game's current rotation (a mouse turn shows in the frame it happens) and moves its position back along its last
tick's motion by `1 - alpha`. The cost is one tick of latency (16.7 ms at a 60 Hz step).

`pause(id)` / `resume()` push and pop `GameLoop`'s pause stack (PAUSE_MENU, PAUSE_DIALOG, PAUSE_PHOTO or a game's own
ids): while paused no ticks run, no time accumulates and latched input is dropped, so pausing N frames then resuming
gives the same state as not pausing. `step_once()` runs one tick on the next frame while paused."""
from game.draw_item import DrawItem
from game.game_loop import GameLoop, InputLatch
from game.game_input import GameInput
from game.intent import Intent
from game.mode import GameMode
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose


def _nlerp(ax: Float64, ay: Float64, az: Float64, aw: Float64, bx: Float64, by: Float64, bz: Float64, bw: Float64, t: Float64) -> Quat:
    var s = Float64(1.0)
    if ax * bx + ay * by + az * bz + aw * bw < 0:  # the short way round
        s = -1.0
    var x = ax + (bx * s - ax) * t
    var y = ay + (by * s - ay) * t
    var z = az + (bz * s - az) * t
    var w = aw + (bw * s - aw) * t
    var n = (x * x + y * y + z * z + w * w) ** 0.5
    if n < 1e-12:
        return Quat(Real(bx), Real(by), Real(bz), Real(bw))
    return Quat(Real(x / n), Real(y / n), Real(z / n), Real(w / n))


def blend_item(a: DrawItem, b: DrawItem, alpha: Float64) -> DrawItem:
    """`b` with its position and rotation `alpha` of the way from `a` (position lerp, rotation nlerp)."""
    var out = b.copy()
    out.pos = a.pos + (b.pos - a.pos) * Real(alpha)
    var q = _nlerp(a.qx, a.qy, a.qz, a.qw, b.qx, b.qy, b.qz, b.qw, alpha)
    out.qx = Float64(q.x)
    out.qy = Float64(q.y)
    out.qz = Float64(q.z)
    out.qw = Float64(q.w)
    return out^


@fieldwise_init
struct LoopClock(Copyable, ImplicitlyCopyable, Movable):
    """The part of a `FrameLoop` that decides the next frames' ticks, at a frame where nothing else waits (`at_rest`)."""
    var acc: Int  # GameLoop.acc
    var scale_num: Int
    var scale_den: Int
    var scale_rem: Int


struct FrameLoop(Movable):
    var clock: GameLoop  # ticks, alpha and the pause stack for a game without its own clock (game/game_loop.mojo)
    var latch: InputLatch
    var alpha: Float64  # leftover fraction of a tick after the latest frame, in [0, 1]
    var ticks: Int  # ticks the latest frame ran
    var total_ticks: Int
    var interpolate: Bool  # False draws the latest tick as it is (the old behaviour; for comparison)
    var prev: List[DrawItem]  # the scene before the latest tick
    var prev_cam: CameraPose  # the camera before and after the latest tick
    var cur_cam: CameraPose
    var has_prev: Bool  # prev / prev_cam hold the tick before the current state, and nothing snapped since
    var background: Bool  # the page or app is in the background: no ticks, no steps (`background_pause`)
    var resume_clamp: Bool  # the first frame after `background_resume` runs at most one tick of time

    def __init__(out self, max_steps: Int = 8) raises:
        self.clock = GameLoop(60, max_steps)
        self.latch = InputLatch()
        self.alpha = 1.0
        self.ticks = 0
        self.total_ticks = 0
        self.interpolate = True
        self.prev = List[DrawItem]()
        var c = CameraPose(Vec3(0, 0, 0, 0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.0, 0.1, 100.0)
        self.prev_cam = c
        self.cur_cam = c
        self.has_prev = False
        self.background = False
        self.resume_clamp = False

    def background_pause(mut self):
        """The shell went to the background (a hidden tab, ludens-engine #126): `advance` runs nothing, whatever the pause
        stack holds, until `background_resume`. Separate from the pause stack, so a game's own pause states are kept."""
        self.background = True

    def background_resume(mut self) -> Bool:
        """Back in the foreground. The next frame's time is cut to one tick, so the time spent away (or a stale frame clock)
        is not caught up as a burst of ticks. False when the loop was not in the background."""
        if not self.background:
            return False
        self.background = False
        self.resume_clamp = True
        return True

    def at_rest(self) -> Bool:
        """The loop holds nothing but its clock: not paused, not in the background, no input waiting for a tick. A fresh loop
        with this `loop_clock()` then runs the coming frames the same way (game/bug_report.mojo)."""
        return self.clock.running() and self.clock.single_steps == 0 and not self.background and not self.latch.pending()

    def loop_clock(self) -> LoopClock:
        return LoopClock(self.clock.acc, self.clock.scale_num, self.clock.scale_den, self.clock.scale_rem)

    def set_loop_clock(mut self, c: LoopClock) raises:
        """Put a fresh loop at `c`."""
        if c.acc < 0 or c.scale_rem < 0:
            raise Error("FrameLoop.set_loop_clock: negative time")
        self.clock.set_time_scale(c.scale_num, c.scale_den)
        self.clock.acc = c.acc
        self.clock.scale_rem = c.scale_rem

    def next_frame_time(self, frame_dt: Float64, tick_dt: Float64) -> Float64:
        """The time the coming `advance` counts for a frame of `frame_dt`: less on the first one after a background."""
        if not self.resume_clamp:
            return frame_dt
        return min(frame_dt, tick_dt if tick_dt > 0 else 1.0 / 60.0)

    def _frame_time(mut self, frame_dt: Float64, tick_dt: Float64) -> Float64:
        """`frame_dt`, cut to one tick (1/60 s for a game without ticks) on the first frame after `background_resume`."""
        var t = self.next_frame_time(frame_dt, tick_dt)
        self.resume_clamp = False
        return t

    def pause(mut self, id: Int):
        """Push a pause state (game/game_loop.mojo PAUSE_MENU, PAUSE_DIALOG, PAUSE_PHOTO or a game's own id)."""
        self.clock.pause(id)

    def resume(mut self) raises -> Int:
        """Pop the top pause state and return its id; raises when nothing is paused."""
        return self.clock.resume()

    def paused(self) -> Bool:
        return not self.clock.running()

    def step_once(mut self):
        """While paused: the next `advance` runs one tick."""
        self.clock.step_once()

    def debt_dropped(self) -> Int:
        """Frames that hit `max_steps` with time still owed, for a game on the loop's clock (a game with its own clock
        counts its own: `EmbedWorld.ticks_due`, GAMELOOP_DEBT_DROPPED)."""
        return self.clock.debt_dropped

    def advance_input[M: GameMode](mut self, mut m: M, mut input: GameInput, frame_dt: Float64) raises -> Int:
        """What the shell calls: `advance` with the frame's `GameInput` (game/game_input.mojo, #209). A game whose `tick_dt`
        is 0 gets the whole `GameInput` through `step_input` once a frame, as before the loop existed; a game on the
        loop's ticks gets it through `InputLatch` in `fixed_tick_input`, every action's edge in the first tick after it.
        Afterwards `input.taken` / `input.requests` hold what every tick took and asked, for the host to apply."""
        if self.background:
            self.ticks = 0
            return 0
        if m.tick_dt() <= 0:
            m.step_input(input, self._frame_time(frame_dt, 0.0))
            self.ticks = 0
            self.alpha = 1.0
            self.has_prev = False
            return 0
        var n = self._ticks(m, input, frame_dt)
        input.taken = self.latch.taken.copy()
        input.requests = self.latch.requests.copy()
        return n

    def advance[M: GameMode](mut self, mut m: M, intent: Intent, frame_dt: Float64) raises -> Int:
        """One display frame of `m`; returns the ticks it ran (0 while paused). A game whose `tick_dt` is 0 is stepped
        with `step` once and drawn as it is. In the background (`background_pause`) nothing runs."""
        if self.background:
            self.ticks = 0
            return 0
        if m.tick_dt() <= 0:
            m.step(intent, self._frame_time(frame_dt, 0.0))
            self.ticks = 0
            self.alpha = 1.0
            self.has_prev = False
            return 0
        var input = GameInput.from_intent(intent)
        return self._ticks(m, input, frame_dt)

    def _ticks[M: GameMode](mut self, mut m: M, input: GameInput, frame_dt: Float64) raises -> Int:
        """The frame of a game on ticks (`tick_dt` > 0): latch the input, `begin_frame`, the ticks due, `end_frame`."""
        var dt = m.tick_dt()
        var intent = input.intent
        self.ticks = 0
        var fdt = self._frame_time(frame_dt, dt)  # one tick at most right after a background resume
        var stepping = not self.clock.running()  # paused; only a step_once request gets past here
        if stepping and self.clock.single_steps == 0:
            self.latch = InputLatch()
            return 0
        self.latch.frame(input)
        if not m.begin_frame(intent, fdt):
            self.latch = InputLatch()
            if m.snapped():
                self.has_prev = False
            return 0
        # paused with a step_once: a game clock is asked with 0 s (it must not move) and the one tick is run anyway
        var n = m.ticks_due(0.0 if stepping else fdt)
        var own = n < 0
        if own:
            self.clock.tick_hz = Int(1.0 / dt + 0.5)
            n = self.clock.advance(fdt)
        elif stepping:
            self.clock.single_steps -= 1
            n = 1
        for i in range(n):
            if i == n - 1 and self.interpolate:
                self.prev = m.scene()
                self.prev_cam = m.camera()
            var t = self.latch.tick()
            m.fixed_tick_input(t)
            self.latch.after_tick(t)
        m.end_frame(fdt)
        if n > 0:
            self.cur_cam = m.camera()
            self.has_prev = self.interpolate
        if m.snapped():
            self.has_prev = False
        self.ticks = n
        self.total_ticks += n
        var a = self.clock.alpha() if own else m.tick_alpha()
        self.alpha = min(max(a, 0.0), 1.0)
        return n

    def items[M: GameMode](mut self, mut m: M) raises -> List[DrawItem]:
        """The scene to draw this frame: `m.scene()` blended from the previous tick by `alpha`."""
        var cur = m.scene()
        if not self.has_prev or len(self.prev) != len(cur) or self.alpha >= 1.0:
            return cur^
        var out = List[DrawItem](capacity=len(cur))
        for i in range(len(cur)):
            if self.prev[i].kind == cur[i].kind and self.prev[i].mesh_id == cur[i].mesh_id:
                out.append(blend_item(self.prev[i], cur[i], self.alpha))
            else:
                out.append(cur[i].copy())
        return out^

    def camera[M: GameMode](self, m: M) -> CameraPose:
        """The camera to draw with: the game's current camera, its position moved back along the latest tick's motion by
        `1 - alpha`, so a camera that follows an interpolated body stays on it."""
        var c = m.camera()
        if not self.has_prev:
            return c
        var back = (self.cur_cam.position - self.prev_cam.position) * Real(1.0 - self.alpha)
        c.position = c.position - back
        return c


def run_frame[M: GameMode](mut m: M, intent: Intent, frame_dt: Float64) raises -> Int:
    """One frame of a game that keeps its own clock, without a `FrameLoop` (no latch, no interpolation): what a game's
    `step` calls so the old entry runs exactly the ticks the loop would. Raises for a game without its own clock."""
    if not m.begin_frame(intent, frame_dt):
        return 0
    var n = m.ticks_due(frame_dt)
    if n < 0:
        raise Error("run_frame: the game keeps no clock of its own (ticks_due returned -1); drive it with FrameLoop")
    for _ in range(n):
        m.fixed_tick(intent)
    m.end_frame(frame_dt)
    return n
