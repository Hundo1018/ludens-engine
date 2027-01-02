"""The built-in asset importers (ludens-engine #12): glTF meshes and WAV sounds, registered through `editor.ext.Importer`.

They are the first users of the importer registration point (#18): `ludens import` (#11) runs `BuiltinImporters`
through `editor.assets.AssetDb`, so a third-party importer is one more type in that list and nothing else changes.

`GlbImporter` (`.glb`) and `GltfImporter` (`.gltf`, buffers embedded as base64 `data:` URIs; an external `.bin` is an
error that names it) read every triangle primitive of every mesh, in mesh and primitive order, in the mesh's own
coordinates (node transforms are not applied). The artifact is an `.lmesh`: the draw mesh as read, plus a collision
mesh baked by ludens-core's `geometry.mesh_bake.bake_collision_mesh` (17.45: weld at 1e-5 of the bounding box
diagonal, repair, active edges; no simplification by default), so a level mesh is welded and repaired once at import and
not at every load.

Import settings (`MeshSettings`, from the asset's `<source>.import` sidecar; `ludens bake` re-imports what they change):

    weld_tol = 0.001            # absolute weld distance; default 1e-5 of the bounding-box diagonal
    simplify_tris = 5000        # collision triangle target (quadric edge collapse, 17.45; boundary vertices are
                                # pinned, so an open mesh can stop above it); default: no simplification
    simplify_error = 0.05       # largest collapse error in length units while simplifying; default: no limit
    active_angle_deg = 5        # crease angle above which an edge is active

The settings change the collision mesh only; the draw mesh is the file's.

`.lmesh`, little-endian: `LMSH`, u32 version = 1, u32 draw vertex count, u32 draw triangle count, u32 has-normals (0 or
1), u32 collision vertex count, u32 collision triangle count, u32[6] bake report (welded, degenerate removed, duplicate
removed, flipped, open edges, non-manifold edges); then f32 positions (3 per vertex), f32 normals (3 per vertex, when
present), u32 indices (3 per triangle), f32 collision positions, u32 collision indices, u8 active-edge flags (one per
collision triangle, bit k = edge k). `game/lmesh.mojo` (`read_lmesh`) reads it back at run time.

`WavImporter` (`.wav`): integer PCM, 8 / 16 / 24 / 32 bit, any channel count, to the engine's `.lsound` (48 kHz mono
int16, the format of `scripts/assets/convert_wav.py`, read by `app/audio_assets.mojo` and `shell/web/assets.mjs`). The
samples are computed the same way as that script (channels averaged, linear resampling, round half to even), so the
PCM is identical to the script's; the header's `name` is empty, since an artifact is named by its hash.

`Mp3Importer` (`.mp3`) and `FlacImporter` (`.flac`) keep the file compressed: the artifact is the source bytes, after
the container is checked (MP3: every frame header from the first to the end of the file, after an ID3v2 tag; FLAC: the
`fLaC` marker, a STREAMINFO block, the metadata chain and the first frame's sync code), so a broken file fails at import
and not when the game plays it. The game streams them through `app/audio_stream.mojo` (miniaudio's decoders); keeping
them compressed is the trade-off docs/audio-streaming.md measures (a 4 s FLAC 12.4x and an MP3 23.6x smaller than the
f32 clip, decoded per render block at 7 to 76 us). WAV, MP3 and FLAC take no settings.

Simulation caches: `CaptureImporter` (`.cap`, below) and, in editor/importer_simcache.mojo, `PointCacheImporter`
(`.ldpc`), `VdbImporter` (`.vdb`, one float grid picked) and `AbcImporter` (`.abc` from any tool, baked to ludens-core's
`AbcArchive`).

What a game reads itself in `GameMode.on_asset` (docs/game-look.md): `TextureImporter` (`.ltexture`), `AtlasImporter`
(`.latlas`), `TilemapImporter` (`.ltilemap`) and `CharacterImporter` (`.lcharacter`), which the asset scripts have written
already, and `DataImporter` (`.bin`, any bytes) are kept byte for byte; so is a converted sound (`SoundImporter`,
`.lsound`), which the game plays like one imported from a WAV. The starter pack (assets/starter/) is these five kinds.
`HdrImporter` (`.hdr`, a panorama brighter than white) makes an `.lenv` (game/env_map.mojo), with these settings:

    size = 512                  # texels across a face, a power of two 64 .. 1024; default: a quarter of the picture's width, at most 512
    turn = 90                   # degrees about the vertical; 0: the picture's middle is toward -z
    limit = 50                  # the brightest value kept; for a sun that a light of the game stands for; default 65408"""
from std.math import floor, sqrt
from std.math import pi
from editor.ext import Importer, ImporterRegistry
from editor.json_lite import JsonKind, JsonDoc, json_parse
from editor.importer_settings import Setting, no_settings, parse_settings, setting_number
from editor.importer_simcache import AbcImporter, PointCacheImporter, VdbImporter
from physics.capture import CaptureReader
from geometry.mesh_bake import bake_collision_mesh
from geometry.vec import Real
from game.lmesh import LMESH_VERSION
from game.env_map import MAX_ENV_SIZE, MIN_ENV_SIZE, RGB9E5_MAX, env_map
from game.hdr_image import read_hdr
from game.ltexture import parse_ltexture
from game.sprite_atlas import parse_latlas
from game.tilemap import check_ltilemap
from app.assets import check_lcharacter

comptime MAX_TRIANGLES = 50_000_000


# ------------------------------------------------------------------ bytes

def _u32_at(b: List[UInt8], off: Int) raises -> Int:
    if off < 0 or off + 4 > len(b):
        raise Error("read past the end (offset " + String(off) + ", " + String(len(b)) + " bytes)")
    return Int(b[off]) | (Int(b[off + 1]) << 8) | (Int(b[off + 2]) << 16) | (Int(b[off + 3]) << 24)


def _u16_at(b: List[UInt8], off: Int) -> Int:
    return Int(b[off]) | (Int(b[off + 1]) << 8)


def _f32_at(b: List[UInt8], off: Int) -> Float32:
    var u = UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24)
    return Pointer(to=u).unsafe_bitcast[Float32]()[]


def _put_u32(mut out: List[UInt8], v: Int):
    out.append(UInt8(v & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 24) & 0xFF))


def _put_f32(mut out: List[UInt8], f: Float32):
    _put_u32(out, Int(_f32_bits(f)))


def _f32_bits(f: Float32) -> UInt32:
    var x = f
    return Pointer(to=x).unsafe_bitcast[UInt32]()[]


def _b64_val(c: UInt8) -> Int:
    if c >= 65 and c <= 90:
        return Int(c) - 65
    if c >= 97 and c <= 122:
        return Int(c) - 71
    if c >= 48 and c <= 57:
        return Int(c) + 4
    if c == 43 or c == 45:
        return 62
    if c == 47 or c == 95:
        return 63
    return -1


def base64_decode(text: String) raises -> List[UInt8]:
    """Standard or URL-safe base64; `=` padding optional, whitespace not allowed."""
    var out = List[UInt8]()
    var acc = 0
    var bits = 0
    for c in text.as_bytes():
        if c == 61:
            break
        var v = _b64_val(c)
        if v < 0:
            raise Error("bad base64 character")
        acc = (acc << 6) | v
        bits += 6
        if bits >= 8:
            bits -= 8
            out.append(UInt8((acc >> bits) & 0xFF))
            acc &= (1 << bits) - 1
    return out^


# ------------------------------------------------------------------- glTF

comptime GLB_MAGIC = 0x46546C67  # "glTF"
comptime CHUNK_JSON = 0x4E4F534A


@fieldwise_init
struct MeshData(Movable):
    """What the glTF importers read: positions (3 per vertex), normals (empty or 3 per vertex), indices (3 per
    triangle)."""
    var pos: List[Float32]
    var nrm: List[Float32]
    var idx: List[Int]


def _component_size(ct: Int) raises -> Int:
    if ct == 5120 or ct == 5121:
        return 1
    if ct == 5122 or ct == 5123:
        return 2
    if ct == 5125 or ct == 5126:
        return 4
    raise Error("unknown accessor componentType " + String(ct))


def _type_count(t: String) raises -> Int:
    if t == "SCALAR":
        return 1
    if t == "VEC2":
        return 2
    if t == "VEC3":
        return 3
    if t == "VEC4":
        return 4
    if t == "MAT4":
        return 16
    raise Error("unknown accessor type `" + t + "`")


def _accessor_span(doc: JsonDoc, buffers: List[List[UInt8]], acc_i: Int) raises -> Tuple[Int, Int, Int, Int, Int, Int]:
    """(buffer index, byte offset of element 0, stride, count, componentType, components) of accessor `acc_i`, every
    element checked to lie inside its buffer."""
    var acc = doc.at(doc.get(0, "accessors"), acc_i)
    if acc < 0:
        raise Error("accessor " + String(acc_i) + " does not exist")
    if doc.get(acc, "sparse") >= 0:
        raise Error("accessor " + String(acc_i) + ": sparse accessors are not supported")
    var view_i = doc.int_of(acc, "bufferView", -1)
    if view_i < 0:
        raise Error("accessor " + String(acc_i) + " has no bufferView")
    var view = doc.at(doc.get(0, "bufferViews"), view_i)
    if view < 0:
        raise Error("bufferView " + String(view_i) + " does not exist")
    var buf = doc.int_of(view, "buffer", 0)
    if buf >= len(buffers):
        raise Error("bufferView " + String(view_i) + " names buffer " + String(buf) + ", which does not exist")
    var ct = doc.int_of(acc, "componentType", 0)
    var nc = _type_count(doc.str_of(acc, "type"))
    var elem = _component_size(ct) * nc
    var stride = doc.int_of(view, "byteStride", 0)
    if stride == 0:
        stride = elem
    if stride < elem or stride > 252:
        raise Error("bufferView " + String(view_i) + ": byteStride " + String(stride) + " is outside " + String(elem) + " .. 252")
    var count = doc.int_of(acc, "count", 0)
    # Every bound is checked by subtraction, never by multiplying a count from the file: a count of 2^61 times a stride
    # of 12 wraps past 2^63 and would pass a check written as `start + (count - 1) * stride + elem <= end` (#12).
    var blen = len(buffers[buf])
    var view_off = doc.int_of(view, "byteOffset", 0)
    var view_len = doc.int_of(view, "byteLength", 0)
    if view_off > blen or view_len > blen - view_off:
        raise Error("bufferView " + String(view_i) + " runs past the end of buffer " + String(buf) + " (" + String(blen) + " bytes)")
    var acc_off = doc.int_of(acc, "byteOffset", 0)
    if count > 0 and (acc_off > view_len or view_len - acc_off < elem or count - 1 > (view_len - acc_off - elem) // stride):
        raise Error("accessor " + String(acc_i) + " runs past the end of its buffer")
    var start = view_off + acc_off
    return (buf, start, stride, count, ct, nc)


def _read_floats(doc: JsonDoc, buffers: List[List[UInt8]], acc_i: Int, want: Int, mut out: List[Float32]) raises -> Int:
    var s = _accessor_span(doc, buffers, acc_i)
    if s[4] != 5126 or s[5] != want:
        raise Error("accessor " + String(acc_i) + " must be float with " + String(want) + " components")
    ref b = buffers[s[0]]
    for i in range(s[3]):
        for k in range(want):
            out.append(_f32_at(b, s[1] + i * s[2] + 4 * k))
    return s[3]


def _read_indices(doc: JsonDoc, buffers: List[List[UInt8]], acc_i: Int, base: Int, nverts: Int, mut out: List[Int]) raises:
    var s = _accessor_span(doc, buffers, acc_i)
    if s[5] != 1 or (s[4] != 5121 and s[4] != 5123 and s[4] != 5125):
        raise Error("index accessor " + String(acc_i) + " must be unsigned SCALAR")
    if s[3] % 3 != 0:
        raise Error("index accessor " + String(acc_i) + " has " + String(s[3]) + " indices, not a multiple of 3")
    ref b = buffers[s[0]]
    for i in range(s[3]):
        var o = s[1] + i * s[2]
        var v = Int(b[o]) if s[4] == 5121 else (_u16_at(b, o) if s[4] == 5123 else _u32_at(b, o))
        if v >= nverts:
            raise Error("index " + String(v) + " >= vertex count " + String(nverts) + " (accessor " + String(acc_i) + ")")
        out.append(base + v)


def gltf_meshes(doc: JsonDoc, buffers: List[List[UInt8]]) raises -> MeshData:
    """Every triangle primitive (mode 4, or no mode) of every mesh, concatenated. Normals are kept only when every
    primitive has them."""
    var md = MeshData(List[Float32](), List[Float32](), List[Int]())
    var all_normals = True
    var meshes = doc.get(0, "meshes")
    if doc.length(meshes) == 0:
        raise Error("the file has no meshes")
    for m in range(doc.length(meshes)):
        var prims = doc.get(doc.at(meshes, m), "primitives")
        for p in range(doc.length(prims)):
            var prim = doc.at(prims, p)
            if doc.int_of(prim, "mode", 4) != 4:
                continue
            var attrs = doc.get(prim, "attributes")
            var pos_i = doc.int_of(attrs, "POSITION", -1)
            if pos_i < 0:
                raise Error("mesh " + String(m) + " primitive " + String(p) + " has no POSITION")
            var base = len(md.pos) // 3
            var n = _read_floats(doc, buffers, pos_i, 3, md.pos)
            var nrm_i = doc.int_of(attrs, "NORMAL", -1)
            if nrm_i >= 0 and all_normals:
                _ = _read_floats(doc, buffers, nrm_i, 3, md.nrm)
            else:
                all_normals = False
            var ind_i = doc.int_of(prim, "indices", -1)
            if ind_i >= 0:
                _read_indices(doc, buffers, ind_i, base, n, md.idx)
            else:
                if n % 3 != 0:
                    raise Error("mesh " + String(m) + " primitive " + String(p) + ": " + String(n) + " vertices without indices, not a multiple of 3")
                for i in range(n):
                    md.idx.append(base + i)
            if len(md.idx) // 3 > MAX_TRIANGLES:
                raise Error("more than " + String(MAX_TRIANGLES) + " triangles")
    if not all_normals:
        md.nrm = List[Float32]()
    if len(md.idx) == 0:
        raise Error("the file has no triangles")
    return md^


def parse_glb(data: List[UInt8]) raises -> MeshData:
    if len(data) < 12 or _u32_at(data, 0) != GLB_MAGIC:
        raise Error("not a glTF binary (no `glTF` magic)")
    if _u32_at(data, 4) != 2:
        raise Error("glTF version " + String(_u32_at(data, 4)) + ", only 2 is read")
    if _u32_at(data, 8) != len(data):
        raise Error("header length " + String(_u32_at(data, 8)) + " != file size " + String(len(data)))
    var off = 12
    var json = List[UInt8]()
    var bin = List[UInt8]()
    var have_json = False
    while off + 8 <= len(data):
        var clen = _u32_at(data, off)
        var ctype = _u32_at(data, off + 4)
        if off + 8 + clen > len(data):
            raise Error("chunk at byte " + String(off) + " runs past the end")
        var body = List[UInt8](capacity=clen)
        for k in range(clen):
            body.append(data[off + 8 + k])
        if ctype == CHUNK_JSON and not have_json:
            json = body^
            have_json = True
        elif ctype == 0x004E4942 and len(bin) == 0:
            bin = body^
        off += 8 + clen
    if not have_json:
        raise Error("no JSON chunk")
    var doc = json_parse(json^)
    var buffers = List[List[UInt8]]()
    var bl = doc.get(0, "buffers")
    for i in range(doc.length(bl)):
        var uri = doc.str_of(doc.at(bl, i), "uri")
        if i == 0 and uri.byte_length() == 0:
            buffers.append(bin.copy())
        else:
            buffers.append(_uri_bytes(uri, i))
    return gltf_meshes(doc, buffers)


def _uri_bytes(uri: String, i: Int) raises -> List[UInt8]:
    if not uri.startswith("data:"):
        raise Error("buffer " + String(i) + " is the external file `" + uri + "`: import a .glb, or embed the buffer as a data: URI")
    var comma = uri.find(",").or_else(0)  # 0 cannot be: the URI starts with `data:`
    if comma == 0 or ";base64" not in uri or uri.find(";base64").value() > comma:
        raise Error("buffer " + String(i) + ": only base64 data: URIs are read")
    return base64_decode(String(uri[byte = comma + 1 :]))


def parse_gltf(data: List[UInt8]) raises -> MeshData:
    var doc = json_parse(data.copy())
    var buffers = List[List[UInt8]]()
    var bl = doc.get(0, "buffers")
    for i in range(doc.length(bl)):
        buffers.append(_uri_bytes(doc.str_of(doc.at(bl, i), "uri"), i))
    return gltf_meshes(doc, buffers)



# --------------------------------------------------------------- settings


struct MeshSettings(Copyable, Movable):
    var weld_tol: Float64  # < 0: 1e-5 of the bounding-box diagonal
    var simplify_tris: Int  # < 0: no simplification
    var simplify_error: Float64
    var active_angle_deg: Float64

    def __init__(out self):
        self.weld_tol = -1.0
        self.simplify_tris = -1
        self.simplify_error = 1e30
        self.active_angle_deg = 5.0

    @staticmethod
    def parse(text: String) raises -> MeshSettings:
        var m = MeshSettings()
        for st in parse_settings(text):
            if st.key == "weld_tol":
                m.weld_tol = setting_number(st, 0.0, 1e6)
            elif st.key == "simplify_tris":
                var v = setting_number(st, 1.0, Float64(MAX_TRIANGLES))
                if v != floor(v):
                    raise Error("settings line " + String(st.line) + ": `simplify_tris` must be a whole number, got `" + st.value + "`")
                m.simplify_tris = Int(v)
            elif st.key == "simplify_error":
                m.simplify_error = setting_number(st, 0.0, 1e30)
            elif st.key == "active_angle_deg":
                m.active_angle_deg = setting_number(st, 0.0, 180.0)
            else:
                raise Error("settings line " + String(st.line) + ": unknown key `" + st.key + "` (mesh settings: weld_tol, simplify_tris, simplify_error, active_angle_deg)")
        return m^


def lmesh_from(md: MeshData, settings: MeshSettings = MeshSettings()) raises -> List[UInt8]:
    """Bake the collision mesh with `settings` and write the `.lmesh` bytes."""
    var nv = len(md.pos) // 3
    var verts = List[Real](capacity=len(md.pos))
    var lo = SIMD[DType.float64, 4](1e300)
    var hi = SIMD[DType.float64, 4](-1e300)
    for i in range(nv):
        for k in range(3):
            var v = Float64(md.pos[3 * i + k])
            if v != v or v > 1e30 or v < -1e30:
                raise Error("vertex " + String(i) + " is not a finite position within 1e30 (" + String(v) + ")")
            verts.append(Real(v))
            lo[k] = min(lo[k], v)
            hi[k] = max(hi[k], v)
    var d = hi - lo
    var diag = sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])
    var tol = Real(diag * 1e-5) if diag > 0 else Real(1e-6)
    if settings.weld_tol >= 0:
        tol = Real(settings.weld_tol)
    var angle = Real(settings.active_angle_deg * pi / 180.0)
    var baked = bake_collision_mesh(verts, md.idx, tol, settings.simplify_tris, Real(settings.simplify_error), angle)
    var out = List[UInt8]()
    for c in "LMSH".as_bytes():
        out.append(c)
    _put_u32(out, LMESH_VERSION)
    _put_u32(out, nv)
    _put_u32(out, len(md.idx) // 3)
    _put_u32(out, 1 if len(md.nrm) > 0 else 0)
    _put_u32(out, len(baked.verts) // 3)
    _put_u32(out, baked.ntri())
    ref r = baked.report
    _put_u32(out, r.welded)
    _put_u32(out, r.degenerate_removed)
    _put_u32(out, r.duplicate_removed)
    _put_u32(out, r.flipped)
    _put_u32(out, r.open_edges)
    _put_u32(out, r.nonmanifold_edges)
    for f in md.pos:
        _put_f32(out, f)
    for f in md.nrm:
        _put_f32(out, f)
    for i in md.idx:
        _put_u32(out, i)
    for v in baked.verts:
        _put_f32(out, Float32(v))
    for i in baked.idx:
        _put_u32(out, i)
    for a in baked.active:
        out.append(a)
    return out^


struct GlbImporter(Importer):
    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "glb"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        return lmesh_from(parse_glb(data), MeshSettings.parse(settings))


struct GltfImporter(Importer):
    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "gltf"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        return lmesh_from(parse_gltf(data), MeshSettings.parse(settings))


# -------------------------------------------------------------------- WAV

comptime LSOUND_RATE = 48000


def _round_half_even(x: Float64) -> Float64:
    var r = floor(x)
    var d = x - r
    if d > 0.5:
        return r + 1.0
    if d < 0.5:
        return r
    return r + 1.0 if (Int(r) % 2) != 0 else r


def _micro_text(x: Float64) -> String:
    """x rounded to 6 decimals, written the way Python's json writes round(x, 6): `0.5`, `1.0`, `0.123457`."""
    var micro = Int(_round_half_even(x * 1e6))
    var whole = micro // 1000000
    var frac = String(micro % 1000000)
    while frac.byte_length() < 6:
        frac = String("0", frac)
    while frac.byte_length() > 1 and frac.endswith("0"):
        var cut = String(frac[byte = : frac.byte_length() - 1])
        frac = cut^
    return String(whole) + "." + frac


def wav_to_lsound(data: List[UInt8]) raises -> List[UInt8]:
    if len(data) < 12 or data[0] != 82 or data[1] != 73 or data[2] != 70 or data[3] != 70 or data[8] != 87 or data[9] != 65 or data[10] != 86 or data[11] != 69:
        raise Error("not a RIFF WAVE file")
    var off = 12
    var fmt_at = -1
    var data_at = -1
    var data_len = 0
    while off + 8 <= len(data):
        var clen = _u32_at(data, off + 4)
        var id = String(unsafe_from_utf8=data[off : off + 4])
        if id == "fmt ":
            fmt_at = off + 8
        elif id == "data":
            data_at = off + 8
            data_len = min(clen, len(data) - data_at)
        off += 8 + clen + (clen & 1)
    if fmt_at < 0 or fmt_at + 16 > len(data):
        raise Error("no fmt chunk")
    if data_at < 0:
        raise Error("no data chunk")
    var tag = _u16_at(data, fmt_at)
    var ch = _u16_at(data, fmt_at + 2)
    var rate = _u32_at(data, fmt_at + 4)
    var bits = _u16_at(data, fmt_at + 14)
    if tag == 0xFFFE and fmt_at + 26 <= len(data):
        tag = _u16_at(data, fmt_at + 24)
    if tag != 1:
        raise Error("only integer PCM is read (format tag " + String(tag) + ")")
    if ch < 1 or rate < 1:
        raise Error("bad channel count or rate")
    var width = bits // 8
    if width < 1 or width > 4 or bits % 8 != 0:
        raise Error("unsupported sample width " + String(bits) + " bits")
    var frames = data_len // (width * ch)
    var vals = List[Float64](capacity=frames)
    for f in range(frames):
        var s = 0.0
        for c in range(ch):
            var o = data_at + (f * ch + c) * width
            var v: Float64
            if width == 1:
                v = (Float64(Int(data[o])) - 128.0) / 128.0
            elif width == 2:
                var u = _u16_at(data, o)
                v = Float64(u - 65536 if u >= 32768 else u) / 32768.0
            elif width == 3:
                var u = Int(data[o]) | (Int(data[o + 1]) << 8) | (Int(data[o + 2]) << 16)
                v = Float64(u - 16777216 if u >= 8388608 else u) / 8388608.0
            else:
                var u = _u32_at(data, o)
                v = Float64(u - 4294967296 if u >= 2147483648 else u) / 2147483648.0
            s = s + v if c > 0 else v
        vals.append(s / Float64(ch) if ch > 1 else s)
    var peak = 0.0
    for v in vals:
        peak = max(peak, abs(v))
    # linear resampling to 48 kHz, as scripts/assets/convert_wav.py resample()
    var res = List[Float64]()
    if rate == LSOUND_RATE or len(vals) == 0:
        res = vals.copy()
    else:
        var n_out = Int(_round_half_even(Float64(len(vals)) * Float64(LSOUND_RATE) / Float64(rate)))
        var step = Float64(rate) / Float64(LSOUND_RATE)
        var last = len(vals) - 1
        for i in range(n_out):
            var pos = Float64(i) * step
            var k = Int(pos)
            if k >= last:
                res.append(vals[last])
                continue
            var frac = pos - Float64(k)
            res.append(vals[k] + (vals[k + 1] - vals[k]) * frac)
    var header = (
        "{\"name\":\"\",\"rate\":" + String(LSOUND_RATE) + ",\"channels\":1,\"frames\":" + String(len(res))
        + ",\"source_rate\":" + String(rate) + ",\"source_frames\":" + String(frames) + ",\"peak\":" + _micro_text(peak) + "}"
    )
    var out = List[UInt8]()
    for c in "LSND".as_bytes():
        out.append(c)
    _put_u32(out, 1)
    _put_u32(out, header.byte_length())
    for c in header.as_bytes():
        out.append(c)
    for v in res:
        var x = max(-1.0, min(1.0, v))
        var q = Int(_round_half_even(x * 32767.0))
        var u = q + 65536 if q < 0 else q
        out.append(UInt8(u & 0xFF))
        out.append(UInt8((u >> 8) & 0xFF))
    return out^


struct WavImporter(Importer):
    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "wav"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a WAV")
        return wav_to_lsound(data)


# -------------------------------------------------------------- MP3, FLAC

comptime _MP3_KBPS_V1_L3 = (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0)
comptime _MP3_KBPS_V2_L3 = (0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0)


@fieldwise_init
struct AudioInfo(Copyable, Movable):
    var rate: Int
    var channels: Int
    var frames: Int  # PCM frames (per channel); FLAC: 0 when STREAMINFO says unknown
    var blocks: Int  # MP3 frames, FLAC metadata blocks


def _mp3_frame(b: List[UInt8], o: Int) -> Tuple[Int, Int, Int, Int]:
    """(frame bytes, sample rate, channels, samples per frame) of the MPEG audio layer III header at `o`; bytes 0
    when it is not one."""
    if o + 4 > len(b) or b[o] != 0xFF or (b[o + 1] & 0xE0) != 0xE0:
        return (0, 0, 0, 0)
    var ver = Int((b[o + 1] >> 3) & 3)  # 0: MPEG 2.5, 2: MPEG 2, 3: MPEG 1
    var layer = Int((b[o + 1] >> 1) & 3)  # 1: layer III
    var bri = Int(b[o + 2] >> 4)
    var sri = Int((b[o + 2] >> 2) & 3)
    var pad = Int((b[o + 2] >> 1) & 1)
    if ver == 1 or layer != 1 or bri == 0 or bri == 15 or sri == 3:
        return (0, 0, 0, 0)
    var base = 44100 if sri == 0 else (48000 if sri == 1 else 32000)
    var rate = base if ver == 3 else (base // 2 if ver == 2 else base // 4)
    var kbps: Int
    var spf: Int
    if ver == 3:
        comptime t = _MP3_KBPS_V1_L3
        kbps = 0
        comptime for k in range(16):
            if k == bri:
                kbps = t[k]
        spf = 1152
    else:
        comptime t2 = _MP3_KBPS_V2_L3
        kbps = 0
        comptime for k in range(16):
            if k == bri:
                kbps = t2[k]
        spf = 576
    var size = (spf // 8) * kbps * 1000 // rate + pad
    var ch = 1 if (b[o + 3] >> 6) == 3 else 2
    return (size, rate, ch, spf)


def check_mp3(b: List[UInt8]) raises -> AudioInfo:
    """Walk every frame header from the first to the end of the file (after an ID3v2 tag; an ID3v1 tag may end it)."""
    var o = 0
    if len(b) >= 10 and b[0] == 73 and b[1] == 68 and b[2] == 51:  # "ID3"
        var sz = (Int(b[6] & 0x7F) << 21) | (Int(b[7] & 0x7F) << 14) | (Int(b[8] & 0x7F) << 7) | Int(b[9] & 0x7F)
        o = 10 + sz + (10 if (b[5] & 0x10) != 0 else 0)
    var first = _mp3_frame(b, o)
    if first[0] == 0:
        raise Error("not an MP3: no MPEG layer III frame header at byte " + String(o))
    var n = 0
    var frames = 0
    while o < len(b):
        if len(b) - o == 128 and b[o] == 84 and b[o + 1] == 65 and b[o + 2] == 71:  # "TAG": ID3v1
            break
        var f = _mp3_frame(b, o)
        if f[0] == 0:
            raise Error("MP3 frame " + String(n) + " at byte " + String(o) + ": no frame header")
        if f[1] != first[1] or f[2] != first[2]:
            raise Error("MP3 frame " + String(n) + " at byte " + String(o) + ": the rate or channels change")
        if o + f[0] > len(b):
            raise Error("MP3 frame " + String(n) + " at byte " + String(o) + ": truncated (" + String(len(b) - o) + " of " + String(f[0]) + " bytes)")
        o += f[0]
        n += 1
        frames += f[3]
    return AudioInfo(first[1], first[2], frames, n)


def check_flac(b: List[UInt8]) raises -> AudioInfo:
    """The `fLaC` marker, STREAMINFO first, every metadata block inside the file, then a frame sync code."""
    if len(b) < 4 or b[0] != 102 or b[1] != 76 or b[2] != 97 or b[3] != 67:
        raise Error("not a FLAC: no fLaC marker")
    if len(b) < 42:
        raise Error("FLAC: " + String(len(b)) + " bytes is too short for a STREAMINFO block")
    if (b[4] & 0x7F) != 0 or Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7]) != 34:
        raise Error("FLAC: the first metadata block is not a 34-byte STREAMINFO")
    var si = 8
    var rate = (Int(b[si + 10]) << 12) | (Int(b[si + 11]) << 4) | Int(b[si + 12] >> 4)
    var ch = Int((b[si + 12] >> 1) & 7) + 1
    var total = (Int(b[si + 13] & 0x0F) << 32) | (Int(b[si + 14]) << 24) | (Int(b[si + 15]) << 16) | (Int(b[si + 16]) << 8) | Int(b[si + 17])
    if rate == 0 or rate > 655350:
        raise Error("FLAC: STREAMINFO sample rate " + String(rate))
    var o = 4
    var blocks = 0
    while True:
        if o + 4 > len(b):
            raise Error("FLAC: metadata block " + String(blocks) + " runs past the end of the file")
        var last = (b[o] & 0x80) != 0
        var size = Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
        o += 4 + size
        blocks += 1
        if o > len(b):
            raise Error("FLAC: metadata block " + String(blocks - 1) + " runs past the end of the file")
        if last:
            break
    if o + 2 > len(b) or b[o] != 0xFF or (b[o + 1] & 0xFE) != 0xF8:
        raise Error("FLAC: no frame sync code after the metadata (byte " + String(o) + ")")
    return AudioInfo(rate, ch, total, blocks)


struct Mp3Importer(Importer):
    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "mp3"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "an MP3")
        _ = check_mp3(data)
        return data.copy()


struct FlacImporter(Importer):
    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "flac"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a FLAC")
        _ = check_flac(data)
        return data.copy()


# ------------------------------------------------------------------ simulation caches (physics captures)

comptime _CAP_HEADER = 32  # magic, version, key_every, frame count: 8 bytes each (ludens-core physics/capture.mojo)


def _u64_at(b: List[UInt8], off: Int) raises -> Int:
    """8 bytes little endian as an Int; a value of 2^63 or more comes out negative, which every caller refuses."""
    if off < 0 or off > len(b) - 8:
        raise Error("read past the end (offset " + String(off) + ", " + String(len(b)) + " bytes)")
    var u = UInt64(0)
    for k in range(8):
        u |= UInt64(b[off + k]) << UInt64(8 * k)
    return Int(u)


@fieldwise_init
struct CaptureInfo(Copyable, Movable):
    var frames: Int
    var keyframes: Int
    var key_every: Int


def check_capture(b: List[UInt8]) raises -> CaptureInfo:
    """Walk a physics capture's layout (`ludens capture`, ludens-core `physics.capture`) before anything is decoded:
    every count and length is checked against the bytes that are left, by subtraction, so a count of 2^62 is an error
    here and not an allocation of 2^62 frames in `CaptureReader`. The frames themselves are not decoded: ludens-core's
    `CaptureReader.frame` trusts the body slot and contact counts inside a delta (a damaged slot of 2^40 grows a list to
    2^40 entries), so decoding a damaged file here would crash the import; that check belongs in ludens-core."""
    if len(b) < _CAP_HEADER + 8:
        raise Error("capture: " + String(len(b)) + " bytes, shorter than its header")
    var nf = _u64_at(b, 24)
    if nf <= 0 or nf > (len(b) - _CAP_HEADER - 8) // 8:
        raise Error("capture: frame count " + String(nf) + " does not fit in " + String(len(b)) + " bytes")
    var at = _CAP_HEADER
    for k in range(nf):
        var ln = _u64_at(b, at)
        if ln < 0 or ln > len(b) - at - 8:
            raise Error("capture: frame " + String(k) + " (" + String(ln) + " bytes at byte " + String(at) + ") runs past the end")
        at += 8 + ln
    var nk = _u64_at(b, at)
    at += 8
    if nk < 0 or nk > (len(b) - at) // 16:
        raise Error("capture: keyframe count " + String(nk) + " does not fit in the bytes left")
    for k in range(nk):
        var fi = _u64_at(b, at)
        var ln = _u64_at(b, at + 8)
        if fi < 0 or fi >= nf:
            raise Error("capture: keyframe " + String(k) + " names frame " + String(fi) + " of " + String(nf))
        if ln < 0 or ln > len(b) - at - 16:
            raise Error("capture: keyframe " + String(k) + " runs past the end")
        at += 16 + ln
    if at != len(b):
        raise Error("capture: " + String(len(b) - at) + " bytes after the last keyframe")
    var rd = CaptureReader(b.copy())  # magic and version
    return CaptureInfo(nf, nk, rd.key_every)


struct CaptureImporter(Importer):
    """A physics capture (`.cap`, `ludens capture`) as a simulation cache (#12): its layout checked (`check_capture`),
    kept byte for byte (a replay reads it as written)."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "cap"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a capture")
        _ = check_capture(data)
        return data.copy()


struct TextureImporter(Importer):
    """A texture with its mip levels (`.ltexture`): read once, kept byte for byte."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "ltexture"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a texture")
        _ = parse_ltexture(data)
        return data.copy()


struct AtlasImporter(Importer):
    """A sprite atlas (`.latlas`, `scripts/assets/pack_atlas.py`): read once, kept byte for byte."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "latlas"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a sprite atlas")
        _ = parse_latlas(data)
        return data.copy()


struct TilemapImporter(Importer):
    """A tilemap (`.ltilemap`, `scripts/assets/convert_tilemap.py`): read once, kept byte for byte."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "ltilemap"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a tilemap")
        check_ltilemap(data)
        return data.copy()


struct CharacterImporter(Importer):
    """A skinned mesh with its clips (`.lcharacter`, `scripts/assets/convert_glb.py`): checked once, kept byte for byte."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "lcharacter"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a character")
        check_lcharacter(data)
        return data.copy()


struct SoundImporter(Importer):
    """A converted sound (`.lsound`, 48000 Hz mono): checked once, kept byte for byte."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "lsound"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a converted sound")
        check_lsound(data)
        return data.copy()


def check_lsound(data: List[UInt8]) raises:
    """Raises unless it is an `.lsound` (magic, version, header length, JSON header, int16 frames) the mixer takes."""
    if len(data) < 12 or data[0] != UInt8(76) or data[1] != UInt8(83) or data[2] != UInt8(78) or data[3] != UInt8(68):
        raise Error("lsound: bad magic (want LSND)")
    var start = 12 + _u32_at(data, 8)
    if start > len(data):
        raise Error("lsound: the header is longer than the file")
    if _u32_at(data, 4) != 1:
        raise Error("lsound: version " + String(_u32_at(data, 4)) + ", this reader knows 1")
    var doc = json_parse(List[UInt8](data[12:start]))
    if doc.int_of(0, "rate", 0) != 48000 or doc.int_of(0, "channels", 0) != 1:
        raise Error("lsound: not 48000 Hz mono")
    if start == len(data) or doc.int_of(0, "frames", 0) * 2 != len(data) - start:
        raise Error("lsound: " + String(len(data) - start) + " bytes of samples, two for each of " + String(doc.int_of(0, "frames", 0)) + " frames")


struct HdrImporter(Importer):
    """A photo of the surroundings (`.hdr`, twice as wide as high) to the sky, reflections and ambient light of an `.lenv`."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "hdr"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        var size = 0
        var turn = 0.0
        var limit = Float64(RGB9E5_MAX)
        for st in parse_settings(settings):
            if st.key == "size":
                var v = setting_number(st, Float64(MIN_ENV_SIZE), Float64(MAX_ENV_SIZE))
                size = Int(v)
                if Float64(size) != v or size & (size - 1) != 0:
                    raise Error("settings line " + String(st.line) + ": `size` must be a power of two, got `" + st.value + "`")
            elif st.key == "turn":
                turn = setting_number(st, -360.0, 360.0)
            elif st.key == "limit":
                limit = setting_number(st, 0.001, Float64(RGB9E5_MAX))
            else:
                raise Error("settings line " + String(st.line) + ": unknown key `" + st.key + "` (environment settings: size, turn, limit)")
        var im = read_hdr(data)
        if size == 0:
            size = MIN_ENV_SIZE
            while size * 8 <= im.width and size < 512:
                size *= 2
        return env_map(im, size, turn, Float32(limit)).bytes()


struct DataImporter(Importer):
    """A game's own file (`.bin`): kept byte for byte, only the game knows what it holds."""

    def __init__(out self):
        pass

    @staticmethod
    def extension() -> String:
        return "bin"

    def import_file(self, data: List[UInt8], settings: String) raises -> List[UInt8]:
        no_settings(settings, "a data file")
        if len(data) == 0:
            raise Error("data file: it is empty")
        return data.copy()


comptime BuiltinImporters = ImporterRegistry[
    GlbImporter, GltfImporter, WavImporter, Mp3Importer, FlacImporter, CaptureImporter, PointCacheImporter, VdbImporter, AbcImporter, TextureImporter, AtlasImporter, TilemapImporter, CharacterImporter, SoundImporter, HdrImporter, DataImporter
]
"""The importers `ludens import` runs (#12), in registration order; a project's importer is one more type here."""


def artifact_kind(path: String) -> String:
    """The file extension an artifact of `path` gets in the import directory and in a build."""
    var p = path.lower()
    if p.endswith(".glb") or p.endswith(".gltf"):
        return "lmesh"
    if p.endswith(".wav"):
        return "lsound"
    if p.endswith(".mp3"):
        return "mp3"
    if p.endswith(".flac"):
        return "flac"
    if p.endswith(".cap"):
        return "cap"
    if p.endswith(".ldpc"):
        return "ldpc"
    if p.endswith(".vdb"):
        return "vdb"
    if p.endswith(".abc"):
        return "abc"
    if p.endswith(".ltexture"):
        return "ltexture"
    if p.endswith(".latlas"):
        return "latlas"
    if p.endswith(".ltilemap"):
        return "ltilemap"
    if p.endswith(".lcharacter"):
        return "lcharacter"
    if p.endswith(".lsound"):
        return "lsound"
    if p.endswith(".hdr"):
        return "lenv"
    return "bin"
