"""Ambient occlusion over a floor, for MeshPass.set_ao (ludens-engine#79): the grid set_ao takes, traced on the CPU with
ludens-core's BVH.raycast over the scene's static boxes.

Each cell of an n by n grid over the floor square (x0, z0) to (x0 + size, z0 + size) is a floor point `height` metres up.
From it, `rays` rays go up over the hemisphere: cosine-weighted, the elevation from the sample index and the azimuth from
the golden angle, the same fixed directions for every cell and every run. A ray that hits a box within `reach` metres
occludes; the cell's value is 1 minus `strength` times the occluded fraction (1 open, 1 - strength fully occluded).
Cells are row-major by z.

The same rays can be traced on the GPU: `ao_rays` gives them (cell by cell, `rays` per cell), app/rt_gpu.mojo's
`rays_to_gpu` and `RtTracer.submit` trace them without blocking (the web path: poll `RtJob.ready()` once a frame), and
`ao_from_hits` turns the hit flags into the same cells `ao_bake` returns. tests/rt_gpu_native.mojo checks that the two
grids are equal cell for cell.
"""
from std.math import cos, sin
from geometry.vec import Real, Vec3
from geometry.aabb import AABB
from geometry.ray import Ray
from spatial.bvh import BVH


def _check(n: Int, rays: Int, size: Float32, reach: Float64) raises:
    if n < 1 or rays < 1 or not (size > 0) or not (reach > 0):
        raise Error("ao_bake: n and rays must be at least 1, size and reach positive")


def ao_rays(
    n: Int = 40, x0: Float32 = -20.0, z0: Float32 = -20.0, size: Float32 = 40.0,
    rays: Int = 16, reach: Float64 = 4.0, height: Float64 = 0.05,
) raises -> List[Ray[3]]:
    """The n * n * rays rays ao_bake traces: cell by cell (row-major by z), `rays` per cell."""
    _check(n, rays, size, reach)
    var out = List[Ray[3]]()
    var cell = size / Float32(n)
    for iz in range(n):
        for ix in range(n):
            var x = x0 + (Float32(ix) + 0.5) * cell
            var z = z0 + (Float32(iz) + 0.5) * cell
            for k in range(rays):
                var u = (Float32(k) + 0.5) / Float32(rays)
                var r = (1.0 - u) ** Float32(0.5)
                var phi = Float32(k) * Float32(2.399963)
                var d = Vec3(Real(Float64(r * cos(phi))), Real(Float64(u ** Float32(0.5))), Real(Float64(r * sin(phi))), Real(0))
                var o = Vec3(Real(Float64(x)), Real(height), Real(Float64(z)), Real(0))
                out.append(Ray[3](o, d, Real(reach)))
    return out^


def ao_from_hits(hits: List[Bool], n: Int, rays: Int, strength: Float64 = 0.7) raises -> List[Float32]:
    """The cells from one hit flag per ray, in ao_rays order: 1 minus strength times the occluded fraction."""
    if n < 1 or rays < 1 or len(hits) != n * n * rays:
        raise Error("ao_from_hits: need n * n * rays flags")
    var cells = List[Float32]()
    for c in range(n * n):
        var occluded = 0
        for k in range(rays):
            if hits[c * rays + k]:
                occluded += 1
        cells.append(1.0 - Float32(strength) * Float32(occluded) / Float32(rays))
    return cells^


def ao_from_gpu_hits(hits: List[Float32], n: Int, rays: Int, strength: Float64 = 0.7) raises -> List[Float32]:
    """ao_from_hits over RtJob.collect()'s output (4 floats per ray, the first is the hit flag)."""
    var flags = List[Bool]()
    for r in range(len(hits) // 4):
        flags.append(hits[4 * r] > 0.5)
    return ao_from_hits(flags, n, rays, strength)


def ao_bake(
    boxes: List[AABB[3]], n: Int = 40, x0: Float32 = -20.0, z0: Float32 = -20.0, size: Float32 = 40.0,
    rays: Int = 16, reach: Float64 = 4.0, strength: Float64 = 0.7, height: Float64 = 0.05,
) raises -> List[Float32]:
    """The n by n cells over the floor square, row-major by z."""
    _check(n, rays, size, reach)
    var cells = List[Float32]()
    if len(boxes) == 0:
        for _ in range(n * n):
            cells.append(1.0)
        return cells^
    var bvh = ao_bvh(boxes)
    var all = ao_rays(n, x0, z0, size, rays, reach, height)
    var hits = List[Bool]()
    for r in all:
        hits.append(bvh.raycast(r).hit)
    return ao_from_hits(hits, n, rays, strength)


def ao_bvh(boxes: List[AABB[3]]) raises -> BVH[3]:
    """The BVH ao_bake traces against (SAH build, proxy = box index); flatten it with rt_gpu.flatten_bvh for the GPU."""
    var proxies = List[Int]()
    for i in range(len(boxes)):
        proxies.append(i)
    var bvh = BVH[3]()
    bvh.build_boxes(boxes, proxies, sah=True)
    return bvh^
