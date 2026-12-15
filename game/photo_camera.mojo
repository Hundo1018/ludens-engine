"""Photo mode (docs/console.md, issue #146): a free camera inside a bound, lens and picture settings, and the size of the
capture. No GPU and no window: the host (app/main.mojo) applies it.

While `active`:
  - the host does not call `GameMode.step`: the simulation stands still (its hash does not change);
  - the camera is `pose()`: it starts where the game's camera was (`enter`) and flies with the intent (forward / right
    along the view, up / down with `move(..., up)`, look with the pointer). Its position is kept inside a sphere of
    `radius` metres around the start and above `floor_y`, so a player cannot fly out of the level or under it;
  - the HUD is not drawn (`hud_hidden`);
  - the lens is a `ZoomLens` (game/zoom_lens.mojo): it starts at the focal length of the game's field of view and
    `set_focal(mm)` (the cvar `photo.focal`) or `zoom(dir, dt)` (held Z / X) moves it, over `ZOOM_TIME`, between
    PHOTO_MIN_MM and PHOTO_MAX_MM; `move` steps it and writes its field into `fov_y`. Looking around turns by
    PHOTO_LOOK times fov_y over the field at `enter`, so a long lens does not swing the view faster on screen;
  - `focus` (m), `fstop` (0 = pinhole), `exposure` (EV, applied as 2^EV) and the post-effect numbers `bloom`,
    `grade` go to the photo pipeline (app/photo.mojo). Each setter clamps to its range and returns the value it kept;
  - the game's own post stages are drawn after the photo stages; `set_user(i, v)` replaces number i of the four they
    read (`Frame.user`) for the photo, NaN gives it back to the game (`post_user(game)` merges them);
  - `capture_size(w, h)` is the frame times `scale` (2 by default), each side at most MAX_CAPTURE_SIDE.

Leaving (`leave`) gives the game back its own camera."""
from std.math import atan2, sqrt
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from game.zoom_lens import ZoomLens

comptime PHOTO_RADIUS: Real = 12.0  # metres the camera may move away from where photo mode started
comptime PHOTO_SPEED: Real = 4.0  # metres per second at full intent
comptime PHOTO_LOOK: Real = 0.004  # radians per pixel of pointer movement
comptime MAX_CAPTURE_SIDE: Int = 8192  # WebGPU's default maxTextureDimension2D
comptime PITCH_LIMIT: Real = 1.5  # radians up or down (just under 90 degrees)
comptime PHOTO_MIN_MM: Float64 = 12.0  # shortest focal length in photo mode (90 degrees vertical on a 24 mm sensor)
comptime PHOTO_MAX_MM: Float64 = 300.0  # longest (4.6 degrees)
comptime PHOTO_ZOOM_RATE: Float64 = 1.5  # stops per second (doublings of the focal length) while a zoom key is held


struct PhotoMode(Copyable, Movable):
    var active: Bool
    var origin: Vec3  # the camera's position when photo mode started: the centre of the bound
    var pos: Vec3
    var yaw: Real  # about +y; 0 looks down -z
    var pitch: Real
    var fov_y: Real  # the lens's field (`lens.fov_y()`), kept here for `pose`
    var lens: ZoomLens
    var enter_fov: Real  # the field when photo mode started: looking is scaled by fov_y / enter_fov
    var aspect: Real
    var near: Real
    var far: Real
    var radius: Real
    var floor_y: Real  # the camera stays above this height
    var focus: Float32
    var fstop: Float32
    var exposure: Float32  # EV
    var bloom: Float32  # bloom intensity, 0 = off
    var grade: Float32  # colour-grade amount, 0..1
    var user: SIMD[DType.float32, 4]  # the game's post stages' four numbers (Frame.user) while in photo mode; NaN = the game's own
    var scale: Int  # capture size = frame size times this
    var hud_hidden: Bool
    var clamped: Int  # moves the bound cut short (for tests and the overlay)

    def __init__(out self):
        self.active = False
        self.origin = Vec3(0.0, 0.0, 0.0, 0.0)
        self.pos = self.origin
        self.yaw = 0.0
        self.pitch = 0.0
        self.lens = ZoomLens()
        self.lens.set_range(PHOTO_MIN_MM, PHOTO_MAX_MM)
        self.lens.match_fov(1.0)
        self.fov_y = self.lens.fov_y()
        self.enter_fov = self.fov_y
        self.aspect = 1.78
        self.near = 0.1
        self.far = 400.0
        self.radius = PHOTO_RADIUS
        self.floor_y = 0.05
        self.focus = 8.0
        self.fstop = 0.0
        self.exposure = 0.0
        self.bloom = 0.0
        self.grade = 0.0
        self.user = SIMD[DType.float32, 4](_nan())
        self.scale = 2
        self.hud_hidden = True
        self.clamped = 0

    def enter(mut self, cam: CameraPose):
        """Start at the game's camera: same place, same heading (yaw and pitch from its forward axis)."""
        self.active = True
        self.origin = cam.position
        self.pos = cam.position
        var f = cam.forward()
        self.yaw = _atan2(-f[0], -f[2])
        var h = sqrt(f[0] * f[0] + f[2] * f[2])
        self.pitch = _atan2(f[1], h)
        self.lens.match_fov(cam.fov_y)  # a field outside 12 .. 300 mm is clamped into it
        self.fov_y = self.lens.fov_y()
        self.enter_fov = self.fov_y
        self.aspect = cam.aspect
        self.near = cam.near
        self.far = cam.far
        self.floor_y = min(self.floor_y, cam.position[1])
        self.clamped = 0

    def leave(mut self):
        self.active = False

    def rotation(self) -> Quat:
        var q_yaw = Quat.from_axis_angle(Vec3(0.0, 1.0, 0.0, 0.0), self.yaw)
        var q_pitch = Quat.from_axis_angle(Vec3(1.0, 0.0, 0.0, 0.0), self.pitch)
        return q_yaw * q_pitch

    def pose(self) -> CameraPose:
        return CameraPose(self.pos, self.rotation(), self.fov_y, self.aspect, self.near, self.far)

    def move(mut self, forward: Real, right: Real, up: Real, look_dx: Real, look_dy: Real, dt: Float64):
        """One frame of flying: the zoom moves, the view turns by the pointer, then the camera moves along the view; the
        result is kept inside the bound."""
        self.lens.step(dt)
        self.fov_y = self.lens.fov_y()
        var look = PHOTO_LOOK * self.fov_y / self.enter_fov
        self.yaw -= look_dx * look
        self.pitch -= look_dy * look
        self.pitch = max(-PITCH_LIMIT, min(PITCH_LIMIT, self.pitch))
        var rot = self.rotation()
        var f = rot.rotate(Vec3(0.0, 0.0, -1.0, 0.0))
        var r = rot.rotate(Vec3(1.0, 0.0, 0.0, 0.0))
        var step = Real(dt) * PHOTO_SPEED
        var want = self.pos + (f * forward + r * right + Vec3(0.0, 1.0, 0.0, 0.0) * up) * step
        self.pos = self.bounded(want)

    def bounded(mut self, p: Vec3) -> Vec3:
        var q = p
        var cut = False
        if q[1] < self.floor_y:
            q = Vec3(q[0], self.floor_y, q[2], 0.0)
            cut = True
        var d = q - self.origin
        var len = sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])
        if len > self.radius:
            q = self.origin + d * (self.radius / len)
            cut = True
        if cut:
            self.clamped += 1
        return q

    def set_focal(mut self, mm: Float32) -> Float32:
        """Zoom to this focal length (mm, PHOTO_MIN_MM .. PHOTO_MAX_MM); `move` gets there over ZOOM_TIME. Returns
        the target kept."""
        return Float32(self.lens.zoom_to(Float64(mm)))

    def zoom(mut self, dir: Real, dt: Float64):
        """A zoom key held for dt seconds: dir 1 zooms in (longer lens), -1 out, PHOTO_ZOOM_RATE stops a second."""
        if dir != 0:
            _ = self.lens.zoom_by(Float64(dir) * PHOTO_ZOOM_RATE * dt)

    def set_focus(mut self, m: Float32) -> Float32:
        self.focus = max(Float32(0.2), min(Float32(1000.0), m))
        return self.focus

    def set_fstop(mut self, n: Float32) -> Float32:
        """0 is a pinhole (no blur); otherwise 1.0 .. 32."""
        self.fstop = Float32(0.0) if n <= 0 else max(Float32(1.0), min(Float32(32.0), n))
        return self.fstop

    def set_exposure(mut self, ev: Float32) -> Float32:
        self.exposure = max(Float32(-4.0), min(Float32(4.0), ev))
        return self.exposure

    def set_bloom(mut self, v: Float32) -> Float32:
        self.bloom = max(Float32(0.0), min(Float32(4.0), v))
        return self.bloom

    def set_grade(mut self, v: Float32) -> Float32:
        self.grade = max(Float32(0.0), min(Float32(1.0), v))
        return self.grade

    def set_user(mut self, i: Int, v: Float32) -> Float32:
        """Number `i` (0 .. 3) of the four the game's own post stages read (`Frame.user`, SceneRendererOf.post_user), for the
        photo only: -1000 .. 1000. NaN gives the number back to the game. Returns the value kept (NaN when given back);
        an index out of range changes nothing and returns NaN."""
        if i < 0 or i > 3:
            return _nan()
        if v != v:
            self.user[i] = _nan()
        else:
            self.user[i] = max(Float32(-1000.0), min(Float32(1000.0), v))
        return self.user[i]

    def post_user(self, game: SIMD[DType.float32, 4]) -> SIMD[DType.float32, 4]:
        """The four numbers for the photo: the game's (`game`), each replaced by the photo's where one was set."""
        var out = game
        for i in range(4):
            if self.user[i] == self.user[i]:
                out[i] = self.user[i]
        return out

    def set_scale(mut self, k: Int) -> Int:
        self.scale = max(1, min(8, k))
        return self.scale

    def capture_size(self, width: Int, height: Int) -> Tuple[Int, Int]:
        """The frame times `scale`, scaled down together (same proportions) if a side would pass MAX_CAPTURE_SIDE."""
        var w = width * self.scale
        var h = height * self.scale
        var big = max(w, h)
        if big > MAX_CAPTURE_SIDE:
            w = w * MAX_CAPTURE_SIDE // big
            h = h * MAX_CAPTURE_SIDE // big
        return (max(w, 1), max(h, 1))


def _nan() -> Float32:
    var z = Float32(0.0)
    return z / z


def _atan2(y: Real, x: Real) -> Real:
    """The standard library's atan2 (geometry.trig has sin and cos only). Photo mode moves no body, so its last bits
    do not have to match between targets."""
    return Real(atan2(Float64(y), Float64(x)))
