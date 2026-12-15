"""The editor's hotspots (ludens-engine #10, step 5b): groups of touching bodies ranked by contact points.

Checked here: a tower of 10 boxes ranks above a tower of 3 and a single box; the static floor joins no group; each
group holds exactly its tower's handles; an empty and an all-static world give no group; the ranking is the same after
a save and load (the warm-start cache is rebuilt by the next tick); and the cost over 10007 bodies.
`pixi run -e wasm test-editor`."""
from editor.hotspot import HeatGroup, heat_groups, heat_report
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from std.time import perf_counter_ns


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


def world() raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    w.set_solver(8, 4)
    _ = w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(40.0, 1.0, 40.0, 0.0), 0.0, True)
    return w^


def tower(mut w: EmbedWorld, x: Real, n: Int) raises -> List[Int64]:
    var hs = List[Int64]()
    for i in range(n):
        hs.append(w.add_box(Vec3(x, 0.5 + Real(i) * 1.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False))
    return hs^


def same(a: List[Int64], b: List[Int64]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def ranks(gs: List[HeatGroup]) -> String:
    var s = String()
    for g in gs:
        s += String(len(g.bodies)) + ":" + String(g.points) + " "
    return s


def main() raises:
    var c = Check()
    var w = world()
    var t3 = tower(w, -6.0, 3)
    var t10 = tower(w, 0.0, 10)
    var one = tower(w, 6.0, 1)
    for _ in range(90):
        w.physics_tick()
    var gs = heat_groups(w)
    print("groups", ranks(gs))
    c.ok(len(gs) == 3, "three groups: two towers and a lone box (the floor joins none)")
    if len(gs) == 3:
        c.ok(same(gs[0].bodies, t10), "first: the tower of 10, exactly its handles")
        c.ok(same(gs[1].bodies, t3), "second: the tower of 3")
        c.ok(same(gs[2].bodies, one), "third: the lone box")
        c.ok(gs[0].points > gs[1].points and gs[1].points > gs[2].points, "points fall with rank")
        c.ok(gs[2].pairs == 1, "the lone box is in one pair (with the floor)")
        c.ok(abs(gs[0].center[0]) < 0.05 and abs(gs[0].center[1] - 5.0) < 0.2, "the tower's center is its middle")
    var rep = heat_report(w, 2)
    c.ok(rep.count == 3 and rep.points == 56 and len(rep.groups) == 2, "report: 3 groups, 56 points in all, 2 kept")
    var top2 = heat_groups(w, 2)
    c.ok(len(top2) == 2 and same(top2[0].bodies, t10), "limit 2 keeps the first two")

    var blob = w.save()
    var w2 = world()
    w2.load(blob)
    w2.physics_tick()
    w.physics_tick()
    c.ok(ranks(heat_groups(w2)) == ranks(heat_groups(w)), "after save and load and one tick: the same ranking")

    var empty = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    empty.physics_tick()
    c.ok(len(heat_groups(empty)) == 0, "an empty world: no group")
    var floor_only = world()
    floor_only.physics_tick()
    c.ok(len(heat_groups(floor_only)) == 0, "only the static floor: no group")
    var flying = world()
    _ = flying.add_box(Vec3(0.0, 20.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    flying.physics_tick()
    c.ok(len(heat_groups(flying)) == 0, "a body touching nothing: no group")

    # 10007 bodies: the floor, 100 x 100 boxes resting on it and a tower of 6
    var big = world()
    for i in range(100):
        for j in range(100):
            _ = big.add_box(Vec3(Real(i) * 1.1 - 55.0, 0.5, Real(j) * 1.1 - 55.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    var t7 = tower(big, 70.0, 6)
    for _ in range(3):
        big.physics_tick()
    var t0 = perf_counter_ns()
    var bg = heat_groups(big)
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    print("10007 bodies:", len(big.bodies()), "groups", ranks(bg), "in", ms, "ms")
    c.ok(len(bg) == 5, "10007 bodies: five groups kept")
    if len(bg) > 0:
        c.ok(same(bg[0].bodies, t7), "10007 bodies: the tower of 6 ranks first, the lone boxes after it")
    c.ok(ms < 50.0, "10007 bodies: under 50 ms")
    print("hotspot:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_hotspot failed")
