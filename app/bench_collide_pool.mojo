"""ludens-core's parallel narrowphase (ROADMAP 17.54, `cfg.parallel_collision`) on wasm64 and native from one source
(ludens-wasm-rt #10): the scenes of core's `benchmarks/bench_collide_par.mojo`, with only the collision stage handed
to `cfg.dispatch` (the solver stays serial), so the time that changes with the worker count is the narrowphase and
contact preparation. Built with `-D LUDENS_TRACE` (the script does), each timed step also reads the solver's
`narrowphase` and `contact_prep` trace spans, the two stages `cfg.dispatch` fans out, so the stage itself is reported
next to the whole step.

Scenes, BVH broadphase, no sleeping, 30 settling steps then `steps` timed ones:
- 0 box piles: n boxes in columns of 1-4 on a floor (cheap box-box pairs);
- 1 terrain: n hulls / spheres / boxes on a 33 x 33 heightfield (each body against a few dozen triangles).

Dispatchers (`mode`): 0 = `Dispatch.serial()`; 1 = on wasm64 (`-D LUDENS_WASM_POOL`) `Dispatch.host` over
ludens-wasm-rt's `rt_parallel_for` (the worker pool of a `--threads` build, a loop otherwise), natively
`Dispatch.parallel()` capped at `workers` threads. Every dispatcher must give the same pose hash (core's dispatch
contract: the items write disjoint state)."""
from geometry.vec import Real, Vec3
from physics.rigid6 import Inertia3, QuatBody6
from physics.solver6 import ContactScene6
from physics.solver_config import SolverConfig
from scheduler.dispatch import Dispatch, HostPool, Opaque, TaskFn
from std.ffi import external_call
from std.sys import get_defined_bool
from std.time import perf_counter_ns
from diag.bytes import FNV_OFFSET, fold

comptime WASM_POOL = get_defined_bool["LUDENS_WASM_POOL", False]()
comptime DT: Real = 1.0 / 60.0
comptime G = Vec3(0, -9.8, 0, 0)


def wasm_parallel_for(ctx: Optional[Opaque], n: Int64, task: TaskFn, data: Opaque) abi("C"):
    """core's DISPATCH_HOST signature over ludens-wasm-rt's rt_parallel_for."""
    comptime if WASM_POOL:
        external_call["rt_parallel_for", NoneType](n, task, data)
    else:
        for i in range(Int(n)):
            task(data, Int64(i))


def _cube(h: Real) -> List[Real]:
    var v = List[Real]()
    for c in range(8):
        v.append(h if c & 1 else -h)
        v.append(h if c & 2 else -h)
        v.append(h if c & 4 else -h)
    return v^


def _build(mut sc: ContactScene6[QuatBody6], scene: Int, n: Int) raises:
    """core's bench_collide_par scenes, body for body."""
    if scene == 0:
        _ = sc.add(QuatBody6.at_rest(Vec3(0, -0.5, 0, 0), Inertia3.box(1, 80, 0.5, 80)), Vec3(80, 0.5, 80, 0), True)
        var side = 1
        while side * side * 5 < n * 2:
            side += 1
        var k = 0
        var col = 0
        while k < n:
            var h = 1 + (col * 7) % 4
            var x = Real(col % side) * 0.55 - Real(side) * 0.275
            var z = Real(col // side) * 0.55 - Real(side) * 0.275
            for l in range(h):
                if k >= n:
                    break
                _ = sc.add(
                    QuatBody6.at_rest(Vec3(x, 0.25 + 0.52 * Real(l), z, 0), Inertia3.box(1, 0.25, 0.25, 0.25)),
                    Vec3(0.25, 0.25, 0.25, 0),
                    False,
                )
                k += 1
            col += 1
    else:
        var hs = List[Real]()
        for z in range(33):
            for x in range(33):
                hs.append(Real((x * 3 + z * 5) % 7) * 0.08)
        _ = sc.add_heightfield(QuatBody6.at_rest(Vec3(0, 0, 0, 0), Inertia3.box(1, 1, 1, 1)), hs, 33, 33, 1.0, -16, -16)
        var side = 1
        while side * side < n:
            side += 1
        var step = Real(30) / Real(side)
        for k in range(n):
            var p = Vec3(Real(k % side) * step - 15, 1.0, Real(k // side) * step - 15, 0)
            if k % 3 == 0:
                _ = sc.add_hull(QuatBody6.at_rest(p, Inertia3.box(1, 0.2, 0.2, 0.2)), _cube(0.2), False)
            elif k % 3 == 1:
                _ = sc.add_sphere(QuatBody6.at_rest(p, Inertia3.sphere(1, 0.2)), 0.2, False)
            else:
                _ = sc.add(QuatBody6.at_rest(p, Inertia3.box(1, 0.2, 0.2, 0.2)), Vec3(0.2, 0.2, 0.2, 0), False)
    for i in range(len(sc.bset.bodies)):
        if sc.bset.is_dynamic(i):
            sc.set_can_sleep(sc.bset.id_of(i), False)


def _median(mut v: List[UInt64]) -> UInt64:
    for i in range(1, len(v)):
        var x = v[i]
        var j = i - 1
        while j >= 0 and v[j] > x:
            v[j + 1] = v[j]
            j -= 1
        v[j + 1] = x
    return v[len(v) // 2]


def _stage_ns(sc: ContactScene6[QuatBody6]) -> UInt64:
    """ns in the `narrowphase` and `contact_prep` spans since the last `trace.clear()` (0 without LUDENS_TRACE)."""
    var t = UInt64(0)
    for st in sc.trace.stats():
        if st.name == "narrowphase" or st.name == "contact_prep":
            t += UInt64(st.total_ns)
    return t


def run(scene: Int, n: Int, steps: Int, mode: Int, workers: Int) raises -> Tuple[UInt64, UInt64, Int, UInt64]:
    """(median ns per timed step, fnv1a of every body's pose after the last step, contacts in the cache, median ns
    per step in narrowphase + contact_prep)."""
    var sc = ContactScene6[QuatBody6]()
    _build(sc, scene, n)
    var cfg = SolverConfig()
    cfg.broadphase = True
    cfg.parallel = False
    cfg.parallel_collision = mode != 0
    cfg.workers = workers
    if mode == 0:
        cfg.dispatch = Dispatch.serial()
    else:
        comptime if WASM_POOL:
            cfg.dispatch = Dispatch.host(HostPool(wasm_parallel_for, None))
        else:
            cfg.dispatch = Dispatch.parallel()
    for _ in range(30):
        sc.step(DT, G, cfg)
    var t = List[UInt64]()
    var stage = List[UInt64]()
    for _ in range(steps):
        sc.trace.clear()
        var t0 = perf_counter_ns()
        sc.step(DT, G, cfg)
        t.append(UInt64(perf_counter_ns() - t0))
        stage.append(_stage_ns(sc))
    var h = FNV_OFFSET
    for i in range(len(sc.bset.bodies)):
        var b = sc.bset.bodies[i]
        for v in [Float32(b.pos[0]), Float32(b.pos[1]), Float32(b.pos[2]), Float32(b.q.x), Float32(b.q.y),
                  Float32(b.q.z), Float32(b.q.w)]:
            h = fold(h, UInt64(v.to_bits()))
    return (_median(t), h, len(sc.cache), _median(stage))


@export
def bench_collide_run(scene: Int32, n: Int32, steps: Int32, mode: Int32, out_ptr: UInt64) abi("C") -> Int32:
    """Writes [median ns per step, pose hash, contacts, median stage ns] to out_ptr (4 x u64). mode 0 serial, 1 the pool. 0 = ok."""
    try:
        var r = run(Int(scene), Int(n), Int(steps), Int(mode), 0)
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        out.unsafe_offset(0)[] = r[0]
        out.unsafe_offset(1)[] = r[1]
        out.unsafe_offset(2)[] = UInt64(r[2])
        out.unsafe_offset(3)[] = r[3]
        return 0
    except e:
        print("bench_collide_run:", e)
        return -1


def main() raises:
    """Native: one line per scene, size and worker count (0 = the serial dispatcher)."""
    var max_w = 8
    for scene in range(2):
        for n in [1024, 4096]:
            var s = run(scene, n, 30, 0, 0)
            print("scene", scene, "n", n, "workers 0 step_ns", s[0], "hash", s[1], "contacts", s[2], "stage_ns", s[3])
            var w = 1
            while w <= max_w:
                var p = run(scene, n, 30, 1, w)
                print("scene", scene, "n", n, "workers", w, "step_ns", p[0], "hash", p[1], "contacts", p[2], "stage_ns", p[3])
                w *= 2
