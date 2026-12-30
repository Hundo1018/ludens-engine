# tier: component
# Line segments and debug drawing (#314), the CPU side: every shape's segments against its surface, the limits, the console
# command, and a world that is the same with and without being drawn. The pixels are tests/lines_native.mojo.
from std.math import inf, nan
from std.random import random_float64, seed
from harness.runner import Suite
from collision.collider_set import CompoundSpec
from diag.draw import DrawQueue
from embed.world import EmbedWorld
from game.camera_view import View
from game.debug_draw import ASLEEP, AWAKE, CARRIED, CONTACT, JOINT, PATH, RAY_PAST, SENSOR, STILL, draw_path, draw_queue, draw_ray, draw_world
from game.lines import LABELS, DebugWhat, LineDepth, LineList, Rgba, flat_view
from game.scene2d import Scene2D
from geometry.quat import Quat
from geometry.sdf_grid import SdfGrid
from geometry.vec import Real, Vec3, WorldType, dot, length
from nav.path import NavPath, PathLink
from physics.rigid6 import Inertia3, QuatBody6
from procedural.camera_math import CameraPose

comptime RED = Rgba(1.0, 0.0, 0.0, 1.0)


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def total(l: LineList) -> Float64:
    var n = 0.0
    for e in l.lines:
        n += Float64(length(e.b - e.a))
    return n


def near(a: Float64, b: Float64, tol: Float64) -> Bool:
    return abs(a - b) <= tol


def colored(l: LineList, c: Rgba) -> Int:
    var n = 0
    for e in l.lines:
        if e.color == c:
            n += 1
    return n


def shapes_on() raises -> DebugWhat:
    var d = DebugWhat()
    _ = d.command(["shapes"])
    return d


def test_shapes(mut s: Suite) raises:
    var rot = Quat.from_axis_angle(v3(1, 2, 3), Real(0.7))
    var c = v3(100, -5, 3)
    var l = LineList()
    l.box(c, v3(1, 2, 3), rot, RED)
    s.check(len(l.lines) == 12 and near(total(l), 4 * (2.0 + 4.0 + 6.0), 1e-3), "a box is 12 edges of its sizes")
    l.clear()
    l.box(c, v3(0, 0, 0), rot, RED)
    s.check(len(l.lines) == 12 and total(l) == 0.0, "a box of no size is 12 points, not an error")
    l.clear()
    l.sphere(c, 2.0, RED, rot=rot)
    var off = 0.0
    for e in l.lines:
        off = max(off, max(abs(Float64(length(e.a - c)) - 2.0), abs(Float64(length(e.b - c)) - 2.0)))
    s.check(len(l.lines) == 72 and off < 1e-4, "a sphere's points are on it")
    l.clear()
    l.capsule(c, 0.5, 1.5, rot, RED)
    off = 0.0
    var top = 0.0
    var axis = rot.rotate(v3(0, 1, 0))
    for e in l.lines:
        for p in [e.a, e.b]:
            var t = dot(p - c, axis)
            var core = c + axis * min(max(t, Real(-1.5)), Real(1.5))
            off = max(off, abs(Float64(length(p - core)) - 0.5))
            top = max(top, abs(Float64(t)))
    s.check(off < 1e-4 and near(top, 2.0, 1e-4), "a capsule's points are on it and reach both ends")
    l.clear()
    l.arrow(c, c, RED)
    s.check(len(l.lines) == 1, "an arrow of no length has no head")
    l.clear()
    for d in [v3(0, 3, 0), v3(3, 0, 0), v3(0, 0, -3), v3(1, 1, 1)]:
        l.clear()
        l.arrow(c, c + d, RED)
        var ok = len(l.lines) == 5
        for i in range(1, 5):
            ok = ok and near(Float64(length(l.lines[i].b - l.lines[i].a)), Float64(length(d)) * 0.215407, 1e-3)
        s.check(ok, "an arrow's head, whatever its direction")


def test_limits(mut s: Suite):
    var l = LineList(capacity=3)
    for _ in range(5):
        l.line(v3(0, 0, 0), v3(1, 0, 0), RED)
    s.check(len(l.lines) == 3 and l.dropped == 2, "past the capacity: dropped and counted")
    l.clear()
    s.check(l.empty() and l.dropped == 0, "clear")
    var bad = v3(0, 0, 0)
    bad[1] = nan[WorldType]()
    l.line(bad, v3(1, 0, 0), RED)
    bad[1] = inf[WorldType]()
    l.line(v3(1, 0, 0), bad, RED)
    l.line(v3(0, 0, 0), v3(1, 0, 0), RED, 0.0)
    l.line(v3(0, 0, 0), v3(1, 0, 0), RED, nan[DType.float32]())
    s.check(len(l.lines) == 0 and l.dropped == 4, "an end that is no number and a width of 0 are dropped")
    for i in range(LABELS + 3):
        l.label(v3(Float64(i), 0, 0), "x", RED)
    s.check(len(l.labels) == LABELS and l.dropped == 7, "labels have a limit too")
    l.clear()
    l.polyline(List[Vec3](), RED, closed=True)
    l.polyline([v3(0, 0, 0)], RED, closed=True)
    l.polyline([v3(0, 0, 0), v3(1, 0, 0)], RED, closed=True)
    s.check(len(l.lines) == 1, "polylines of 0, 1 and 2 points")
    l.clear()
    l.polyline([v3(0, 0, 0), v3(1, 0, 0), v3(1, 1, 0)], RED, closed=True)
    s.check(len(l.lines) == 3, "a closed triangle is 3")


def test_volumes(mut s: Suite) raises:
    var pose = CameraPose(v3(3, 4, 5), Quat.from_axis_angle(v3(0, 1, 0), Real(0.5)), Real(1.0), Real(1.5), 0.5, 20.0)
    for ortho in [False, True]:
        var v = View.orthographic(pose, 2.0, 1.5) if ortho else View(pose, 1.5)
        var l = LineList()
        l.frustum(v, RED)
        var ok = len(l.lines) == 12
        for e in l.lines:
            for p in [e.a, e.b]:
                var c = v.project(p)
                ok = ok and near(abs(Float64(c.x / c.w)), 1.0, 1e-3) and near(abs(Float64(c.y / c.w)), 1.0, 1e-3)
                ok = ok and min(abs(Float64(c.z / c.w)), abs(Float64(c.z / c.w) - 1.0)) < 1e-3
        s.check(ok, "a view's volume has its corners in the corners of the picture")
        # the same view as a matrix (column-major), as the lights hold theirs
        var m = List[Float32](length=16, fill=0.0)
        for col in range(4):
            var at = v3(0, 0, 0)
            if col < 3:
                at[col] = 1.0
            var c = v.project(at)
            var o = v.project(v3(0, 0, 0))
            var f: List[Real] = [c.x, c.y, c.z, c.w]
            var z: List[Real] = [o.x, o.y, o.z, o.w]
            for r in range(4):
                m[4 * col + r] = Float32(f[r] - z[r]) if col < 3 else Float32(f[r])
        var l2 = LineList()
        l2.clip_box(m, RED)
        var worst = 0.0 if len(l2.lines) == 12 else 1e9
        for i in range(len(l2.lines)):  # the frustum's x runs with the bit, so do both
            worst = max(worst, max(Float64(length(l.lines[i].a - l2.lines[i].a)), Float64(length(l.lines[i].b - l2.lines[i].b))))
        s.check(worst < 0.01, "clip_box of its matrix is the same volume (" + String(worst) + " m)")
    var l = LineList()
    l.clip_box(List[Float32](length=16, fill=0.0), RED)
    s.check(l.empty(), "a matrix without an inverse draws nothing")
    var refused = False
    try:
        l.clip_box([Float32(1.0)], RED)
    except:
        refused = True
    s.check(refused, "a matrix of 1 number is refused")
    var flat = Scene2D()
    flat.cam_x = 1000.0
    flat.cam_y = -20.0
    flat.half_height = 5.0
    var fv = flat_view(flat, Real(2.0))
    var p = fv.screen(v3(1010.0, -15.0, 0.0), 200.0, 100.0)
    s.check(near(Float64(p[0]), 200.0, 0.01) and near(Float64(p[1]), 0.0, 0.01), "the 2D camera's corner is the picture's")


def test_command(mut s: Suite) raises:
    var d = DebugWhat()
    s.check(not d.any() and d.words() == "off", "off at the start")
    s.check(d.command(["shapes", "contacts"]) == "debug: shapes contacts", "two kinds")
    s.check(d.command(["shapes"]) == "debug: contacts", "again turns it off")
    s.check(d.command(List[String]()) == "debug: contacts", "alone it says what is on")
    s.check(d.command(["all"]) == "debug: shapes contacts joints rays paths lights", "all")
    s.check(d.command(["reach", "80"]).startswith("debug: shapes") and d.reach == 80.0, "reach")
    for text in ["shapes nosuch", "reach", "reach 0", "reach -3", "reach x", "reach nan", "reach 1e9"]:
        var bad = List[String]()
        for word in String(text).split(" "):
            bad.append(String(word))
        var before = d.words()
        var refused = False
        try:
            _ = d.command(bad.copy())
        except:
            refused = True
        s.check(refused and d.words() == before and d.reach == 80.0, "refused, nothing changed: " + bad[len(bad) - 1])
    _ = d.command(["off"])
    s.check(not d.any(), "off")


def test_world(mut s: Suite) raises:
    var w = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    var l = LineList()
    var d = shapes_on()
    draw_world(l, w, d)
    s.check(l.empty(), "an empty world draws nothing")
    var floor = w.add_box(v3(0, -0.5, 0), v3(10, 0.5, 10), 0.0, True)
    var crate = w.add_box(v3(0, 0.5, 0), v3(0.5, 0.5, 0.5), 1.0, False)
    draw_world(l, w, d)
    s.check(len(l.lines) == 24 and colored(l, STILL) == 12 and colored(l, AWAKE) == 12, "two boxes")
    for _ in range(300):
        w.physics_tick()
    l.clear()
    draw_world(l, w, d)
    s.check(colored(l, ASLEEP) == 12, "at rest it is drawn asleep")
    d = DebugWhat()
    _ = d.command(["contacts"])
    l.clear()
    draw_world(l, w, d)
    s.check(colored(l, CONTACT) == 4 * 8, "a crate on a floor has 4 contacts")
    w.remove(crate)
    l.clear()
    draw_world(l, w, shapes_on())
    s.check(len(l.lines) == 12, "a removed body is not drawn")
    # hulls: a cube given as 8 corners, and 60 points of a ball, whose edges follow Euler's formula
    var cube = List[Vec3]()
    for i in range(8):
        cube.append(v3(1.0 if i & 1 else -1.0, 1.0 if i & 2 else -1.0, 1.0 if i & 4 else -1.0))
    var w2 = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    _ = w2.add_hull(v3(0, 5, 0), cube, 1.0, False)
    l.clear()
    draw_world(l, w2, shapes_on())
    s.check(len(l.lines) == 12 and near(total(l), 24.0, 1e-3), "a cube's hull has 12 edges: " + String(len(l.lines)))
    seed(7)
    var ball = List[Vec3]()
    while len(ball) < 60:
        var p = v3(random_float64(-1, 1), random_float64(-1, 1), random_float64(-1, 1))
        if length(p) > 0.1:
            ball.append(p * (Real(1.0) / length(p)))
    var w3 = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    _ = w3.add_hull(v3(0, 5, 0), ball, 1.0, False)
    l.clear()
    draw_world(l, w3, shapes_on())
    s.check(len(l.lines) == 3 * 60 - 6, "60 points on a ball have 3 V - 6 edges: " + String(len(l.lines)))
    # a mesh of 2 triangles, a height field of 5 x 4 corners
    var w4 = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    _ = w4.add_trimesh(v3(2, 0, 0), [v3(0, 0, 0), v3(1, 0, 0), v3(1, 0, 1), v3(0, 0, 1)], [0, 2, 1, 0, 3, 2])
    l.clear()
    draw_world(l, w4, shapes_on())
    s.check(len(l.lines) == 5 and near(Float64(l.lines[0].a[0]), 2.0, 1.01), "a quad's 5 edges, the shared one once")
    var w5 = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    var h = List[Real]()
    for i in range(20):
        h.append(Real(i % 3))
    _ = w5.add_heightfield(h, 5, 4, 1.0, -2.0, -1.0)
    l.clear()
    draw_world(l, w5, shapes_on())
    s.check(len(l.lines) == 4 * 4 + 5 * 3 + 4 * 3, "a height field: rows, columns, diagonals: " + String(len(l.lines)))
    d = shapes_on()
    d.eye = v3(500, 0, 0)
    l.clear()
    draw_world(l, w5, d)
    s.check(l.empty(), "one out of reach is not drawn, its border neither")
    # a large one is cut to what is near
    var big = List[Real](length=1000 * 1000, fill=0.0)
    var w6 = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    _ = w6.add_heightfield(big, 1000, 1000, 1.0, -500.0, -500.0)
    l.clear()
    draw_world(l, w6, shapes_on())
    s.check(len(l.lines) == 80 * 81 * 2 + 80 * 80 and l.dropped == 0, "1 km of terrain: 40 m around the camera: " + String(len(l.lines)))
    _ = w6.add_box(v3(0, 5, 0), v3(1, 1, 1), 1.0, False)
    d = shapes_on()
    d.reach = 80.0
    l.clear()
    draw_world(l, w6, d)
    s.check(len(l.lines) == l.capacity * 3 // 4 + 12 and colored(l, AWAKE) == 12 and l.dropped == 160 * 161 * 2 + 160 * 160 - l.capacity * 3 // 4,
            "too much terrain leaves room for the bodies on it: " + String(len(l.lines)) + ", dropped " + String(l.dropped))


def test_untouched(mut s: Suite) raises:
    """200 ticks of a falling pile over terrain, drawn every tick in one world and never in the other."""
    def pile() raises -> EmbedWorld:
        var w = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
        var h = List[Real]()
        for i in range(400):
            h.append(Real((i * 7) % 5) * 0.1)
        _ = w.add_heightfield(h, 20, 20, 1.0, -10.0, -10.0)
        for i in range(40):
            var at = v3(Float64(i % 4) * 0.9, 2.0 + 0.8 * Float64(i), Float64(i % 3) * 0.7)
            if i % 2 == 0:
                _ = w.add_box(at, v3(0.4, 0.3, 0.5), 1.0, False)
            else:
                _ = w.add_sphere(at, 0.4, 1.0, False)
        return w^

    var drawn = pile()
    var bare = pile()
    var d = DebugWhat()
    _ = d.command(["all"])
    var l = LineList()
    var same = True
    var most = 0
    for _ in range(200):
        drawn.physics_tick()
        bare.physics_tick()
        l.clear()
        draw_world(l, drawn, d)
        most = max(most, len(l.lines))
        same = same and drawn.hash() == bare.hash()
    s.check(same and most > 3000, "the world's hash is the same with and without drawing, up to " + String(most) + " lines a tick")


def at(x: Float64) -> QuatBody6:
    return QuatBody6.at_rest(v3(x, 0, 0), Inertia3.box(1, 1, 1, 1))


def test_other_shapes(mut s: Suite) raises:
    """The kinds the embedding has no call for, put into the scene directly."""
    var w = EmbedWorld(1.0 / 60.0, v3(0, 0, 0))
    var l = LineList()
    _ = w.scene.add_ellipsoid(at(0), v3(1, 2, 3), False)
    draw_world(l, w, shapes_on())
    var off = 0.0
    for e in l.lines:
        var q = Vec3(e.a[0], e.a[1] / 2, e.a[2] / 3, 0)
        off = max(off, abs(Float64(length(q)) - 1.0))
    s.check(len(l.lines) == 72 and off < 1e-4, "an ellipsoid")
    var w2 = EmbedWorld(1.0 / 60.0, v3(0, 0, 0))
    var spec = CompoundSpec()
    spec.box(v3(0.5, 0.5, 0.5), v3(2, 0, 0))
    spec.sphere(0.25, v3(-2, 0, 0))
    var body = at(10)
    body.q = Quat.from_axis_angle(v3(0, 0, 1), Real(1.5707963267948966))
    var id = w2.scene.add_compound(body^, spec, 100.0, False)
    var origin = w2.scene.bset.bodies[id.index()].position()
    l.clear()
    draw_world(l, w2, shapes_on())
    var mid = v3(0, 0, 0)
    for i in range(12):
        mid = mid + (l.lines[i].a + l.lines[i].b) * Real(1.0 / 24.0)
    var ball = l.lines[12].a
    s.check(len(l.lines) == 12 + 72 and near(Float64(abs(mid[0] - origin[0])), 0.0, 1e-3), "a compound: each child, turned with the body")
    s.check(near(abs(Float64(mid[1] - ball[1])), 4.0, 0.26), "and at its own place: " + String(mid[1]) + " " + String(ball[1]))
    var w3 = EmbedWorld(1.0 / 60.0, v3(0, 0, 0))
    var g = SdfGrid(5, v3(1, 2, 3), 0.5)
    _ = w3.scene.add_sdf(at(50), g^)
    l.clear()
    draw_world(l, w3, shapes_on())
    var lo = Real(1e9)
    var hi = Real(-1e9)
    for e in l.lines:
        lo = min(lo, e.a[0])
        hi = max(hi, e.b[0])
    s.check(len(l.lines) == 12 and lo == 1.0 and hi == 3.0, "a distance grid: its box in world space")
    var w4 = EmbedWorld(1.0 / 60.0, v3(0, 0, 0))
    var a = w4.add_box(v3(0, 0, 0), v3(1, 1, 1), 1.0, False)
    _ = w4.add_box(v3(5, 0, 0), v3(1, 1, 1), 1.0, False)
    w4.set_kinematic(a)
    w4.scene.set_sensor(1, True)
    l.clear()
    draw_world(l, w4, shapes_on())
    s.check(colored(l, CARRIED) == 12 and colored(l, SENSOR) == 12, "a kinematic body and a sensor have their own colours")


def test_joints(mut s: Suite) raises:
    var w = EmbedWorld(1.0 / 60.0, v3(0, -9.81, 0))
    var post = w.add_box(v3(0, 3, 0), v3(0.1, 0.1, 0.1), 0.0, True)
    var bob = w.add_sphere(v3(1, 3, 0), 0.2, 1.0, False)
    var j = w.add_ball_joint(post, bob, v3(0, 0, 0), v3(-1, 0, 0))
    var d = DebugWhat()
    _ = d.command(["joints"])
    var l = LineList()
    draw_world(l, w, d)
    s.check(colored(l, JOINT) == 5, "a pendulum: arm, gap and anchor: " + String(len(l.lines)))
    w.remove_joint(j)
    l.clear()
    draw_world(l, w, d)
    s.check(l.empty(), "a removed joint is not drawn")


def test_helpers(mut s: Suite):
    var l = LineList()
    draw_ray(l, v3(0, 0, 0), v3(0, 0, -2), 10.0)
    s.check(len(l.lines) == 5 and near(Float64(l.lines[0].b[2]), -10.0, 1e-4), "a ray that hits nothing goes its whole way")
    l.clear()
    draw_ray(l, v3(0, 0, 0), v3(0, 0, -2), 10.0, 0.0)
    s.check(len(l.lines) == 5 and colored(l, RAY_PAST) == 1, "a hit at 0")
    l.clear()
    draw_ray(l, v3(0, 0, 0), v3(0, 0, 0), 10.0)
    s.check(l.dropped + len(l.lines) >= 1, "no direction: no crash")
    l.clear()
    var path = NavPath()
    path.add(v3(0, 0, 0), PathLink.walk)
    path.add(v3(1, 0, 0), PathLink.walk)
    path.add(v3(5, 2, 0), PathLink.offmesh)
    draw_path(l, path)
    s.check(l.empty(), "a path not found")
    path.found = True
    draw_path(l, path)
    s.check(len(l.lines) == 3 * 3 + 2 and colored(l, JOINT) == 1 and colored(l, PATH) == 10, "a path with a jump")
    var q = DrawQueue[WorldType](16)
    q.line(v3(0, 0, 0), v3(1, 0, 0), RED)
    q.sphere(v3(0, 0, 0), 1.0, RED)
    q.box(v3(1, 1, 1), v3(2, 3, 4), RED)
    q.arrow(v3(0, 0, 0), v3(1, 0, 0), RED)
    q.point(v3(0, 0, 0), RED)
    q.text(v3(1, 2, 3), "here", RED)
    l.clear()
    draw_queue(l, q)
    s.check(len(l.lines) == 1 + 72 + 12 + 5 + 3, "core's queue: " + String(len(l.lines)))
    s.check(len(l.labels) == 1 and l.labels[0].text == "here" and l.labels[0].at == v3(1, 2, 3), "and its text")
    s.check(near(Float64(l.lines[73].a[0]), 1.0, 1e-5) and near(Float64(l.lines[73].a[2]), 1.0, 1e-5), "its box is given by two corners")


def main() raises:
    var s = Suite("lines")
    test_shapes(s)
    test_limits(s)
    test_volumes(s)
    test_command(s)
    test_world(s)
    test_untouched(s)
    test_other_shapes(s)
    test_joints(s)
    test_helpers(s)
    s.finish()
