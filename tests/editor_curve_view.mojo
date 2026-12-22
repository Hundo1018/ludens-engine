"""The curve page's geometry (plan step 10a): layout at the sizes a phone has, the plot-to-world map, picking and the
point a button adds. Native only. `pixi run -e wasm test-editor`."""
from editor.curve_view import (
    AXIS_X, AXIS_Y, AXIS_Z, BUTTON_DP, MIN_SPAN, PICK_DP, fit_view, nearest, new_point, nudged, page_layout, step_metres, to_plot, to_world,
)
from geometry.vec import Real, Vec3
from ui.geom import Rect


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def pts(*xyz: Float64) -> List[Vec3]:
    var out = List[Vec3]()
    var i = 0
    while i + 2 < len(xyz):
        out.append(Vec3(Real(xyz[i]), Real(xyz[i + 1]), Real(xyz[i + 2]), 0))
        i += 3
    return out^


def layout(mut c: Check):
    print("layout")
    # the panel's content area at the phone sizes: 844 x 390 dp at k = 1, and 2.75 (a 2400 x 1080 phone)
    for kk in [Float32(1.0), Float32(2.0), Float32(2.75), Float32(3.5)]:
        var cw = 337 * kk
        var chh = 314 * kk
        var pg = page_layout(Rect(500 * kk, 70 * kk, cw, chh), kk)
        var ok = True
        var all = pg.cells.copy()
        all.append(pg.bar.copy())
        for b in all:
            if b.w < BUTTON_DP * kk or b.h < BUTTON_DP * kk:
                ok = False
        c.ok(ok and pg.fits, "k=" + String(kk) + ": three cells and a bar at least 56 dp high and a plot of " + String(pg.plot.h / kk) + " dp")
        c.ok(pg.plot.y + pg.plot.h <= pg.cells[0].y and pg.cells[0].y + pg.cells[0].h <= pg.bar.y + 0.01, "k=" + String(kk) + ": the plot, the cells, the bar, never overlapping")
        var none = page_layout(Rect(500 * kk, 70 * kk, cw, chh), kk, True)
        c.ok(none.fits and none.plot.h == chh, "k=" + String(kk) + ": without a point the plot takes the page")
    # a window too short for a plot: the buttons stay, the plot is dropped
    var low = page_layout(Rect(0, 0, 337, 170), 1.0)
    c.ok(not low.fits and low.plot.h >= 0, "a 170 dp content: no plot, buttons kept")
    var zero = page_layout(Rect(0, 0, 0, 0), 1.0)
    c.ok(not zero.fits and zero.plot.h == 0, "an empty content area: nothing fits and nothing is negative")


def mapping(mut c: Check):
    print("mapping")
    var plot = Rect(100, 50, 330, 160)
    var p = pts(0, 0, 0, 4, 0, 0, 4, 1, 4)
    var v = fit_view(p, plot)
    c.ok(v.px_per_m > 0, "the view has a scale")
    var all_in = True
    for q in p:
        var s = to_plot(v, plot, q)
        if s[0] < plot.x or s[0] > plot.x + plot.w or s[1] < plot.y or s[1] > plot.y + plot.h:
            all_in = False
    c.ok(all_in, "every point lies inside the plot")
    # world -> plot -> world
    var s = to_plot(v, plot, p[1])
    var w = to_world(v, plot, s[0], s[1])
    c.ok(abs(w[0] - 4) < 1e-4 and abs(w[1] - 0) < 1e-4, "to_world undoes to_plot")
    # one point or none: the plot still shows at least MIN_SPAN metres
    var one = fit_view(pts(1, 0, 1), plot)
    c.ok(one.px_per_m * Real(MIN_SPAN) <= Real(plot.h) + 1, "one point: at least " + String(MIN_SPAN) + " m in the shorter direction")
    var none = fit_view(List[Vec3](), plot)
    c.ok(none.px_per_m > 0 and none.px_per_m < 1e6, "no point: a sane view")
    # far, NaN and infinite points
    var far = pts(0, 0, 0, 1e12, 0, 0, 2, 0, 2)
    far.append(Vec3(Real(0) / Real(0), 0, 0, 0))
    var fv = fit_view(far, plot)
    c.ok(fv.px_per_m > 1.0 and fv.px_per_m == fv.px_per_m, "a point at 1e12 m and a NaN point are left out of the fit")
    var sf = to_plot(fv, plot, far[1])
    c.ok(sf[0] <= plot.x + plot.w and sf[0] >= plot.x, "the far point is clamped to the plot's edge")
    # a degenerate plot
    var dv = fit_view(p, Rect(0, 0, 0, 0))
    c.ok(dv.px_per_m > 0, "a zero-size plot gives a positive scale")


def picking(mut c: Check):
    print("picking")
    var plot = Rect(0, 0, 300, 150)
    var p = pts(0, 0, 0, 4, 0, 0, 4, 0, 4)
    var v = fit_view(p, plot)
    var s1 = to_plot(v, plot, p[1])
    c.ok(nearest(p, v, plot, s1[0], s1[1], PICK_DP) == 1, "a finger on a point picks it")
    c.ok(nearest(p, v, plot, s1[0] + PICK_DP - 1, s1[1], PICK_DP) == 1, "just inside the radius still picks it")
    c.ok(nearest(p, v, plot, s1[0] + PICK_DP + 3, s1[1], PICK_DP) == -1, "just outside the radius picks nothing")
    # two points on the same pixel: the later one (drawn on top)
    var dup = pts(1, 0, 1, 1, 0, 1)
    var dv = fit_view(dup, plot)
    var sd = to_plot(dv, plot, dup[0])
    c.ok(nearest(dup, dv, plot, sd[0], sd[1], PICK_DP) == 1, "points on one pixel: the later one wins")
    c.ok(nearest(List[Vec3](), v, plot, 10, 10, PICK_DP) == -1, "no points: nothing to pick")


def adding(mut c: Check):
    print("adding and nudging")
    var a = new_point(List[Vec3](), 0)
    c.ok(a[0] == 0 and a[1][0] == 0, "an empty curve: the first point at the origin")
    var one = new_point(pts(2, 1, 3), 0)
    c.ok(one[0] == 1 and one[1][0] == 3 and one[1][1] == 1 and one[1][2] == 3, "one point: another 1 m along x")
    var two = new_point(pts(0, 0, 0, 3, 0, 4), 1)
    c.ok(two[0] == 2 and abs(two[1][0] - 3.6) < 1e-6 and abs(two[1][2] - 4.8) < 1e-6, "after the last point: 1 m further along the last segment")
    var mid = new_point(pts(0, 0, 0, 4, 2, 0, 8, 0, 0), 0)
    c.ok(mid[0] == 1 and mid[1][0] == 2 and mid[1][1] == 1, "between two points: their midpoint")
    var same = new_point(pts(1, 1, 1, 1, 1, 1), 1)
    c.ok(same[0] == 2 and same[1][0] == 2, "two equal points: falls back to +x")
    var out = new_point(pts(0, 0, 0, 1, 0, 0), 99)
    c.ok(out[0] == 2, "an index past the end counts as the last point")
    var neg = new_point(pts(0, 0, 0, 1, 0, 0), -5)
    c.ok(neg[0] == 1, "a negative index counts as the first point")
    var nz = nudged(Vec3(1, 2, 3, 0), AXIS_Z, Real(0.5))
    c.ok(nz[0] == 1 and nz[1] == 2 and nz[2] == 3.5, "nudged moves one axis only")
    var ny = nudged(Vec3(1, 2, 3, 0), AXIS_Y, Real(-2))
    c.ok(ny[1] == 0 and nudged(Vec3(1, 2, 3, 0), AXIS_X, Real(1))[0] == 2, "nudged y and x")
    c.ok(step_metres(0) > step_metres(1) and step_metres(1) > step_metres(2) and step_metres(2) > 0, "the three step sizes shrink, as on the 屬性 page")


def main() raises:
    var c = Check()
    layout(c)
    mapping(c)
    picking(c)
    adding(c)
    print("editor_curve_view:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_curve_view failed")
