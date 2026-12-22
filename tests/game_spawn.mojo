# tier: integration
"""Object pools and run-time spawning (ludens-engine #144): game/spawn.mojo `Spawner` over ludens-core's `EmbedWorld`.

- Handles are generational: after a despawn the old handle is refused, also once the slot holds a new copy.
- A full pool drops the newest spawn and counts it.
- Lifetimes despawn in (prefab, slot) order on the tick they run out.
- Two runs with the same calls end with the same handles, spawner hash and world hash.
- Cost: 10 000 spawns and 10 000 despawns a second at 60 ticks a second (167 + 167 per tick), with physics ticks, timed.
`pixi run -e wasm test-spawn`."""
from embed.world import EmbedWorld
from game.draw_item import DrawItem
from game.spawn import NO_HANDLE, Prefab, SpawnShape, Spawner
from geometry.quat import Quat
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
        else:
            self.failed += 1
            print("  [FAIL]", label)


def _world() raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -0.5, 0.0, 0.0), Vec3(50.0, 0.5, 50.0, 0.0), 0.0, True)
    return w^


def test_handles(mut c: Check) raises:
    var w = _world()
    var s = Spawner()
    var crate = s.add_prefab(Prefab("crate", SpawnShape.box, Vec3(0.5, 0.5, 0.5, 0.0), cue=3), 2)
    var mark = s.add_prefab(Prefab("mark", SpawnShape.none, Vec3(0.2, 0.2, 0.2, 0.0)), 1)
    c.ok(s.find("mark") == mark and s.find("x") is None, "find by name")
    var a = s.spawn(w, crate, Vec3(0.0, 2.0, 0.0, 0.0))
    var b = s.spawn(w, crate, Vec3(2.0, 2.0, 0.0, 0.0))
    var full = s.spawn(w, crate, Vec3(4.0, 2.0, 0.0, 0.0))
    c.ok(a != NO_HANDLE and b != NO_HANDLE and a != b, "two spawns, two handles")
    c.ok(full == NO_HANDLE and s.dropped == 1, "pool of 2: the third is dropped and counted")
    c.ok(s.live(crate) == 2 and w.is_alive(s.body(a)), "two live, bodies in the world")
    var cues = s.take_cues()
    c.ok(len(cues) == 2 and cues[0].cue == 3 and cues[1].x == 2.0, "a spawn cue per accepted spawn, at its position")
    c.ok(s.despawn(w, a), "despawn a")
    c.ok(not s.despawn(w, a), "despawn a again: refused")
    c.ok(not s.is_live(a) and s.body(a) == -1, "a is stale")
    var a2 = s.spawn(w, crate, Vec3(0.0, 3.0, 0.0, 0.0))
    c.ok(a2 != a and s.is_live(a2) and not s.is_live(a), "the slot's next copy has another handle; the old one stays refused")
    c.ok(not s.despawn(w, a), "a stale handle never despawns the slot's new copy")
    c.ok(not s.despawn(w, UInt64(0xFFFF_0000_0000_0001)), "a handle naming no prefab: refused")
    var m = s.spawn(w, mark, Vec3(1.0, 1.0, 1.0, 0.0))
    c.ok(s.body(m) == -1 and s.set_pose(m, Vec3(5.0, 1.0, 1.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0)), "a body-less copy moves by set_pose")
    c.ok(not s.set_pose(a2, Vec3(0.0, 0.0, 0.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0)), "a copy with a body is moved by physics, not set_pose")
    var items = List[DrawItem]()
    s.draw_items(w, items)
    c.ok(len(items) == 3 and items[2].pos[0] == 5.0, "one DrawItem per live copy, in (prefab, slot) order")


def test_lifetime(mut c: Check) raises:
    var w = _world()
    var s = Spawner()
    var shot = s.add_prefab(Prefab("shot", SpawnShape.sphere, Vec3(0.1, 0.0, 0.0, 0.0), mass=0.1, lifetime=3), 8)
    var h1 = s.spawn(w, shot, Vec3(0.0, 1.0, 0.0, 0.0), vel=Vec3(10.0, 0.0, 0.0, 0.0))
    _ = s.tick(w)
    var h2 = s.spawn(w, shot, Vec3(0.0, 1.0, 1.0, 0.0))
    var expired = List[Int]()
    for _ in range(4):
        expired.append(s.tick(w))
    c.ok(expired == [0, 1, 1, 0], "lifetime 3: each expires on its third tick")
    c.ok(not s.is_live(h1) and not s.is_live(h2) and s.live(shot) == 0, "both gone")


def _run(seed: Int) raises -> Tuple[UInt64, UInt64, UInt64]:
    var w = _world()
    var s = Spawner()
    var shot = s.add_prefab(Prefab("shot", SpawnShape.sphere, Vec3(0.1, 0.0, 0.0, 0.0), mass=0.1, lifetime=40), 64)
    var crate = s.add_prefab(Prefab("crate", SpawnShape.box, Vec3(0.3, 0.3, 0.3, 0.0), mass=1.0), 16)
    var live = List[UInt64]()
    var last = UInt64(0)
    var x = UInt64(seed)
    for _ in range(300):
        x = x * 6364136223846793005 + 1442695040888963407
        var r = Int(x >> 33)
        if r % 3 == 0:
            last = s.spawn(w, shot, Vec3(Real(r % 7), 1.0, 0.0, 0.0), vel=Vec3(0.0, 2.0, Real(r % 5), 0.0))
        if r % 5 == 0:
            var h = s.spawn(w, crate, Vec3(Real(r % 11) - 5.0, 3.0, 0.0, 0.0))
            if h != NO_HANDLE:
                live.append(h)
        if r % 7 == 0 and len(live) > 0:
            _ = s.despawn(w, live[0])
            _ = live.pop(0)
        _ = s.tick(w)
        w.physics_tick()
    return (s.hash(), w.hash(), last)


def test_determinism(mut c: Check) raises:
    var a = _run(11)
    var b = _run(11)
    var d = _run(12)
    print("spawn: replay seed 11:", a[0], a[1], "again:", b[0], b[1], "seed 12:", d[0], d[1])
    c.ok(a[0] == b[0] and a[1] == b[1] and a[2] == b[2], "same calls: same spawner hash, world hash and handles")
    c.ok(a[0] != d[0], "other calls: another spawner hash")


def test_cost(mut c: Check) raises:
    """10 000 spawns and despawns a second at 60 Hz: 167 a tick, each living 60 ticks (about 10 000 live)."""
    var w = _world()
    var s = Spawner()
    var shot = s.add_prefab(Prefab("shot", SpawnShape.sphere, Vec3(0.05, 0.0, 0.0, 0.0), mass=0.01, lifetime=60, category=2, mask=0), 12000)
    comptime TICKS = 180
    var spawn_ns = Int(0)
    var tick_ns = Int(0)
    var phys_ns = Int(0)
    for t in range(TICKS):
        var n = 166 + (1 if t % 3 == 0 else 0)  # 10 000 a second
        var t0 = perf_counter_ns()
        for i in range(n):
            _ = s.spawn(w, shot, Vec3(Real(i % 40) - 20.0, 5.0 + Real(t % 7), Real(i // 40), 0.0), vel=Vec3(0.0, 0.0, 3.0, 0.0))
        var t1 = perf_counter_ns()
        _ = s.tick(w)
        var t2 = perf_counter_ns()
        w.physics_tick()
        var t3 = perf_counter_ns()
        if t >= 60:  # steady state: as many despawns as spawns each tick
            spawn_ns += Int(t1 - t0)
            tick_ns += Int(t2 - t1)
            phys_ns += Int(t3 - t2)
    var k = TICKS - 60
    print("spawn: cost per tick at 10 000 spawns/s and 10 000 despawns/s,", s.live(shot), "live:")
    print("spawn:   spawn", spawn_ns // k // 1000, "us, lifetime despawns", tick_ns // k // 1000, "us, physics tick", phys_ns // k // 1000, "us")
    c.ok(s.dropped == 0, "capacity 12 000 is enough: nothing dropped")
    c.ok(s.despawned > 0 and s.spawned - s.despawned == s.live(shot), "spawned - despawned == live")


def main() raises:
    var c = Check()
    test_handles(c)
    test_lifetime(c)
    test_determinism(c)
    test_cost(c)
    print("spawn: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("spawn: " + String(c.failed) + " checks failed")
