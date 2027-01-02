"""Native / wasm64 parity probe for the CPU side of rendering tier 2 (#140): the stitched vertices of every terrain chunk
at levels picked by distance and at forced mixed levels, the clipped triangles of decals on that terrain and on a few
loose triangles, and the trail records packed from a fixed run: the vertices' integer grid coordinates as an exact hash,
the float parts as three `ParityStream`s (presentation output: bit for bit or within scripts/parity_tol.py's tolerance), and
the line segments of a falling pile drawn by `draw_world` (#314): their number exactly, their ends as a stream. The
heights are a polynomial of the corner indices, so only this repository's code is compared. `main` prints for native,
`tier2_parity_run` is exported for wasm64 (scripts/tier2_same.py)."""
from diag.bytes import FNV_OFFSET, fold
from game.terrain import TerrainField
from game.decals import Decal, DecalMesh
from game.debug_draw import draw_world
from game.lines import DebugWhat, LineList
from game.sprites import Blend
from game.trails import TrailSystem, TrailStyle
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from ui.testing import STREAM_VALUES, ParityStream

comptime TIER2_VALUES = 2 + 4 * STREAM_VALUES


def _fnv(h: UInt64, bits: UInt64) -> UInt64:
    return fold(h, bits)


def field() raises -> TerrainField:
    var n = 129
    var h = List[Float32](capacity=n * n)
    for iz in range(n):
        for ix in range(n):
            var x = Float32(ix) / 128.0
            var z = Float32(iz) / 128.0
            h.append(Float32(6.0) * x * (1.0 - x) * z + Float32(2.0) * (z - x) * (z - x) - Float32(1.5) * x * z * z)
    return TerrainField(h^, n, n, 0.5, -10.0, 4.0, 16, 6.0)


def run() raises -> List[UInt64]:
    """[terrain grid hash, terrain height stream (6), decal stream (6), trail stream (6), line count, line stream (6)]."""
    var f = field()
    var h = FNV_OFFSET
    var heights = ParityStream()
    var by_distance = f.levels(-2.0, 9.0, 12.0)
    var mixed = List[Int]()
    for i in range(f.ccx * f.ccz):
        mixed.append((i * 7 + i // 8) % 5)
    for levels in [by_distance.copy(), mixed^]:
        for cz in range(f.ccz):
            for cx in range(f.ccx):
                var r = f.record(levels, cx, cz)
                for vi in range(f.vertices_at(r.level)):
                    var v = f.chunk_vertex(r, vi)
                    h = _fnv(h, UInt64(v[0]))
                    h = _fnv(h, UInt64(v[1]))
                    heights.add(v[2])
    var dv = List[Float32]()
    for k in range(6):
        var d = DecalMesh(Decal(
            -6.0 + Float64(k) * 4.3, 6.0, 9.0 + Float64(k) * 3.1, 0.1 * Float64(k), -1.0, 0.2, 0.0, 0.0, 1.0,
            1.0 + 0.3 * Float64(k), 0.8, 4.0, [0.2, 0.1, 0.05, 0.9],
        ))
        _ = d.project_terrain(f)
        d.project_triangle(-8.0, 1.0, 10.0, -2.0, 3.0, 14.0, 3.0, 0.5, 8.0)
        for i in range(len(d.verts)):
            dv.append(d.verts[i])
    var ts = TrailSystem()
    var a = ts.add(TrailStyle(1.5, 0.07, 64, [0.6, 0.2, 0.0], [1.0, 0.7, 0.2, 1.0], [1.0, 0.4, 0.1, 0.7], [0.8, 0.2, 0.1, 0.0], Blend.alpha))
    var b = ts.add(TrailStyle(4.0, 0.2, 40, [0.5], [0.1, 0.5, 0.9, 0.9], [0.1, 0.4, 0.8, 0.6], [0.1, 0.3, 0.6, 0.2], Blend.add, True))
    var c = ts.add(TrailStyle(0.9, 0.03, 128, [0.3, 0.1], [0.9, 0.9, 0.9, 0.8], [0.6, 0.6, 0.9, 0.5], [0.2, 0.2, 0.9, 0.0], Blend.alpha))
    var rec = List[Float32]()
    for i in range(240):
        var t = Float64(i) / 60.0
        var u = t - 2.0
        ts.trails[a].move_to(t, 3.0 * u, 2.0 - u * u, 1.0 + 0.3 * t)
        ts.trails[b].move_to(t, -5.0 + 2.5 * t, 0.1, 0.4 * t * t)
        ts.trails[c].move_to(t, 1.0 / (1.0 + t), t * 0.7, -t)
        ts.expire(t)
        if i % 30 == 29:
            _ = ts.pack(t, 0.5 * t, 3.0, 8.0 - t, 0.0, -0.3, -0.95, rec, 100000)
    var decals = ParityStream()
    decals.add_all(dv)
    var trails = ParityStream()
    trails.add_all(rec)
    var out = List[UInt64]()
    out.append(h)
    heights.emit(out)
    decals.emit(out)
    trails.emit(out)
    var l = _pile()
    out.append(UInt64(len(l.lines)))
    var ends = ParityStream()
    for e in l.lines:
        for k in range(3):
            ends.add(Float32(e.a[k]))
            ends.add(Float32(e.b[k]))
    ends.emit(out)
    return out^


def _pile() raises -> LineList:
    """Boxes, balls, capsules and hulls dropped on a height field, drawn every 20 ticks: shapes, contacts, joints."""
    var w = EmbedWorld(1.0 / 60.0, Vec3(0, -9.81, 0, 0))
    var h = List[Real]()
    for i in range(32 * 32):
        h.append(Real((i * 7) % 5) * 0.1)
    _ = w.add_heightfield(h, 32, 32, 1.0, -16.0, -16.0)
    var tetra: List[Vec3] = [Vec3(0.5, 0, 0, 0), Vec3(-0.5, 0, 0.4, 0), Vec3(-0.5, 0, -0.4, 0), Vec3(0, 0.7, 0, 0)]
    var last: Int64 = -1
    for i in range(24):
        var at = Vec3(Real(i % 5) * 0.7 - 1.4, 1.5 + Real(i) * 0.4, Real(i % 3) * 0.6, 0)
        var b: Int64
        if i % 4 == 0:
            b = w.add_box(at, Vec3(0.3, 0.2, 0.4, 0), 2.0, False)
        elif i % 4 == 1:
            b = w.add_sphere(at, 0.3, 1.0, False)
        elif i % 4 == 2:
            b = w.add_capsule(at, 0.2, 0.3, 1.0, False)
        else:
            b = w.add_hull(at, tetra, 1.0, False)
        if i % 6 == 5:
            _ = w.add_distance_joint(last, b, Vec3(0, 0, 0, 0), Vec3(0, 0, 0, 0), 0.8)
        last = b
    var what = DebugWhat()
    _ = what.command(["all"])
    var out = LineList(1 << 20)
    for t in range(121):
        if t % 20 == 0:
            draw_world(out, w, what)
        w.physics_tick()
    return out^


@export
def tier2_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes TIER2_VALUES u64 (see `run`) to out_ptr. 0 = ok."""
    try:
        var r = run()
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(TIER2_VALUES):
            out.unsafe_offset(i)[] = r[i]
        return 0
    except e:
        print("tier2_parity_run:", e)
        return -1


def main() raises:
    var r = run()
    var line = String("tier2")
    for i in range(len(r)):
        line += " " + String(r[i])
    print(line)
