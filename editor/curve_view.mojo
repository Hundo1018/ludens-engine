"""What the buttons of 路徑 do to a curve's control points (plan step 10a, ludens-engine #19): the step sizes, a move along one axis, and
where 新增點 puts a point. Nothing here draws or touches the editor; tests/editor_curve_view.mojo checks it alone."""
from geometry.vec import Real, Vec3

comptime AXIS_X = 0
comptime AXIS_Y = 1
comptime AXIS_Z = 2
comptime STEP_COUNT = 3


def step_metres(i: Int) -> Real:
    """The nudge sizes, coarsest first as on the 屬性 page: 1 m, 0.5 m, 0.1 m."""
    if i == 0:
        return Real(1.0)
    if i == 1:
        return Real(0.5)
    return Real(0.1)


def axis_name(a: Int) -> String:
    if a == AXIS_X:
        return "x"
    if a == AXIS_Y:
        return "y"
    return "z"


def nudged(p: Vec3, axis: Int, delta: Real) -> Vec3:
    """`p` moved by `delta` metres along one axis."""
    return Vec3(p[0] + (delta if axis == AXIS_X else Real(0)), p[1] + (delta if axis == AXIS_Y else Real(0)), p[2] + (delta if axis == AXIS_Z else Real(0)), 0)


def new_point(points: List[Vec3], after: Int) -> Tuple[Int, Vec3]:
    """Where 新增點 puts a point and its index: between the chosen point and the next one (their midpoint); after the last
    point, one metre further along the last segment (+x when the curve has one point or none)."""
    var n = len(points)
    if n == 0:
        return (0, Vec3(0, 0, 0, 0))
    var i = min(max(after, 0), n - 1)
    if i + 1 < n:
        var a = points[i]
        var b = points[i + 1]
        return (i + 1, Vec3((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, 0))
    var a = points[i]
    if n >= 2:
        var p = points[i - 1]
        var dx = a[0] - p[0]
        var dy = a[1] - p[1]
        var dz = a[2] - p[2]
        var len = (dx * dx + dy * dy + dz * dz) ** Real(0.5)
        if len > Real(1e-9):
            return (n, Vec3(a[0] + dx / len, a[1] + dy / len, a[2] + dz / len, 0))
    return (n, Vec3(a[0] + 1, a[1], a[2], 0))
