"""Reading glTF (ludens-engine #12, #312): a `.glb` or `.gltf` to plain buffers, and its triangles for the mesh importers.

`read_glb` / `read_gltf` give a `GltfFile`: the JSON document and the bytes of its buffers. They undo the compression
extensions, so nothing after them knows a file was compressed:

    EXT_meshopt_compression, KHR_meshopt_compression    each compressed bufferView decoded (editor/importer_meshopt.mojo)
    KHR_draco_mesh_compression                          each primitive decoded, its accessors pointed at the result
                                                        (editor/importer_draco.mojo)

An extension in `extensionsRequired` that this reader does not know is an error that names it; the ones about materials,
textures and lights are let through, since only the geometry is read.

`gltf_meshes` concatenates every triangle primitive of every mesh. Float positions stay in the mesh's own coordinates
(node transforms are not applied) unless the caller asks for `place`. Whole-number positions (`KHR_mesh_quantization`, what gltfpack writes) have their
scale in the nodes, so those meshes are placed by them: one copy for each node that shows the mesh, in the coordinates of
the scene; a skinned one is placed by its joints at rest.

`write_glb` writes the plain file again, for a converter outside this program: `core gltf-expand <in> <out.glb>`, which
scripts/assets/convert_glb.py runs on a compressed character."""
from std.math import sqrt
from editor.importer_draco import DT_FLOAT32, DracoAttribute, draco_decode
from editor.importer_meshopt import meshopt_decode
from editor.json_lite import JsonDoc, JsonKind, json_parse, json_write

comptime MAX_TRIANGLES = 50_000_000
comptime GLB_MAGIC = 0x46546C67  # "glTF"
comptime CHUNK_JSON = 0x4E4F534A
comptime CHUNK_BIN = 0x004E4942


def _u32_at(b: List[UInt8], off: Int) raises -> Int:
    if off < 0 or off + 4 > len(b):
        raise Error("read past the end (offset " + String(off) + ", " + String(len(b)) + " bytes)")
    return Int(b[off]) | (Int(b[off + 1]) << 8) | (Int(b[off + 2]) << 16) | (Int(b[off + 3]) << 24)


def _u16_at(b: List[UInt8], off: Int) -> Int:
    return Int(b[off]) | (Int(b[off + 1]) << 8)


def _f32_at(b: List[UInt8], off: Int) -> Float32:
    var u = UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24)
    return Pointer(to=u).unsafe_bitcast[Float32]()[]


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


@fieldwise_init
struct MeshData(Movable):
    """What the glTF importers read: positions (3 per vertex), normals (empty or 3 per vertex), indices (3 per
    triangle)."""
    var pos: List[Float32]
    var nrm: List[Float32]
    var idx: List[Int]


struct GltfFile(Movable):
    var doc: JsonDoc
    var buffers: List[List[UInt8]]

    def __init__(out self, var doc: JsonDoc):
        self.doc = doc^
        self.buffers = List[List[UInt8]]()


# ----------------------------------------------------------- the file


def _meshopt_of(doc: JsonDoc, n: Int) -> Int:
    """The meshopt extension object of a buffer or bufferView, or -1."""
    var ext = doc.get(n, "extensions")
    var e = doc.get(ext, "EXT_meshopt_compression")
    return e if e >= 0 else doc.get(ext, "KHR_meshopt_compression")


def _is_placeholder(doc: JsonDoc, buffer: Int) -> Bool:
    """A buffer that only holds what the compressed views decode to, or nothing at all (`fallback` of the extension)."""
    var f = doc.get(_meshopt_of(doc, buffer), "fallback")
    return f >= 0 and doc.nodes[f].num != 0


def _geometry_is_known(ext: String) -> Bool:
    """Whether a file that requires `ext` gives the right triangles here."""
    return (
        ext == "KHR_draco_mesh_compression" or ext == "EXT_meshopt_compression" or ext == "KHR_meshopt_compression"
        or ext == "KHR_mesh_quantization" or ext == "KHR_lights_punctual" or ext.startswith("KHR_materials_")
        or ext.startswith("EXT_materials_") or ext.startswith("KHR_texture_") or ext.startswith("EXT_texture_")
    )


def _open(var doc: JsonDoc, var bin: List[UInt8], is_glb: Bool) raises -> GltfFile:
    var req = doc.get(0, "extensionsRequired")
    for i in range(doc.length(req)):
        var n = doc.at(req, i)
        if n < 0 or doc.nodes[n].kind != JsonKind.string or not _geometry_is_known(doc.nodes[n].text):
            raise Error("the file requires the glTF extension `" + (doc.nodes[n].text if n >= 0 else String()) + "`, which is not supported")
    var f = GltfFile(doc^)
    var bl = f.doc.get(0, "buffers")
    for i in range(f.doc.length(bl)):
        var b = f.doc.at(bl, i)
        var uri = f.doc.str_of(b, "uri")
        if _is_placeholder(f.doc, b):
            f.buffers.append(List[UInt8]())
        elif is_glb and i == 0 and uri.byte_length() == 0:
            f.buffers.append(bin.copy())
        else:
            f.buffers.append(_uri_bytes(uri, i))
    _expand_views(f)
    _expand_draco(f)
    return f^


def read_glb(data: List[UInt8]) raises -> GltfFile:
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
        elif ctype == CHUNK_BIN and len(bin) == 0:
            bin = body^
        off += 8 + clen
    if not have_json:
        raise Error("no JSON chunk")
    return _open(json_parse(json^), bin^, True)


def read_gltf(data: List[UInt8]) raises -> GltfFile:
    return _open(json_parse(data.copy()), List[UInt8](), False)


def _uri_bytes(uri: String, i: Int) raises -> List[UInt8]:
    if not uri.startswith("data:"):
        raise Error("buffer " + String(i) + " is the external file `" + uri + "`: import a .glb, or embed the buffer as a data: URI")
    var comma = uri.find(",").or_else(0)  # 0 cannot be: the URI starts with `data:`
    if comma == 0 or ";base64" not in uri or uri.find(";base64").value() > comma:
        raise Error("buffer " + String(i) + ": only base64 data: URIs are read")
    return base64_decode(String(uri[byte = comma + 1 :]))


def parse_glb(data: List[UInt8], place: Bool = False) raises -> MeshData:
    return gltf_meshes(read_glb(data), place)


def parse_gltf(data: List[UInt8], place: Bool = False) raises -> MeshData:
    return gltf_meshes(read_gltf(data), place)


def write_glb(f: GltfFile) raises -> List[UInt8]:
    """The file as one `.glb` whose bufferViews all lie in its binary chunk."""
    var doc = f.doc.copy()
    var bin = List[UInt8]()
    var views = doc.get(0, "bufferViews")
    for i in range(doc.length(views)):
        var v = doc.at(views, i)
        var span = _view_span(f, i)
        while len(bin) % 4 != 0:
            bin.append(0)
        doc.set_int(v, "buffer", 0)
        doc.set_int(v, "byteOffset", len(bin))
        for k in range(span[2]):
            bin.append(f.buffers[span[0]][span[1] + k])
    while len(bin) % 4 != 0:
        bin.append(0)
    var bl = doc.get(0, "buffers")
    if bl >= 0:
        doc.nodes[bl].kids = List[Int]()
        var b = doc.add_object(bl)
        doc.set_int(b, "byteLength", len(bin))
    var json = List[UInt8]()
    for c in json_write(doc).as_bytes():
        json.append(c)
    while len(json) % 4 != 0:
        json.append(32)
    var out = List[UInt8](capacity=len(bin) + len(json) + 28)
    for v in [GLB_MAGIC, 2, 28 + len(json) + len(bin), len(json), CHUNK_JSON]:
        _le32(out, v)
    out.extend(json^)
    _le32(out, len(bin))
    _le32(out, CHUNK_BIN)
    out.extend(bin^)
    return out^


def _le32(mut out: List[UInt8], v: Int):
    for k in range(4):
        out.append(UInt8((v >> (8 * k)) & 255))


# ------------------------------------------------------ compression


def _view_span(f: GltfFile, view_i: Int) raises -> Tuple[Int, Int, Int]:
    """(buffer index, first byte, length) of a bufferView, checked to lie inside its buffer."""
    var view = f.doc.at(f.doc.get(0, "bufferViews"), view_i)
    if view < 0:
        raise Error("bufferView " + String(view_i) + " does not exist")
    return _range_of(f, view, "bufferView " + String(view_i))


def _range_of(f: GltfFile, n: Int, what: String) raises -> Tuple[Int, Int, Int]:
    """`buffer`, `byteOffset` and `byteLength` of object `n`, checked against the buffer."""
    var buf = f.doc.int_of(n, "buffer", 0)
    if buf >= len(f.buffers):
        raise Error(what + " names buffer " + String(buf) + ", which does not exist")
    var off = f.doc.int_of(n, "byteOffset", 0)
    var size = f.doc.int_of(n, "byteLength", 0)
    var blen = len(f.buffers[buf])
    if off > blen or size > blen - off:
        raise Error(what + " runs past the end of buffer " + String(buf) + " (" + String(blen) + " bytes)")
    return (buf, off, size)


def _expand_views(mut f: GltfFile) raises:
    """Every meshopt-compressed bufferView becomes a plain one in a buffer of its own."""
    var views = f.doc.get(0, "bufferViews")
    for i in range(f.doc.length(views)):
        var v = f.doc.at(views, i)
        var e = _meshopt_of(f.doc, v)
        if e < 0:
            continue
        var what = "bufferView " + String(i)
        var at = _range_of(f, e, what + " (compressed)")
        var count = f.doc.int_of(e, "count", 0)
        var stride = f.doc.int_of(e, "byteStride", 0)
        var want = f.doc.int_of(v, "byteLength", 0)
        if stride < 1 or want % stride != 0 or want // stride != count:
            raise Error(what + ": " + String(count) + " records of " + String(stride) + " bytes do not fill its " + String(want) + " bytes")
        try:
            f.buffers.append(meshopt_decode(f.buffers[at[0]], at[1], at[2], count, stride, f.doc.str_of(e, "mode"), f.doc.str_of(e, "filter")))
        except err:
            raise Error(what + ": " + String(err))
        f.doc.set_int(v, "buffer", len(f.buffers) - 1)
        f.doc.set_int(v, "byteOffset", 0)
        f.doc.drop(v, "extensions")
    var bl = f.doc.get(0, "buffers")
    for i in range(f.doc.length(bl)):
        f.doc.drop(f.doc.at(bl, i), "extensions")
    f.doc.forget_extension("EXT_meshopt_compression")
    f.doc.forget_extension("KHR_meshopt_compression")


def _new_view(mut f: GltfFile, var bytes: List[UInt8]) raises -> Int:
    var views = f.doc.get(0, "bufferViews")
    var v = f.doc.add_object(views)
    f.doc.set_int(v, "buffer", len(f.buffers))
    f.doc.set_int(v, "byteLength", len(bytes))
    f.buffers.append(bytes^)
    return f.doc.length(views) - 1


def _expand_draco(mut f: GltfFile) raises:
    """Every Draco-compressed primitive gets its indices and attributes as plain bufferViews."""
    var meshes = f.doc.get(0, "meshes")
    for m in range(f.doc.length(meshes)):
        var prims = f.doc.get(f.doc.at(meshes, m), "primitives")
        for p in range(f.doc.length(prims)):
            var prim = f.doc.at(prims, p)
            var ext = f.doc.get(f.doc.get(prim, "extensions"), "KHR_draco_mesh_compression")
            if ext >= 0:
                try:
                    _expand_primitive(f, prim, ext)
                except err:
                    raise Error("mesh " + String(m) + " primitive " + String(p) + ": " + String(err))
                f.doc.drop(f.doc.get(prim, "extensions"), "KHR_draco_mesh_compression")
    f.doc.forget_extension("KHR_draco_mesh_compression")


def _expand_primitive(mut f: GltfFile, prim: Int, ext: Int) raises:
    var accessors = f.doc.get(0, "accessors")
    var index = f.doc.at(accessors, f.doc.int_of(prim, "indices", -1))
    var attrs = f.doc.get(prim, "attributes")
    var position = f.doc.at(accessors, f.doc.int_of(attrs, "POSITION", -1))
    if index < 0 or position < 0:
        raise Error("a Draco primitive without indices or positions")
    if f.doc.int_of(prim, "mode", 4) != 4:
        raise Error("a Draco primitive that is not a triangle list")
    var names = f.doc.get(ext, "attributes")
    var plain = f.doc.get(index, "bufferView") >= 0
    for i in range(f.doc.length(names)):
        var acc = f.doc.at(accessors, f.doc.int_of(attrs, f.doc.nodes[names].keys[i], -1))
        if acc < 0:
            raise Error("the Draco attribute " + f.doc.nodes[names].keys[i] + " has no accessor")
        plain = plain and f.doc.get(acc, "bufferView") >= 0
    if plain:  # the file holds the same data uncompressed, or another primitive shares these accessors
        return
    var view_i = f.doc.int_of(ext, "bufferView", -1)
    var at = _view_span(f, view_i)
    var bytes = List[UInt8](capacity=at[2])
    for k in range(at[2]):
        bytes.append(f.buffers[at[0]][at[1] + k])
    var count = f.doc.int_of(index, "count", 0)
    var points = f.doc.int_of(position, "count", 0)
    if count % 3 != 0 or count // 3 > MAX_TRIANGLES or points > 3 * MAX_TRIANGLES:
        raise Error(String(count) + " indices and " + String(points) + " vertices are not a mesh this reader takes")
    var mesh = draco_decode(bytes^, count // 3, points)
    var ib = List[UInt8](capacity=4 * count)
    for v in mesh.index:
        _le32(ib, Int(v))
    f.doc.set_int(index, "bufferView", _new_view(f, ib^))
    f.doc.set_int(index, "componentType", 5125)
    f.doc.drop(index, "byteOffset")
    for i in range(f.doc.length(names)):
        var name = f.doc.nodes[names].keys[i]
        var acc = f.doc.at(accessors, f.doc.int_of(attrs, name, -1))
        var a = mesh.find(f.doc.int_of(names, name, -1))
        if a < 0:
            raise Error("the Draco data has no attribute for " + name)
        if f.doc.int_of(acc, "count", 0) != points:
            raise Error("the accessor of " + name + " does not have " + String(points) + " elements")
        var ab = _attribute_bytes(mesh.attributes[a], points, f.doc.int_of(acc, "componentType", 0), _type_count(f.doc.str_of(acc, "type")), name)
        f.doc.set_int(acc, "bufferView", _new_view(f, ab^))
        f.doc.drop(acc, "byteOffset")


def _attribute_bytes(a: DracoAttribute, points: Int, component: Int, comps: Int, name: String) raises -> List[UInt8]:
    """The values of a decoded attribute, point by point, as the accessor says they are."""
    var size = _component_size(component)
    if a.comps != comps or (a.dtype == DT_FLOAT32) != (component == 5126) or a.size() > size:
        raise Error("the Draco data of " + name + " is not of the type of its accessor")
    var out = List[UInt8](capacity=points * comps * size)
    for p in range(points):
        var e = Int(a.entry_of[p]) * comps
        for k in range(comps):
            var bits: Int
            if component == 5126:
                var x = a.floats[e + k]
                bits = Int(Pointer(to=x).unsafe_bitcast[UInt32]()[])
            else:
                bits = Int(a.ints[e + k])
            for b in range(size):
                out.append(UInt8((bits >> (8 * b)) & 255))
    return out^


# ------------------------------------------------------------ accessors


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


def _accessor_span(f: GltfFile, acc_i: Int) raises -> Tuple[Int, Int, Int, Int, Int, Int]:
    """(buffer index, byte offset of element 0, stride, count, componentType, components) of accessor `acc_i`, every
    element checked to lie inside its buffer."""
    ref doc = f.doc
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
    var vs = _range_of(f, view, "bufferView " + String(view_i))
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
    var view_len = vs[2]
    var acc_off = doc.int_of(acc, "byteOffset", 0)
    if count > 0 and (acc_off > view_len or view_len - acc_off < elem or count - 1 > (view_len - acc_off - elem) // stride):
        raise Error("accessor " + String(acc_i) + " runs past the end of its buffer")
    var start = vs[1] + acc_off
    return (vs[0], start, stride, count, ct, nc)


def _read_indices(f: GltfFile, acc_i: Int, base: Int, nverts: Int, flip: Bool, mut out: List[Int]) raises:
    var s = _accessor_span(f, acc_i)
    if s[5] != 1 or (s[4] != 5121 and s[4] != 5123 and s[4] != 5125):
        raise Error("index accessor " + String(acc_i) + " must be unsigned SCALAR")
    if s[3] % 3 != 0:
        raise Error("index accessor " + String(acc_i) + " has " + String(s[3]) + " indices, not a multiple of 3")
    ref b = f.buffers[s[0]]
    for i in range(s[3]):
        var o = s[1] + i * s[2]
        var v = Int(b[o]) if s[4] == 5121 else (_u16_at(b, o) if s[4] == 5123 else _u32_at(b, o))
        if v >= nverts:
            raise Error("index " + String(v) + " >= vertex count " + String(nverts) + " (accessor " + String(acc_i) + ")")
        out.append(base + v)
    if flip:
        _flip(out, s[3])


def _flip(mut idx: List[Int], n: Int):
    """Turn the last n // 3 triangles over."""
    for i in range(len(idx) - n, len(idx), 3):
        var k = idx[i + 1]
        idx[i + 1] = idx[i + 2]
        idx[i + 2] = k


def _read_floats(f: GltfFile, acc_i: Int, want: Int, mut out: List[Float32]) raises -> Int:
    """Append accessor `acc_i`, whole numbers as KHR_mesh_quantization reads them (normalized ones to -1 .. 1)."""
    var s = _accessor_span(f, acc_i)
    if s[5] != want or s[4] == 5125:
        raise Error("accessor " + String(acc_i) + " must be float, or whole numbers of 8 or 16 bits, with " + String(want) + " components")
    ref b = f.buffers[s[0]]
    if s[4] == 5126:
        for i in range(s[3]):
            for k in range(want):
                out.append(_f32_at(b, s[1] + i * s[2] + 4 * k))
        return s[3]
    var size = _component_size(s[4])
    var signed = s[4] == 5120 or s[4] == 5122
    var full = 1 << (8 * size)
    var norm = f.doc.get(f.doc.at(f.doc.get(0, "accessors"), acc_i), "normalized")
    var unit = Float32(full // 2 - 1 if signed else full - 1) if norm >= 0 and f.doc.nodes[norm].num != 0 else Float32(1)
    for i in range(s[3]):
        for k in range(want):
            var o = s[1] + i * s[2] + size * k
            var v = Int(b[o]) if size == 1 else _u16_at(b, o)
            if signed and v >= full // 2:
                v -= full
            out.append(max(Float32(v) / unit, -1) if unit != 1 else Float32(v))
    return s[3]


# ---------------------------------------------------------- placing by nodes


struct _Matrix(Copyable, Movable):
    """Column by column, as glTF has it; the last row is 0 0 0 1."""
    var m: Array[Float64, 16]

    def __init__(out self):
        self.m = Array[Float64, 16](fill=0)
        for k in range(4):
            self.m[5 * k] = 1

    def then(self, b: _Matrix) -> _Matrix:
        """self * b: b is applied first."""
        var out = _Matrix()
        for c in range(4):
            for r in range(4):
                var x = 0.0
                for k in range(4):
                    x += self.m[4 * k + r] * b.m[4 * c + k]
                out.m[4 * c + r] = x
        return out^

    def point(self, x: Float64, y: Float64, z: Float64, r: Int) -> Float64:
        return self.m[r] * x + self.m[4 + r] * y + self.m[8 + r] * z + self.m[12 + r]

    def cofactor(self, c: Int, r: Int) -> Float64:
        var c1 = (c + 1) % 3
        var c2 = (c + 2) % 3
        var r1 = (r + 1) % 3
        var r2 = (r + 2) % 3
        return self.m[4 * c1 + r1] * self.m[4 * c2 + r2] - self.m[4 * c1 + r2] * self.m[4 * c2 + r1]

    def det(self) -> Float64:
        return self.m[0] * self.cofactor(0, 0) + self.m[1] * self.cofactor(0, 1) + self.m[2] * self.cofactor(0, 2)


def _numbers(doc: JsonDoc, n: Int, key: String, count: Int, mut out: List[Float64]) raises -> Bool:
    """`count` numbers of member `key`, when it is there."""
    var a = doc.get(n, key)
    if a < 0:
        return False
    if doc.length(a) != count:
        raise Error("a node's `" + key + "` must have " + String(count) + " numbers")
    out = List[Float64]()
    for i in range(count):
        var k = doc.at(a, i)
        if k < 0 or doc.nodes[k].kind != JsonKind.number:
            raise Error("a node's `" + key + "` must have " + String(count) + " numbers")
        out.append(doc.nodes[k].num)
    return True


def _local_matrix(doc: JsonDoc, node: Int) raises -> _Matrix:
    var out = _Matrix()
    var v = List[Float64]()
    if _numbers(doc, node, "matrix", 16, v):
        for i in range(16):
            out.m[i] = v[i]
        return out^
    if _numbers(doc, node, "rotation", 4, v):
        var n = v[0] * v[0] + v[1] * v[1] + v[2] * v[2] + v[3] * v[3]
        var s = 2 / n if n > 0 else 0.0
        var x = v[0]
        var y = v[1]
        var z = v[2]
        var w = v[3]
        out.m[0] = 1 - s * (y * y + z * z)
        out.m[1] = s * (x * y + z * w)
        out.m[2] = s * (x * z - y * w)
        out.m[4] = s * (x * y - z * w)
        out.m[5] = 1 - s * (x * x + z * z)
        out.m[6] = s * (y * z + x * w)
        out.m[8] = s * (x * z + y * w)
        out.m[9] = s * (y * z - x * w)
        out.m[10] = 1 - s * (x * x + y * y)
    if _numbers(doc, node, "scale", 3, v):
        for c in range(3):
            for r in range(3):
                out.m[4 * c + r] *= v[c]
    if _numbers(doc, node, "translation", 3, v):
        for r in range(3):
            out.m[12 + r] = v[r]
    return out^


def _world_matrices(doc: JsonDoc) raises -> List[_Matrix]:
    """The matrix of every node to the scene."""
    var nodes = doc.get(0, "nodes")
    var n = doc.length(nodes)
    var out = List[_Matrix](length=n, fill=_Matrix())
    var child = List[Bool](length=n, fill=False)
    for i in range(n):
        var kids = doc.get(doc.at(nodes, i), "children")
        for k in range(doc.length(kids)):
            var c = _index_at(doc, kids, k, n, "node")
            if child[c]:
                raise Error("node " + String(c) + " has two parents")
            child[c] = True
    var todo = List[Int]()
    for i in range(n):
        if not child[i]:
            out[i] = _local_matrix(doc, doc.at(nodes, i))
            todo.append(i)
    while len(todo) > 0:
        var i = todo.pop()
        var kids = doc.get(doc.at(nodes, i), "children")
        for k in range(doc.length(kids)):
            var c = _index_at(doc, kids, k, n, "node")
            out[c] = out[i].then(_local_matrix(doc, doc.at(nodes, c)))
            todo.append(c)
    return out^


def _index_at(doc: JsonDoc, array: Int, i: Int, limit: Int, what: String) raises -> Int:
    var k = doc.at(array, i)
    if k < 0 or doc.nodes[k].kind != JsonKind.number or doc.nodes[k].num < 0 or not doc.nodes[k].num < Float64(limit):
        raise Error("a list of " + what + "s names one that does not exist")
    return Int(doc.nodes[k].num)


def _place(m: _Matrix, pos: List[Float32], nrm: List[Float32], mut md: MeshData):
    """Append the vertices, moved by `m`; the normals stay square to the faces and get length 1."""
    for o in range(0, len(pos), 3):
        for r in range(3):
            md.pos.append(Float32(m.point(Float64(pos[o]), Float64(pos[o + 1]), Float64(pos[o + 2]), r)))
    var side = -1.0 if m.det() < 0 else 1.0
    for o in range(0, len(nrm), 3):
        var v: List[Float64] = [0.0, 0.0, 0.0]
        for r in range(3):
            for c in range(3):
                v[r] += side * m.cofactor(c, r) * Float64(nrm[o + c])
        _append_unit(md.nrm, v[0], v[1], v[2])


def _append_unit(mut out: List[Float32], x: Float64, y: Float64, z: Float64):
    var n = sqrt(x * x + y * y + z * z)
    var s = 1 / n if n > 0 else 0.0
    out.append(Float32(x * s))
    out.append(Float32(y * s))
    out.append(Float32(z * s))


def _place_by_joints(f: GltfFile, world: List[_Matrix], skin_i: Int, attrs: Int, pos: List[Float32], nrm: List[Float32], mut md: MeshData) raises:
    """Append the vertices of a skinned primitive with its joints at rest."""
    ref doc = f.doc
    var skin = doc.at(doc.get(0, "skins"), skin_i)
    var joints = doc.get(skin, "joints")
    var nj = doc.length(joints)
    if nj == 0:
        raise Error("skin " + String(skin_i) + " has no joints")
    var inverse = List[Float32]()
    var inv_i = doc.int_of(skin, "inverseBindMatrices", -1)
    if inv_i >= 0 and _read_floats(f, inv_i, 16, inverse) < nj:
        raise Error("skin " + String(skin_i) + " has fewer matrices than joints")
    var palette = List[_Matrix]()
    for j in range(nj):
        var b = _Matrix()
        if inv_i >= 0:
            for k in range(16):
                b.m[k] = Float64(inverse[16 * j + k])
        palette.append(world[_index_at(doc, joints, j, len(world), "joint")].then(b))
    var which = List[Float32]()
    var weight = List[Float32]()
    var n = len(pos) // 3
    if _read_floats(f, doc.int_of(attrs, "JOINTS_0", -1), 4, which) != n or _read_floats(f, doc.int_of(attrs, "WEIGHTS_0", -1), 4, weight) != n:
        raise Error("a skinned mesh whose joints or weights do not match its vertices")
    var one = List[Float32](length=3, fill=0)
    var up = List[Float32](length=3 if len(nrm) > 0 else 0, fill=0)
    for v in range(n):
        var m = _Matrix()
        var sum = 0.0
        for k in range(4):
            sum += Float64(weight[4 * v + k])
        if sum > 0:
            for i in range(16):
                m.m[i] = 0
            for k in range(4):
                var j = Int(which[4 * v + k])
                if j >= nj:
                    raise Error("a vertex follows joint " + String(j) + " of " + String(nj))
                for i in range(16):
                    m.m[i] += Float64(weight[4 * v + k]) / sum * palette[j].m[i]
        for k in range(3):
            one[k] = pos[3 * v + k]
            if len(nrm) > 0:
                up[k] = nrm[3 * v + k]
        _place(m, one, up, md)


def gltf_meshes(f: GltfFile, place: Bool = False) raises -> MeshData:
    """Every triangle primitive (mode 4, or no mode) of every mesh, concatenated. Normals are kept only when every
    primitive has them. `place`: float positions too are moved by the nodes that show the mesh, one copy for each."""
    ref doc = f.doc
    var md = MeshData(List[Float32](), List[Float32](), List[Int]())
    var all_normals = True
    var meshes = doc.get(0, "meshes")
    if doc.length(meshes) == 0:
        raise Error("the file has no meshes")
    var nodes = doc.get(0, "nodes")
    var world = List[_Matrix]()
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
            var nrm_i = doc.int_of(attrs, "NORMAL", -1)
            var pos = List[Float32]()
            var nrm = List[Float32]()
            var n = _read_floats(f, pos_i, 3, pos)
            if nrm_i >= 0 and all_normals:
                if _read_floats(f, nrm_i, 3, nrm) != n:
                    raise Error("mesh " + String(m) + " primitive " + String(p) + " has more or fewer normals than vertices")
            else:
                all_normals = False
            if doc.int_of(doc.at(doc.get(0, "accessors"), pos_i), "componentType", 0) == 5126 and not place:
                var base = len(md.pos) // 3
                md.pos.extend(pos^)
                if len(nrm) > 0 and doc.int_of(doc.at(doc.get(0, "accessors"), nrm_i), "componentType", 0) != 5126:
                    for o in range(0, len(nrm), 3):
                        _append_unit(md.nrm, Float64(nrm[o]), Float64(nrm[o + 1]), Float64(nrm[o + 2]))
                else:
                    md.nrm.extend(nrm^)
                _triangles(f, prim, m, p, base, n, False, md)
                continue
            # one copy for each node that shows the mesh
            if len(world) == 0:
                world = _world_matrices(doc)
            var shown = 0
            for i in range(doc.length(nodes)):
                var node = doc.at(nodes, i)
                if doc.int_of(node, "mesh", -1) != m:
                    continue
                shown += 1
                var base = len(md.pos) // 3
                var skin = doc.int_of(node, "skin", -1)
                if skin >= 0:
                    _place_by_joints(f, world, skin, attrs, pos, nrm, md)
                else:
                    _place(world[i], pos, nrm, md)
                _triangles(f, prim, m, p, base, n, skin < 0 and world[i].det() < 0, md)
                if len(md.pos) // 9 > MAX_TRIANGLES:
                    raise Error("more than " + String(3 * MAX_TRIANGLES) + " vertices")
            if shown == 0:
                var base = len(md.pos) // 3
                _place(_Matrix(), pos, nrm, md)
                _triangles(f, prim, m, p, base, n, False, md)
    if not all_normals:
        md.nrm = List[Float32]()
    if len(md.idx) == 0:
        raise Error("the file has no triangles")
    return md^


def _triangles(f: GltfFile, prim: Int, m: Int, p: Int, base: Int, n: Int, flip: Bool, mut md: MeshData) raises:
    """Append the triangles of a primitive whose `n` vertices start at `base`; `flip` turns them over (a mirrored node)."""
    var ind_i = f.doc.int_of(prim, "indices", -1)
    if ind_i >= 0:
        _read_indices(f, ind_i, base, n, flip, md.idx)
    else:
        if n % 3 != 0:
            raise Error("mesh " + String(m) + " primitive " + String(p) + ": " + String(n) + " vertices without indices, not a multiple of 3")
        for i in range(n):
            md.idx.append(base + i)
        if flip:
            _flip(md.idx, n)
    if len(md.idx) // 3 > MAX_TRIANGLES:
        raise Error("more than " + String(MAX_TRIANGLES) + " triangles")
