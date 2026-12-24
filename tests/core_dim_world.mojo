# tier: integration
"""The pinned ludens-core has the dimension-parameterised world (#326, #343; core ROADMAP 17.107): a game imports
`physics2d.dim_world.World[D]` and `physics2d.dim_mixed.MixedWorld` from the rev in deps.lock.

- `World[2]` and `World[3]`: a tower of ten 0.5 m boxes set down with gaps, box i shifted sideways by 1 cm times -1, 0
  or +1, stands after 1000 ticks (every box within 5 cm of the one below, height error under 4 cm). These are the
  limits of core's own gate (`tests/test_dim_extreme.mojo` case 12).
- `MixedWorld`: 40 bodies (spheres and turned boxes, at different depths) are lowered to the plane z = 0 one by one
  while the world steps, then raised back. Side by side (shadows apart) all 40 are lowered and all 40 raised. In five
  rows over eight columns they fall into piles: a lowering whose shadow would overlap another is refused and the
  entity stays 3D, a raising into an occupied place is refused and the entity stays 2D (measured: 9 lowered, 3
  raised). In both scenes every 3D pose is finite and no centre is below 0.1 at the end.
- Two runs of the same calls end with the same `MixedWorld.hash()`.
`pixi run -e wasm test-game`."""
from std.math import isfinite
from geometry.quat import Quat
from geometry.vec import Real, Vec2, Vec3
from physics2d.dim_mixed import DimChange, EntityId, MixedWorld
from physics2d.dim_world import Shape3, World
from physics2d.motion import Motion
from physics2d.shape2d import Poly2, Rot2

comptime DT: Real = 1.0 / 60.0


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def test_towers(mut c: Check) raises:
    var w2 = World[2](Vec2(0, -10))
    var w3 = World[3](Vec3(0, -10, 0, 0))
    _ = w2.add_body(Poly2.box(10, 1), Vec2(0, -1), Rot2.identity(), Motion.static)
    _ = w3.add_body(Shape3.box(10, 1, 10), Vec3(0, -1, 0, 0), Quat.identity(), Motion.static)
    for i in range(10):
        var x = Real(0.01) * Real((i * 7) % 3 - 1)
        var y = Real(0.3) + Real(0.52) * Real(i)
        _ = w2.add_body(Poly2.box(0.25, 0.25), Vec2(x, y), Rot2.identity(), Motion.dynamic, 8)
        _ = w3.add_body(Shape3.box(0.25, 0.25, 0.25), Vec3(x, y, 0, 0), Quat.identity(), Motion.dynamic, 16)
    for _ in range(1000):
        w2.step(DT)
        w3.step(DT)
    var sag2: Real = 0
    var sag3: Real = 0
    var stand = True
    for i in range(10):
        var want = Real(0.25) + Real(0.5) * Real(i)
        sag2 = max(sag2, abs(w2.c[i + 1][1] - want))
        sag3 = max(sag3, abs(w3.c[i + 1][1] - want))
        if i > 0:
            if abs(w2.c[i + 1][0] - w2.c[i][0]) > 0.05 or abs(w3.c[i + 1][0] - w3.c[i][0]) > 0.05:
                stand = False
            if abs(w3.c[i + 1][2] - w3.c[i][2]) > 0.05:
                stand = False
    print("tower sag World[2]", sag2, "World[3]", sag3)
    c.ok(stand, "ten boxes: every box within 5 cm of the one below (World[2] and World[3])")
    c.ok(sag2 < 0.04, "World[2] tower height error under 4 cm")
    c.ok(sag3 < 0.04, "World[3] tower height error under 4 cm")


def mixed_run(mut c: Check, report: Bool, piled: Bool) raises -> UInt64:
    var w = MixedWorld(Vec3(0, -10, 0, 0))
    _ = w.add_3d(Shape3.box(30, 1, 30), Vec3(0, -1, 0, 0), Quat.identity(), Motion.static)
    var ids = List[EntityId]()
    for k in range(40):
        var x = Real(k) * Real(0.9) - Real(18)
        var y = Real(0.6) + Real(k % 5) * Real(0.4)
        if piled:
            x = Real(k % 8) * Real(1.1) - Real(4)
            y = Real(0.6) + Real(k // 8) * Real(1.2)
        var z = Real((k * 5) % 7) * Real(0.2) - Real(0.6)
        if k % 2 == 0:
            ids.append(w.add_3d(Shape3.sphere(0.3), Vec3(x, y, z, 0), Quat.identity(), Motion.dynamic))
        else:
            ids.append(w.add_3d(Shape3.box(0.3, 0.2, 0.25), Vec3(x, y, z, 0), Quat.from_euler(Real(0.1) * Real(k), 0.3, 0.2), Motion.dynamic))
    var lowered = 0
    var refused = 0
    for k in range(40):
        if w.lower(ids[k]) == DimChange.ok:
            lowered += 1
        else:
            refused += 1
        for _ in range(3):
            w.step(DT)
    var flat = 0
    for k in range(40):
        if w.dimension(ids[k]) == 2:
            flat += 1
    for _ in range(120):
        w.step(DT)
    var raised = 0
    for k in range(40):
        if w.dimension(ids[k]) == 2 and w.raise_up(ids[k]) == DimChange.ok:
            raised += 1
        w.step(DT)
    for _ in range(120):
        w.step(DT)
    var all3 = 0
    var finite = True
    var lowest: Real = 100
    for k in range(40):
        if w.dimension(ids[k]) == 3:
            all3 += 1
            var p = w.w3.c[w.body(ids[k]).slot]
            if not (isfinite(p[0]) and isfinite(p[1]) and isfinite(p[2])):
                finite = False
            lowest = min(lowest, p[1])
    if report:
        print("mixed: lowered", lowered, "refused", refused, "2D after lowering", flat, "raised", raised, "3D at the end", all3, "lowest centre y", lowest)
        c.ok(lowered + refused == 40 and flat == lowered, "every lowering is accepted or refused, and the accepted ones are 2D")
        if not piled:
            c.ok(lowered == 40 and raised == 40, "40 bodies with separate shadows: all lowered, all raised")
        c.ok(finite, "every 3D pose is finite at the end")
        c.ok(all3 + (lowered - raised) == 40, "every entity is 3D again unless its raising was refused")
        c.ok(lowest > 0.1, "no 3D body's centre is below 0.1 over the floor at the end")
    return w.hash()


def main() raises:
    var c = Check()
    test_towers(c)
    var a = mixed_run(c, True, False)
    var b = mixed_run(c, False, False)
    c.ok(a == b, "side by side, two runs of the same calls: same MixedWorld hash")
    var p = mixed_run(c, True, True)
    var q = mixed_run(c, False, True)
    c.ok(p == q, "piled, two runs of the same calls: same MixedWorld hash")
    print("core_dim_world: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("core_dim_world: " + String(c.failed) + " checks failed")
