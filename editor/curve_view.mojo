"""The curve page's geometry (plan step 10a, ludens-engine #19): where the plot, the buttons and the control points sit
on a phone in landscape, and the map between the plot and the world. Nothing here draws or touches the editor, so
tests/editor_curve_view.mojo can lay out any size and any curve.

The plot is a top-down view: world x to the right, world z down. y is not drawn; the page shows it as a number and
nudges it with buttons. Every move a finger can make has a button that does the same without dragging: 前一點 / 後一點
choose a point, 軸 chooses x, y or z, and - / + move the chosen point by `STEPS[step]` metres along that axis.

Sizes are in dp (`k` window pixels each): a button is at least `BUTTON_DP` tall and wide (the 55 CSS px target of
ludens-engine #19), a control point is drawn `POINT_DP` square and picked within `PICK_DP` of its centre."""
from geometry.vec import Real, Vec3
from ui.geom import Rect

comptime BUTTON_DP = Float32(56)  # the smallest button, wide or tall
comptime GAP_DP = Float32(6)
comptime LABEL_DP = Float32(26)  # the line of numbers above the plot
comptime POINT_DP = Float32(24)  # a control point as drawn
comptime PICK_DP = Float32(28)  # a finger within this of a point's centre picks it (a 56 dp target)
comptime MIN_PLOT_DP = Float32(60)  # a plot shorter than this is not worth drawing
comptime MIN_SPAN = Real(4.0)  # the plot shows at least this many metres across
comptime PAD = Real(0.12)  # the border around the points, a part of the span

comptime AXIS_X = 0
comptime AXIS_Y = 1
comptime AXIS_Z = 2
comptime STEP_COUNT = 3


def step_metres(i: Int) -> Real:
    """The nudge sizes, finest first: 0.1 m, 0.5 m, 2 m."""
    if i == 0:
        return Real(0.1)
    if i == 1:
        return Real(0.5)
    return Real(2.0)


def axis_name(a: Int) -> String:
    if a == AXIS_X:
        return "x"
    if a == AXIS_Y:
        return "y"
    return "z"


@fieldwise_init
struct CurvePage(Copyable, Movable):
    """The page's rectangles, from the panel's content area."""
    var label: Rect
    var plot: Rect
    var prev: Rect
    var next: Rect
    var add: Rect
    var remove: Rect
    var axis: Rect
    var minus: Rect
    var plus: Rect
    var step: Rect
    var fits: Bool  # False when the plot would be shorter than MIN_PLOT_DP: the buttons still show, the plot is left out


def page_layout(c: Rect, k: Float32) -> CurvePage:
    """The label on top, the plot under it, then two rows of four buttons filling the content's width."""
    var gap = GAP_DP * k
    var bh = BUTTON_DP * k
    var lh = LABEL_DP * k
    var bw = (c.w - 3 * gap) / 4
    var row2 = c.y + c.h - bh
    var row1 = row2 - gap - bh
    var plot_y = c.y + lh + gap
    var plot_h = row1 - gap - plot_y
    var fits = plot_h >= MIN_PLOT_DP * k and bw >= BUTTON_DP * k
    return CurvePage(
        Rect(c.x, c.y, c.w, lh),
        Rect(c.x, plot_y, c.w, max(plot_h, Float32(0))),
        Rect(c.x, row1, bw, bh),
        Rect(c.x + (bw + gap), row1, bw, bh),
        Rect(c.x + 2 * (bw + gap), row1, bw, bh),
        Rect(c.x + 3 * (bw + gap), row1, bw, bh),
        Rect(c.x, row2, bw, bh),
        Rect(c.x + (bw + gap), row2, bw, bh),
        Rect(c.x + 2 * (bw + gap), row2, bw, bh),
        Rect(c.x + 3 * (bw + gap), row2, bw, bh),
        fits,
    )


@fieldwise_init
struct PlotView(Copyable, Movable):
    """Which part of the world the plot shows: the centre (x, z) and how many window pixels a metre is."""
    var cx: Real
    var cz: Real
    var px_per_m: Real


def fit_view(points: List[Vec3], plot: Rect) -> PlotView:
    """The view that shows every point with a border, and at least `MIN_SPAN` metres in the shorter direction. NaN or
    infinite coordinates are left out of the fit (a point that far can still be picked and nudged back by number)."""
    var lo_x = Real(0)
    var hi_x = Real(0)
    var lo_z = Real(0)
    var hi_z = Real(0)
    var first = True
    for p in points:
        var x = p[0]
        var z = p[2]
        if not (x == x and z == z) or abs(x) > Real(1e9) or abs(z) > Real(1e9):
            continue
        if first:
            lo_x = x
            hi_x = x
            lo_z = z
            hi_z = z
            first = False
        else:
            lo_x = min(lo_x, x)
            hi_x = max(hi_x, x)
            lo_z = min(lo_z, z)
            hi_z = max(hi_z, z)
    var sx = max(hi_x - lo_x, MIN_SPAN)
    var sz = max(hi_z - lo_z, MIN_SPAN)
    sx = sx * (1 + 2 * PAD)
    sz = sz * (1 + 2 * PAD)
    var w = Real(max(plot.w, Float32(1)))
    var h = Real(max(plot.h, Float32(1)))
    return PlotView((lo_x + hi_x) / 2, (lo_z + hi_z) / 2, min(w / sx, h / sz))


def to_plot(v: PlotView, plot: Rect, p: Vec3) -> Tuple[Float32, Float32]:
    """The window pixel of a world point, clamped to the plot's rectangle (a point outside shows on the edge)."""
    var x = Float32((p[0] - v.cx) * v.px_per_m) + plot.x + plot.w / 2
    var y = Float32((p[2] - v.cz) * v.px_per_m) + plot.y + plot.h / 2
    return (min(max(x, plot.x), plot.x + plot.w), min(max(y, plot.y), plot.y + plot.h))


def to_world(v: PlotView, plot: Rect, sx: Float32, sy: Float32) -> Tuple[Real, Real]:
    """The world (x, z) under a window pixel of the plot."""
    var x = v.cx + Real(sx - plot.x - plot.w / 2) / v.px_per_m
    var z = v.cz + Real(sy - plot.y - plot.h / 2) / v.px_per_m
    return (x, z)


def nearest(points: List[Vec3], v: PlotView, plot: Rect, sx: Float32, sy: Float32, max_px: Float32) -> Int:
    """The point whose drawn centre is nearest to the pixel and within `max_px`, else -1. Ties go to the later point
    (it was drawn on top)."""
    var best = -1
    var best_d = max_px * max_px
    for i in range(len(points)):
        var s = to_plot(v, plot, points[i])
        var dx = s[0] - sx
        var dy = s[1] - sy
        var d = dx * dx + dy * dy
        if d <= best_d:
            best = i
            best_d = d
    return best


def nudged(p: Vec3, axis: Int, delta: Real) -> Vec3:
    """`p` moved by `delta` metres along one axis."""
    return Vec3(p[0] + (delta if axis == AXIS_X else Real(0)), p[1] + (delta if axis == AXIS_Y else Real(0)), p[2] + (delta if axis == AXIS_Z else Real(0)), 0)


def new_point(points: List[Vec3], after: Int) -> Tuple[Int, Vec3]:
    """Where 加點 puts a point and its index: between the chosen point and the next one (their midpoint); after the last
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
