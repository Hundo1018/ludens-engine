"""Skinned characters and textures read from the engine's asset formats: .lcharacter v2 (LCHR) and .ltexture (LTEX v1)
(moved from ludens-playground's app/frontier_assets.mojo, issue #12).

Both are written by scripts/assets/convert_glb.py and scripts/assets/convert_texture.py. A page copies each file into
wasm memory and its host hands the bytes here; this module copies what it needs, so the page may free its buffer when
the call returns. Counts come from blob sizes, so no JSON is parsed here; the one thing read from the JSON header is
fps.

Blob kinds (scripts/assets/convert_glb.py): 1 positions f32x3, 2 normals f32x3, 3 uv f32x2, 4 joints u16x4, 5 weights f32x4,
6 indices u32, 7 inverse bind f32x16 (column-major), 8 rest f32x10 (T3 R4 S3, quaternion x y z w), 9 parents i32,
10 root transform f32x16 (column-major), 100 + k clip k (f32x10 per joint per frame)."""
from std.math import sqrt
from geometry.mat import Mat4
from geometry.quat import Quat
from geometry.vec import Real
from app.mesh_data import MeshData
from game.ltexture import parse_ltexture  # part of this module's names
from app.skin_pass import build_palette_root, palette_to_mats


@fieldwise_init
struct Character(Copyable, Movable):
    """One character, as the host needs it: the skinned mesh, the skin, the rest pose and one clip."""

    var positions: List[Float32]
    var normals: List[Float32]
    var uv: List[Float32]
    var joints: List[UInt16]
    var weights: List[Float32]
    var indices: List[UInt32]
    var ibm: List[Float32]  # 16 per joint, column-major
    var rest: List[Float32]  # 10 per joint: translation, quaternion x y z w, scale
    var parents: List[Int]
    var root: List[Float32]  # 16, column-major
    var clip: List[Float32]  # 10 per joint per frame
    var motion: List[List[Float32]]  # every clip from kind 101 up, in kind order (the motion matching's trials)
    var frames: Int
    var joint_count: Int
    var fps: Int


def _u32(b: List[UInt8], off: Int) raises -> UInt32:
    if off + 4 > len(b):
        raise Error("asset: read past the end")
    return UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24)


def _floats(b: List[UInt8], off: Int, n: Int) raises -> List[Float32]:
    """n little-endian f32 from byte offset off (the blobs are 16-byte aligned, so the reads are aligned)."""
    if off + 4 * n > len(b):
        raise Error("asset: a float blob runs past the end")
    var p = Pointer[Float32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(b.unsafe_ptr()) + off)
    var out = List[Float32]()
    for i in range(n):
        out.append(p.unsafe_offset(i)[])
    return out^


def _blob(b: List[UInt8], kind: Int) raises -> Tuple[Int, Int]:
    """(offset, bytes) of the blob with this kind, from the directory after the 12-byte header."""
    if len(b) < 12 or b[0] != UInt8(76) or b[1] != UInt8(67) or b[2] != UInt8(72) or b[3] != UInt8(82):
        raise Error("lcharacter: bad magic (want LCHR)")
    var count = Int(_u32(b, 8))
    for i in range(count):
        var at = 12 + 12 * i
        if Int(_u32(b, at)) == kind:
            return (Int(_u32(b, at + 4)), Int(_u32(b, at + 8)))
    raise Error("lcharacter: no blob of kind " + String(kind))


def _has_blob(b: List[UInt8], kind: Int) raises -> Bool:
    """Whether the directory lists this kind. Raises on a bad header or a directory that runs past the data."""
    if len(b) < 12 or b[0] != UInt8(76) or b[1] != UInt8(67) or b[2] != UInt8(72) or b[3] != UInt8(82):
        raise Error("lcharacter: bad magic (want LCHR)")
    var count = Int(_u32(b, 8))
    if 12 + 12 * count > len(b):
        raise Error("lcharacter: the directory (" + String(count) + " entries) runs past the data")
    for i in range(count):
        if Int(_u32(b, 12 + 12 * i)) == kind:
            return True
    return False


def _fps(b: List[UInt8]) raises -> Int:
    """The "fps" number of the JSON header, found by its key (the header is written with no spaces)."""
    var count = Int(_u32(b, 8))
    var hpos = 12 + 12 * count
    var hlen = Int(_u32(b, hpos))
    var kb = "\"fps\":".as_bytes()
    var klen = len(kb)
    var start = hpos + 4
    for at in range(start, start + hlen - klen):
        var hit = True
        for k in range(klen):
            if b[at + k] != kb[k]:
                hit = False
                break
        if hit:
            var v = 0
            var i = at + klen
            while i < start + hlen and b[i] >= UInt8(48) and b[i] <= UInt8(57):
                v = v * 10 + Int(b[i]) - 48
                i += 1
            return v
    raise Error("lcharacter: no fps in the header")


def joint_names(b: List[UInt8]) raises -> List[String]:
    """The "joint_names" list of the JSON header, in joint order (names with no quote or backslash, as convert_glb.py
    writes them for ordinary bone names)."""
    var count = Int(_u32(b, 8))
    var hpos = 12 + 12 * count
    var hlen = Int(_u32(b, hpos))
    var start = hpos + 4
    var kb = "\"joint_names\":[".as_bytes()
    var klen = len(kb)
    for at in range(start, start + hlen - klen):
        var hit = True
        for k in range(klen):
            if b[at + k] != kb[k]:
                hit = False
                break
        if not hit:
            continue
        var out = List[String]()
        var i = at + klen
        while i < start + hlen and b[i] != UInt8(93):  # ]
            if b[i] == UInt8(34):  # "
                var name = String()
                i += 1
                while i < start + hlen and b[i] != UInt8(34):
                    if b[i] == UInt8(92):
                        raise Error("lcharacter: a joint name with a backslash escape")
                    name += chr(Int(b[i]))
                    i += 1
                out.append(name)
            i += 1
        return out^
    raise Error("lcharacter: no joint_names in the header")


def motion_clips(b: List[UInt8]) raises -> List[List[Float32]]:
    """Every clip from kind 101 up, in kind order, until the first missing kind. Kind 100 is the rest clip."""
    var out = List[List[Float32]]()
    var kind = 101
    while _has_blob(b, kind):  # a missing kind ends the list; a corrupt blob raises (it used to end the list too)
        var blob = _blob(b, kind)
        out.append(_floats(b, blob[0], blob[1] // 4))
        kind += 1
    return out^


def parse_character(b: List[UInt8], clip_kind: Int) raises -> Character:
    var pos = _blob(b, 1)
    var nv = pos[1] // 12
    var positions = _floats(b, pos[0], 3 * nv)
    var nrm = _blob(b, 2)
    var normals = _floats(b, nrm[0], 3 * nv)
    var uvb = _blob(b, 3)
    var uv = _floats(b, uvb[0], 2 * nv)
    var jb = _blob(b, 4)
    var joints = List[UInt16]()
    var jp = Pointer[UInt16, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(b.unsafe_ptr()) + jb[0])
    for i in range(4 * nv):
        joints.append(jp.unsafe_offset(i)[])
    var wb = _blob(b, 5)
    var weights = _floats(b, wb[0], 4 * nv)
    var ib = _blob(b, 6)
    var indices = List[UInt32]()
    var ip = Pointer[UInt32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(b.unsafe_ptr()) + ib[0])
    for i in range(ib[1] // 4):
        indices.append(ip.unsafe_offset(i)[])
    var ibmb = _blob(b, 7)
    var joint_count = ibmb[1] // 64
    var ibm = _floats(b, ibmb[0], 16 * joint_count)
    var restb = _blob(b, 8)
    var rest = _floats(b, restb[0], 10 * joint_count)
    var parb = _blob(b, 9)
    var parents = List[Int]()
    var pp = Pointer[Int32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(b.unsafe_ptr()) + parb[0])
    for i in range(joint_count):
        parents.append(Int(pp.unsafe_offset(i)[]))
    var rootb = _blob(b, 10)
    var root = _floats(b, rootb[0], 16)
    var clipb = _blob(b, clip_kind)
    var clip = _floats(b, clipb[0], clipb[1] // 4)
    var frames = len(clip) // (10 * joint_count)
    return Character(
        positions^, normals^, uv^, joints^, weights^, indices^, ibm^, rest^, parents^, root^, clip^,
        motion_clips(b), frames, joint_count, _fps(b),
    )


def check_lcharacter(b: List[UInt8]) raises:
    """Raises unless every blob lies inside the file, the vertex blobs agree, and indices and joints name what exists.
    `ludens import` runs it once (editor/importers.mojo); the parsers below trust the file."""
    _ = _has_blob(b, 1)  # the magic and the directory
    var count = Int(_u32(b, 8))
    for i in range(count):
        var at = 12 + 12 * i
        var off = Int(_u32(b, at + 4))
        var size = Int(_u32(b, at + 8))
        if off % 4 != 0 or off + size > len(b):
            raise Error("lcharacter: the blob of kind " + String(_u32(b, at)) + " (" + String(size) + " bytes at " + String(off) + ") is not inside the file")
    var head = 12 + 12 * count
    if head + 4 > len(b) or head + 4 + Int(_u32(b, head)) > len(b):
        raise Error("lcharacter: the header runs past the end of the file")
    _ = _fps(b)
    var nv = _blob(b, 1)[1] // 12
    var joints = _blob(b, 7)[1] // 64
    if nv == 0 or joints == 0:
        raise Error("lcharacter: no vertices or no joints")
    for want in [(1, 12 * nv), (2, 12 * nv), (3, 8 * nv), (4, 8 * nv), (5, 16 * nv), (7, 64 * joints), (8, 40 * joints), (9, 4 * joints), (10, 64)]:
        if _blob(b, want[0])[1] != want[1]:
            raise Error("lcharacter: the blob of kind " + String(want[0]) + " has " + String(_blob(b, want[0])[1]) + " bytes, " + String(want[1]) + " fit "
                        + String(nv) + " vertices and " + String(joints) + " joints")
    var ib = _blob(b, 6)
    for i in range(ib[1] // 4):
        if Int(_u32(b, ib[0] + 4 * i)) >= nv:
            raise Error("lcharacter: index " + String(_u32(b, ib[0] + 4 * i)) + " past " + String(nv) + " vertices")
    var pb = _blob(b, 9)[0]
    for i in range(joints):
        var parent = Int(_u32(b, pb + 4 * i))  # -1 is 2^32 - 1 here
        if parent >= i and parent != 4294967295:
            raise Error("lcharacter: joint " + String(i) + " comes before its parent " + String(parent))
    var jb = _blob(b, 4)[0]
    for i in range(4 * nv):
        var j = Int(b[jb + 2 * i]) | (Int(b[jb + 2 * i + 1]) << 8)
        if j >= joints:
            raise Error("lcharacter: a vertex on joint " + String(j) + " of " + String(joints))
    var kind = 100
    while _has_blob(b, kind):
        var size = _blob(b, kind)[1]
        if size == 0 or size % (40 * joints) != 0:
            raise Error("lcharacter: the clip of kind " + String(kind) + " is not a whole number of frames")
        kind += 1


def parse_static_mesh(b: List[UInt8]) raises -> MeshData:
    """The triangles of an .lcharacter as a static mesh for `MeshRegistry.add_static`: positions, normals, uv and indices
    in the bind pose; the skin, rest pose and clips are not read. For one-joint files such as the starter pack's props
    (assets/starter/, docs/starter-pack.md), whose joint sits at the origin with an identity inverse bind."""
    var pos = _blob(b, 1)
    var nv = pos[1] // 12
    var nrm = _blob(b, 2)
    var uvb = _blob(b, 3)
    if nrm[1] != pos[1] or uvb[1] != 8 * nv:
        raise Error("lcharacter: normals or uv do not match " + String(nv) + " positions")
    var ib = _blob(b, 6)
    var indices = List[UInt32]()
    var ip = Pointer[UInt32, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(b.unsafe_ptr()) + ib[0])
    for i in range(ib[1] // 4):
        if Int(ip.unsafe_offset(i)[]) >= nv:
            raise Error("lcharacter: index " + String(ip.unsafe_offset(i)[]) + " past " + String(nv) + " vertices")
        indices.append(ip.unsafe_offset(i)[])
    return MeshData(_floats(b, pos[0], 3 * nv), _floats(b, nrm[0], 3 * nv), _floats(b, uvb[0], 2 * nv), indices^)


def trs(v: List[Float32], off: Int) -> Mat4:
    """Translation, quaternion x y z w, scale at v[off .. off+9] (the converter's rest and clip layout), as T * R * S."""
    var q = Quat(Real(Float64(v[off + 3])), Real(Float64(v[off + 4])), Real(Float64(v[off + 5])), Real(Float64(v[off + 6])))
    var m = q.to_mat4()
    for col in range(3):
        for row in range(3):
            m.set(row, col, m.get(row, col) * Real(Float64(v[off + 7 + col])))
    for row in range(3):
        m.set(row, 3, Real(Float64(v[off + row])))
    return m^


def locals_at(v: List[Float32], frame: Int, joints: Int) -> List[Mat4]:
    """One local per joint from the frame's 10 floats per joint (frame 0 of the rest list is the rest pose)."""
    var out = List[Mat4]()
    for j in range(joints):
        out.append(trs(v, (frame * joints + j) * 10))
    return out^


def strip_root_xz(mut locals: List[Mat4], root: Mat4):
    """The clip plays in place (ludens-playground step 6.2): the root's horizontal translation is removed in the shared
    frame, before build_palette_root. The clip keeps it, for matching. With t the root's local translation and R the
    root transform's rotation, the shared translation is R·t; its x and z become 0, and the local is R^T·(0, y, 0)."""
    var sy = root.get(1, 0) * locals[0].get(0, 3) + root.get(1, 1) * locals[0].get(1, 3) + root.get(1, 2) * locals[0].get(2, 3)
    locals[0].set(0, 3, root.get(1, 0) * sy)
    locals[0].set(1, 3, root.get(1, 1) * sy)
    locals[0].set(2, 3, root.get(1, 2) * sy)


def pose_palette_frame(c: Character, frame: Int) raises -> List[Float32]:
    """The palette of one character at a clip frame: each joint's local from its TRS, the root's horizontal translation
    removed (in place), then the inverse bind and the root transform (the ancestors the bind matrices exclude)."""
    if frame < 0 or frame >= c.frames:
        raise Error("pose_palette_frame: frame " + String(frame) + " is outside the clip (" + String(c.frames) + " frames)")
    return pose_palette_clip(c, c.clip, frame)


def pose_palette_clip(c: Character, clip: List[Float32], frame: Int) raises -> List[Float32]:
    """pose_palette_frame for another clip of the same skeleton (10 values per joint per frame), e.g. one of c.motion."""
    var frames = len(clip) // (10 * c.joint_count)
    if frame < 0 or frame >= frames:
        raise Error("pose_palette_clip: frame " + String(frame) + " is outside the clip (" + String(frames) + " frames)")
    var locals = locals_at(clip, frame, c.joint_count)
    var ibm = palette_to_mats(c.ibm)
    var root = palette_to_mats(c.root)[0].copy()
    strip_root_xz(locals, root)
    return build_palette_root(locals, c.parents, ibm, root)


def pose_palette(c: Character, clock: Float64) raises -> List[Float32]:
    """The palette at a clock: the clip sampled at frame floor(clock * fps), looping."""
    return pose_palette_frame(c, Int(clock * Float64(c.fps)) % c.frames)


def blended_locals(clip: List[Float32], frame: Float64, joints: Int) raises -> List[Mat4]:
    """The clip's locals at a fractional frame: frames floor(frame) and the next one (the first again past the last, as
    a looping clip plays), translation and scale lerped, rotation nlerped along the shorter arc."""
    var frames = len(clip) // (10 * joints)
    if frames < 1 or frame < 0.0 or frame >= Float64(frames):
        raise Error("blended_locals: frame " + String(frame) + " is outside the clip (" + String(frames) + " frames)")
    var a = Int(frame)
    var b = (a + 1) % frames
    var u = Float32(frame - Float64(a))
    var mix = List[Float32](length=10 * joints, fill=0.0)
    for j in range(joints):
        var oa = (a * joints + j) * 10
        var ob = (b * joints + j) * 10
        var o = j * 10
        for k in range(3):
            mix[o + k] = clip[oa + k] + (clip[ob + k] - clip[oa + k]) * u
            mix[o + 7 + k] = clip[oa + 7 + k] + (clip[ob + 7 + k] - clip[oa + 7 + k]) * u
        var dot = Float32(0)
        for k in range(4):
            dot += clip[oa + 3 + k] * clip[ob + 3 + k]
        var sign = Float32(1) if dot >= 0 else Float32(-1)
        var n2 = Float32(0)
        for k in range(4):
            var q = clip[oa + 3 + k] + (sign * clip[ob + 3 + k] - clip[oa + 3 + k]) * u
            mix[o + 3 + k] = q
            n2 += q * q
        var inv = Float32(1) / sqrt(n2) if n2 > 0 else Float32(1)
        for k in range(4):
            mix[o + 3 + k] *= inv
    return locals_at(mix, 0, joints)


def pose_palette_blend(c: Character, clip: List[Float32], frame: Float64) raises -> List[Float32]:
    """pose_palette_clip at a fractional frame (blended_locals), so a pose drawn faster than the clip's fps moves every
    frame instead of holding a clip frame. A whole frame gives pose_palette_clip's palette exactly."""
    if frame == Float64(Int(frame)):
        return pose_palette_clip(c, clip, Int(frame))
    var locals = blended_locals(clip, frame, c.joint_count)
    var ibm = palette_to_mats(c.ibm)
    var root = palette_to_mats(c.root)[0].copy()
    strip_root_xz(locals, root)
    return build_palette_root(locals, c.parents, ibm, root)


def pose_palette_at(c: Character, clock: Float64) raises -> List[Float32]:
    """The palette at a clock, blended between the two clip frames around clock * fps (looping); pose_palette holds
    frame floor(clock * fps) instead."""
    var f = clock * Float64(c.fps)
    f = f - Float64(c.frames) * Float64(Int(f / Float64(c.frames)))
    if f < 0.0:
        f += Float64(c.frames)
    if f >= Float64(c.frames):
        f = 0.0
    return pose_palette_blend(c, c.clip, f)


def rest_palette(c: Character) raises -> List[Float32]:
    """The palette at the rest pose (the rest TRS, no clip): B1 applies it to the rest positions."""
    var locals = locals_at(c.rest, 0, c.joint_count)
    var ibm = palette_to_mats(c.ibm)
    var root = palette_to_mats(c.root)[0].copy()
    return build_palette_root(locals, c.parents, ibm, root)
