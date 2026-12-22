"""Simulation-cache importers (ludens-engine #12, ludens-core 17.63): point caches, OpenVDB volumes and Alembic archives
made by other tools, registered through `editor.ext.Importer` like the other built-in importers, plus a preview.

`PointCacheImporter` (`.ldpc`, ludens-core `physics.sim_cache.PointCacheWriter`): the header and checksum are checked by
`PointCacheReader`, then every frame's point count is checked against the bytes after it before anything is decoded (the
reader allocates `3 * count` integers for a keyframe and trusts the count), then every frame is decoded (the last frame of
each keyframe run, which decodes the whole run, and every raw frame). The artifact is the source, byte for byte.

`VdbImporter` (`.vdb`, OpenVDB file version 224 or 225): the grid descriptors are listed (name, type, instance parent,
stream offsets; `vdb_grids`), one float grid is picked and written out as a file of its own (the header and file
metadata as they were, one descriptor with its offsets moved, the grid's bytes unchanged), and that file is read by
ludens-core's `geometry.vdb_file.vdb_grid`, which is also how a game reads the artifact. A smoke cache holds several
grids (OpenVDB and Blender write `velocity`, a vector grid, before `density`), and `vdb_grid` reads only the first, so
the pick is what makes such a file usable. Settings:

    grid = density              # the grid to keep; default: the first `Tree_float_5_4_3` grid that is not an instance

A file with one grid gives an artifact equal to its source. Half-float grids, vector grids and instances are refused by
name (`vdb_grid` reads full floats only).

`AbcImporter` (`.abc`, Alembic in the Ogawa container, as Blender, Houdini and Maya write it): the archive is walked from
the root (time samplings, the indexed metadata table, objects, compound / scalar / array properties, the
first-and-last-changed sample index rule), and every polygon mesh (`AbcGeom_PolyMesh_v1`, `AbcGeom_SubD_v1` as its
control cage), point set (`AbcGeom_Points_v1`) and linear curve set (`AbcGeom_Curve_v2`) is baked to world space: its
transforms (`AbcGeom_Xform_v3` ops scale, translate, rotate about an axis, matrix, rotate X / Y / Z, and `inherits`) are
applied per frame. An object's frame count is the largest sample count among its own geometry properties and the
transforms above it, so a mesh that only moves gets one frame per transform sample. The artifact is the archive
ludens-core's `geometry.abc_file.AbcArchive` writes, which `abc_read` reads at run time; the frame rate and start time are
the file's uniform time sampling. An object is named after its transform when that transform holds only it (Blender
writes `Crate/Cube` for an object `Crate`), else by its own name; a name taken twice gets the path below the root, joined
with `_`. Kept: positions, faces, point ids, curve vertex counts. Not kept: normals, UVs, colours, widths, velocities and
other arbitrary geometry parameters, face sets, cameras, lights and NURBS patches (the objects are listed by `preview`
as skipped). Refused by name: cubic curves, time samplings that are not uniform (cyclic or acyclic) where an object is
animated, two animated objects with different samplings, positions that are not finite, and any layout the walk does not
recognise. The walk keeps every read inside the file, follows each object group once, stops at depth 64, and stops at
50 million output values, so a damaged or hostile archive ends in an error.

`sim_preview` gives a text summary (frames, counts, bounds; the skipped Alembic objects; a VDB file's grids) and a
picture of one frame: a top view (X right, Z down) and a front view (X right, Y up) on one scale, mesh and curve edges
drawn as lines, points and active voxels as dots. `ludens preview <asset>` writes it (scripts/ludens.py, the editor
core's `preview` command)."""
from std.collections import Dict
from std.math import cos, isfinite, log, sin, sqrt
from editor.ext import Importer
from editor.importer_settings import no_settings, parse_settings
from geometry.abc_file import AbcKind, AbcArchive, abc_read
from geometry.vdb_file import vdb_grid
from geometry.vec import Real
from physics.sim_cache import PointCacheReader

comptime _DATA_BIT = UInt64(1) << 63
comptime ABC_MAX_DEPTH = 64
comptime ABC_MAX_VALUES = 50_000_000
comptime VDB_FLOAT_TREE = "Tree_float_5_4_3"


# ------------------------------------------------------------------ bytes

def _le(d: List[UInt8], at: Int, n: Int) raises -> UInt64:
    """Little-endian unsigned read of `n` bytes at `at`, inside the file."""
    if at < 0 or n < 0 or at > len(d) - n:
        raise Error("read past the end (byte " + String(at) + " + " + String(n) + " of " + String(len(d)) + ")")
    var v = UInt64(0)
    for k in range(n):
        v |= UInt64(d[at + k]) << UInt64(8 * k)
    return v


def _f32(d: List[UInt8], at: Int) raises -> Float32:
    var u = UInt32(_le(d, at, 4))
    return Pointer(to=u).unsafe_bitcast[Float32]()[]


def _f64(d: List[UInt8], at: Int) raises -> Float64:
    var u = _le(d, at, 8)
    return Pointer(to=u).unsafe_bitcast[Float64]()[]


def _put_u32(mut b: List[UInt8], v: Int):
    for k in range(4):
        b.append(UInt8((v >> (8 * k)) & 0xFF))


def _put_u64(mut b: List[UInt8], v: Int):
    for k in range(8):
        b.append(UInt8((v >> (8 * k)) & 0xFF))


def _text(d: List[UInt8], at: Int, n: Int) raises -> String:
    """`n` bytes at `at` as text; a byte outside printable ASCII becomes `?` (names in a damaged file need not be UTF-8)."""
    if at < 0 or n < 0 or at > len(d) - n:
        raise Error("read past the end (byte " + String(at) + " + " + String(n) + " of " + String(len(d)) + ")")
    var s = String()
    for k in range(n):
        var c = d[at + k]
        s += chr(Int(c)) if c >= 32 and c < 127 else "?"
    return s^


@fieldwise_init
struct Bounds(Copyable, Movable):
    var lo: SIMD[DType.float64, 4]
    var hi: SIMD[DType.float64, 4]
    var count: Int

    @staticmethod
    def empty() -> Bounds:
        return Bounds(SIMD[DType.float64, 4](1e300), SIMD[DType.float64, 4](-1e300), 0)

    def add(mut self, x: Float64, y: Float64, z: Float64):
        var p = SIMD[DType.float64, 4](x, y, z, 0)
        self.lo = min(self.lo, p)
        self.hi = max(self.hi, p)
        self.count += 1

    def text(self) -> String:
        if self.count == 0:
            return "(empty)"
        return ("(" + _num(self.lo[0]) + ", " + _num(self.lo[1]) + ", " + _num(self.lo[2]) + ") .. (" + _num(self.hi[0]) + ", "
                + _num(self.hi[1]) + ", " + _num(self.hi[2]) + ")")


def _num(v: Float64) -> String:
    """Four decimals, enough for a summary line and the same on every machine."""
    var r = Float64(Int(abs(v) * 10000 + 0.5)) / 10000
    if v < 0 and r != 0:
        r = -r
    return String(r)


# ------------------------------------------------------------ point cache

comptime _PC_KEY = 0
comptime _PC_DELTA = 1
comptime _PC_RAW = 2
comptime _PC_PACKED = 3


@fieldwise_init
struct PointCacheInfo(Copyable, Movable):
    var frames: Int
    var keyframe_every: Int
    var err: Float64
    var version: Int
    var min_points: Int
    var max_points: Int
    var raw_frames: Int


def check_point_cache(d: List[UInt8]) raises -> PointCacheInfo:
    """Check a point cache so that decoding it cannot run past the file or allocate more than the file can hold, then
    decode every frame. Raises naming the frame."""
    var rd = PointCacheReader(d.copy())  # magic, version, frame index in range, checksum
    if rd.nframes < 1:
        raise Error("point cache: no frames")
    if not (isfinite(rd.err) and rd.err >= 0):
        raise Error("point cache: error bound " + String(rd.err) + " is not a finite number >= 0")
    var lo = Int(1) << 62
    var hi = 0
    var raw = 0
    var kinds = List[Int](capacity=rd.nframes)
    for f in range(rd.nframes):
        var at = rd.base + rd.offsets[f]
        var kind = Int(d[at])
        if at + 5 > rd.end:
            raise Error("point cache: frame " + String(f) + " header runs past the end")
        var n = Int(_le(d, at + 1, 4))
        var left = rd.end - at - 5
        if kind == _PC_KEY or kind == _PC_DELTA:
            if n > left // 3:  # one varint byte at least per coordinate
                raise Error("point cache: frame " + String(f) + " says " + String(n) + " points, more than its " + String(left) + " bytes hold")
        elif kind == _PC_RAW:
            if n > left // 12:
                raise Error("point cache: raw frame " + String(f) + " says " + String(n) + " points, more than its " + String(left) + " bytes hold")
            raw += 1
        elif kind == _PC_PACKED:
            if left < 1:
                raise Error("point cache: packed frame " + String(f) + " has no bit width")
        else:
            raise Error("point cache: frame " + String(f) + " has unknown kind " + String(kind))
        kinds.append(kind)
        lo = min(lo, n)
        hi = max(hi, n)
    for f in range(rd.nframes):
        var last_of_run = f == rd.nframes - 1 or kinds[f + 1] == _PC_KEY or kinds[f + 1] == _PC_RAW
        if last_of_run or kinds[f] == _PC_RAW:
            try:
                _ = rd.frame(f)
            except e:
                raise Error("point cache: frame " + String(f) + ": " + String(e))
    return PointCacheInfo(rd.nframes, rd.keyframe_every, rd.err, Int(_le(d, 4, 4)), lo, hi, raw)


struct PointCacheImporter(Importer):
    """A point cache (`.ldpc`, ludens-core `PointCacheWriter`): checked (`check_point_cache`), kept byte for byte (a game
    plays it with ludens-core's `physics.sim_cache.PointCacheReader`)."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "ldpc"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a point cache")
        _ = check_point_cache(data)
        return data.copy()


# -------------------------------------------------------------------- VDB

@fieldwise_init
struct VdbEntry(Copyable, Movable):
    """One grid descriptor of a `.vdb` file: where it starts, its name, tree type, instance parent and stream offsets."""
    var desc_at: Int
    var name: String
    var gtype: String
    var parent: String
    var grid_pos: Int
    var block_pos: Int
    var end_pos: Int


@fieldwise_init
struct VdbFile(Copyable, Movable):
    var version: Int
    var count_at: Int  # where the grid count is: everything before it is the header and file metadata
    var grids: List[VdbEntry]


def _utf8_ok(d: List[UInt8], at: Int, n: Int) -> Bool:
    """Whether `n` bytes at `at` are UTF-8 (no overlong forms, no surrogates, at most U+10FFFF)."""
    var i = at
    var end = at + n
    while i < end:
        var b = Int(d[i])
        var more: Int
        var lo = 0x80
        var hi = 0xBF
        if b < 0x80:
            i += 1
            continue
        elif b >= 0xC2 and b <= 0xDF:
            more = 1
        elif b >= 0xE0 and b <= 0xEF:
            more = 2
            if b == 0xE0:
                lo = 0xA0
            elif b == 0xED:
                hi = 0x9F
        elif b >= 0xF0 and b <= 0xF4:
            more = 3
            if b == 0xF0:
                lo = 0x90
            elif b == 0xF4:
                hi = 0x8F
        else:
            return False
        if i + more >= end:
            return False
        for k in range(1, more + 1):
            var c = Int(d[i + k])
            var l = lo if k == 1 else 0x80
            var h = hi if k == 1 else 0xBF
            if c < l or c > h:
                return False
        i += 1 + more
    return True


def _vdb_string(d: List[UInt8], mut at: Int) raises -> String:
    """A length-prefixed string, which must be UTF-8: ludens-core's `vdb_grid` reads these strings as `String` and
    asserts on bytes that are not."""
    var n = Int(_le(d, at, 4))
    if n > len(d) - at - 4:
        raise Error("vdb: a string at byte " + String(at) + " runs past the end")
    if not _utf8_ok(d, at + 4, n):
        raise Error("vdb: the string at byte " + String(at) + " is not UTF-8")
    var s = _text(d, at + 4, n)
    at += 4 + n
    return s^


def _vdb_skip_metadata(d: List[UInt8], mut at: Int, what: String) raises:
    var count = Int(_le(d, at, 4))
    at += 4
    if count > (len(d) - at) // 12:
        raise Error("vdb: " + String(count) + " " + what + " metadata entries do not fit in the file")
    for _ in range(count):
        _ = _vdb_string(d, at)
        _ = _vdb_string(d, at)
        var size = Int(_le(d, at, 4))
        if size > len(d) - at - 4:
            raise Error("vdb: " + what + " metadata runs past the end")
        at += 4 + size


def vdb_grids(d: List[UInt8]) raises -> VdbFile:
    """The grid descriptors of a `.vdb` file, each checked against the stream (its grid starts right after it, its
    offsets are in order and inside the file, the next descriptor starts at its end)."""
    if len(d) == 0:
        raise Error("vdb: empty file")
    var at = 0
    if _le(d, 0, 8) != 0x56444220:
        raise Error("vdb: not a .vdb file (magic)")
    var version = Int(_le(d, 8, 4))
    if version != 224 and version != 225:
        raise Error("vdb: file version " + String(version) + " (224 and 225 are read)")
    at = 20
    if Int(_le(d, at, 1)) != 1:
        raise Error("vdb: a file without grid offsets is not read")
    at += 37  # offsets flag + UUID
    _vdb_skip_metadata(d, at, "file")
    var count_at = at
    var n = Int(_le(d, at, 4))
    at += 4
    if n < 1:
        raise Error("vdb: no grids")
    if n > (len(d) - at) // 36:
        raise Error("vdb: " + String(n) + " grids do not fit in the file")
    var grids = List[VdbEntry]()
    for i in range(n):
        var desc_at = at
        var name = _vdb_string(d, at)
        var gtype = _vdb_string(d, at)
        var parent = _vdb_string(d, at)
        var gp = Int(_le(d, at, 8))
        var bp = Int(_le(d, at + 8, 8))
        var ep = Int(_le(d, at + 16, 8))
        at += 24
        if gp != at or not (gp < bp and bp <= ep and ep <= len(d)):
            raise Error("vdb: grid " + String(i) + " (" + name + ") offsets do not match the stream")
        var g = gp + 4  # compression flags, then the grid's metadata and its transform's name
        _vdb_skip_metadata(d, g, "grid")
        _ = _vdb_string(d, g)
        grids.append(VdbEntry(desc_at, name^, gtype^, parent^, gp, bp, ep))
        at = ep
    return VdbFile(version, count_at, grids^)


def _vdb_display(name: String) -> String:
    """OpenVDB writes a second grid of the same name as `name` + byte 0x1e + index; `_text` shows 0x1e as `?`."""
    var q = name.find("?").or_else(-1)
    return String(name[byte=:q]) if q > 0 else name


def vdb_pick(d: List[UInt8], settings: String) raises -> List[UInt8]:
    """The grid the settings name (`grid = <name>`), or the first float grid, as a `.vdb` file of its own."""
    var want = String()
    var want_line = 0
    for st in parse_settings(settings):
        if st.key == "grid":
            want = st.value
            want_line = st.line
        else:
            raise Error("settings line " + String(st.line) + ": unknown key `" + st.key + "` for a VDB file (keys: grid)")
    var vf = vdb_grids(d)
    var pick = -1
    var listing = String()
    for i in range(len(vf.grids)):
        ref g = vf.grids[i]
        listing += ("" if i == 0 else ", ") + _vdb_display(g.name) + " (" + g.gtype + ")"
        if pick >= 0:
            continue
        if want.byte_length() > 0:
            if g.name == want or _vdb_display(g.name) == want:
                pick = i
        elif g.gtype == VDB_FLOAT_TREE and g.parent.byte_length() == 0:
            pick = i
    if pick < 0:
        if want.byte_length() > 0:
            raise Error("settings line " + String(want_line) + ": no grid `" + want + "` (grids: " + listing + ")")
        raise Error("vdb: no float grid to keep (grids: " + listing + "); a vector or half-float grid is not read")
    ref g = vf.grids[pick]
    if g.parent.byte_length() > 0:
        raise Error("vdb: grid `" + _vdb_display(g.name) + "` is an instance of `" + g.parent + "`; name the grid it shares")
    if g.gtype != VDB_FLOAT_TREE:
        raise Error("vdb: grid `" + _vdb_display(g.name) + "` is " + g.gtype + "; only " + VDB_FLOAT_TREE + " is read")
    var out = List[UInt8](capacity=vf.count_at + 64 + g.end_pos - g.grid_pos)
    for k in range(vf.count_at):
        out.append(d[k])
    _put_u32(out, 1)
    var desc_end = g.grid_pos - 24
    for k in range(g.desc_at, desc_end):
        out.append(d[k])
    var shift = len(out) + 24 - g.grid_pos
    _put_u64(out, g.grid_pos + shift)
    _put_u64(out, g.block_pos + shift)
    _put_u64(out, g.end_pos + shift)
    for k in range(g.grid_pos, g.end_pos):
        out.append(d[k])
    return out^


struct VdbImporter(Importer):
    """An OpenVDB file (`.vdb`): one float grid picked (`vdb_pick`, setting `grid`), checked by reading it with
    `vdb_grid`, kept as a file of its own."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "vdb"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        var one = vdb_pick(data, settings)
        _ = vdb_grid(one)
        return one^


# ---------------------------------------------------------------- Alembic

@fieldwise_init
struct _Span(Copyable, Movable):
    var at: Int
    var size: Int


def _og_kids(d: List[UInt8], v: UInt64) raises -> List[UInt64]:
    """The children of the Ogawa group at `v` (offset 0 is the empty group)."""
    if v & _DATA_BIT != 0:
        raise Error("alembic: expected a group, found a data block")
    var kids = List[UInt64]()
    if v == 0:
        return kids^
    if v >= UInt64(len(d)):
        raise Error("alembic: group offset " + String(v) + " outside the file")
    var off = Int(v)
    var n = _le(d, off, 8)
    if n > UInt64((len(d) - off - 8) // 8):
        raise Error("alembic: group at byte " + String(off) + " has more children than the file holds")
    for i in range(Int(n)):
        kids.append(_le(d, off + 8 + 8 * i, 8))
    return kids^


def _og_data(d: List[UInt8], v: UInt64) raises -> _Span:
    """The bytes of the Ogawa data block `v` (its offset with bit 63 set; offset 0 is empty data)."""
    if v != 0 and v & _DATA_BIT == 0:
        raise Error("alembic: expected a data block, found a group")
    var off64 = v & ~_DATA_BIT
    if off64 == 0:
        return _Span(0, 0)
    if off64 >= UInt64(len(d)):
        raise Error("alembic: data offset " + String(off64) + " outside the file")
    var off = Int(off64)
    var size = _le(d, off, 8)
    if size > UInt64(len(d) - off - 8):
        raise Error("alembic: data block at byte " + String(off) + " is larger than the file")
    return _Span(off + 8, Int(size))


@fieldwise_init
struct _TimeSampling(Copyable, Movable):
    var per_cycle: Int
    var tpc: Float64
    var first: Float64


enum _PropKind(Equatable, ImplicitlyCopyable, Writable):
    case compound
    case scalar
    case array


@fieldwise_init
struct _AbcProp(Copyable, Movable):
    var name: String
    var kind: _PropKind
    var pod: Int
    var extent: Int
    var next: Int
    var first: Int
    var last: Int
    var ts: Int
    var group: UInt64


struct _Abc(Movable):
    """The archive being walked: the file, its metadata table and time samplings, the objects found and skipped."""

    var meta: List[String]
    var times: List[_TimeSampling]
    var seen: Dict[Int, Int]
    var visits: Int
    var values: Int
    var skipped: List[String]

    def __init__(out self):
        self.meta = List[String]()
        self.times = List[_TimeSampling]()
        self.seen = Dict[Int, Int]()
        self.visits = 0
        self.values = 0
        self.skipped = List[String]()


def _sized(d: List[UInt8], mut at: Int, end: Int, hint: Int) raises -> Int:
    var n = 1 if hint == 0 else (2 if hint == 1 else 4)
    if hint > 2:
        raise Error("alembic: bad size hint in a property header")
    if at + n > end:
        raise Error("alembic: property header runs past its block")
    var v = Int(_le(d, at, n))
    at += n
    return v


def _props(d: List[UInt8], abc: _Abc, group: UInt64) raises -> List[_AbcProp]:
    """The properties of the compound property group `group`: one child group per property, then the header block."""
    var kids = _og_kids(d, group)
    var out = List[_AbcProp]()
    if len(kids) == 0:
        return out^
    var hb = _og_data(d, kids[len(kids) - 1])
    var at = hb.at
    var end = hb.at + hb.size
    while at < end:
        if len(out) >= len(kids) - 1:
            raise Error("alembic: more property headers than properties")
        var info = Int(_le(d, at, 4))
        at += 4
        # 3 is an array that reads like a scalar
        var kind = _PropKind.compound if info & 3 == 0 else _PropKind.scalar if info & 3 == 1 else _PropKind.array
        var hint = (info >> 2) & 3
        var pod = 0
        var extent = 0
        var nxt = 0
        var first = 0
        var last = 0
        var ts = 0
        if kind != .compound:
            pod = (info >> 4) & 0xF
            extent = (info >> 12) & 0xFF
            nxt = _sized(d, at, end, hint)
            if info & 0x200 != 0:
                first = _sized(d, at, end, hint)
                last = _sized(d, at, end, hint)
            elif info & 0x800 == 0:
                first = 1
                last = nxt - 1
            if info & 0x100 != 0:
                ts = _sized(d, at, end, hint)
            if nxt > 0 and not (first >= 0 and last >= 0 and last < nxt and (first <= last or (first == 1 and last == 0))):
                raise Error("alembic: property sample indices out of order (" + String(first) + ", " + String(last) + " of " + String(nxt) + ")")
        var nl = _sized(d, at, end, hint)
        if nl > end - at:
            raise Error("alembic: property name runs past its block")
        var name = _text(d, at, nl)
        at += nl
        var mi = (info >> 20) & 0xFF
        if mi == 0xFF:
            var ml = _sized(d, at, end, hint)
            if ml > end - at:
                raise Error("alembic: property metadata runs past its block")
            at += ml
        elif mi >= len(abc.meta) + 1:
            raise Error("alembic: property " + name + " names metadata " + String(mi) + " of " + String(len(abc.meta)))
        out.append(_AbcProp(name^, kind, pod, extent, nxt, first, last, ts, kids[len(out)]))
    if len(out) != len(kids) - 1:
        raise Error("alembic: " + String(len(kids) - 1) + " properties but " + String(len(out)) + " headers")
    return out^


def _find(props: List[_AbcProp], name: String) -> Int:
    for i in range(len(props)):
        if props[i].name == name:
            return i
    return -1


def _sample(d: List[UInt8], p: _AbcProp, i: Int) raises -> _Span:
    """The values of sample `i` of a scalar or array property (index past the last sample reads the last)."""
    if p.kind == .compound:
        raise Error("alembic: " + p.name + " is a compound, not a value")
    if p.next < 1:
        raise Error("alembic: " + p.name + " has no samples")
    var j: Int
    if i < p.first or (p.first == 0 and p.last == 0):
        j = 0
    elif i >= p.last:
        j = p.last - p.first + 1
    else:
        j = i - p.first + 1
    var per = 1 if p.kind == .scalar else 2
    var kids = _og_kids(d, p.group)
    if j * per >= len(kids):
        raise Error("alembic: " + p.name + " sample " + String(i) + " is not stored")
    var s = _og_data(d, kids[j * per])
    if s.size == 0:
        return s^
    if s.size < 16:
        raise Error("alembic: " + p.name + " sample " + String(i) + " has no key")
    return _Span(s.at + 16, s.size - 16)


def _pod_size(pod: Int) -> Int:
    if pod <= 2:
        return 1
    if pod <= 4:
        return 2
    if pod == 5 or pod == 6 or pod == 10:
        return 4
    if pod == 9:
        return 2
    return 8


def _ints(d: List[UInt8], p: _AbcProp, i: Int) raises -> List[Int]:
    """An integer property's sample as Ints (u8 .. i64)."""
    if p.pod < 1 or p.pod > 8 or p.pod == 0:
        raise Error("alembic: " + p.name + " is not an integer property (pod " + String(p.pod) + ")")
    var s = _sample(d, p, i)
    var w = _pod_size(p.pod)
    if s.size % w != 0:
        raise Error("alembic: " + p.name + " sample " + String(i) + " is not a whole number of values")
    var signed = p.pod == 2 or p.pod == 4 or p.pod == 6 or p.pod == 8
    var out = List[Int](capacity=s.size // w)
    for k in range(s.size // w):
        var u = _le(d, s.at + w * k, w)
        if signed and w < 8 and (u >> UInt64(8 * w - 1)) & 1 == 1:
            out.append(Int(u) - (1 << (8 * w)))
        else:
            out.append(Int(u))
    return out^


def _points3(d: List[UInt8], p: _AbcProp, i: Int) raises -> List[Float64]:
    """A float32 or float64 vector property's sample (x, y, z per element)."""
    if p.pod != 10 and p.pod != 11:
        raise Error("alembic: " + p.name + " is not a float property (pod " + String(p.pod) + ")")
    var s = _sample(d, p, i)
    var w = 4 if p.pod == 10 else 8
    if s.size % (3 * w) != 0:
        raise Error("alembic: " + p.name + " sample " + String(i) + " is not a whole number of 3-vectors")
    var out = List[Float64](capacity=s.size // w)
    for k in range(s.size // w):
        var v = Float64(_f32(d, s.at + 4 * k)) if w == 4 else _f64(d, s.at + 8 * k)
        if not isfinite(v):
            raise Error("alembic: " + p.name + " sample " + String(i) + " value " + String(k) + " is not finite")
        out.append(v)
    return out^


struct _Xf(Copyable, Movable):
    """The transform properties of one `AbcGeom_Xform_v3` object (`ops` < 0: identity)."""

    var ops: Int
    var vals: Int
    var inherits: Int
    var props: List[_AbcProp]

    def __init__(out self, var props: List[_AbcProp]):
        self.ops = _find(props, ".ops")
        self.vals = _find(props, ".vals")
        self.inherits = _find(props, ".inherits")
        self.props = props^

    def samples(self) -> Int:
        var n = 1
        for p in self.props:
            if p.kind != .compound:
                n = max(n, p.next)
        return n


def xform_matrix(ops: List[Int], vals: List[Float64]) raises -> List[Float64]:
    """The 4 x 4 matrix of a list of Alembic transform ops (row vectors, translation in the last row, as Imath): each op is
    `type << 4 | hint` with type 0 scale (3 channels), 1 translate (3), 2 rotate (axis x, y, z, angle in degrees), 3 matrix
    (16), 4 / 5 / 6 rotate about X / Y / Z (1, degrees); the result is op_n * ... * op_1, so the last op applies first."""
    var ret = _identity()
    var k = 0
    for o in ops:
        var t = o >> 4
        var need = 3 if t <= 1 else (4 if t == 2 else (16 if t == 3 else 1))
        if t > 6:
            raise Error("alembic: transform op type " + String(t))
        if k + need > len(vals):
            raise Error("alembic: transform ops need more channels than .vals has")
        var m = _identity()
        if t == 0:
            m[0] = vals[k]
            m[5] = vals[k + 1]
            m[10] = vals[k + 2]
        elif t == 1:
            m[12] = vals[k]
            m[13] = vals[k + 1]
            m[14] = vals[k + 2]
        elif t == 3:
            for q in range(16):
                m[q] = vals[k + q]
        else:
            var ax = 0.0
            var ay = 0.0
            var az = 0.0
            var deg: Float64
            if t == 2:
                ax = vals[k]
                ay = vals[k + 1]
                az = vals[k + 2]
                deg = vals[k + 3]
            else:
                deg = vals[k]
                if t == 4:
                    ax = 1.0
                elif t == 5:
                    ay = 1.0
                else:
                    az = 1.0
            var ln = sqrt(ax * ax + ay * ay + az * az)
            if not (ln > 0):
                raise Error("alembic: rotation about a zero axis")
            ax /= ln
            ay /= ln
            az /= ln
            var a = deg * 3.141592653589793 / 180.0
            var c = cos(a)
            var s = sin(a)
            var t1 = 1.0 - c
            # the column-vector rotation transposed (row vectors)
            m[0] = c + ax * ax * t1
            m[1] = ay * ax * t1 + az * s
            m[2] = az * ax * t1 - ay * s
            m[4] = ax * ay * t1 - az * s
            m[5] = c + ay * ay * t1
            m[6] = az * ay * t1 + ax * s
            m[8] = ax * az * t1 + ay * s
            m[9] = ay * az * t1 - ax * s
            m[10] = c + az * az * t1
        ret = _mul(m, ret)
        k += need
    if k != len(vals):
        raise Error("alembic: .vals has " + String(len(vals)) + " channels, the ops use " + String(k))
    return ret^


def _identity() -> List[Float64]:
    var m = List[Float64](length=16, fill=0.0)
    m[0] = 1.0
    m[5] = 1.0
    m[10] = 1.0
    m[15] = 1.0
    return m^


def _mul(a: List[Float64], b: List[Float64]) -> List[Float64]:
    var m = List[Float64](length=16, fill=0.0)
    for r in range(4):
        for c in range(4):
            var s = 0.0
            for k in range(4):
                s += a[4 * r + k] * b[4 * k + c]
            m[4 * r + c] = s
    return m^


def _xf_local(d: List[UInt8], xf: _Xf, i: Int, mut inherits: Bool) raises -> List[Float64]:
    inherits = True
    if xf.inherits >= 0:
        var s = _sample(d, xf.props[xf.inherits], i)
        if s.size >= 1:
            inherits = d[s.at] != 0
    if xf.ops < 0:
        return _identity()
    if xf.vals < 0:
        raise Error("alembic: a transform with .ops and no .vals")
    ref po = xf.props[xf.ops]
    var ops = List[Int]()
    var so = _sample(d, po, i)
    for k in range(so.size):
        ops.append(Int(d[so.at + k]))
    ref pv = xf.props[xf.vals]
    if pv.pod != 11:
        raise Error("alembic: transform .vals is not float64 (pod " + String(pv.pod) + ")")
    var sv = _sample(d, pv, i)
    if sv.size % 8 != 0:
        raise Error("alembic: transform .vals is not a whole number of float64")
    var vals = List[Float64](capacity=sv.size // 8)
    for k in range(sv.size // 8):
        var v = _f64(d, sv.at + 8 * k)
        if not isfinite(v):
            raise Error("alembic: transform value " + String(k) + " is not finite")
        vals.append(v)
    return xform_matrix(ops, vals)


def _world(d: List[UInt8], xfs: List[_Xf], i: Int) raises -> List[Float64]:
    """The world matrix at frame `i` of an object under the transforms `xfs` (root first)."""
    var w = _identity()
    for ref xf in xfs:
        var inh = True
        var m = _xf_local(d, xf, i, inh)
        w = _mul(m, w) if inh else m^
    return w^


def _schema(meta: String) -> String:
    var at = meta.find("schema=").or_else(-1)
    if at < 0:
        return String()
    var rest = String(meta[byte = at + 7 :])
    var semi = rest.find(";").or_else(-1)
    return String(rest[byte=:semi]) if semi >= 0 else rest


@fieldwise_init
struct _Shape(Copyable, Movable):
    """A geometry object found by the walk: its schema kind, names, transforms above it and geometry properties."""
    var kind: AbcKind
    var name: String
    var xform_name: String  # the transform holding it when it is that transform's only child, else empty
    var path: String
    var xfs: List[_Xf]
    var geom: List[_AbcProp]


def _walk(d: List[UInt8], mut abc: _Abc, group: UInt64, path: String, xfs: List[_Xf], depth: Int, mut shapes: List[_Shape]) raises:
    """The child objects of the object group `group`: its properties, its children, then their headers."""
    if depth > ABC_MAX_DEPTH:
        raise Error("alembic: objects nested deeper than " + String(ABC_MAX_DEPTH))
    if Int(group) in abc.seen:
        raise Error("alembic: object group at byte " + String(group) + " is reached twice")
    abc.seen[Int(group)] = 1
    abc.visits += 1
    if abc.visits > 1_000_000:
        raise Error("alembic: more than a million objects")
    var kids = _og_kids(d, group)
    if len(kids) < 2:
        if len(kids) == 1:
            return  # a leaf object: its properties and no children
        raise Error("alembic: object group without properties")
    var nchild = len(kids) - 2
    var hb = _og_data(d, kids[len(kids) - 1])
    var at = hb.at
    var end = hb.at + hb.size
    var names = List[String]()
    var metas = List[String]()
    for c in range(nchild):
        if at + 4 > end:
            raise Error("alembic: object headers run past their block")
        var nl = Int(_le(d, at, 4))
        at += 4
        if nl > end - at:
            raise Error("alembic: object name runs past its block")
        names.append(_text(d, at, nl))
        at += nl
        if at + 1 > end:
            raise Error("alembic: object headers run past their block")
        var mi = Int(d[at])
        at += 1
        if mi == 0xFF:
            if at + 4 > end:
                raise Error("alembic: object headers run past their block")
            var ml = Int(_le(d, at, 4))
            at += 4
            if ml > end - at:
                raise Error("alembic: object metadata runs past its block")
            metas.append(_text(d, at, ml))
            at += ml
        elif mi == 0:
            metas.append(String())
        elif mi <= len(abc.meta):
            metas.append(abc.meta[mi - 1])
        else:
            raise Error("alembic: object " + names[c] + " names metadata " + String(mi) + " of " + String(len(abc.meta)))
    for c in range(nchild):
        var cv = kids[1 + c]
        var schema = _schema(metas[c])
        var cpath = names[c] if path.byte_length() == 0 else path + "_" + names[c]
        var ckids = _og_kids(d, cv)
        if len(ckids) < 1:
            raise Error("alembic: object " + names[c] + " has no property group")
        var top = _props(d, abc, ckids[0])
        if schema == "AbcGeom_Xform_v3":
            var xi = _find(top, ".xform")
            var below = xfs.copy()
            if xi >= 0:
                below.append(_Xf(_props(d, abc, top[xi].group)))
            else:
                below.append(_Xf(List[_AbcProp]()))
            var before = len(shapes)
            _walk(d, abc, cv, cpath, below, depth + 1, shapes)
            # the transform's only child takes the transform's name, as Blender names it
            if len(ckids) == 3 and len(shapes) == before + 1 and shapes[before].path == cpath + "_" + shapes[before].name:
                shapes[before].xform_name = names[c]
            continue
        var found: Optional[AbcKind] = None
        if schema == "AbcGeom_PolyMesh_v1" or schema == "AbcGeom_SubD_v1":
            found = AbcKind.mesh
        elif schema == "AbcGeom_Points_v1":
            found = AbcKind.points
        elif schema == "AbcGeom_Curve_v2":
            found = AbcKind.curves
        if case .some(kind) = found:
            var gi = _find(top, ".geom")
            if gi < 0:
                raise Error("alembic: " + cpath + " (" + schema + ") has no .geom")
            shapes.append(_Shape(kind, names[c], String(), cpath, xfs.copy(), _props(d, abc, top[gi].group)))
        else:
            abc.skipped.append(cpath + " (" + (schema if schema.byte_length() > 0 else "no schema") + ")")
        _walk(d, abc, cv, cpath, xfs, depth + 1, shapes)


def _need_prop(sh: _Shape, name: String) raises -> Int:
    var i = _find(sh.geom, name)
    if i < 0:
        raise Error("alembic: " + sh.path + " has no " + name)
    if sh.geom[i].kind == .compound:
        raise Error("alembic: " + sh.path + " " + name + " is a compound")
    return i


def _uniform(abc: _Abc, ts: Int, what: String) raises -> _TimeSampling:
    if ts < 0 or ts >= len(abc.times):
        raise Error("alembic: " + what + " names time sampling " + String(ts) + " of " + String(len(abc.times)))
    var t = abc.times[ts].copy()
    if t.per_cycle != 1 or not (isfinite(t.tpc) and t.tpc > 0) or not isfinite(t.first):
        raise Error("alembic: " + what + " is animated on a time sampling that is not uniform (cyclic or acyclic)")
    return t^


@fieldwise_init
struct AbcImportInfo(Copyable, Movable):
    var objects: List[String]  # `name kind frames` per object written
    var skipped: List[String]
    var fps: Float64
    var start: Float64


def abc_import(d: List[UInt8], mut info: AbcImportInfo) raises -> List[UInt8]:
    """Read an Alembic (Ogawa) archive written by any tool and write its meshes, points and linear curves, in world space,
    as ludens-core's `AbcArchive`."""
    if len(d) < 16:
        raise Error("alembic: " + String(len(d)) + " bytes, shorter than the Ogawa header")
    if _text(d, 0, 5) != "Ogawa":
        raise Error("alembic: not an Ogawa file (header)")
    if d[5] != 0xFF:
        raise Error("alembic: the file was not finished (Ogawa frozen byte " + String(Int(d[5])) + ")")
    if Int(d[6]) << 8 | Int(d[7]) != 1:  # big-endian, as Ogawa writes it
        raise Error("alembic: Ogawa version " + String(Int(d[6]) << 8 | Int(d[7])))
    var abc = _Abc()
    var arch = _og_kids(d, _le(d, 8, 8))
    if len(arch) < 6:
        raise Error("alembic: archive group has " + String(len(arch)) + " children, not 6")
    var ms = _og_data(d, arch[5])
    var at = ms.at
    while at < ms.at + ms.size:
        var n = Int(d[at])
        if at + 1 + n > ms.at + ms.size:
            raise Error("alembic: metadata table runs past its block")
        abc.meta.append(_text(d, at + 1, n))
        at += 1 + n
    var tsb = _og_data(d, arch[4])
    at = tsb.at
    while at < tsb.at + tsb.size:
        if at + 16 > tsb.at + tsb.size:
            raise Error("alembic: time samplings run past their block")
        var tpc = _f64(d, at + 4)
        var n = Int(_le(d, at + 12, 4))
        if n < 1 or n > (tsb.at + tsb.size - at - 16) // 8:
            raise Error("alembic: time sampling with " + String(n) + " times")
        abc.times.append(_TimeSampling(n, tpc, _f64(d, at + 16)))
        at += 16 + 8 * n
    if len(abc.times) == 0:
        abc.times.append(_TimeSampling(1, 1.0, 0.0))
    var shapes = List[_Shape]()
    _walk(d, abc, arch[2], String(), List[_Xf](), 0, shapes)
    # names: the transform's name, else the object's own; a name taken twice gets its path
    var names = List[String]()
    var taken = Dict[String, Int]()
    for ref sh in shapes:
        var nm = sh.xform_name if sh.xform_name.byte_length() > 0 else sh.name
        if nm in taken:
            nm = sh.path
        if nm in taken or nm.byte_length() == 0:
            raise Error("alembic: two objects named " + nm)
        taken[nm] = 1
        names.append(nm)
    # frames per shape and the one time sampling of everything animated
    var frames = List[Int]()
    var have_ts = False
    var ts = _TimeSampling(1, 1.0 / 24.0, 0.0)
    for ref sh in shapes:
        var nf = 1
        for p in sh.geom:
            if p.kind != .compound and (p.name == "P" or p.name.startswith(".face") or p.name == ".pointIds" or p.name == "nVertices"):
                nf = max(nf, p.next)
                if p.next > 1 and not (p.first == 0 and p.last == 0):  # changes over time
                    var t = _uniform(abc, p.ts, sh.path + " " + p.name)
                    if have_ts and (t.tpc != ts.tpc or t.first != ts.first):
                        raise Error("alembic: " + sh.path + " is animated on another time sampling than the objects before it")
                    ts = t^
                    have_ts = True
        for ref xf in sh.xfs:
            for p in xf.props:
                if p.kind != .compound and p.next > 1:
                    nf = max(nf, p.next)
                    if p.first == 0 and p.last == 0:
                        continue  # the same sample at every index: no time sampling to agree on
                    var t = _uniform(abc, p.ts, sh.path + " transform " + p.name)
                    if have_ts and (t.tpc != ts.tpc or t.first != ts.first):
                        raise Error("alembic: " + sh.path + " is animated on another time sampling than the objects before it")
                    ts = t^
                    have_ts = True
        frames.append(nf)
    if not have_ts:
        for ref sh in shapes:  # nothing animated: the sampling of the first position property, when uniform
            var pi = _find(sh.geom, "P")
            if pi >= 0 and sh.geom[pi].ts > 0 and sh.geom[pi].ts < len(abc.times):
                var t = abc.times[sh.geom[pi].ts].copy()
                if t.per_cycle == 1 and isfinite(t.tpc) and t.tpc > 0 and isfinite(t.first):
                    ts = t^
                    break
    var ar = AbcArchive(1.0 / ts.tpc, ts.first)
    info.fps = 1.0 / ts.tpc
    info.start = ts.first
    for k in range(len(shapes)):
        ref sh = shapes[k]
        var obj: Int
        var pp = _need_prop(sh, "P")
        if sh.kind == AbcKind.mesh:
            obj = ar.add_mesh(names[k])
        elif sh.kind == AbcKind.points:
            obj = ar.add_points(names[k])
        else:
            obj = ar.add_curves(names[k])
        for f in range(frames[k]):
            var p = _points3(d, sh.geom[pp], f)
            abc.values += len(p) + 1  # a frame counts, so 2^32 frames of nothing stop too
            if abc.values > ABC_MAX_VALUES:
                raise Error("alembic: more than " + String(ABC_MAX_VALUES) + " position values")
            var w = _world(d, sh.xfs, f)
            var pos = List[Real](capacity=len(p))
            for q in range(len(p) // 3):
                var x = p[3 * q]
                var y = p[3 * q + 1]
                var z = p[3 * q + 2]
                var wx = x * w[0] + y * w[4] + z * w[8] + w[12]
                var wy = x * w[1] + y * w[5] + z * w[9] + w[13]
                var wz = x * w[2] + y * w[6] + z * w[10] + w[14]
                if not (isfinite(wx) and isfinite(wy) and isfinite(wz)):
                    raise Error("alembic: " + sh.path + " frame " + String(f) + " vertex " + String(q) + " is not finite in world space")
                pos.append(Real(wx))
                pos.append(Real(wy))
                pos.append(Real(wz))
            var nv = len(pos) // 3
            try:
                if sh.kind == AbcKind.mesh:
                    var counts = _ints(d, sh.geom[_need_prop(sh, ".faceCounts")], f)
                    var cw = _ints(d, sh.geom[_need_prop(sh, ".faceIndices")], f)
                    var ccw = List[Int](capacity=len(cw))
                    var a = 0
                    for c in counts:
                        if c < 1 or c > len(cw) - a:
                            raise Error("face of " + String(c) + " vertices at index " + String(a) + " of " + String(len(cw)))
                        for j in range(c):
                            ccw.append(cw[a + c - 1 - j])
                        a += c
                    abc.values += len(cw)
                    ar.mesh_frame(obj, pos, counts, ccw)
                elif sh.kind == AbcKind.points:
                    var ids: List[Int]
                    var ii = _find(sh.geom, ".pointIds")
                    if ii >= 0:
                        ids = _ints(d, sh.geom[ii], f)
                    else:
                        ids = List[Int](capacity=nv)
                        for q in range(nv):
                            ids.append(q)
                    ar.points_frame(obj, pos, ids)
                else:
                    var bt = _sample(d, sh.geom[_need_prop(sh, "curveBasisAndType")], f)
                    if bt.size < 2:
                        raise Error("curveBasisAndType has " + String(bt.size) + " bytes")
                    if d[bt.at] != 1:
                        raise Error("cubic curves are not read (curve type " + String(Int(d[bt.at])) + "; linear is 1)")
                    var counts = _ints(d, sh.geom[_need_prop(sh, "nVertices")], f)
                    if d[bt.at + 1] != 0:  # periodic: close each curve by repeating its first vertex
                        var closed = List[Real](capacity=len(pos) + 3 * len(counts))
                        var a = 0
                        for ci in range(len(counts)):
                            var c = counts[ci]
                            if c < 1 or c > nv - a:
                                raise Error("curve of " + String(c) + " vertices at vertex " + String(a) + " of " + String(nv))
                            for j in range(3 * c):
                                closed.append(pos[3 * a + j])
                            for j in range(3):
                                closed.append(pos[3 * a + j])
                            counts[ci] = c + 1
                            a += c
                        pos = closed^
                    ar.curves_frame(obj, pos, counts)
            except e:
                raise Error("alembic: " + sh.path + " frame " + String(f) + ": " + String(e))
        info.objects.append(names[k] + " " + ("mesh" if sh.kind == AbcKind.mesh else ("points" if sh.kind == AbcKind.points else "curves")) + " " + String(frames[k]))
    info.skipped = abc.skipped.copy()
    return ar.bytes()


struct AbcImporter(Importer):
    """An Alembic archive (`.abc`) from any tool: meshes, points and linear curves baked to world space per frame
    (`abc_import`), stored as ludens-core's `AbcArchive` (read at run time by `abc_read`)."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "abc"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "an Alembic archive")
        var info = AbcImportInfo(List[String](), List[String](), 0, 0)
        var out = abc_import(data, info)
        if len(info.objects) == 0:
            raise Error("alembic: no mesh, points or curves (skipped: " + String(len(info.skipped)) + " objects)")
        return out^


# ---------------------------------------------------------------- preview

comptime PREVIEW_SIDE = 256
comptime PREVIEW_PAD = 8


struct SimPreview(Movable):
    """What `sim_preview` gives: the summary text and an RGBA picture (`width` x `height`)."""

    var text: String
    var rgba: List[UInt8]
    var width: Int
    var height: Int
    var pts: List[Float64]  # x, y, z, weight per dot
    var segs: List[Float64]  # x0, y0, z0, x1, y1, z1 per line
    var dot: Float64  # the world size of a dot (a voxel), 0 for one pixel

    def __init__(out self):
        self.text = String()
        self.width = 2 * PREVIEW_SIDE + 3 * PREVIEW_PAD
        self.height = PREVIEW_SIDE + 2 * PREVIEW_PAD
        self.rgba = List[UInt8](length=self.width * self.height * 4, fill=0)
        self.pts = List[Float64]()
        self.segs = List[Float64]()
        self.dot = 0.0

    def line(mut self, s: String):
        self.text += s + "\n"

    def _plot(mut self, px: Int, py: Int, r: Int, g: Int, b: Int):
        if px < 0 or py < 0 or px >= self.width or py >= self.height:
            return
        var o = 4 * (py * self.width + px)
        self.rgba[o] = UInt8(max(Int(self.rgba[o]), r))
        self.rgba[o + 1] = UInt8(max(Int(self.rgba[o + 1]), g))
        self.rgba[o + 2] = UInt8(max(Int(self.rgba[o + 2]), b))

    def draw(mut self):
        """Two views on one scale: top (X right, Z down) left, front (X right, Y up) right."""
        for i in range(len(self.rgba) // 4):
            self.rgba[4 * i] = 24
            self.rgba[4 * i + 1] = 26
            self.rgba[4 * i + 2] = 32
            self.rgba[4 * i + 3] = 255
        var bb = Bounds.empty()
        for i in range(len(self.pts) // 4):
            bb.add(self.pts[4 * i], self.pts[4 * i + 1], self.pts[4 * i + 2])
        for i in range(len(self.segs) // 3):
            bb.add(self.segs[3 * i], self.segs[3 * i + 1], self.segs[3 * i + 2])
        for v in range(2):
            var ox = PREVIEW_PAD + v * (PREVIEW_SIDE + PREVIEW_PAD)
            for k in range(PREVIEW_SIDE):
                self._plot(ox + k, PREVIEW_PAD - 1, 70, 70, 80)
                self._plot(ox + k, PREVIEW_PAD + PREVIEW_SIDE, 70, 70, 80)
                self._plot(ox - 1, PREVIEW_PAD + k, 70, 70, 80)
                self._plot(ox + PREVIEW_SIDE, PREVIEW_PAD + k, 70, 70, 80)
        if bb.count == 0:
            return
        var c = (bb.lo + bb.hi) * 0.5
        var ext = bb.hi - bb.lo
        var span = max(max(ext[0], ext[1]), max(ext[2], 1e-9))
        var scale = Float64(PREVIEW_SIDE - 4) / span
        var wmax = 1e-30
        for i in range(len(self.pts) // 4):
            wmax = max(wmax, abs(self.pts[4 * i + 3]))
        for v in range(2):
            var ox = PREVIEW_PAD + v * (PREVIEW_SIDE + PREVIEW_PAD)
            for i in range(len(self.segs) // 6):
                var a = self._to2(v, self.segs[6 * i], self.segs[6 * i + 1], self.segs[6 * i + 2], c, scale, ox)
                var b = self._to2(v, self.segs[6 * i + 3], self.segs[6 * i + 4], self.segs[6 * i + 5], c, scale, ox)
                var n = Int(max(abs(b[0] - a[0]), abs(b[1] - a[1])))
                for s in range(n + 1):
                    var t = Float64(s) / Float64(max(n, 1))
                    self._plot(Int(Float64(a[0]) + t * Float64(b[0] - a[0]) + 0.5), Int(Float64(a[1]) + t * Float64(b[1] - a[1]) + 0.5), 120, 180, 230)
            for i in range(len(self.pts) // 4):
                var a = self._to2(v, self.pts[4 * i], self.pts[4 * i + 1], self.pts[4 * i + 2], c, scale, ox)
                var w = 0.35 + 0.65 * sqrt(abs(self.pts[4 * i + 3]) / wmax)
                var side = max(1, Int(self.dot * scale + 0.5))
                for dy in range(side):
                    for dx in range(side):
                        self._plot(Int(a[0]) + dx - side // 2, Int(a[1]) + dy - side // 2, Int(250 * w), Int(190 * w), Int(80 * w))

    def _to2(self, view: Int, x: Float64, y: Float64, z: Float64, c: SIMD[DType.float64, 4], scale: Float64, ox: Int) -> SIMD[DType.int64, 2]:
        var u = (x - c[0]) * scale
        var w = ((z - c[2]) if view == 0 else -(y - c[1])) * scale
        var px = ox + PREVIEW_SIDE // 2 + Int(u + (0.5 if u >= 0 else -0.5))
        var py = PREVIEW_PAD + PREVIEW_SIDE // 2 + Int(w + (0.5 if w >= 0 else -0.5))
        return SIMD[DType.int64, 2](Int64(px), Int64(py))


def _ext(path: String) -> String:
    var p = path.lower()
    var dot = p.rfind(".").or_else(-1)
    return String(p[byte = dot + 1 :]) if dot >= 0 else String()


def sim_preview(path: String, data: List[UInt8], settings: String, frame: Int) raises -> SimPreview:
    """A summary and a picture of frame `frame` of a simulation cache (`.ldpc`, `.vdb`, `.abc`), read the way its importer
    reads it (the same settings)."""
    var pv = SimPreview()
    var ext = _ext(path)
    if ext == "ldpc":
        var info = check_point_cache(data)
        pv.line("point cache: version " + String(info.version) + ", " + String(info.frames) + " frames, keyframe every "
                + String(info.keyframe_every) + ", error bound " + String(info.err) + ", " + String(info.raw_frames) + " raw frames")
        pv.line("points per frame: " + String(info.min_points) + " .. " + String(info.max_points))
        if frame < 0 or frame >= info.frames:
            raise Error("frame " + String(frame) + " of " + String(info.frames))
        var rd = PointCacheReader(data.copy())
        var bb = Bounds.empty()
        var bad = 0
        for p in rd.frame(frame):
            var x = Float64(p[0])
            var y = Float64(p[1])
            var z = Float64(p[2])
            if not (isfinite(x) and isfinite(y) and isfinite(z)):
                bad += 1
                continue
            bb.add(x, y, z)
            pv.pts.append(x)
            pv.pts.append(y)
            pv.pts.append(z)
            pv.pts.append(1.0)
        pv.line("frame " + String(frame) + ": " + String(bb.count) + " points, bounds " + bb.text() + (", " + String(bad) + " not finite" if bad > 0 else ""))
    elif ext == "vdb":
        var vf = vdb_grids(data)
        for g in vf.grids:
            pv.line("grid " + _vdb_display(g.name) + ": " + g.gtype + (", instance of " + g.parent if g.parent.byte_length() > 0 else "")
                    + ", " + String(g.end_pos - g.grid_pos) + " bytes")
        var one = vdb_pick(data, settings)
        var vg = vdb_grid(one)
        pv.dot = vg.voxel_size
        var bb = Bounds.empty()
        for ref lf in vg.volume.leaves:
            for o in range(512):
                if not lf.mask[o]:
                    continue
                var x = Float64(lf.ox + (o & 7)) * vg.voxel_size
                var y = Float64(lf.oy + ((o >> 3) & 7)) * vg.voxel_size
                var z = Float64(lf.oz + (o >> 6)) * vg.voxel_size
                bb.add(x, y, z)
                pv.pts.append(x)
                pv.pts.append(y)
                pv.pts.append(z)
                pv.pts.append(Float64(lf.val[o]))
        pv.line("kept " + vg.name + ": voxel size " + String(vg.voxel_size) + ", " + String(vg.volume.active_voxels()) + " active voxels in "
                + String(vg.volume.leaf_count()) + " leaves, bounds " + bb.text())
    elif ext == "abc":
        var info = AbcImportInfo(List[String](), List[String](), 0, 0)
        var bytes = abc_import(data, info)
        pv.line("alembic: " + String(len(info.objects)) + " objects, " + String(info.fps) + " fps from " + _num(info.start) + " s, "
                + String(len(bytes)) + " bytes as written")
        var objs = abc_read(bytes)
        for ref o in objs:
            var nf = len(o.pos)
            var f = min(frame, nf - 1)
            var bb = Bounds.empty()
            for ref fp in o.pos:
                for q in range(len(fp) // 3):
                    bb.add(Float64(fp[3 * q]), Float64(fp[3 * q + 1]), Float64(fp[3 * q + 2]))
            var kind = "mesh" if o.kind == AbcKind.mesh else ("points" if o.kind == AbcKind.points else "curves")
            var desc = o.name + ": " + kind + ", " + String(nf) + " frames, " + String(len(o.pos[0]) // 3) + " .. " + String(len(o.pos[nf - 1]) // 3) + " vertices"
            if o.kind == AbcKind.mesh:
                desc += ", " + String(len(o.counts[f])) + " faces"
            elif o.kind == AbcKind.curves:
                desc += ", " + String(len(o.counts[f])) + " curves"
            pv.line(desc + ", bounds over all frames " + bb.text())
            ref p = o.pos[f]
            if o.kind == AbcKind.points:
                for q in range(len(p) // 3):
                    pv.pts.append(Float64(p[3 * q]))
                    pv.pts.append(Float64(p[3 * q + 1]))
                    pv.pts.append(Float64(p[3 * q + 2]))
                    pv.pts.append(1.0)
            else:
                var a = 0
                for c in o.counts[f]:
                    var closed = o.kind == AbcKind.mesh
                    var segs = c if closed else c - 1
                    for j in range(segs):
                        var i0 = o.indices[f][a + j] if o.kind == AbcKind.mesh else a + j
                        var i1 = o.indices[f][a + (j + 1) % c] if o.kind == AbcKind.mesh else a + j + 1
                        for k in range(3):
                            pv.segs.append(Float64(p[3 * i0 + k]))
                        for k in range(3):
                            pv.segs.append(Float64(p[3 * i1 + k]))
                    a += c
        for s in info.skipped:
            pv.line("skipped " + s)
    else:
        raise Error("no preview for `." + ext + "` (previews: .abc, .ldpc, .vdb)")
    pv.draw()
    return pv^
