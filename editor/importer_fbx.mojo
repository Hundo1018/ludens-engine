"""Reading FBX (ludens-engine #153): an `.fbx` file, binary or text, as the glTF document the other importers already read.

`read_fbx` gives a `GltfFile` (editor/importer_gltf.mojo) with plain float buffers: nodes, meshes with one primitive per
material (positions, normals, uv, skin), skins, one animation per take, material names and the embedded PNG and JPEG
pictures. So the mesh importer places an `.fbx` with the code that places a `.glb`, and `core gltf-expand in.fbx out.glb`
gives scripts/assets/convert_glb.py and validate.py a file they know.

The file format itself is ufbx's (third_party/fbx/ufbx), called through third_party/fbx/fbx_shim.c, whose head describes the buffer
read here. It is asked for glTF's conventions: metres, Y up, polygons cut into triangles, normals made where the file has
none, animation curves sampled at 30 Hz where they are not straight lines, every take from time 0.

Not read: material values and the links between materials and pictures, morph targets, NURBS, cameras and lights, and the
second and later uv sets. A mesh with two skins keeps the first.

A take named `Rig|Walk` (Blender writes `<object>|<action>`) is called `Walk` when no other take has that name."""
from std.ffi import external_call
from editor.importer_gltf import GltfFile
from editor.json_lite import JsonDoc, JsonKind

comptime _MESSAGE = 512
comptime _HAS_UV = 1
comptime _HAS_SKIN = 2
comptime _FLOAT = 5126
comptime _U32 = 5125
comptime _U16 = 5123


def read_fbx(data: List[UInt8]) raises -> GltfFile:
    """The scene of an `.fbx`; an error says why the file cannot be read."""
    var r = _Reader(_flat(data))
    var b = _Builder()
    r.nodes(b)
    r.meshes(b)
    r.skins(b)
    r.clips(b)
    r.materials(b)
    r.pictures(b)
    return b^.finish()


def _flat(data: List[UInt8]) raises -> List[UInt8]:
    """What fbx_shim.c makes of the file."""
    var size = UInt64(0)
    var message = List[UInt8](length=_MESSAGE, fill=0)
    var got = external_call["ludens_fbx_read", Optional[Pointer[UInt8, MutUnsafeUntrackedOrigin]]](
        data.unsafe_ptr(), UInt64(len(data)), Pointer(to=size), message.unsafe_ptr(), UInt64(_MESSAGE)
    )
    guard case .some(p) = got else:
        var n = 0
        while message[n] != 0:
            n += 1
        raise Error("FBX: " + String(StringSpan(unsafe_from_utf8=Span(message)[:n])))
    var out = List[UInt8](capacity=Int(size))
    out.extend(Span(unsafe_ptr=p, length=Int(size)))
    external_call["ludens_fbx_free", NoneType](p)
    return out^


struct _Builder(Movable):
    """A glTF document under construction; every list of it is one buffer view in a buffer of its own."""
    var f: GltfFile
    var accessors: Int
    var views: Int
    var mesh_names: List[String]

    def __init__(out self):
        var doc = JsonDoc()
        _ = doc.add(JsonKind.object)
        self.accessors = -1
        self.views = -1
        self.mesh_names = List[String]()
        self.f = GltfFile(doc^)
        var asset = self.member(0, "asset", JsonKind.object)
        self.text(asset, "version", "2.0")
        self.text(asset, "generator", "ludens-engine FBX importer")
        self.f.doc.set_int(0, "scene", 0)
        self.views = self.member(0, "bufferViews", JsonKind.array)
        self.accessors = self.member(0, "accessors", JsonKind.array)
        _ = self.member(0, "buffers", JsonKind.array)

    def member(mut self, n: Int, key: String, kind: JsonKind, num: Float64 = 0) -> Int:
        var c = self.f.doc.add(kind, num)
        self.f.doc.nodes[n].keys.append(key)
        self.f.doc.nodes[n].kids.append(c)
        return c

    def text(mut self, n: Int, key: String, v: String):
        var c = self.member(n, key, JsonKind.string)
        self.f.doc.nodes[c].text = v

    def push(mut self, array: Int, v: Float64):
        var c = self.f.doc.add(JsonKind.number, v)
        self.f.doc.nodes[array].kids.append(c)

    def view(mut self, var bytes: List[UInt8]) raises -> Int:
        var v = self.f.doc.add_object(self.views)
        self.f.doc.set_int(v, "buffer", len(self.f.buffers))
        self.f.doc.set_int(v, "byteLength", len(bytes))
        var b = self.f.doc.add_object(self.f.doc.get(0, "buffers"))
        self.f.doc.set_int(b, "byteLength", len(bytes))
        self.f.buffers.append(bytes^)
        return self.f.doc.length(self.views) - 1

    def accessor(mut self, var bytes: List[UInt8], count: Int, component: Int, type: String) raises -> Int:
        var v = self.view(bytes^)
        var a = self.f.doc.add_object(self.accessors)
        self.f.doc.set_int(a, "bufferView", v)
        self.f.doc.set_int(a, "componentType", component)
        self.f.doc.set_int(a, "count", count)
        self.text(a, "type", type)
        return self.f.doc.length(self.accessors) - 1

    def finish(deinit self) -> GltfFile:
        return self.f^


struct _Reader:
    """Walks the buffer of fbx_shim.c, whose counts are its own, so a length is only checked against the buffer's end."""
    var b: List[UInt8]
    var at: Int

    def __init__(out self, var b: List[UInt8]):
        self.b = b^
        self.at = 0

    def take(mut self, n: Int) raises -> List[UInt8]:
        if n < 0 or self.at + n > len(self.b):
            raise Error("FBX: the reader's buffer ends early")
        var out = List[UInt8](capacity=n)
        out.extend(Span(self.b)[self.at : self.at + n])
        self.at += n
        return out^

    def u32(mut self) raises -> Int:
        if self.at + 4 > len(self.b):
            raise Error("FBX: the reader's buffer ends early")
        var v = 0
        for k in range(4):
            v |= Int(self.b[self.at + k]) << (8 * k)
        self.at += 4
        return v

    def i32(mut self) raises -> Int:
        var v = self.u32()
        return v - (1 << 32) if v >= 1 << 31 else v

    def f64(mut self) raises -> Float64:
        var lo = self.u32()
        var bits = UInt64(lo) | (UInt64(self.u32()) << 32)
        return Pointer(to=bits).unsafe_bitcast[Float64]()[]

    def text(mut self) raises -> String:
        var n = self.u32()
        var bytes = self.take(n)
        return String(StringSpan(unsafe_from_utf8=Span(bytes)))

    def nodes(mut self, mut b: _Builder) raises:
        var n = self.u32()
        var list = b.member(0, "nodes", JsonKind.array)
        var kids = List[List[Int]]()
        for _ in range(n + 1):  # the last one: the nodes without a parent
            kids.append(List[Int]())
        var at = List[Int]()
        for i in range(n):
            var node = b.f.doc.add_object(list)
            at.append(node)
            b.text(node, "name", self.text())
            var parent = self.i32()
            kids[parent if parent >= 0 else n].append(i)
            var mesh = self.i32()
            if mesh >= 0:
                b.f.doc.set_int(node, "mesh", mesh)
            var skin = self.i32()
            if skin >= 0:
                b.f.doc.set_int(node, "skin", skin)
            self._numbers(b, node, "translation", 3)
            self._numbers(b, node, "rotation", 4)
            self._numbers(b, node, "scale", 3)
        for i in range(n):
            if len(kids[i]) > 0:
                var c = b.member(at[i], "children", JsonKind.array)
                for k in kids[i]:
                    b.push(c, Float64(k))
        var scenes = b.member(0, "scenes", JsonKind.array)
        var scene = b.f.doc.add_object(scenes)
        var roots = b.member(scene, "nodes", JsonKind.array)
        for k in kids[n]:
            b.push(roots, Float64(k))

    def _numbers(mut self, mut b: _Builder, node: Int, key: String, count: Int) raises:
        var a = b.member(node, key, JsonKind.array)
        for _ in range(count):
            b.push(a, self.f64())

    def meshes(mut self, mut b: _Builder) raises:
        var n = self.u32()
        var list = b.member(0, "meshes", JsonKind.array)
        for _ in range(n):
            var mesh = b.f.doc.add_object(list)
            b.text(mesh, "name", self.text())
            var prims = b.member(mesh, "primitives", JsonKind.array)
            for _ in range(self.u32()):
                var prim = b.f.doc.add_object(prims)
                var material = self.i32()
                if material >= 0:
                    b.f.doc.set_int(prim, "material", material)
                var verts = self.u32()
                var indices = self.u32()
                var flags = self.u32()
                var attrs = b.member(prim, "attributes", JsonKind.object)
                var pos = self.take(12 * verts)
                var box = _box(pos)
                var p = b.accessor(pos^, verts, _FLOAT, "VEC3")
                var acc = b.f.doc.at(b.accessors, p)  # glTF requires the box of the positions
                var lo = b.member(acc, "min", JsonKind.array)
                var hi = b.member(acc, "max", JsonKind.array)
                for k in range(3):
                    b.push(lo, box[k])
                    b.push(hi, box[3 + k])
                b.f.doc.set_int(attrs, "POSITION", p)
                b.f.doc.set_int(attrs, "NORMAL", b.accessor(self.take(12 * verts), verts, _FLOAT, "VEC3"))
                if flags & _HAS_UV:
                    b.f.doc.set_int(attrs, "TEXCOORD_0", b.accessor(self.take(8 * verts), verts, _FLOAT, "VEC2"))
                if flags & _HAS_SKIN:
                    b.f.doc.set_int(attrs, "JOINTS_0", b.accessor(self.take(8 * verts), verts, _U16, "VEC4"))
                    b.f.doc.set_int(attrs, "WEIGHTS_0", b.accessor(self.take(16 * verts), verts, _FLOAT, "VEC4"))
                b.f.doc.set_int(prim, "indices", b.accessor(self.take(4 * indices), indices, _U32, "SCALAR"))

    def skins(mut self, mut b: _Builder) raises:
        var n = self.u32()
        if n == 0:
            return
        var list = b.member(0, "skins", JsonKind.array)
        for _ in range(n):
            var skin = b.f.doc.add_object(list)
            b.text(skin, "name", self.text())
            var count = self.u32()
            var joints = b.member(skin, "joints", JsonKind.array)
            for _ in range(count):
                b.push(joints, Float64(self.u32()))
            b.f.doc.set_int(skin, "inverseBindMatrices", b.accessor(self.take(64 * count), count, _FLOAT, "MAT4"))

    def clips(mut self, mut b: _Builder) raises:
        var n = self.u32()
        if n == 0:
            return
        var list = b.member(0, "animations", JsonKind.array)
        var full = List[String]()
        var clip_at = List[Int]()
        for _ in range(n):
            var clip = b.f.doc.add_object(list)
            clip_at.append(clip)
            full.append(self.text())
            var channels = b.member(clip, "channels", JsonKind.array)
            var samplers = b.member(clip, "samplers", JsonKind.array)
            for c in range(self.u32()):
                var node = self.u32()
                var path = self.u32()
                var keys = self.u32()
                var width = 4 if path == 1 else 3
                var s = b.f.doc.add_object(samplers)
                b.f.doc.set_int(s, "input", b.accessor(self.take(4 * keys), keys, _FLOAT, "SCALAR"))
                b.f.doc.set_int(s, "output", b.accessor(self.take(4 * width * keys), keys, _FLOAT, "VEC4" if path == 1 else "VEC3"))
                b.text(s, "interpolation", "LINEAR")
                var ch = b.f.doc.add_object(channels)
                b.f.doc.set_int(ch, "sampler", c)
                var target = b.member(ch, "target", JsonKind.object)
                b.f.doc.set_int(target, "node", node)
                b.text(target, "path", "translation" if path == 0 else ("rotation" if path == 1 else "scale"))
        var short = take_names(full)
        for i in range(n):
            b.text(clip_at[i], "name", short[i])

    def materials(mut self, mut b: _Builder) raises:
        var n = self.u32()
        if n == 0:
            return
        var list = b.member(0, "materials", JsonKind.array)
        for _ in range(n):
            var m = b.f.doc.add_object(list)
            b.text(m, "name", self.text())

    def pictures(mut self, mut b: _Builder) raises:
        var n = self.u32()
        var list = -1
        for _ in range(n):
            var name = self.text()
            var bytes = self.take(self.u32())
            var mime = _picture_type(bytes)
            if mime.byte_length() == 0:
                continue  # a .tga or .psd: glTF holds PNG and JPEG only
            if list < 0:
                list = b.member(0, "images", JsonKind.array)
            var im = b.f.doc.add_object(list)
            b.text(im, "name", name)
            b.text(im, "mimeType", mime)
            b.f.doc.set_int(im, "bufferView", b.view(bytes^))


def _picture_type(b: List[UInt8]) -> String:
    if len(b) >= 8 and b[0] == 0x89 and b[1] == 0x50 and b[2] == 0x4E and b[3] == 0x47:
        return "image/png"
    if len(b) >= 3 and b[0] == 0xFF and b[1] == 0xD8 and b[2] == 0xFF:
        return "image/jpeg"
    return ""


def _box(pos: List[UInt8]) -> List[Float64]:
    """Smallest x y z, then largest; zeros without vertices."""
    var n = len(pos) // 4
    var p = pos.unsafe_ptr().unsafe_bitcast[Float32]()
    var out = List[Float64](length=6, fill=0)
    for i in range(n):
        var v = Float64(p[unsafe_offset=i])
        if i < 3:
            out[i] = v
            out[3 + i] = v
        else:
            out[i % 3] = min(out[i % 3], v)
            out[3 + i % 3] = max(out[3 + i % 3], v)
    return out^


def take_names(full: List[String]) -> List[String]:
    """Each name after its last `|`, unless that leaves nothing or gives two takes one name; those keep the whole name."""
    var short = List[String]()
    for name in full:
        var parts = name.split("|")
        var last = String(parts[len(parts) - 1])
        short.append(last if last.byte_length() > 0 else name)
    var out = List[String]()
    for i in range(len(full)):
        var alone = True
        for k in range(len(full)):
            if k != i and (short[k] == short[i] or full[k] == short[i]):
                alone = False
        out.append(short[i] if alone else full[i])
    return out^
