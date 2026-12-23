"""2D camera follow (#211): a dead zone, look-ahead, room bounds, critically damped smoothing and pixel snapping, one
fixed tick at a time.

Each `step(target_x, target_y, vel_x, vel_y)` is one game tick:

1. Dead zone: `focus` is the centre of a `dead_w` x `dead_h` rectangle (world units). It moves only as far as the target
   pushes past an edge, so a target that moves inside the rectangle leaves the camera where it is.
2. Look-ahead: when |vel_x| > `lead_min_speed` the lead direction on x becomes the sign of vel_x (y the same way with
   `lead_y`); below that speed the last direction is kept. The lead offset (`lead_x` * direction) is approached by a
   critically damped spring with `lead_half_life` seconds, so turning around moves the view to the other side over a few
   ticks instead of in one.
3. Goal = focus + lead + (`offset_x`, `offset_y`), clamped so that the view (`half_w()` x `half_h` around the goal) stays
   inside the room rectangle. On an axis where the room is smaller than the view, the goal is the room's centre.
4. The position goes toward the goal by a critically damped spring with `half_life` seconds (0: it is the goal; within
   1e-9 of the goal at a speed below 1e-9 it rests on the goal exactly), then is
   clamped to the room once more. A critically damped spring does not overshoot a fixed goal; the second clamp keeps
   "the view never leaves the room" exact while the goal moves.

Rooms: `set_room(min_x, min_y, max_x, max_y, RoomChange.cut)` puts the camera on the new goal in the same call (velocity 0).
`RoomChange.smooth` lets the spring carry it there and lifts the clamp of step 4 until the position is within 1/1024 unit of
the new room's range on both axes. `clear_room()` removes the bounds.

Determinism: Float64 with + - * / and `floor` only. The spring's per-tick factor exp(-k dt) comes from `exp_neg` (halving
and a Taylor series, no libm call), computed once when a half-life changes. The same calls give the same bits on native
and wasm64 (`pixi run -e wasm sprites-same` compares a 600-tick run).

View: `view_x(shake_x)` / `view_y(shake_y)` are the position plus a shake offset (game/camera_shake.mojo
`CameraShake.offset_x(scale)`), rounded to whole virtual pixels when `ppu` > 0. Give them to the sprite pass
(its cam_x and cam_y, with half_height = half_h). `screen_to_world` and `world_to_screen` map window pixels
(origin top-left, y down) to world units (y up) for the same view; `screen_to_world_in` does it inside a `PixelGrid`
viewport (letterbox bars).

Standard library and game/sprites.mojo (`PixelGrid`, `snap`)."""
from std.math import floor

from game.sprites import PixelGrid, snap


enum RoomChange(Equatable, ImplicitlyCopyable, Writable):
    """How the camera enters a new room."""

    case cut  # set_room: the camera jumps to the new room
    case smooth  # set_room: the spring carries it there



def exp_neg(a: Float64) -> Float64:
    """exp(-a) for a >= 0 with + - * / only: a is halved until it is at most 1/2, a 14-term Taylor series gives exp(-a),
    and the result is squared back once per halving. Against glibc's exp, relative error below 1e-15 for a <= 1 (a spring's k dt)
and below 1e-13 for a <= 50 (tests/camera2d.mojo)."""
    if a <= 0.0:
        return 1.0
    var x = a
    var n = 0
    while x > 0.5 and n < 64:
        x *= 0.5
        n += 1
    var term = Float64(1.0)
    var sum = Float64(1.0)
    for i in range(1, 15):
        term = term * (-x) / Float64(i)
        sum += term
    for _ in range(n):
        sum *= sum
    return sum


struct Spring1(Copyable, ImplicitlyCopyable, Movable):
    """A critically damped spring on one axis with a fixed time step: the exact solution of x'' = -k^2 (x - g) - 2k x',
    as ludens-core's procedural/camera_math.mojo spring_damp writes it, with k = 2 ln 2 / half_life."""

    var k: Float64  # 0: no smoothing
    var e: Float64  # exp(-k dt)
    var dt: Float64

    def __init__(out self, half_life: Float64, dt: Float64):
        self.dt = dt
        if half_life <= 0.0:
            self.k = 0.0
            self.e = 0.0
        else:
            self.k = 2.0 * 0.6931471805599453 / half_life
            self.e = exp_neg(self.k * dt)

    def step(self, x: Float64, v: Float64, goal: Float64) -> Tuple[Float64, Float64]:
        """(position, velocity) one step later."""
        if self.k == 0.0:
            return (goal, 0.0)
        var j0 = x - goal
        if abs(j0) < 1e-9 and abs(v) < 1e-9:
            return (goal, 0.0)  # settled: rest exactly on the goal instead of approaching it forever
        var j1 = v + j0 * self.k
        return (goal + (j0 + j1 * self.dt) * self.e, (v - j1 * (self.k * self.dt)) * self.e)


def _clamp_axis(c: Float64, half: Float64, lo: Float64, hi: Float64) -> Float64:
    """c moved so that [c - half, c + half] is inside [lo, hi]; the middle of [lo, hi] when the room is narrower."""
    var a = lo + half
    var b = hi - half
    if a > b:
        return (lo + hi) * 0.5
    return a if c < a else (b if c > b else c)


def _inside_axis(c: Float64, half: Float64, lo: Float64, hi: Float64) -> Bool:
    var a = lo + half
    var b = hi - half
    var tol = 1.0 / 1024.0  # 1/16 of a pixel at 64 pixels per unit: the clamp's correction is not visible
    if a > b:
        return abs(c - (lo + hi) * 0.5) <= tol
    return c >= a - tol and c <= b + tol


struct Camera2D(Copyable, Movable):
    """A follow camera for one target. Set the fields, `reset` on the target, then `step` once per tick."""

    var x: Float64  # the camera centre, world units (no shake, no snapping)
    var y: Float64
    var vx: Float64  # the spring's velocity
    var vy: Float64
    var focus_x: Float64  # the dead zone's centre
    var focus_y: Float64
    var half_h: Float64  # half the view's height in world units (the sprite pass's half_height)
    var aspect: Float64  # width / height of the view
    var dead_w: Float64  # dead zone size; 0 = the focus is the target
    var dead_h: Float64
    var lead_x: Float64  # look-ahead distance at full lead; 0 = none
    var lead_y: Float64
    var lead_min_speed: Float64  # |velocity| above which the lead direction follows the velocity's sign
    var lead_dir_x: Int  # -1, 0, 1
    var lead_dir_y: Int
    var lead_off_x: Float64  # the lead now (spring state)
    var lead_off_y: Float64
    var lead_vx: Float64
    var lead_vy: Float64
    var offset_x: Float64  # fixed framing offset, e.g. show more above the player
    var offset_y: Float64
    var has_room: Bool
    var room_min_x: Float64
    var room_min_y: Float64
    var room_max_x: Float64
    var room_max_y: Float64
    var entering: Bool  # RoomChange.smooth under way: the final clamp waits until the camera is inside
    var ppu: Float64  # virtual pixels per world unit for view_x / view_y; 0 = no rounding
    var tick_hz: Int
    var spring: Spring1
    var lead_spring: Spring1
    var ticks: Int

    def __init__(out self, half_h: Float64, aspect: Float64, tick_hz: Int = 60, half_life: Float64 = 0.15,
                 lead_half_life: Float64 = 0.4):
        self.x = 0.0
        self.y = 0.0
        self.vx = 0.0
        self.vy = 0.0
        self.focus_x = 0.0
        self.focus_y = 0.0
        self.half_h = half_h
        self.aspect = aspect
        self.dead_w = 0.0
        self.dead_h = 0.0
        self.lead_x = 0.0
        self.lead_y = 0.0
        self.lead_min_speed = 0.5
        self.lead_dir_x = 0
        self.lead_dir_y = 0
        self.lead_off_x = 0.0
        self.lead_off_y = 0.0
        self.lead_vx = 0.0
        self.lead_vy = 0.0
        self.offset_x = 0.0
        self.offset_y = 0.0
        self.has_room = False
        self.room_min_x = 0.0
        self.room_min_y = 0.0
        self.room_max_x = 0.0
        self.room_max_y = 0.0
        self.entering = False
        self.ppu = 0.0
        self.tick_hz = max(tick_hz, 1)
        var dt = 1.0 / Float64(self.tick_hz)
        self.spring = Spring1(half_life, dt)
        self.lead_spring = Spring1(lead_half_life, dt)
        self.ticks = 0

    def half_w(self) -> Float64:
        return self.half_h * self.aspect

    def set_smoothing(mut self, half_life: Float64, lead_half_life: Float64):
        """Seconds for the position and the lead to close half the gap; 0 = no smoothing."""
        var dt = 1.0 / Float64(self.tick_hz)
        self.spring = Spring1(half_life, dt)
        self.lead_spring = Spring1(lead_half_life, dt)

    def set_dead_zone(mut self, w: Float64, h: Float64):
        self.dead_w = max(w, 0.0)
        self.dead_h = max(h, 0.0)

    def set_lead(mut self, x: Float64, y: Float64, min_speed: Float64 = 0.5):
        self.lead_x = x
        self.lead_y = y
        self.lead_min_speed = min_speed

    def goal(self) -> Tuple[Float64, Float64]:
        """Where the camera is heading this tick: focus + lead + offset, clamped to the room."""
        var gx = self.focus_x + self.lead_off_x + self.offset_x
        var gy = self.focus_y + self.lead_off_y + self.offset_y
        if self.has_room:
            gx = _clamp_axis(gx, self.half_w(), self.room_min_x, self.room_max_x)
            gy = _clamp_axis(gy, self.half_h, self.room_min_y, self.room_max_y)
        return (gx, gy)

    def reset(mut self, target_x: Float64, target_y: Float64):
        """Put the camera on the target at once: no lead, no velocity, the room's clamp applied."""
        self.focus_x = target_x
        self.focus_y = target_y
        self.lead_dir_x = 0
        self.lead_dir_y = 0
        self.lead_off_x = 0.0
        self.lead_off_y = 0.0
        self.lead_vx = 0.0
        self.lead_vy = 0.0
        self.entering = False
        var g = self.goal()
        self.x = g[0]
        self.y = g[1]
        self.vx = 0.0
        self.vy = 0.0

    def set_room(mut self, min_x: Float64, min_y: Float64, max_x: Float64, max_y: Float64, mode: RoomChange = .cut):
        """Keep the view inside this rectangle from now on. RoomChange.cut jumps there now; RoomChange.smooth lets the spring move
        the camera and clamps only once it is inside."""
        self.has_room = True
        self.room_min_x = min(min_x, max_x)
        self.room_min_y = min(min_y, max_y)
        self.room_max_x = max(min_x, max_x)
        self.room_max_y = max(min_y, max_y)
        if mode == .smooth:
            self.entering = not self.inside_room()
        else:
            self.entering = False
            var g = self.goal()
            self.x = g[0]
            self.y = g[1]
            self.vx = 0.0
            self.vy = 0.0

    def clear_room(mut self):
        self.has_room = False
        self.entering = False

    def inside_room(self) -> Bool:
        """True when the view at the current position is inside the room (or there is no room)."""
        if not self.has_room:
            return True
        return _inside_axis(self.x, self.half_w(), self.room_min_x, self.room_max_x) and _inside_axis(
            self.y, self.half_h, self.room_min_y, self.room_max_y
        )

    def step(mut self, target_x: Float64, target_y: Float64, vel_x: Float64 = 0.0, vel_y: Float64 = 0.0):
        """One tick toward the target (world units) moving at (vel_x, vel_y) units per second."""
        # 1. dead zone
        var hw = self.dead_w * 0.5
        var hh = self.dead_h * 0.5
        if target_x > self.focus_x + hw:
            self.focus_x = target_x - hw
        elif target_x < self.focus_x - hw:
            self.focus_x = target_x + hw
        if target_y > self.focus_y + hh:
            self.focus_y = target_y - hh
        elif target_y < self.focus_y - hh:
            self.focus_y = target_y + hh
        # 2. look-ahead
        if vel_x > self.lead_min_speed:
            self.lead_dir_x = 1
        elif vel_x < -self.lead_min_speed:
            self.lead_dir_x = -1
        if vel_y > self.lead_min_speed:
            self.lead_dir_y = 1
        elif vel_y < -self.lead_min_speed:
            self.lead_dir_y = -1
        var lx = self.lead_spring.step(self.lead_off_x, self.lead_vx, self.lead_x * Float64(self.lead_dir_x))
        var ly = self.lead_spring.step(self.lead_off_y, self.lead_vy, self.lead_y * Float64(self.lead_dir_y))
        self.lead_off_x = lx[0]
        self.lead_vx = lx[1]
        self.lead_off_y = ly[0]
        self.lead_vy = ly[1]
        # 3. goal, 4. spring and the room's clamp
        var g = self.goal()
        var sx = self.spring.step(self.x, self.vx, g[0])
        var sy = self.spring.step(self.y, self.vy, g[1])
        self.x = sx[0]
        self.vx = sx[1]
        self.y = sy[0]
        self.vy = sy[1]
        if self.has_room:
            if self.entering and self.inside_room():
                self.entering = False
            if not self.entering:
                var cx = _clamp_axis(self.x, self.half_w(), self.room_min_x, self.room_max_x)
                var cy = _clamp_axis(self.y, self.half_h, self.room_min_y, self.room_max_y)
                if cx != self.x:
                    self.x = cx
                    self.vx = 0.0
                if cy != self.y:
                    self.y = cy
                    self.vy = 0.0
        self.ticks += 1

    def view_x(self, shake_x: Float64 = 0.0) -> Float64:
        """The centre the picture is drawn around: position + shake, rounded to whole virtual pixels when ppu > 0."""
        var v = self.x + shake_x
        return snap(v, self.ppu) if self.ppu > 0.0 else v

    def view_y(self, shake_y: Float64 = 0.0) -> Float64:
        var v = self.y + shake_y
        return snap(v, self.ppu) if self.ppu > 0.0 else v

    def screen_to_world(self, px: Float64, py: Float64, w: Float64, h: Float64, shake_x: Float64 = 0.0,
                        shake_y: Float64 = 0.0) -> Tuple[Float64, Float64]:
        """A window pixel (origin top-left, y down, `w` x `h` pixels showing the whole view) as a world point."""
        var nx = px / w * 2.0 - 1.0
        var ny = 1.0 - py / h * 2.0
        return (self.view_x(shake_x) + nx * self.half_w(), self.view_y(shake_y) + ny * self.half_h)

    def world_to_screen(self, wx: Float64, wy: Float64, w: Float64, h: Float64, shake_x: Float64 = 0.0,
                        shake_y: Float64 = 0.0) -> Tuple[Float64, Float64]:
        """The inverse of `screen_to_world`."""
        var nx = (wx - self.view_x(shake_x)) / self.half_w()
        var ny = (wy - self.view_y(shake_y)) / self.half_h
        return ((nx + 1.0) * 0.5 * w, (1.0 - ny) * 0.5 * h)

    def screen_to_world_in(self, px: Float64, py: Float64, grid: PixelGrid, shake_x: Float64 = 0.0,
                           shake_y: Float64 = 0.0) -> Tuple[Float64, Float64]:
        """Like `screen_to_world` for a window that shows the view in `grid`'s viewport (bars outside it). A pixel on a
        bar maps past the view's edge, which callers can test with `in_grid`."""
        return self.screen_to_world(px - Float64(grid.x), py - Float64(grid.y), Float64(grid.w), Float64(grid.h), shake_x,
                                    shake_y)


def in_grid(px: Float64, py: Float64, grid: PixelGrid) -> Bool:
    """True when the window pixel is inside the grid's viewport, not on a bar."""
    return px >= Float64(grid.x) and py >= Float64(grid.y) and px < Float64(grid.x + grid.w) and py < Float64(grid.y + grid.h)
