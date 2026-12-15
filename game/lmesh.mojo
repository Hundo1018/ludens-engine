"""`.lmesh`, the imported mesh a game loads at run time (ludens-engine #12): the draw mesh and its baked collision mesh.

`ludens import` writes one per glTF asset (`editor/importers.mojo`, `GlbImporter` / `GltfImporter`), `ludens pack` puts
the ones a scene names into `assets/` with `assets/index.txt`, and the shells hand each to the module with
`app_load_mesh` (`app/main.mojo`): the shell registers the draw mesh with its renderers and calls `GameMode.on_mesh`
with the asset's name, the `mesh_id` a `DrawItem` draws it with, and this struct, whose collision arrays the game gives
its physics world.

Layout, little-endian: `LMSH`, u32 version = 1, u32 draw vertex count, u32 draw triangle count, u32 has-normals (0 or
1), u32 collision vertex count, u32 collision triangle count, u32[6] bake report (welded, degenerate removed, duplicate
removed, flipped, open edges, non-manifold edges); then f32 positions (3 per vertex), f32 normals (3 per vertex, when
present), u32 indices (3 per triangle), f32 collision positions, u32 collision indices, u8 active-edge flags (one per
collision triangle, bit k = edge k).

`read_lmesh` checks everything a file can get wrong before it keeps anything: the magic, the version, the byte length
against the header's counts (computed without overflow, so a header claiming 2^32 vertices is a size error, not an
allocation), an index outside its vertex range, a non-finite position, a has-normals flag other than 0 or 1, and an
empty draw mesh. `draw_arrays` gives the renderer's arrays: the file's normals, or area-weighted vertex normals when it
has none, and a zero uv (an `.lmesh` has none; `MAT_TRIPLANAR` textures it)."""
from std.math import sqrt
from std.memory import bitcast

comptime LMESH_VERSION = 1
comptime LMESH_HEADER = 52
comptime LMESH_MAX_BYTES = 1 << 40  # larger than any wasm64 memory a browser gives; a header past it is refused


def _u32(b: Span[UInt8, _], off: Int) -> Int:
    return Int(b[off]) | (Int(b[off + 1]) << 8) | (Int(b[off + 2]) << 16) | (Int(b[off + 3]) << 24)


def _f32(b: Span[UInt8, _], off: Int) -> Float32:
    return bitcast[DType.float32](UInt32(_u32(b, off)))


struct LMesh(Copyable, Movable):
    """An `.lmesh` as read: the draw mesh (positions, optional normals, triangle indices), the collision mesh and its
    active-edge flags, and the bake report."""

    var pos: List[Float32]
    var nrm: List[Float32]
    var idx: List[Int]
    var col_pos: List[Float32]
    var col_idx: List[Int]
    var active: List[UInt8]
    var report: List[Int]  # welded, degenerate, duplicate, flipped, open edges, non-manifold edges

    def __init__(out self):
        self.pos = List[Float32]()
        self.nrm = List[Float32]()
        self.idx = List[Int]()
        self.col_pos = List[Float32]()
        self.col_idx = List[Int]()
        self.active = List[UInt8]()
        self.report = List[Int]()

    def vertices(self) -> Int:
        return len(self.pos) // 3

    def triangles(self) -> Int:
        return len(self.idx) // 3

    def draw_arrays(self) -> Tuple[List[Float32], List[Float32], List[Float32], List[UInt32]]:
        """Positions, normals, uv and indices for `MeshRegistry.add_static`. Without normals in the file: per vertex the
        sum of its triangles' unnormalized face normals (area-weighted), normalized; a vertex whose triangles cancel or are
        all degenerate gets +Y."""
        var nv = self.vertices()
        var nrm = self.nrm.copy()
        if len(nrm) != 3 * nv:
            nrm = List[Float32](length=3 * nv, fill=0.0)
            for t in range(self.triangles()):
                var a = self.idx[3 * t]
                var b = self.idx[3 * t + 1]
                var c = self.idx[3 * t + 2]
                var ux = self.pos[3 * b] - self.pos[3 * a]
                var uy = self.pos[3 * b + 1] - self.pos[3 * a + 1]
                var uz = self.pos[3 * b + 2] - self.pos[3 * a + 2]
                var vx = self.pos[3 * c] - self.pos[3 * a]
                var vy = self.pos[3 * c + 1] - self.pos[3 * a + 1]
                var vz = self.pos[3 * c + 2] - self.pos[3 * a + 2]
                var nx = uy * vz - uz * vy
                var ny = uz * vx - ux * vz
                var nz = ux * vy - uy * vx
                for v in [a, b, c]:
                    nrm[3 * v] += nx
                    nrm[3 * v + 1] += ny
                    nrm[3 * v + 2] += nz
            for v in range(nv):
                var l = sqrt(nrm[3 * v] * nrm[3 * v] + nrm[3 * v + 1] * nrm[3 * v + 1] + nrm[3 * v + 2] * nrm[3 * v + 2])
                if l > Float32(1e-30):
                    nrm[3 * v] /= l
                    nrm[3 * v + 1] /= l
                    nrm[3 * v + 2] /= l
                else:
                    nrm[3 * v] = 0.0
                    nrm[3 * v + 1] = 1.0
                    nrm[3 * v + 2] = 0.0
        var idx = List[UInt32](capacity=len(self.idx))
        for i in self.idx:
            idx.append(UInt32(i))
        return (self.pos.copy(), nrm^, List[Float32](length=2 * nv, fill=0.0), idx^)

    def content_hash(self) -> UInt64:
        """FNV-1a 64 over the draw and collision arrays' bits, in file order: two loads of the same file agree on every
        target (the bytes are copied, not computed)."""
        var h = UInt64(0xCBF29CE484222325)
        for v in self.pos:
            h = _fnv32(h, UInt32(_f32_u(v)))
        for v in self.nrm:
            h = _fnv32(h, UInt32(_f32_u(v)))
        for i in self.idx:
            h = _fnv32(h, UInt32(i))
        for v in self.col_pos:
            h = _fnv32(h, UInt32(_f32_u(v)))
        for i in self.col_idx:
            h = _fnv32(h, UInt32(i))
        for a in self.active:
            h = (h ^ UInt64(a)) * 0x100000001B3
        return h


def _f32_u(v: Float32) -> UInt32:
    return bitcast[DType.uint32](v)


def _fnv32(h0: UInt64, w: UInt32) -> UInt64:
    var h = h0
    for k in range(4):
        h = (h ^ UInt64((w >> UInt32(8 * k)) & 0xFF)) * 0x100000001B3
    return h


def read_lmesh(b: List[UInt8]) raises -> LMesh:
    """Read an `.lmesh`; raises with what is wrong (see the module docstring) and keeps nothing on an error."""
    var s = Span(b)
    if len(b) < LMESH_HEADER or b[0] != 76 or b[1] != 77 or b[2] != 83 or b[3] != 72:
        raise Error("not an .lmesh (" + String(len(b)) + " bytes)")
    if _u32(s, 4) != LMESH_VERSION:
        raise Error(".lmesh version " + String(_u32(s, 4)) + ", this reader knows " + String(LMESH_VERSION))
    var nv = _u32(s, 8)
    var nt = _u32(s, 12)
    var hn = _u32(s, 16)
    var cv = _u32(s, 20)
    var ctn = _u32(s, 24)
    if hn > 1:
        raise Error(".lmesh has-normals is " + String(hn) + ", not 0 or 1")
    # every count is < 2^32, so each term is < 2^37 and the sum cannot overflow an Int
    var need = LMESH_HEADER + 12 * nv * (1 + hn) + 12 * nt + 12 * cv + 13 * ctn
    if len(b) != need:
        raise Error(".lmesh is " + String(len(b)) + " bytes, its header says " + String(need))
    if nv == 0 or nt == 0:
        raise Error(".lmesh has an empty draw mesh (" + String(nv) + " vertices, " + String(nt) + " triangles)")
    var m = LMesh()
    for k in range(6):
        m.report.append(_u32(s, 28 + 4 * k))
    var o = LMESH_HEADER
    m.pos = List[Float32](capacity=3 * nv)
    for _ in range(3 * nv):
        var v = _f32(s, o)
        if v != v or v - v != v - v:  # NaN, or an infinity (inf - inf is NaN)
            raise Error(".lmesh has a non-finite position at byte " + String(o))
        m.pos.append(v)
        o += 4
    if hn == 1:
        m.nrm = List[Float32](capacity=3 * nv)
        for _ in range(3 * nv):
            m.nrm.append(_f32(s, o))
            o += 4
    m.idx = List[Int](capacity=3 * nt)
    for _ in range(3 * nt):
        var i = _u32(s, o)
        if i >= nv:
            raise Error(".lmesh index " + String(i) + " at byte " + String(o) + " is outside its " + String(nv) + " vertices")
        m.idx.append(i)
        o += 4
    m.col_pos = List[Float32](capacity=3 * cv)
    for _ in range(3 * cv):
        m.col_pos.append(_f32(s, o))
        o += 4
    m.col_idx = List[Int](capacity=3 * ctn)
    for _ in range(3 * ctn):
        var i = _u32(s, o)
        if i >= cv:
            raise Error(".lmesh collision index " + String(i) + " at byte " + String(o) + " is outside its " + String(cv) + " vertices")
        m.col_idx.append(i)
        o += 4
    m.active = List[UInt8](capacity=ctn)
    for _ in range(ctn):
        m.active.append(b[o])
        o += 1
    return m^
