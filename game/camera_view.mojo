"""A camera pose as the numbers the vertex shader needs, and the same projection on the CPU so a test can check it.

Right-handed view space looking down -z. `project` returns clip coordinates (x, y, z, w); the point is on screen when
-w <= x <= w, -w <= y <= w and 0 <= z <= w. z is linear in view depth, which is all the painter's-order renderer needs.

The other way: `unproject(px, py, width, height)` turns a canvas pixel (origin top-left) into the ray of world points that
land on it (`ViewRay`): from the eye for a perspective view, from the pixel's place on the eye's plane along the view
direction for an orthographic one. Pass it to a ray query (core `collision/world_query.mojo`) to pick what is under the
pointer, or intersect it with a plane (`ViewRay.hit_plane`) for a ground point. `screen(p, width, height)` is `project` in
pixels."""
from geometry.trig import sin, cos
from geometry.vec import Real, Vec3, dot, normalize
from procedural.camera_math import CameraPose


struct Clip(Copyable, ImplicitlyCopyable, Movable):
    var x: Real
    var y: Real
    var z: Real
    var w: Real

    def __init__(out self, x: Real, y: Real, z: Real, w: Real):
        self.x = x
        self.y = y
        self.z = z
        self.w = w

    def on_screen(self) -> Bool:
        return self.w > 0 and abs(self.x) <= self.w and abs(self.y) <= self.w and self.z >= 0 and self.z <= self.w


struct ViewRay(Copyable, ImplicitlyCopyable, Movable):
    """The world points under one pixel: `origin + t * dir` for t >= 0, `dir` of length 1."""
    var origin: Vec3
    var dir: Vec3

    def __init__(out self, origin: Vec3, dir: Vec3):
        self.origin = origin
        self.dir = dir

    def at(self, t: Real) -> Vec3:
        return self.origin + self.dir * t

    def hit_plane(self, point: Vec3, normal: Vec3) -> Real:
        """The t at which the ray meets the plane through `point` with `normal`; -1 when it runs parallel or the plane is behind."""
        var d = dot(self.dir, normal)
        if abs(d) < 1e-8:
            return -1.0
        var t = dot(point - self.origin, normal) / d
        return t if t >= 0 else -1.0


struct View(Copyable, Movable):
    var eye: Vec3
    var right: Vec3
    var up: Vec3
    var fwd: Vec3
    var sx: Real  # 1 / (aspect * tan(fov / 2))
    var sy: Real  # 1 / tan(fov / 2)
    var near: Real
    var far: Real
    var ortho: Bool  # parallel projection: sx and sy are then 1 / half-width and 1 / half-height in metres

    def __init__(out self, cam: CameraPose, aspect: Real):
        var half = cam.fov_y * 0.5
        var t = sin(half) / cos(half)
        self.eye = cam.position
        self.right = cam.right()
        self.up = cam.up()
        self.fwd = cam.forward()
        self.sx = 1.0 / (aspect * t)
        self.sy = 1.0 / t
        self.near = cam.near
        self.far = cam.far
        self.ortho = False

    @staticmethod
    def orthographic(cam: CameraPose, half_height: Real, aspect: Real) -> Self:
        """The camera's pose with a parallel projection: 2 half_height metres from the bottom of the picture to the
        top, whatever the distance (the pose's field of view is not used)."""
        var v = Self(cam, aspect)
        v.sx = 1.0 / (half_height * aspect)
        v.sy = 1.0 / half_height
        v.ortho = True
        return v^

    def depth(self, p: Vec3) -> Real:
        """Distance along the view direction; negative behind the camera."""
        var d = p - self.eye
        return d[0] * self.fwd[0] + d[1] * self.fwd[1] + d[2] * self.fwd[2]

    def project(self, p: Vec3) -> Clip:
        var d = p - self.eye
        var x = d[0] * self.right[0] + d[1] * self.right[1] + d[2] * self.right[2]
        var y = d[0] * self.up[0] + d[1] * self.up[1] + d[2] * self.up[2]
        var z = self.depth(p)
        if self.ortho:
            return Clip(x * self.sx, y * self.sy, (z - self.near) / (self.far - self.near), 1.0)
        return Clip(x * self.sx, y * self.sy, self.far * (z - self.near) / (self.far - self.near), z)

    def screen(self, p: Vec3, width: Real, height: Real) -> Tuple[Real, Real, Bool]:
        """Where `p` lands in canvas pixels (origin top-left, y down), and whether it is on screen."""
        var c = self.project(p)
        if c.w <= 0:
            return (Real(-1), Real(-1), False)
        var nx = c.x / c.w
        var ny = c.y / c.w
        return ((nx * 0.5 + 0.5) * width, (0.5 - ny * 0.5) * height, c.on_screen())

    def unproject(self, px: Real, py: Real, width: Real, height: Real) -> ViewRay:
        """The ray of world points that `screen` puts at the canvas pixel (px, py); see the module docstring."""
        var nx = 2.0 * px / width - 1.0
        var ny = 1.0 - 2.0 * py / height
        var side = self.right * (nx / self.sx) + self.up * (ny / self.sy)
        if self.ortho:
            return ViewRay(self.eye + side, self.fwd)
        return ViewRay(self.eye, normalize(side + self.fwd))
