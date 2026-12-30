# tier: integration
"""Skipping a staged scene in a physics world (ludens-engine #165): app/staging_parity.mojo's yard, 20 stacked crates, a
chain on ball joints, a gate, an arm and a ram on core's SequencePlayer, events that kick, add and remove bodies.

- The scene does something: the ram and the arm move crates, the gate stops at its track's end.
- A skip before every tick from 0 to the end, with budgets of 1, 7 and 100000 ticks per call, gives the played-through
  world hash on the scene's last tick and 60 ticks later, the stage hash, the flag and the tick count.
- Skipping the running cues gives the same hashes, and stops when they have ended.
- Fast-forwarded ticks play no sound; sequence events still arrive, since they change the world.
- The jump to end states (`skip`), a tick without the scene, a zero budget, a scene_tick that does not tick the run
  and a body track out of range are refused.
`pixi run -e wasm test-staging`."""
from app.staging_parity import SCENE, Yard, YardResult, run_yard
from embed.world import unpack_body
from game.staging import PropBinding, SceneRun, SceneWorld, Stage, parse_scenes
from gameplay.flow import Flags
from gameplay.sequence_player import BodyBinding
from geometry.vec import Real, Vec3
from procedural.sequence import Sequence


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


struct Idle(SceneWorld):
    """A world whose tick forgets the run."""

    def __init__(out self):
        pass

    def scene_tick(mut self, mut run: SceneRun, mut stage: Stage, mut flags: Flags) raises:
        pass


def _same(a: YardResult, b: YardResult) -> Bool:
    return a.at_end == b.at_end and a.later == b.later and a.stage == b.stage and a.ticks == b.ticks and a.flag == b.flag and a.seq_events == b.seq_events


def main() raises:
    var c = Check()
    var full = run_yard(-1, 1)
    print("yard: played through in", full.ticks, "ticks, world hash", full.at_end, ", 60 ticks later", full.later, ", stage", full.stage)
    c.ok(_same(full, run_yard(-1, 1)), "two plays: same hashes")
    c.ok(full.sounds == 3 and full.seq_events == 3 and full.flag == 1 and full.calls == full.ticks, "3 sounds, 3 sequence events, the flag, one tick per call")

    # what the scene does to the world
    var y = Yard()
    var st = y.stage()
    var flags = Flags()
    var run = SceneRun(parse_scenes(SCENE)[0].copy(), st)
    var start = List[Vec3]()
    for h in y.crates:
        start.append(y.world.scene.pose(unpack_body(h)).pos)
    var ram_v = Real(0)
    while run.play(y, st, flags, 1) > 0:
        ram_v = max(ram_v, y.world.scene.bset.bodies[unpack_body(y.ram).index()].vel[0])
    var gate_y = y.world.scene.pose(unpack_body(y.gate)).pos[1]
    var moved = 0
    for i in range(len(start)):
        if i == 16:
            continue  # removed by the arm's event
        var d = y.world.scene.pose(unpack_body(y.crates[i])).pos - start[i]
        if d[0] * d[0] + d[1] * d[1] + d[2] * d[2] > 0.01:
            moved += 1
    for _ in range(60):
        y.world.physics_tick()
    var gate_later = y.world.scene.pose(unpack_body(y.gate)).pos[1]
    c.ok(moved >= 4 and ram_v > 7, String(moved) + " of 19 crates moved more than 0.1 m, the ram reached " + String(ram_v) + " m/s")
    c.ok(abs(gate_y - 5) < 1e-3 and gate_later == gate_y, "the gate stops at its track's end: y " + String(gate_y) + ", 60 ticks later " + String(gate_later))

    # skip at every tick
    var bad = 0
    var first = String()
    var runs = 0
    for k in range(0, full.ticks + 1):
        var budgets: List[Int] = [100000]
        if k % 10 == 0:
            budgets = [1, 7, 100000]
        for b in budgets:
            var r = run_yard(k, b)
            runs += 1
            var calls = k + (full.ticks - k + b - 1) // b
            if not _same(r, full) or r.calls != calls:
                bad += 1
                if first == "":
                    first = "tick " + String(k) + " budget " + String(b)
    c.ok(bad == 0, String(runs) + " skips, at every tick 0 .. " + String(full.ticks) + ": the played-through hashes, in the budget's number of calls (" + String(bad) + " differ, first: " + first + ")")
    var now = run_yard(0, 100000)
    c.ok(now.sounds == 0 and now.seq_events == 3 and now.calls == 1, "skipped at the start: 0 sounds, the 3 sequence events, 1 call")

    bad = 0
    var fewest = full.calls
    for k in range(0, full.ticks + 1, 5):
        var r = run_yard(k, 100000, line=True)
        fewest = min(fewest, r.calls)
        if not _same(r, full):
            bad += 1
    c.ok(bad == 0 and fewest == 5 + 1 + 43 + 30 + 1, "skipping the running cues every 5 ticks: same hashes; at tick 5 one call ends the gate and the arm and the rest plays on (ram 43 ticks, lamp 30, last cue 1), " + String(fewest) + " calls")

    # refused
    var y2 = Yard()
    var st2 = y2.stage()
    var f2 = Flags()
    var r2 = SceneRun(parse_scenes(SCENE)[0].copy(), st2)
    var refused = 0
    try:
        r2.skip(st2, f2)
    except:
        refused += 1
    try:
        r2.skip_running(st2, f2)
    except:
        refused += 1
    try:
        r2.tick(st2, f2)
    except:
        refused += 1
    try:
        _ = r2.play(y2, st2, f2, 0)
    except:
        refused += 1
    var idle = Idle()
    try:
        _ = r2.play(idle, st2, f2, 1)
    except:
        refused += 1
    try:
        st2.add_sequence("bad", Sequence(Real(1)), List[PropBinding](), [BodyBinding(unpack_body(y2.gate), 0, -1, False)])
    except:
        refused += 1
    c.ok(refused == 6 and r2.tick_no == 0, "skip, skip_running, tick without the scene, a zero budget, an idle world and a missing track are refused: " + String(refused) + " of 6")
    print("staging_physics:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("staging_physics: " + String(c.failed) + " checks failed")
