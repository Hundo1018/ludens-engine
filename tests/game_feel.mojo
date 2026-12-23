# tier: integration
"""Game feel (ludens-engine #143): game/feel.mojo `TimeControl` and `Rumbler`, game/camera_shake.mojo with a seed.

- A hitstop and a slow motion change which real tick a simulation tick runs in, never what it does: the world hash after
  the same number of simulation ticks is the same as without them (a falling box stack in ludens-core's `EmbedWorld`).
- A time scale of num / den runs exactly num ticks per den real ticks, spread evenly.
- A shake with the same seed and the same calls gives the same offsets bit for bit; another seed does not.
- Rumble patterns: delay, cooldown, strength scale, the haptics limits.
`pixi run -e wasm test-feel`."""
from embed.world import EmbedWorld
from game.camera_shake import CameraShake
from game.feel import Rumbler, TimeControl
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
        else:
            self.failed += 1
            print("  [FAIL]", label)


def _world() raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -0.5, 0.0, 0.0), Vec3(10.0, 0.5, 10.0, 0.0), 0.0, True)
    for i in range(4):
        _ = w.add_box(Vec3(Real(i) * 0.1, 0.6 + Real(i) * 1.1, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = w.add_sphere(Vec3(2.0, 3.0, 0.5, 0.0), 0.4, 2.0, False)
    return w^


def test_hitstop_keeps_hash(mut c: Check) raises:
    comptime N = 180
    var plain = _world()
    for _ in range(N):
        plain.physics_tick()
    var want = plain.hash()

    var w = _world()
    var t = TimeControl()
    var real = 0
    var frozen_real = 0
    while t.sim_ticks < UInt64(N):
        if real == 20:
            t.hitstop(6)  # a hit
        if real == 50:
            t.slow_motion(1, 4, 40)  # bullet time for 40 real ticks
        if real == 120:
            t.hitstop(3)
        var before = t.frozen()
        var n = t.advance(1)
        if before:
            frozen_real += 1
        for _ in range(n):
            w.physics_tick()
        real += 1
    print("feel: hitstop + slow motion:", N, "sim ticks in", real, "real ticks,", frozen_real, "frozen; hash", w.hash(), "plain", want)
    c.ok(t.sim_ticks == UInt64(N), "exactly N sim ticks handed out")
    c.ok(w.hash() == want, "world hash with hitstop and slow motion == plain stepping")
    c.ok(frozen_real == 9, "6 + 3 frozen real ticks")
    # 9 frozen + 40 ticks at 1/4 (10 sim) + the rest at 1/1: N - 10 + 40 + 9 real ticks
    c.ok(real == N - 10 + 40 + 9, "real ticks = N - 10 + 40 + 9")


def test_scale(mut c: Check) raises:
    var t = TimeControl()
    t.set_scale(1, 4)
    var seq = List[Int]()
    for _ in range(8):
        seq.append(t.advance(1))
    c.ok(seq == [0, 0, 0, 1, 0, 0, 0, 1], "1/4: every fourth real tick")
    t.set_scale(3, 2)
    var total = 0
    var most = 0
    for _ in range(200):
        var n = t.advance(1)
        total += n
        most = max(most, n)
    c.ok(total == 300, "3/2: 300 ticks in 200 real ticks")
    c.ok(most == 2, "3/2: never more than 2 in one real tick")
    t.set_scale(0, 1)
    c.ok(t.advance(10) == 0, "0/1 pauses")
    c.ok(t.alpha(0.5) == 0.0, "paused: alpha 0")
    t.set_scale(1, 2)
    _ = t.advance(1)  # acc = 1
    c.ok(t.alpha(0.0) == 0.5 and t.alpha(1.0) == 1.0, "1/2: alpha = (acc + real_alpha * num) / den")
    var raised = False
    try:
        t.set_scale(9, 1)
    except:
        raised = True
    c.ok(raised, "scale above 8 refused")
    var u = TimeControl()
    u.slow_motion(1, 2, 4)
    var s = List[Int]()
    for _ in range(6):
        s.append(u.advance(1))
    c.ok(s == [0, 1, 0, 1, 1, 1], "slow motion 1/2 for 4 real ticks, then 1/1")


def test_shake_seeded(mut c: Check):
    var a = CameraShake(seed=7)
    var b = CameraShake(seed=7)
    var d = CameraShake(seed=8)
    a.add(0.8)
    b.add(0.8)
    d.add(0.8)
    var same = True
    var differs = False
    for i in range(60):
        if i == 30:
            a.add(0.5)
            b.add(0.5)
            d.add(0.5)
        a.step(1.0 / 60.0)
        b.step(1.0 / 60.0)
        d.step(1.0 / 60.0)
        if a.offset_x(1.0).to_bits() != b.offset_x(1.0).to_bits() or a.offset_y(1.0).to_bits() != b.offset_y(1.0).to_bits():
            same = False
        if a.roll(1.0, 5.0).to_bits() != b.roll(1.0, 5.0).to_bits():
            same = False
        if a.offset_x(1.0) != d.offset_x(1.0):
            differs = True
    c.ok(same, "same seed, same calls: same offsets and roll bit for bit")
    c.ok(differs, "another seed: other offsets")
    c.ok(a.roll(0.0, 5.0) == 0.0, "scale 0: no roll")


def test_rumble(mut c: Check) raises:
    var r = Rumbler()
    var hit = r.add("hit", [20, 255, 40, 80], delay=0, cooldown=5)
    var land = r.add("land", [60, 120], delay=3)
    c.ok(r.find("land") == land and r.find("none") is None, "find by name")
    c.ok(r.trigger(hit), "hit accepted")
    var got = r.take()
    c.ok(len(got) == 1 and got[0] == [20, 255, 40, 80], "no delay: due at once")
    c.ok(len(r.take()) == 0, "take hands a pattern out once")
    r.tick()
    c.ok(not r.trigger(hit) and r.dropped == 1, "inside the cooldown: dropped and counted")
    for _ in range(4):
        r.tick()
    c.ok(r.trigger(hit), "after the cooldown: accepted")
    _ = r.take()
    _ = r.trigger(land, extra_delay=6)  # starts when a 6-tick hitstop ends
    var due_at = -1
    for i in range(12):
        r.tick()
        if len(r.due) > 0 and due_at < 0:
            due_at = i + 1
    c.ok(due_at == 9, "delay 3 + extra 6: due on the 9th tick")
    _ = r.take()
    r.strength_pct = 50
    _ = r.trigger(land)
    for _ in range(3):
        r.tick()
    var half = r.take()
    c.ok(len(half) == 1 and half[0] == [60, 60], "strength 50 %: 120 -> 60, durations kept")
    r.strength_pct = 0
    for _ in range(10):
        r.tick()
    _ = r.trigger(hit)
    c.ok(len(r.take()) == 0, "strength 0: nothing")
    var bad = 0
    var cases = List[List[Int]]()
    cases.append([1, 2, 3])
    cases.append([6000, 10])
    cases.append([10, 256])
    cases.append(List[Int]())
    for i in range(len(cases)):
        try:
            _ = r.add("bad", cases[i].copy())
        except:
            bad += 1
    c.ok(bad == 4, "odd length, too long a step, strength > 255, empty: refused")


def main() raises:
    var c = Check()
    test_hitstop_keeps_hash(c)
    test_scale(c)
    test_shake_seeded(c)
    test_rumble(c)
    print("feel: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("feel: " + String(c.failed) + " checks failed")
