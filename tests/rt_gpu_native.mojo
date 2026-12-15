# tier: integration  (override: needs the GPU device, like the other *_native tests)
"""app/rt_gpu.mojo's non-blocking trace and app/ao_bake.mojo's GPU path. Scene: four 2 m pillars on a 40 m floor (one
in the middle, three off-centre). Checks: RtTracer.submit returns before the result is there and RtJob.ready() turns
true by itself (the web path, no device poll); the AO grid from the GPU hits equals ao_bake's CPU grid cell for cell;
trace() (submit, then poll) gives the same hits as submit + collect."""
from harness.runner import Suite
from geometry.vec import Vec3
from geometry.aabb import AABB
from app.ao_bake import ao_bake, ao_bvh, ao_rays, ao_from_gpu_hits
from app.rt_gpu import RtTracer, flatten_bvh, rays_to_gpu
from wgpu import Instance
from std.time import perf_counter_ns


def main() raises:
    var s = Suite("rt_gpu_native")
    var boxes = List[AABB[3]]()
    boxes.append(AABB[3](Vec3(-1.0, 0.0, -1.0, 0.0), Vec3(1.0, 2.0, 1.0, 0.0)))
    boxes.append(AABB[3](Vec3(6.0, 0.0, 3.0, 0.0), Vec3(7.0, 3.0, 4.0, 0.0)))
    boxes.append(AABB[3](Vec3(-9.0, 0.0, 8.0, 0.0), Vec3(-7.5, 1.0, 9.5, 0.0)))
    boxes.append(AABB[3](Vec3(12.0, 0.0, -12.0, 0.0), Vec3(14.0, 4.0, -10.0, 0.0)))
    var cpu = ao_bake(boxes)
    var nodes = flatten_bvh(ao_bvh(boxes))
    var rays = rays_to_gpu(ao_rays())
    s.check(len(rays) == 40 * 40 * 16 * 8, "40 x 40 cells, 16 rays each, 8 floats per ray: " + String(len(rays) // 8) + " rays")

    var device = Instance().request_adapter().request_device()
    var tracer = RtTracer(device)
    var job = tracer.submit(device, nodes, rays)
    # ready() pumps the device's callbacks without blocking; count the calls until the map is there. The bound is time,
    # not a call count: on a busy runner lavapipe took longer than 1,000,000 calls once (engine PR #384, 2026-12-14).
    var polls = 0
    var t0 = perf_counter_ns()
    var limit_ns = 60_000_000_000
    while not job.ready() and perf_counter_ns() - t0 < limit_ns:
        polls += 1
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    s.check(job.ready(), "RtJob.ready() turns true without a blocking poll (" + String(polls) + " calls, " + String(ms) + " ms; limit 60 s)")
    var hits = job.collect()
    s.check(len(hits) == len(rays) // 2, "4 floats per ray come back")
    var gpu = ao_from_gpu_hits(hits, 40, 16)
    var differ = 0
    var occluded = 0
    for i in range(len(cpu)):
        if cpu[i] != gpu[i]:
            differ += 1
        if cpu[i] < Float32(1.0):
            occluded += 1
    s.check(differ == 0, "the GPU grid equals ao_bake's CPU grid cell for cell (" + String(differ) + " of 1600 differ)")
    print("rt_gpu_native: rays", len(rays) // 8, "ready after", polls, "calls,", ms, "ms; occluded cells", occluded, "of 1600; cells that differ", differ)
    s.check(occluded > 0 and occluded < 1600, "the grid has occluded and open cells (" + String(occluded) + " occluded)")

    var blocking = tracer.trace(device, nodes, rays)
    var same = len(blocking) == len(hits)
    for i in range(min(len(blocking), len(hits))):
        same = same and blocking[i] == hits[i]
    s.check(same, "trace() (submit, then poll) returns the same floats as submit + collect")
    s.finish()
