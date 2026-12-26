"""What the buttons of 路徑 do to a curve's points (plan step 10a): the point a button adds, a move along an axis, the steps.
Native only. `pixi run -e wasm test-editor`."""
from editor.curve_view import AXIS_X, AXIS_Y, AXIS_Z, new_point, nudged, step_metres
from geometry.vec import Real, Vec3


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
    adding(c)
    print("editor_curve_view:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_curve_view failed")
