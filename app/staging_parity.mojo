"""A staged scene in a physics world (ludens-engine #165): played through, and skipped, native against wasm64.

`Yard` is an `EmbedWorld` with stacks of crates, a chain hanging from a gate, a turning arm and a ram; the scene `yard`
opens the gate (kinematic, stops at the top), turns the arm through a stack, drives the ram and lets it go at speed, and
its sequence events kick a crate, add a crate, remove one and set a flag. `run_yard` plays it with a skip at a given tick
and hashes the world, the stage and the flags. tests/staging_physics.mojo skips it at every tick; `staging_parity_run` is the wasm64 export that
scripts/staging_same.py compares with native."""
from embed.world import EmbedWorld, unpack_body
from game.staging import PropBinding, SceneRun, SceneWorld, Stage, parse_scenes
from gameplay.flow import Flags
from gameplay.sequence_player import BodyBinding
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.sequence import Sequence

comptime SCENE = """
#@ scene yard
#@ shot yard_wide
#@ anim guard wave 50
#@ sound creak
#@ sequence gate_open
#@ sequence arm_turn
#@ wait
#@ shot ram_close
#@ sound rumble
#@ sequence ram_go
#@ anim guard duck 20
#@ wait
#@ sequence lamp
#@ sound cheer
#@ wait
#@ set yard_done 1
#@ end
"""
comptime EV_KICK = 1
comptime EV_ADD = 2
comptime EV_REMOVE = 3
comptime AFTER = 60  # ticks after the scene, hashed too


struct Yard(SceneWorld):
    var world: EmbedWorld
    var crates: List[Int64]
    var gate: Int64
    var arm: Int64
    var ram: Int64
    var sounds: Int
    var seq_events: Int

    def __init__(out self) raises:
        self.world = EmbedWorld(1.0 / 60.0, Vec3(0, -9.81, 0, 0))
        self.crates = List[Int64]()
        self.sounds = 0
        self.seq_events = 0
        _ = self.world.add_box(Vec3(0, -0.5, 0, 0), Vec3(30, 0.5, 30, 0), 0, True)
        for s in range(5):
            for k in range(4):
                var x = Real(4 + 1.3 * Float64(s))
                self.crates.append(self.world.add_box(Vec3(x, 0.4 + 0.8 * Real(k), 0, 0), Vec3(0.4, 0.4, 0.4, 0), 2, False))
        self.gate = self.world.add_box(Vec3(-6, 2, 0, 0), Vec3(0.2, 2, 2, 0), 40, False)
        var prev = self.gate
        for k in range(4):  # a chain from the gate's side
            var link = self.world.add_box(Vec3(-5.5 + 0.5 * Real(k), 3.5, 0, 0), Vec3(0.2, 0.08, 0.08, 0), 1, False)
            _ = self.world.add_ball_joint(prev, link, Vec3(0.25, 1.5, 0, 0) if k == 0 else Vec3(0.25, 0, 0, 0), Vec3(-0.25, 0, 0, 0))
            prev = link
        self.arm = self.world.add_box(Vec3(9.2, 0.5, 3, 0), Vec3(2, 0.3, 0.15, 0), 15, False)
        self.ram = self.world.add_sphere(Vec3(-3, 0.6, 0, 0), 0.6, 60, False)

    def stage(self) raises -> Stage:
        var st = Stage()
        var lamp = st.add_prop("lamp", Vec3(0, 5, 0, 0), Quat(0, 0, 0, 1))
        var gate = Sequence(Real(1.0))
        var gp = gate.add_vec3_track()
        gate.key_vec3(gp, 0, Vec3(-6, 2, 0, 0))
        gate.key_vec3(gp, 1.0, Vec3(-6, 5, 0, 0))
        gate.events.add(0.4, EV_KICK)
        st.add_sequence("gate_open", gate^, List[PropBinding](), [BodyBinding(unpack_body(self.gate), gp, -1, False)])
        var arm = Sequence(Real(0.81))  # not a whole number of ticks
        var ap = arm.add_vec3_track()
        arm.key_vec3(ap, 0, Vec3(9.2, 0.5, 3, 0))
        arm.key_vec3(ap, 0.81, Vec3(9.2, 0.5, 0.5, 0))
        var ar = arm.add_quat_track()
        arm.key_quat(ar, 0, Quat(0, 0, 0, 1))
        arm.key_quat(ar, 0.81, Quat(0, 0.70710678, 0, 0.70710678))
        arm.events.add(0.5, EV_REMOVE)
        st.add_sequence("arm_turn", arm^, List[PropBinding](), [BodyBinding(unpack_body(self.arm), ap, ar, True)])
        var ram = Sequence(Real(0.7))
        var rp = ram.add_vec3_track()
        ram.key_vec3(rp, 0, Vec3(-3, 0.6, 0, 0))
        ram.key_vec3(rp, 0.7, Vec3(2.5, 0.9, 0, 0))
        ram.events.add(0.3, EV_ADD)
        st.add_sequence("ram_go", ram^, [PropBinding(lamp, rp, -1)], [BodyBinding(unpack_body(self.ram), rp, -1, True)])
        var lamp_seq = Sequence(Real(0.5))
        var lp = lamp_seq.add_vec3_track()
        lamp_seq.key_vec3(lp, 0, Vec3(2.5, 0.9, 0, 0))
        lamp_seq.key_vec3(lp, 0.5, Vec3(0, 6, 0, 0))
        st.add_sequence("lamp", lamp_seq^, [PropBinding(lamp, lp, -1)])
        return st^

    def scene_tick(mut self, mut run: SceneRun, mut stage: Stage, mut flags: Flags) raises:
        run.tick(stage, flags, self.world.scene)
        for e in run.take_events():
            if e.kind == .sound:
                self.sounds += 1
                continue
            self.seq_events += 1
            if e.event == EV_KICK:
                self.world.apply_impulse(self.crates[3], Vec3(3, 6, 1, 0))
            elif e.event == EV_ADD:
                self.crates.append(self.world.add_box(Vec3(6, 6, 0.1, 0), Vec3(0.3, 0.3, 0.3, 0), 3, False))
            elif e.event == EV_REMOVE:
                self.world.remove(self.crates[16])
        self.world.physics_tick()


@fieldwise_init
struct YardResult(Copyable, ImplicitlyCopyable, Movable):
    var at_end: UInt64  # world hash on the scene's last tick
    var later: UInt64  # world hash AFTER ticks later
    var stage: UInt64
    var ticks: Int
    var calls: Int  # `play` calls (game ticks) the scene took
    var sounds: Int
    var seq_events: Int
    var flag: Int


def run_yard(skip_at: Int, budget: Int, line: Bool = False) raises -> YardResult:
    """Play the scene; before game tick `skip_at` (-1: never) fast-forward the scene, or the cues then running (`line`)."""
    var y = Yard()
    var st = y.stage()
    var flags = Flags()
    var run = SceneRun(parse_scenes(SCENE)[0].copy(), st)
    var calls = 0
    while True:
        if calls == skip_at:
            run.fast_forward(line)
        if run.play(y, st, flags, budget) == 0:
            break
        calls += 1
    var at_end = y.world.hash()
    var ticks = run.tick_no
    for _ in range(AFTER):
        y.world.physics_tick()
    var f = flags.find("yard_done")
    return YardResult(at_end, y.world.hash(), st.hash(), ticks, calls, y.sounds, y.seq_events, flags.get(f.value()) if f else -1)


def fill(res: Pointer[UInt64, MutAnyOrigin]) raises:
    var full = run_yard(-1, 1)
    var skipped = run_yard(20, 16)
    res.unsafe_offset(0)[] = full.at_end
    res.unsafe_offset(1)[] = skipped.at_end
    res.unsafe_offset(2)[] = full.later
    res.unsafe_offset(3)[] = skipped.later
    res.unsafe_offset(4)[] = full.stage
    res.unsafe_offset(5)[] = UInt64(full.ticks)


@export
def staging_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes 6 u64: world hash at the scene's end (played, skipped), 60 ticks later (played, skipped), stage hash, ticks."""
    try:
        fill(Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(out_ptr)))
        return 0
    except e:
        print("staging_parity_run:", e)
        return -1


def main() raises:
    var buf = List[UInt64](length=6, fill=0)
    fill(Pointer[UInt64, MutAnyOrigin](unsafe_from_address=Int(buf.unsafe_ptr())))
    print("staging", buf[0], buf[1], buf[2], buf[3], buf[4], buf[5])
