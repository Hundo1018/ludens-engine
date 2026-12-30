"""3D line segments a game hands the renderer each frame (#314): `LineList`, with lines, boxes, spheres, capsules, arrows,
points and view frustums as segments. The GPU side is `app/line_pass.mojo`; `game/debug_draw.mojo` turns a physics world, a path
and ludens-core's `DrawQueue` into the same list.

    # GameMode (game/mode.mojo)
    def lines(mut self, mut out: LineList, debug: DebugWhat) raises:   # every drawn frame, `out` is empty
        out.line(self.muzzle, self.aim_point, RED, px=3.0)
        out.box(self.zone_centre, self.zone_half, Quat.identity(), YELLOW, depth=LineDepth.ghost)

Coordinates are world space, widths are pixels of the frame, whatever the distance. A colour is r g b a, 0 .. 1; `a` blends.
`LineDepth` says what a surface in front does to a line: `tested` hides it, `ghost` leaves it faint, `on_top` changes nothing.

A 2D scene uses the same list: set `flat = True` and give x and y in the units of `Scene2D`; the host then draws with the 2D
camera (`flat_view`) instead of the 3D one, over the sprites.

A list holds at most `capacity` segments and `LABELS` labels: what comes after is counted in `dropped`, not kept. A segment with
an end that is not finite is counted there too. Labels are drawn by the host as HUD text at their point (`LineLabel`)."""
from std.math import isfinite, pi
from game.camera_view import View
from game.scene2d import Scene2D
from geometry.quat import Quat
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3, cross, dot
from procedural.camera_math import CameraPose

comptime LINE_CAPACITY = 65536  # 48 B each on the GPU: 3 MB
comptime LABELS = 256
comptime CIRCLE_SEGMENTS = 24
comptime REACH = 40.0

comptime Rgba = SIMD[DType.float32, 4]


enum LineDepth(Equatable, ImplicitlyCopyable, Writable):
    """What the surfaces of the scene in front of a line do to it."""

    case tested  # they hide it
    case ghost  # the hidden part is drawn at a quarter of its alpha
    case on_top  # nothing: the line is over everything

    def code(self) -> Int:
        match self:
            case .tested:
                return 0
            case .ghost:
                return 1
            case .on_top:
                return 2


@fieldwise_init
struct Line(Copyable, ImplicitlyCopyable, Movable):
    var a: Vec3
    var b: Vec3
    var color: Rgba
    var px: Float32  # width in pixels
    var depth: LineDepth


@fieldwise_init
struct LineLabel(Copyable, Movable):
    var at: Vec3
    var text: String
    var color: Rgba


struct LineList(Movable):
    var lines: List[Line]
    var labels: List[LineLabel]
    var capacity: Int
    var dropped: Int
    var flat: Bool  # x and y are a 2D scene's: drawn with its camera

    def __init__(out self, capacity: Int = LINE_CAPACITY):
        self.lines = List[Line]()
        self.labels = List[LineLabel]()
        self.capacity = capacity
        self.dropped = 0
        self.flat = False

    def clear(mut self):
        self.lines.clear()
        self.labels.clear()
        self.dropped = 0
        self.flat = False

    def empty(self) -> Bool:
        return len(self.lines) == 0 and len(self.labels) == 0

    def line(mut self, a: Vec3, b: Vec3, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested):
        var ok = isfinite(px) and px > 0.0
        comptime for k in range(3):
            ok = ok and isfinite(a[k]) and isfinite(b[k])
        if not ok or len(self.lines) >= self.capacity:
            self.dropped += 1
            return
        self.lines.append(Line(a, b, color, px, depth))

    def polyline(mut self, points: List[Vec3], color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested, closed: Bool = False):
        for i in range(1, len(points)):
            self.line(points[i - 1], points[i], color, px, depth)
        if closed and len(points) > 2:
            self.line(points[len(points) - 1], points[0], color, px, depth)

    def label(mut self, at: Vec3, text: String, color: Rgba):
        if len(self.labels) >= LABELS or not (isfinite(at[0]) and isfinite(at[1]) and isfinite(at[2])):
            self.dropped += 1
            return
        self.labels.append(LineLabel(at, text, color))

    def point(mut self, at: Vec3, size: Real, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested):
        """A cross of three segments, `size` from the middle to an end."""
        for e in [Vec3(size, 0, 0, 0), Vec3(0, size, 0, 0), Vec3(0, 0, size, 0)]:
            self.line(at - e, at + e, color, px, depth)

    def arrow(mut self, a: Vec3, b: Vec3, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested):
        """A segment with a head of four strokes at `b`, a fifth of its length."""
        self.line(a, b, color, px, depth)
        var d = b - a
        var l2 = dot(d, d)
        if l2 < 1e-12:
            return
        var side = cross(d, Vec3(0, 1, 0, 0) if d[1] * d[1] < l2 * 0.8 else Vec3(1, 0, 0, 0))
        side = side * (l2 / dot(side, side)) ** 0.5
        var over = cross(d, side) * (Real(1.0) / l2 ** 0.5)
        var back = b - d * 0.2
        for e in [side, -side, over, -over]:
            self.line(b, back + e * 0.08, color, px, depth)

    def box(mut self, centre: Vec3, half: Vec3, rot: Quat, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested):
        """The 12 edges of a box."""
        var c = List[Vec3](capacity=8)
        for i in range(8):
            var s = Vec3(half[0] if i & 1 else -half[0], half[1] if i & 2 else -half[1], half[2] if i & 4 else -half[2], 0)
            c.append(centre + rot.rotate(s))
        self._box_edges(c, color, px, depth)

    def _box_edges(mut self, c: List[Vec3], color: Rgba, px: Float32, depth: LineDepth):
        """The edges between the corners that differ in one bit of their index."""
        for i in range(8):
            for bit in [1, 2, 4]:
                if i & bit == 0:
                    self.line(c[i], c[i | bit], color, px, depth)

    def arc(mut self, centre: Vec3, u: Vec3, v: Vec3, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested, turn: Float64 = 1.0):
        """The points centre + u cos t + v sin t for t from 0 to `turn` times a full circle."""
        var n = max(Int(Float64(CIRCLE_SEGMENTS) * turn + 0.5), 1)
        var last = centre + u
        for i in range(1, n + 1):
            var t = Real(2.0 * pi * turn * Float64(i) / Float64(n))
            var at = centre + u * cos(t) + v * sin(t)
            self.line(last, at, color, px, depth)
            last = at

    def ellipsoid(mut self, centre: Vec3, radii: Vec3, rot: Quat, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested):
        """Three rings, one around each axis."""
        var x = rot.rotate(Vec3(radii[0], 0, 0, 0))
        var y = rot.rotate(Vec3(0, radii[1], 0, 0))
        var z = rot.rotate(Vec3(0, 0, radii[2], 0))
        self.arc(centre, x, y, color, px, depth)
        self.arc(centre, y, z, color, px, depth)
        self.arc(centre, z, x, color, px, depth)

    def sphere(mut self, centre: Vec3, r: Real, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested, rot: Quat = Quat.identity()):
        self.ellipsoid(centre, Vec3(r, r, r, 0), rot, color, px, depth)

    def capsule(mut self, centre: Vec3, r: Real, half_len: Real, rot: Quat, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested):
        """Along its own y: two rings, four sides and two half rings at each end."""
        var x = rot.rotate(Vec3(r, 0, 0, 0))
        var y = rot.rotate(Vec3(0, r, 0, 0))
        var z = rot.rotate(Vec3(0, 0, r, 0))
        var up = rot.rotate(Vec3(0, half_len, 0, 0))
        self.arc(centre + up, x, z, color, px, depth)
        self.arc(centre - up, x, z, color, px, depth)
        for s in [x, -x, z, -z]:
            self.line(centre - up + s, centre + up + s, color, px, depth)
        for s in [x, z]:
            self.arc(centre + up, s, y, color, px, depth, 0.5)
            self.arc(centre - up, s, -y, color, px, depth, 0.5)

    def frustum(mut self, view: View, color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested, far: Real = 0.0):
        """What a camera sees, from its near to its far plane (`far` > 0: to there), perspective or parallel."""
        var c = List[Vec3](capacity=8)
        for i in range(8):
            var z = view.near if i & 4 == 0 else (far if far > 0.0 else view.far)
            var k = Real(1.0) if view.ortho else z
            var x = (k if i & 1 else -k) / view.sx
            var y = (k if i & 2 else -k) / view.sy
            c.append(view.eye + view.right * x + view.up * y + view.fwd * z)
        self._box_edges(c, color, px, depth)

    def clip_box(mut self, vp: List[Float32], color: Rgba, px: Float32 = 2.0, depth: LineDepth = .tested) raises:
        """The volume a view-projection maps to the clip cube (16 floats, column-major, z 0 .. 1): a light's shadow range.
        Nothing for a matrix that cannot be inverted."""
        if len(vp) != 16:
            raise Error("LineList.clip_box: a matrix has 16 numbers, not " + String(len(vp)))
        guard case .some(inv) = _inverse(vp) else:
            return
        var c = List[Vec3](capacity=8)
        for i in range(8):
            var x = 1.0 if i & 1 else -1.0
            var y = 1.0 if i & 2 else -1.0
            var z = 1.0 if i & 4 else 0.0
            var w = inv[3] * x + inv[7] * y + inv[11] * z + inv[15]
            if abs(w) < 1e-12:
                return
            c.append(Vec3(
                Real((inv[0] * x + inv[4] * y + inv[8] * z + inv[12]) / w), Real((inv[1] * x + inv[5] * y + inv[9] * z + inv[13]) / w),
                Real((inv[2] * x + inv[6] * y + inv[10] * z + inv[14]) / w), 0,
            ))
        self._box_edges(c, color, px, depth)


struct DebugWhat(Copyable, ImplicitlyCopyable, Movable):
    """What the player's console asked to see, and where the camera is."""

    var shapes: Bool
    var contacts: Bool
    var joints: Bool
    var rays: Bool
    var paths: Bool
    var lights: Bool
    var eye: Vec3  # the camera, set by the host each frame
    var reach: Real  # metres around `eye`: farther triangles of meshes and height fields are left out

    def __init__(out self):
        self.shapes = False
        self.contacts = False
        self.joints = False
        self.rays = False
        self.paths = False
        self.lights = False
        self.eye = Vec3(0, 0, 0, 0)
        self.reach = REACH

    def any(self) -> Bool:
        return self.shapes or self.contacts or self.joints or self.rays or self.paths or self.lights

    def _set_all(mut self, on: Bool):
        self.shapes = on
        self.contacts = on
        self.joints = on
        self.rays = on
        self.paths = on
        self.lights = on

    def _toggle(mut self, word: String) -> Bool:
        """Turn one kind over; False for a word that is none."""
        if word == "shapes":
            self.shapes = not self.shapes
        elif word == "contacts":
            self.contacts = not self.contacts
        elif word == "joints":
            self.joints = not self.joints
        elif word == "rays":
            self.rays = not self.rays
        elif word == "paths":
            self.paths = not self.paths
        elif word == "lights":
            self.lights = not self.lights
        else:
            return False
        return True

    def command(mut self, args: List[String]) raises -> String:
        """The console's `debug` line. Returns what is on. Nothing changes when a word is refused."""
        var next = self
        var i = 0
        while i < len(args):
            if args[i] == "off" or args[i] == "all":
                next._set_all(args[i] == "all")
            elif args[i] == "reach":
                i += 1
                if i == len(args):
                    raise Error("debug reach: how many metres?")
                var m = Float64(args[i])
                if not (m > 0.0 and m <= 10000.0):
                    raise Error("debug reach: more than 0 and at most 10000 metres")
                next.reach = Real(m)
            elif not next._toggle(args[i]):
                raise Error("debug: no '" + args[i] + "' (shapes contacts joints rays paths lights, all, off, reach <m>)")
            i += 1
        self = next
        return "debug: " + self.words()

    def words(self) -> String:
        """The kinds that are on, `off` for none."""
        var out = String()
        if self.shapes:
            out += " shapes"
        if self.contacts:
            out += " contacts"
        if self.joints:
            out += " joints"
        if self.rays:
            out += " rays"
        if self.paths:
            out += " paths"
        if self.lights:
            out += " lights"
        return String(out[byte=1:]) if out.byte_length() > 0 else String("off")


def _inverse(m: List[Float32]) -> Optional[List[Float64]]:
    """The inverse of a 4 x 4 matrix by elimination with row exchanges; none when a pivot is 0. The storage order does not matter:
    the inverse of the transpose is the transpose of the inverse."""
    var a = List[Float64](capacity=32)
    for r in range(4):
        for c in range(4):
            a.append(Float64(m[4 * r + c]))
        for c in range(4):
            a.append(1.0 if r == c else 0.0)
    for k in range(4):
        var p = k
        for r in range(k + 1, 4):
            if abs(a[8 * r + k]) > abs(a[8 * p + k]):
                p = r
        var d = a[8 * p + k]
        if not (abs(d) > 1e-20):
            return None
        for c in range(8):
            var t = a[8 * p + c] / d
            a[8 * p + c] = a[8 * k + c]
            a[8 * k + c] = t
        for r in range(4):
            if r != k:
                var f = a[8 * r + k]
                for c in range(8):
                    a[8 * r + c] -= f * a[8 * k + c]
    var out = List[Float64](capacity=16)
    for r in range(4):
        for c in range(4):
            out.append(a[8 * r + 4 + c])
    return out^


def flat_view(s: Scene2D, aspect: Real) -> View:
    """The 2D scene's camera as a view of the plane z = 0, looking along -z."""
    var pose = CameraPose(Vec3(Real(s.cam_x), Real(s.cam_y), 1, 0), Quat.identity(), 1.0, aspect, 0.0, 2.0)
    return View.orthographic(pose, Real(s.half_height), aspect)
