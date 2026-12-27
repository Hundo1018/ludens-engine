"""The handles over the selection in the scene: arrows and a square that move it, rings that turn it, cubes that size it.

    var g = Gizmo()
    g.place(view, w, h, k, recs_middle, frame, how)     # once a frame: where every handle is in the window
    if case .some(p) = g.hit(x, y): g.take(p, x, y)     # a finger went down on one
    var line = g.drag(x, y)                             # where it is now: the command line of the whole drag, or ""

The handles keep their size on the screen (`REACH_DP`), whatever the distance. One that could not be dragged with any
precision is not there: an arrow that points at the eye, a square seen from its edge. A finger takes the nearest handle within
`TOUCH_DP`, more than twice what is drawn.

A drag is measured from where it began, never from the frame before, and in steps: `MOVE_STEP` metres, `TURN_STEP` degrees,
`SIZE_STEP` metres of a side, `SCALE_STEP` of the size. So the line it gives says the whole drag, and `Journal.run_whole`
puts it in the place of the line before. The commands are in editor/builtin.mojo."""
from embed.scene_io import SceneBody
from game.camera_view import View
from geometry.quat import Quat
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3, cross, dot, normalize
from std.math import atan2, floor, pi, sqrt
from ui.draw import Color, DrawList
from ui.geom import Rect

comptime REACH_DP = Float32(84)  # how long an arrow is when it lies across the view
comptime RING = Real(0.9)  # a ring's radius, of that
comptime TOUCH_DP = Float32(24)
comptime MOVE_STEP = 0.1
comptime TURN_STEP = 5
comptime SIZE_STEP = 0.1
comptime SCALE_STEP = 0.05
comptime SCALE_DP = Float32(120)  # this far up or to the right doubles the size
comptime RING_PARTS = 48
comptime END_ON = Real(0.97)  # an arrow this much along the line of sight is not there
comptime EDGE_ON = Real(0.2)  # a plane seen under a flatter angle: no square; a ring is then turned along its line on the screen
comptime FAR = Real(1000)  # a drag to the horizon stops here


enum GizmoKind(Equatable, ImplicitlyCopyable, Writable):
    case move
    case turn
    case size

    def code(self) -> Int:
        """Its button's place in the bar, and the number `state()` prints."""
        match self:
            case .move:
                return 0
            case .turn:
                return 1
            case .size:
                return 2

    @staticmethod
    def of(code: Int) -> GizmoKind:
        return GizmoKind.turn if code == 1 else (GizmoKind.size if code == 2 else GizmoKind.move)


union Grip(Equatable, ImplicitlyCopyable):
    """One handle."""

    case arrow(Int)  # moves along the world's axis 0 .. 2
    case ground()  # moves over the ground
    case ring(Int)  # turns about the world's axis
    case side(Int)  # sizes along the body's own axis
    case whole()  # sizes all of it

    def word(self) -> String:
        """The name a check finds it by (`EditorMode.ui_report`)."""
        match self:
            case .arrow(a):
                return "move_" + axis_name(a)
            case .ground():
                return "move_ground"
            case .ring(a):
                return "turn_" + axis_name(a)
            case .side(a):
                return "size_" + axis_name(a)
            case .whole():
                return "size_all"


def axis_name(a: Int) -> String:
    return "x" if a == 0 else ("y" if a == 1 else "z")


def axis_color(a: Int) -> Color:
    """x red, y green, z blue, as in the panel (editor/web/panel.css) and in every other editor."""
    return Color(1.0, 0.4549, 0.4392, 1.0) if a == 0 else (Color(0.5529, 0.8353, 0.3843, 1.0) if a == 1 else Color(0.4353, 0.6588, 1.0, 1.0))


def axis_vector(a: Int) -> Vec3:
    var v = Vec3(0.0, 0.0, 0.0, 0.0)
    v[a] = 1.0
    return v


struct Part(Copyable, Movable):
    """A handle in the window: the line through these points, in window pixels."""

    var grip: Grip
    var xs: List[Float32]
    var ys: List[Float32]

    def __init__(out self, grip: Grip):
        self.grip = grip
        self.xs = List[Float32]()
        self.ys = List[Float32]()

    def distance(self, x: Float32, y: Float32) -> Float32:
        var best = Float32(1e9)
        for i in range(max(len(self.xs) - 1, 1)):
            var j = min(i + 1, len(self.xs) - 1)
            var ex = self.xs[j] - self.xs[i]
            var ey = self.ys[j] - self.ys[i]
            var n = ex * ex + ey * ey
            var t = min(max(((x - self.xs[i]) * ex + (y - self.ys[i]) * ey) / n, Float32(0)), Float32(1)) if n > 0 else Float32(0)
            var dx = x - self.xs[i] - ex * t
            var dy = y - self.ys[i] - ey * t
            best = min(best, sqrt(dx * dx + dy * dy))
        return best

    def middle(self) -> Tuple[Float32, Float32]:
        """A point to take it by: of an arrow or a cube the end, of a ring the middle of what shows."""
        var i = len(self.xs) // 2 if len(self.xs) > 2 else len(self.xs) - 1
        return (self.xs[i], self.ys[i])


def _steps(v: Real, step: Float64) -> Int:
    return Int(floor(Float64(v) / step + 0.5))


def decimal(n: Int, places: Int) -> String:
    """`n` tenths or hundredths as a number: (-5, 1) is -0.5, (20, 1) is 2."""
    var unit = 10 if places == 1 else 100
    var m = abs(n)
    var out = ("-" if n < 0 else "") + String(m // unit)
    var rest = m % unit
    if rest == 0:
        return out
    out += "." + ("0" if places == 2 and rest < 10 else "")
    return out + String(rest // 10 if places == 2 and rest % 10 == 0 else rest)


def _signed(n: Int) -> String:
    return ("−" if n < 0 else "+") + decimal(abs(n), 1)


struct Gizmo(Movable):
    var kind: GizmoKind
    var parts: List[Part]  # empty: no handles this frame
    var held: Optional[Grip]
    var said: String  # what the held handle has done, for the label at the finger
    var view: Optional[View]
    var w: Real
    var h: Real
    var k: Float32
    var at: Vec3  # the selection's middle
    var reach: Real  # REACH_DP in metres, there
    var rot: Quat  # the body's own axes, for the cubes
    # where the drag began
    var from_x: Float32
    var from_y: Float32
    var last_x: Float32
    var last_y: Float32
    var from_at: Vec3
    var from_reach: Real
    var from_rot: Quat
    var from_size: Vec3
    var capsule: Bool
    var from_along: Real
    var from_point: Vec3
    var turned: Float64  # radians so far, over as many turns as the finger makes
    var last_angle: Float64

    def __init__(out self):
        self.kind = GizmoKind.move
        self.parts = List[Part]()
        self.held = None
        self.said = String()
        self.view = None
        self.w = 0
        self.h = 0
        self.k = 1
        self.at = Vec3(0.0, 0.0, 0.0, 0.0)
        self.reach = 1
        self.rot = Quat.identity()
        self.from_x = 0
        self.from_y = 0
        self.last_x = 0
        self.last_y = 0
        self.from_at = self.at
        self.from_reach = 1
        self.from_rot = Quat.identity()
        self.from_size = self.at
        self.capsule = False
        self.from_along = 0
        self.from_point = self.at
        self.turned = 0
        self.last_angle = 0

    def hide(mut self):
        self.parts = List[Part]()
        self.held = None

    def place(mut self, view: View, w: Float32, h: Float32, k: Float32, at: Vec3, one: Optional[SceneBody]) raises:
        """Works out where the handles are: `at` the selection's middle, `one` the body when only one is selected (only then
        do the cubes along its own sides show)."""
        self.parts = List[Part]()
        self.view = view.copy()
        self.w = Real(w)
        self.h = Real(h)
        self.k = k
        self.at = at
        var depth = view.depth(at)
        if not (depth > view.near * 2):
            return
        # a length across the view, `depth` away, is `sy * h / 2 / depth` pixels a metre
        self.reach = Real(REACH_DP * k) * 2 * depth / (view.sy * self.h)
        var sight = normalize(at - view.eye)
        if self.kind == GizmoKind.move:
            for a in range(3):
                if abs(sight[a]) < END_ON:
                    self._line(Grip.arrow(a), at + axis_vector(a) * (self.reach * 0.22), at + axis_vector(a) * self.reach)
            if abs(sight[1]) > EDGE_ON:
                self._line(Grip.ground(), at + Vec3(0.6, 0.0, 0.6, 0.0) * self.reach, at + Vec3(0.6, 0.0, 0.6, 0.0) * self.reach)
        elif self.kind == GizmoKind.turn:
            for a in range(3):
                self._ring(a, sight)
        else:
            if case .some(b) = one:
                self.rot = b.rot
                for a in range(3):
                    var v = b.rot.rotate(axis_vector(a))
                    if b.kind != .sphere and not (b.kind == .capsule and a == 2) and abs(dot(v, sight)) < END_ON:
                        self._line(Grip.side(a), at + v * (self.reach * 0.22), at + v * self.reach)
            self._line(Grip.whole(), at, at)

    def _add(self, mut p: Part, at: Vec3) -> Bool:
        """The next point of a part; False when it is behind the eye."""
        guard case .some(view) = self.view else:
            return False
        if not (view.depth(at) > view.near):
            return False
        var s = view.screen(at, self.w, self.h)
        p.xs.append(Float32(s[0]))
        p.ys.append(Float32(s[1]))
        return True

    def _line(mut self, grip: Grip, a: Vec3, b: Vec3):
        var p = Part(grip)
        if self._add(p, a) and self._add(p, b):
            self.parts.append(p^)

    def _ring(mut self, a: Int, sight: Vec3):
        """The half of the ring in front; all of it when it faces the eye."""
        var u = axis_vector((a + 1) % 3)
        var v = axis_vector((a + 2) % 3)
        var round = abs(sight[a]) > END_ON
        var start = 0
        if not round:  # from where the ring goes behind the middle, so the half is one line
            var toward = Float64(atan2(-dot(sight, v), -dot(sight, u)))  # the point of it nearest the eye
            start = Int(floor(toward / (2 * pi) * RING_PARTS + 0.5)) - RING_PARTS // 4
        var p = Part(Grip.ring(a))
        for i in range((RING_PARTS if round else RING_PARTS // 2) + 1):
            var t = Real(2 * pi * Float64(start + i) / RING_PARTS)
            if not self._add(p, self.at + (u * cos(t) + v * sin(t)) * (self.reach * RING)):
                return
        self.parts.append(p^)

    def hit(self, x: Float32, y: Float32) -> Optional[Grip]:
        """The handle a finger at (x, y) takes: the nearest, if it is near enough."""
        var best = TOUCH_DP * self.k
        var found = Optional[Grip]()
        for p in self.parts:
            var d = p.distance(x, y)
            if d < best:
                best = d
                found = p.grip
        return found

    # ---- a drag -----------------------------------------------------------------------------------------------------

    def _along(self, axis: Vec3, x: Float32, y: Float32) -> Optional[Real]:
        """How far along the line through the drag's middle the point nearest to what is under (x, y) lies, in metres."""
        guard case .some(view) = self.view else:
            return None
        var ray = view.unproject(Real(x), Real(y), self.w, self.h)
        var b = dot(axis, ray.dir)
        var n = 1 - b * b
        if n < 1e-4:
            return None
        var to = ray.origin - self.from_at
        var t = (dot(to, axis) - b * dot(to, ray.dir)) / n
        var s = (b * dot(to, axis) - dot(to, ray.dir)) / n  # along the ray: behind the eye there is nothing
        return Optional(t) if s > 0 and abs(t) < FAR else None

    def _on_plane(self, normal: Vec3, x: Float32, y: Float32) -> Optional[Vec3]:
        """What is under (x, y) of the plane through the drag's middle."""
        guard case .some(view) = self.view else:
            return None
        var ray = view.unproject(Real(x), Real(y), self.w, self.h)
        var t = ray.hit_plane(self.from_at, normal)
        if t <= 0:
            return None
        var p = ray.at(t)
        var d = p - self.from_at
        return Optional(p) if dot(d, d) < FAR * FAR else None

    def _faces(self, a: Int) -> Bool:
        """The ring of this axis is seen well enough to follow the finger's angle on its plane."""
        if case .some(view) = self.view:
            return abs(normalize(self.from_at - view.eye)[a]) > EDGE_ON
        return False

    def _angle(self, a: Int, x: Float32, y: Float32) -> Optional[Float64]:
        if case .some(p) = self._on_plane(axis_vector(a), x, y):
            var d = p - self.from_at
            return Float64(atan2(d[(a + 2) % 3], d[(a + 1) % 3]))
        return None

    def take(mut self, grip: Grip, x: Float32, y: Float32, body: SceneBody):
        """The drag of `grip` begins at (x, y); `body` is the one selected (of several, any: only the cubes use it)."""
        self.held = grip
        self.said = String()
        self.from_x = x
        self.from_y = y
        self.last_x = x
        self.last_y = y
        self.from_at = self.at
        self.from_reach = self.reach
        self.from_rot = self.rot
        self.from_size = body.size
        self.capsule = body.kind == .capsule
        self.turned = 0
        match grip:
            case .arrow(a):
                self.from_along = self._along(axis_vector(a), x, y).or_else(0)
            case .side(a):
                self.from_along = self._along(self.from_rot.rotate(axis_vector(a)), x, y).or_else(0)
            case .ground():
                self.from_point = self._on_plane(axis_vector(1), x, y).or_else(self.from_at)
            case .ring(a):
                self.last_angle = self._angle(a, x, y).or_else(0)
            case .whole():
                pass

    def drag(mut self, x: Float32, y: Float32, body: Int64) -> Optional[String]:
        """The finger is at (x, y): the line of the whole drag, blank when that is back where it began; none when this place
        says nothing (the sky, for a drag over the ground): what was there stays. `body` is the one selected."""
        guard case .some(grip) = self.held else:
            return None
        var lx = self.last_x
        var ly = self.last_y
        self.last_x = x
        self.last_y = y
        match grip:
            case .arrow(a):
                guard case .some(t) = self._along(axis_vector(a), x, y) else:
                    return None
                var n = _steps(t - self.from_along, MOVE_STEP)
                self.said = axis_name(a) + " " + _signed(n)
                if n == 0:
                    return String()
                var d = decimal(n, 1)
                return "move_selection " + (d if a == 0 else String("0")) + " " + (d if a == 1 else String("0")) + " " + (d if a == 2 else String("0"))
            case .ground():
                guard case .some(p) = self._on_plane(axis_vector(1), x, y) else:
                    return None
                var nx = _steps(p[0] - self.from_point[0], MOVE_STEP)
                var nz = _steps(p[2] - self.from_point[2], MOVE_STEP)
                self.said = "x " + _signed(nx) + "  z " + _signed(nz)
                return "move_selection " + decimal(nx, 1) + " 0 " + decimal(nz, 1) if nx != 0 or nz != 0 else String()
            case .ring(a):
                if self._faces(a):
                    guard case .some(now) = self._angle(a, x, y) else:
                        return None
                    var by = now - self.last_angle
                    self.turned += by - 2 * pi * floor(by / (2 * pi) + 0.5)  # the short way round
                    self.last_angle = now
                else:
                    self.turned += self._roll(a, lx, ly, x, y)
                var n = Int(floor(self.turned * 180 / pi / TURN_STEP + 0.5)) * TURN_STEP
                self.said = ("−" if n < 0 else "") + String(abs(n)) + "°"
                return "turn_selection " + axis_name(a) + " " + String(n) if n % 360 != 0 else String()
            case .side(a):
                guard case .some(t) = self._along(self.from_rot.rotate(axis_vector(a)), x, y) else:
                    return None
                # both faces move, so the side grows by twice what the finger went
                var n = _steps((t - self.from_along) * 2, SIZE_STEP)
                return self._sized(a, n, body)
            case .whole():
                var n = _steps(Real((x - self.from_x - y + self.from_y) / (SCALE_DP * self.k)), SCALE_STEP)
                var percent = max(100 + n * 5, 5)
                self.said = "×" + decimal(percent, 2)
                return "scale_selection " + decimal(percent, 2) if percent != 100 else String()

    def _roll(self, a: Int, lx: Float32, ly: Float32, x: Float32, y: Float32) -> Float64:
        """A ring seen from its edge: the finger pulls the point of it nearest the eye along the line it looks like."""
        guard case .some(view) = self.view else:
            return 0
        var near = view.eye - self.from_at
        near[a] = 0
        near = normalize(near)
        var tangent = cross(axis_vector(a), near)
        var p = view.screen(self.from_at + near * (self.from_reach * RING), self.w, self.h)
        var q = view.screen(self.from_at + near * (self.from_reach * RING) + tangent * (self.from_reach * 0.1), self.w, self.h)
        var ex = Float64(q[0] - p[0])
        var ey = Float64(q[1] - p[1])
        var n = ex * ex + ey * ey
        if not (n > 0):
            return 0
        return (Float64(x - lx) * ex + Float64(y - ly) * ey) / n * 0.1 / Float64(RING)

    def _sized(mut self, a: Int, n: Int, body: Int64) -> String:
        """The body with `n` steps more along its own axis `a`: a box's side, a capsule's length (y) or thickness (x)."""
        var s = self.from_size
        var full = Float64(s[a]) * 2
        var least = min(full, SIZE_STEP)
        if self.capsule and a == 1:  # its length counts the round ends, which stay
            full += Float64(s[0]) * 2
            least = min(full, Float64(s[0]) * 2 + SIZE_STEP)
        var now = max(full + Float64(n) * SIZE_STEP, least)
        self.said = axis_name(a) + " " + decimal(Int(floor(now * 10 + 0.5)), 1)
        if n == 0 or now == full:
            return String()
        if self.capsule and a == 1:
            return "resize_body " + String(body) + " " + String(s[0]) + " " + _short(now / 2 - Float64(s[0]))
        if self.capsule:
            return "resize_body " + String(body) + " " + _short(now / 2) + " " + String(s[1])
        var out = "resize_body " + String(body)
        for i in range(3):
            out += " " + (_short(now / 2) if i == a else String(s[i]))
        return out^

    # ---- drawing ----------------------------------------------------------------------------------------------------

    def draw(self, mut to: DrawList, line_image: Int, white: Color):
        """The handles, each with a dark edge so that it shows on any background. While one is held only that one."""
        var dark = Color(0, 0, 0, 0.7)
        for layer in range(2):
            var more = Float32(2) * self.k if layer == 0 else Float32(0)
            for p in self.parts:
                if case .some(g) = self.held:
                    if g != p.grip:
                        continue
                var end = len(p.xs) - 1
                match p.grip:
                    case .arrow(a):
                        self._shaft(to, p, 3 * self.k + more, dark if layer == 0 else axis_color(a), line_image, more)
                        self._cone(to, p, dark if layer == 0 else axis_color(a), line_image, more)
                    case .side(a):
                        self._shaft(to, p, 3 * self.k + more, dark if layer == 0 else axis_color(a), line_image, more)
                        _box(to, p.xs[1], p.ys[1], 12 * self.k + more, dark if layer == 0 else axis_color(a))
                    case .ring(a):
                        for i in range(end):
                            to.line(p.xs[i], p.ys[i], p.xs[i + 1], p.ys[i + 1], 3 * self.k + more, dark if layer == 0 else axis_color(a), line_image)
                    case .ground():
                        self._square(to, dark if layer == 0 else axis_color(1), line_image, more)
                    case .whole():
                        _box(to, p.xs[0], p.ys[0], 16 * self.k + more, dark if layer == 0 else white)

    def _shaft(self, mut to: DrawList, p: Part, width: Float32, c: Color, image: Int, more: Float32):
        to.line(p.xs[0], p.ys[0], p.xs[1], p.ys[1], width, c, image)

    def _way(self, p: Part) -> Tuple[Float32, Float32]:
        var ex = p.xs[1] - p.xs[0]
        var ey = p.ys[1] - p.ys[0]
        var n = sqrt(ex * ex + ey * ey)
        return (ex / n, ey / n) if n > 0 else (Float32(1), Float32(0))

    def _cone(self, mut to: DrawList, p: Part, c: Color, image: Int, more: Float32):
        """An arrow's head: thinner and thinner pieces."""
        var e = self._way(p)
        var n = 12
        var length = 18 * self.k + more
        for i in range(n):
            var a = length * Float32(i) / Float32(n) - more / 2
            var b = length * Float32(i + 1) / Float32(n) - more / 2
            var width = 13 * self.k * (1 - Float32(i) / Float32(n)) + more
            to.line(p.xs[1] + e[0] * a, p.ys[1] + e[1] * a, p.xs[1] + e[0] * b, p.ys[1] + e[1] * b, width, c, image)

    def _square(self, mut to: DrawList, c: Color, image: Int, more: Float32):
        """The square on the ground between the x and the z arrow, seen as it lies."""
        var corners = Part(Grip.ground())
        for o in [(0.45, 0.45), (0.75, 0.45), (0.75, 0.75), (0.45, 0.75)]:
            if not self._add(corners, self.at + Vec3(Real(o[0]), 0.0, Real(o[1]), 0.0) * self.reach):
                return
        for i in range(4):
            var j = (i + 1) % 4
            to.line(corners.xs[i], corners.ys[i], corners.xs[j], corners.ys[j], 3 * self.k + more, c, image)


def _box(mut to: DrawList, x: Float32, y: Float32, side: Float32, c: Color):
    to.fill(Rect(x - side / 2, y - side / 2, side, side), c)


def _short(v: Float64) -> String:
    """A half size with at most five decimals: 1.05, not 1.0500000000000003."""
    var n = Int(floor(v * 100000 + 0.5))
    var places = 5
    while places > 0 and n % 10 == 0:
        n //= 10
        places -= 1
    var unit = 1
    for _ in range(places):
        unit *= 10
    var rest = String(n % unit)
    while rest.byte_length() < places:
        rest = String("0") + rest.copy()
    return String(n // unit) + ("." + rest if places > 0 else String())
