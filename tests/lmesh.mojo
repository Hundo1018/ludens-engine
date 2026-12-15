"""game/lmesh.mojo (#12): the run-time `.lmesh` reader. Good files read back exactly; every malformed file raises with
what is wrong and keeps nothing; normals are computed for a file without them; the content hash follows the bytes.

    pixi run -e wasm test-lmesh"""
from std.math import sqrt
from std.memory import bitcast
from std.time import perf_counter_ns
from game.lmesh import LMesh, LMESH_VERSION, read_lmesh
from harness.runner import Suite


def put_u32(mut b: List[UInt8], v: Int):
    for k in range(4):
        b.append(UInt8((v >> (8 * k)) & 0xFF))


def put_f32(mut b: List[UInt8], v: Float32):
    put_u32(b, Int(bitcast[DType.uint32](v)))


def lmesh_bytes(pos: List[Float32], nrm: List[Float32], idx: List[Int], col_pos: List[Float32], col_idx: List[Int], version: Int = LMESH_VERSION, has_normals: Int = -1) -> List[UInt8]:
    var b = List[UInt8]()
    for c in [76, 77, 83, 72]:
        b.append(UInt8(c))
    put_u32(b, version)
    put_u32(b, len(pos) // 3)
    put_u32(b, len(idx) // 3)
    put_u32(b, (1 if len(nrm) > 0 else 0) if has_normals < 0 else has_normals)
    put_u32(b, len(col_pos) // 3)
    put_u32(b, len(col_idx) // 3)
    for k in range(6):
        put_u32(b, k + 1)
    for v in pos:
        put_f32(b, v)
    for v in nrm:
        put_f32(b, v)
    for i in idx:
        put_u32(b, i)
    for v in col_pos:
        put_f32(b, v)
    for i in col_idx:
        put_u32(b, i)
    for t in range(len(col_idx) // 3):
        b.append(UInt8(t % 8))
    return b^


def tetra() -> Tuple[List[Float32], List[Int]]:
    """A tetrahedron with outward, counter-clockwise faces."""
    var p: List[Float32] = [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
    var i: List[Int] = [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]
    return (p^, i^)


def refused(mut s: Suite, b: List[UInt8], want: String, label: String):
    try:
        _ = read_lmesh(b)
    except e:
        var msg = String(e)
        s.check(want in msg, label + ": " + msg)
        return
    s.check(False, label + ": read without an error")


def main() raises:
    var s = Suite("lmesh")
    var t = tetra()
    var nrm = List[Float32]()
    for _ in range(4):
        for c in [0.0, 1.0, 0.0]:
            nrm.append(Float32(c))
    var cp: List[Float32] = [0.0, 0.0, 0.0, 2.0, 0.0, 0.0, 0.0, 0.0, 2.0]
    var ci: List[Int] = [0, 2, 1]
    var good = lmesh_bytes(t[0], nrm, t[1], cp, ci)
    var m = read_lmesh(good)
    s.check(m.vertices() == 4 and m.triangles() == 4, "a tetrahedron reads back: 4 vertices, 4 triangles")
    s.check(m.pos == t[0] and m.idx == t[1] and m.nrm == nrm, "positions, indices and normals are the file's")
    s.check(m.col_pos == cp and m.col_idx == ci and len(m.active) == 1 and m.active[0] == 0, "collision mesh and active-edge flags")
    s.check(m.report == [1, 2, 3, 4, 5, 6], "bake report")
    var a = m.draw_arrays()
    s.check(a[1] == nrm and len(a[2]) == 8 and len(a[3]) == 12, "draw arrays keep the file's normals; a zero uv per vertex")
    s.check(read_lmesh(good).content_hash() == m.content_hash(), "two reads of one file hash the same")
    var flipped = good.copy()
    flipped[52] ^= 1  # lowest bit of the first position
    s.check(read_lmesh(flipped).content_hash() != m.content_hash(), "one flipped bit changes the content hash")

    # no normals in the file: area-weighted vertex normals, unit length, pointing away from the centroid
    var bare = read_lmesh(lmesh_bytes(t[0], List[Float32](), t[1], List[Float32](), List[Int]()))
    var n = bare.draw_arrays()[1].copy()
    var ok = len(n) == 12
    for v in range(4):
        var l = sqrt(n[3 * v] * n[3 * v] + n[3 * v + 1] * n[3 * v + 1] + n[3 * v + 2] * n[3 * v + 2])
        var out = (t[0][3 * v] - 0.25) * n[3 * v] + (t[0][3 * v + 1] - 0.25) * n[3 * v + 1] + (t[0][3 * v + 2] - 0.25) * n[3 * v + 2]
        ok = ok and abs(l - 1.0) < 1e-6 and out > 0.0
    s.check(ok, "computed normals: unit length, outward at all 4 vertices")
    s.check(bare.vertices() == 4 and len(bare.col_pos) == 0 and len(bare.active) == 0, "a mesh with no collision mesh reads")
    # a degenerate triangle and an unused vertex: +Y, not NaN
    var dp: List[Float32] = [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 2.0, 0.0, 0.0, 5.0, 5.0, 5.0]
    var di: List[Int] = [0, 1, 2]
    var dn = read_lmesh(lmesh_bytes(dp, List[Float32](), di, List[Float32](), List[Int]())).draw_arrays()[1].copy()
    s.check(dn[1] == 1.0 and dn[4] == 1.0 and dn[10] == 1.0 and dn[0] == 0.0, "a degenerate triangle and an unused vertex get +Y")

    # malformed files: each raises, saying what is wrong
    refused(s, List[UInt8](), "not an .lmesh", "empty file")
    var short = List[UInt8]()
    for i in range(51):
        short.append(good[i])
    refused(s, short, "not an .lmesh", "51 bytes, one short of a header")
    var magic = good.copy()
    magic[0] = 77
    refused(s, magic, "not an .lmesh", "wrong magic")
    refused(s, lmesh_bytes(t[0], nrm, t[1], cp, ci, version=2), "version 2", "version 2")
    refused(s, lmesh_bytes(t[0], List[Float32](), t[1], cp, ci, has_normals=2), "has-normals is 2", "has-normals flag 2")
    var cut = good.copy()
    _ = cut.pop()
    refused(s, cut, "its header says", "one byte cut off the end")
    var extra = good.copy()
    extra.append(0)
    refused(s, extra, "its header says", "one byte too many")
    var huge = good.copy()
    for k in range(4):
        huge[8 + k] = 0xFF  # 2^32 - 1 vertices: a size error, not an allocation of 48 GiB
    refused(s, huge, "its header says", "a header claiming 2^32 - 1 vertices")
    var hugec = good.copy()
    for k in range(4):
        hugec[24 + k] = 0xFF
    refused(s, hugec, "its header says", "a header claiming 2^32 - 1 collision triangles")
    var bad_idx = t[1].copy()
    bad_idx[5] = 4
    refused(s, lmesh_bytes(t[0], nrm, bad_idx, cp, ci), "outside its 4 vertices", "index 4 of 4 vertices")
    var bad_ci: List[Int] = [0, 3, 1]
    refused(s, lmesh_bytes(t[0], nrm, t[1], cp, bad_ci), "collision index 3", "collision index 3 of 3 vertices")
    var nan_p = t[0].copy()
    nan_p[7] = Float32(0.0) / Float32(0.0)
    refused(s, lmesh_bytes(nan_p, nrm, t[1], cp, ci), "non-finite position", "a NaN position")
    var inf_p = t[0].copy()
    inf_p[2] = Float32(1.0) / Float32(0.0)
    refused(s, lmesh_bytes(inf_p, nrm, t[1], cp, ci), "non-finite position", "an infinite position")
    refused(s, lmesh_bytes(t[0], nrm, List[Int](), cp, ci), "empty draw mesh", "no triangles")
    refused(s, lmesh_bytes(List[Float32](), List[Float32](), List[Int](), cp, ci), "empty draw mesh", "no vertices")

    # a large grid: 1001 x 1001 vertices, 2,000,000 triangles, without normals
    var gn = 1001
    var gp = List[Float32](capacity=3 * gn * gn)
    for z in range(gn):
        for x in range(gn):
            gp.append(Float32(x))
            gp.append(Float32((x * 7 + z * 13) % 5) * 0.1)
            gp.append(Float32(z))
    var gi = List[Int](capacity=6 * (gn - 1) * (gn - 1))
    for z in range(gn - 1):
        for x in range(gn - 1):
            var v = z * gn + x
            for c in [v, v + gn, v + 1, v + 1, v + gn, v + gn + 1]:
                gi.append(c)
    var gb = lmesh_bytes(gp, List[Float32](), gi, List[Float32](), List[Int]())
    var t0 = perf_counter_ns()
    var g = read_lmesh(gb)
    var t1 = perf_counter_ns()
    var ga = g.draw_arrays()
    var t2 = perf_counter_ns()
    s.check(g.triangles() == 2_000_000 and len(ga[1]) == 3 * gn * gn, "2,000,000-triangle grid: read and normals computed")
    var up = True
    for v in range(gn * gn):
        up = up and ga[1][3 * v + 1] > 0.0
    s.check(up, "every grid normal points up (+Y component > 0)")
    print("  grid:", len(gb), "bytes; read", (t1 - t0) // 1_000_000, "ms; draw arrays", (t2 - t1) // 1_000_000, "ms")
    s.finish()
