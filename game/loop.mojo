"""The engine's frame loop (ludens-engine #126): the host calls `FrameLoop.advance(game, intent, frame_dt)` once per
display frame and the loop runs the game's fixed ticks, so a game writes one tick instead of its own accumulator loop.

A game opts in by returning its step from `GameMode.tick_dt` (0, the default, keeps the old contract: the loop calls
`GameMode.step` once a frame and draws the latest state). For a game that opts in, each display frame is:

1. `begin_frame(intent, frame_dt)`: what does not wait for a tick (a camera turn, the pause key). False = the game is
   paused: no ticks run and its clock does not move.
2. the ticks due: `ticks_due(frame_dt)` when the game keeps its own clock (a world whose saved state holds the
   accumulator, such as `EmbedWorld.ticks_due`), else the loop's accumulator. Both cap a frame at `max_steps` ticks and
   drop the time still owed after that, counting it (`debt_dropped`, the rule of ludens-core `scheduler.gameloop.FixedLoop`).
3. `fixed_tick(intent)` per tick. Input is sampled per display frame and latched (`IntentLatch`): a key that went down in a
   frame with no tick reaches the next tick, and only that one.
4. `end_frame(frame_dt)`.

Drawing: `items(game)` and `camera(game)` interpolate between the last two ticks with `alpha`, the leftover fraction of
a tick, so motion is smooth on displays faster than the step (144 Hz against a 60 Hz step: `scripts/frame_pacing.py`).
Positions lerp, rotations nlerp. An item is blended only when the previous tick had an item of the same kind and mesh at
the same index, and nothing is blended after `GameMode.snapped` (restart, load, teleport) until two ticks have run
again. The camera keeps the game's current rotation (a mouse turn shows in the frame it happens) and moves its position
back along its last tick's motion by `1 - alpha`. The cost is one tick of latency (16.7 ms at a 60 Hz step).

`pause(reason)` / `resume(reason)` hold the loop for host reasons (a menu, a hidden tab): while any reason is held no
ticks run, no time accumulates and latched input is dropped, so pausing N frames then resuming gives the same state as
not pausing."""
from game.draw_item import DrawItem
from game.intent import Intent
from game.mode import GameMode
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose

comptime PAUSE_MENU = 1  # a menu over the game
comptime PAUSE_HIDDEN = 2  # the page or app is in the background
comptime PAUSE_HOST = 4  # anything else the host holds the game for (a dialog, a store sheet)


struct IntentLatch(Copyable, Movable):
    """The input of the frames since the last tick. Axes take the latest frame's value, look deltas add up, and a key
    that went down (jump, pause, restart) stays down until a tick takes it."""
    var pending: Intent
    var fresh: Bool  # a frame added input since the last `take`

    def __init__(out self):
        self.pending = Intent.idle()
        self.fresh = False

    def add(mut self, intent: Intent):
        if not self.fresh:
            var keep_jump = self.pending.jump
            var keep_pause = self.pending.pause
            var keep_restart = self.pending.restart
            var dx = self.pending.look_dx
            var dy = self.pending.look_dy
            self.pending = intent
            self.pending.jump = intent.jump or keep_jump
            self.pending.pause = intent.pause or keep_pause
            self.pending.restart = intent.restart or keep_restart
            self.pending.look_dx = intent.look_dx + dx
            self.pending.look_dy = intent.look_dy + dy
        else:
            self.pending.forward = intent.forward
            self.pending.right = intent.right
            self.pending.jump_buffer_ms = intent.jump_buffer_ms
            self.pending.look_dx += intent.look_dx
            self.pending.look_dy += intent.look_dy
            self.pending.jump = self.pending.jump or intent.jump
            self.pending.pause = self.pending.pause or intent.pause
            self.pending.restart = self.pending.restart or intent.restart
        self.fresh = True

    def take(mut self) -> Intent:
        """The input for one tick; the edges and look deltas are consumed, the axes stay for the frame's later ticks."""
        var out = self.pending
        self.pending.jump = False
        self.pending.pause = False
        self.pending.restart = False
        self.pending.look_dx = 0
        self.pending.look_dy = 0
        self.fresh = False
        return out

    def clear(mut self):
        self.pending = Intent.idle()
        self.fresh = False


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


struct FrameLoop(Movable):
    var acc: Float64  # seconds not yet ticked, for a game without its own clock
    var max_steps: Int  # ticks at most per frame
    var debt_dropped: Int  # frames that hit max_steps with time still owed (that time was dropped)
    var alpha: Float64  # leftover fraction of a tick after the latest frame, in [0, 1]
    var pauses: Int  # held reasons (PAUSE_*), 0 = running
    var latch: IntentLatch
    var ticks: Int  # ticks the latest frame ran
    var total_ticks: Int
    var interpolate: Bool  # False draws the latest tick as it is (the old behaviour; for comparison)
    var prev: List[DrawItem]  # the scene before the latest tick
    var prev_cam: CameraPose  # the camera before and after the latest tick
    var cur_cam: CameraPose
    var has_prev: Bool  # prev / prev_cam hold the tick before the current state, and nothing snapped since

    def __init__(out self, max_steps: Int = 8):
        self.acc = 0.0
        self.max_steps = max_steps
        self.debt_dropped = 0
        self.alpha = 1.0
        self.pauses = 0
        self.latch = IntentLatch()
        self.ticks = 0
        self.total_ticks = 0
        self.interpolate = True
        self.prev = List[DrawItem]()
        var c = CameraPose(Vec3(0, 0, 0, 0), Quat(0.0, 0.0, 0.0, 1.0), 1.0, 1.0, 0.1, 100.0)
        self.prev_cam = c
        self.cur_cam = c
        self.has_prev = False

    def reset(mut self):
        """Forget the clock, the latched input and the previous tick (a new game, a new scene)."""
        self.acc = 0.0
        self.alpha = 1.0
        self.latch.clear()
        self.ticks = 0
        self.has_prev = False
        self.prev.clear()

    def pause(mut self, reason: Int):
        self.pauses |= reason

    def resume(mut self, reason: Int):
        self.pauses &= ~reason

    def paused(self) -> Bool:
        return self.pauses != 0

    def _due(mut self, frame_dt: Float64, dt: Float64) raises -> Int:
        if not (frame_dt >= 0) or frame_dt != frame_dt or frame_dt > 1e9:
            raise Error("FrameLoop.advance: frame_dt must be finite and >= 0")
        self.acc += frame_dt
        var n = 0
        while self.acc >= dt and n < self.max_steps:
            self.acc -= dt
            n += 1
        if self.acc >= dt:
            self.acc = 0.0
            self.debt_dropped += 1
        return n

    def advance[M: GameMode](mut self, mut m: M, intent: Intent, frame_dt: Float64) raises -> Int:
        """One display frame of `m`; returns the ticks it ran (0 while paused). A game whose `tick_dt` is 0 is stepped
        with `step` once and drawn as it is."""
        var dt = m.tick_dt()
        if dt <= 0:
            m.step(intent, frame_dt)
            self.ticks = 0
            self.alpha = 1.0
            self.has_prev = False
            return 0
        self.ticks = 0
        if self.pauses != 0:
            self.latch.clear()
            return 0
        self.latch.add(intent)
        if not m.begin_frame(intent, frame_dt):
            self.latch.clear()
            if m.snapped():
                self.has_prev = False
            return 0
        var n = m.ticks_due(frame_dt)
        var own = n < 0
        if own:
            n = self._due(frame_dt, dt)
        for i in range(n):
            if i == n - 1 and self.interpolate:
                self.prev = m.scene()
                self.prev_cam = m.camera()
            m.fixed_tick(self.latch.take())
        m.end_frame(frame_dt)
        if n > 0:
            self.cur_cam = m.camera()
            self.has_prev = self.interpolate
        if m.snapped():
            self.has_prev = False
        self.ticks = n
        self.total_ticks += n
        var a = self.acc / dt if own else m.tick_alpha()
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
