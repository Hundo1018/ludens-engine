"""B3 with the parallel solver: per-frame cost of n boxes on a floor with `cfg.parallel` and `cfg.parallel_collision`
on, run by a chosen dispatcher, on wasm64 and native from one source (ludens-wasm-rt #10).

Islands and contact chunks are handed to `cfg.dispatch`:
- wasm64 (`-D LUDENS_WASM_POOL`): mode 1 = `Dispatch.host(wasm_parallel_for)`, which calls ludens-wasm-rt's
  `rt_parallel_for` (the worker pool of a `--threads` build, a loop otherwise); mode 0 = `Dispatch.serial()`.
- native: mode 1 = `Dispatch.parallel()` with `workers` threads; mode 0 = `Dispatch.serial()`.
Every dispatcher must give the same pose hash (core's dispatch contract: items write disjoint state)."""
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from scheduler.dispatch import Dispatch, HostPool, Opaque, TaskFn
from std.ffi import external_call
from std.sys import get_defined_bool
from std.time import perf_counter_ns
from diag.bytes import FNV_OFFSET, fold

comptime WASM_POOL = get_defined_bool["LUDENS_WASM_POOL", False]()


def wasm_parallel_for(ctx: Optional[Opaque], n: Int64, task: TaskFn, data: Opaque) abi("C"):
    """core's DISPATCH_HOST signature over ludens-wasm-rt's rt_parallel_for."""
    comptime if WASM_POOL:
        external_call["rt_parallel_for", NoneType](n, task, data)
    else:
        for i in range(Int(n)):
            task(data, Int64(i))


def _build(n: Int, mode: Int, workers: Int) raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    w.cfg.parallel = True
    w.cfg.parallel_collision = True
    w.cfg.workers = workers
    if mode == 0:
        w.cfg.dispatch = Dispatch.serial()
    else:
        comptime if WASM_POOL:
            w.cfg.dispatch = Dispatch.host(HostPool(wasm_parallel_for, None))
        else:
            w.cfg.dispatch = Dispatch.parallel()
    _ = w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(400.0, 1.0, 400.0, 0.0), 0.0, True)
    var side = 1
    while side * side < n:
        side += 1
    var half = Real(side) * 0.6
    for i in range(n):
        var x = Real(i % side) * 1.2 - half
        var z = Real(i // side) * 1.2 - half
        _ = w.add_box(Vec3(x, 0.55, z, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    return w^


def _median(mut v: List[UInt64]) -> UInt64:
    for i in range(1, len(v)):
        var x = v[i]
        var j = i - 1
        while j >= 0 and v[j] > x:
            v[j + 1] = v[j]
            j -= 1
        v[j + 1] = x
    return v[len(v) // 2]


def run(n: Int, frames: Int, mode: Int, workers: Int) raises -> Tuple[UInt64, UInt64]:
    """(median physics ns per frame, fnv1a of the poses after the last frame); two warm-up frames not counted."""
    var w = _build(n, mode, workers)
    var handles = w.bodies()
    var physics = List[UInt64]()
    for f in range(frames + 2):
        var t0 = perf_counter_ns()
        for _ in range(w.ticks_due(1.0 / 60.0)):
            w.physics_tick()
        if f >= 2:
            physics.append(UInt64(perf_counter_ns() - t0))
    var h = FNV_OFFSET
    for i in range(len(handles)):
        var st = w.state(handles[i])
        for v in [Float32(st.pos[0]), Float32(st.pos[1]), Float32(st.pos[2]), Float32(st.rot.x), Float32(st.rot.y),
                  Float32(st.rot.z), Float32(st.rot.w)]:
            h = fold(h, UInt64(v.to_bits()))
    return (_median(physics), h)


@export
def bench_pool_run(n: Int32, frames: Int32, mode: Int32, out_ptr: UInt64) abi("C") -> Int32:
    """Writes [median physics ns, pose hash] to out_ptr (2 x u64). mode 0 serial, 1 the pool. 0 = ok."""
    try:
        var r = run(Int(n), Int(frames), Int(mode), 0)
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        out.unsafe_offset(0)[] = r[0]
        out.unsafe_offset(1)[] = r[1]
        return 0
    except e:
        print("bench_pool_run:", e)
        return -1


def main() raises:
    """Native: `bench_pool N FRAMES` prints one line per worker count 1, 2, 4 and the serial dispatcher."""
    for n in [1000, 10000]:
        var frames = 30 if n == 1000 else 10
        var s = run(n, frames, 0, 0)
        print("n", n, "mode serial workers 1 physics_ns", s[0], "hash", s[1])
        for workers in [1, 2, 4]:
            var p = run(n, frames, 1, workers)
            print("n", n, "mode parallel workers", workers, "physics_ns", p[0], "hash", p[1])
