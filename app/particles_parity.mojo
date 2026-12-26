"""Native / wasm64 parity probe for the particle simulation (#121): the state of every particle after a fixed run, and the
bytes the particle pass uploads for it (sorted, packed), as two `ParityStream`s (presentation output: compared bit for bit
or within scripts/parity_tol.py's tolerance). The run: three emitters (an additive burst, a rate
with LOD, a repeating burst against a small budget and a cap), 120 steps of 1/60 s, a camera that moves. Same functions
as game/particles.mojo; `main` prints for native, `particles_parity_run` is exported for wasm64."""
from game.particles import ParticleSystem
from game.particles_table import particles_default_table, particles_row
from ui.testing import STREAM_VALUES, ParityStream

comptime PARTICLES_VALUES = 2 * STREAM_VALUES + 2


def run() raises -> List[UInt64]:
    """[state stream (6), packed-record stream (6), live particles, drops: budget + cap + LOD] after the run."""
    var t = particles_default_table()
    var ps = ParticleSystem(900)
    _ = ps.add(particles_row(t, "spark"), 0.0, 1.0, 1.0, 7)
    var smoke = particles_row(t, "smoke")
    smoke.rate = 300.0
    _ = ps.add(smoke^, 2.0, 0.0, -1.0, 11)
    var dust = particles_row(t, "dust")
    dust.burst_count = 200
    dust.burst_every = 0.4
    dust.max_particles = 150
    _ = ps.add(dust^, -2.0, 0.0, 0.0, 13)
    for i in range(120):
        ps.step(1.0 / 60.0, Float64(i) * 0.5, 2.5, 7.0 + Float64(i) * 0.4)  # the camera walks away: the smoke's LOD kicks in
    var rec = List[Float32]()
    _ = ps.pack(119.0 * 0.5, 2.5, 7.0 + 119.0 * 0.4, 0.0, 0.0, -1.0, rec, 131072)
    var state = ParityStream()
    for e in range(len(ps.emitters)):
        ref em = ps.emitters[e]
        for i in range(len(em.px)):
            for v in [em.px[i], em.py[i], em.pz[i], em.vx[i], em.vy[i], em.vz[i], em.age[i]]:
                state.add64(v)
    var records = ParityStream()
    records.add_all(rec)
    var out = List[UInt64]()
    state.emit(out)
    records.emit(out)
    out.append(UInt64(ps.live_total))
    out.append(UInt64(ps.dropped_budget() + ps.dropped_cap() + ps.lod_skipped()))
    return out^


@export
def particles_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes PARTICLES_VALUES u64 (see `run`) to out_ptr. 0 = ok."""
    try:
        var r = run()
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(PARTICLES_VALUES):
            out.unsafe_offset(i)[] = r[i]
        return 0
    except e:
        print("particles_parity_run:", e)
        return -1


def main() raises:
    var r = run()
    var line = String("particles")
    for i in range(len(r)):
        line += " " + String(r[i])
    print(line)
