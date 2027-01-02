"""An imported Alembic cache (`.abc`) at run time: the meshes, points and curves of every frame with their normals, UVs,
velocities and colours, and the cameras (ludens-engine #389).

    var cache = read_geometry_cache(bytes)           # the artifact `editor/importer_simcache.mojo` wrote
    var f = cache.frame_at(seconds)                  # the nearest frame, clamped to the clip
    ref drum = cache.objects[cache.find("Drum")]
    var uv = drum.uvs.at(f, vertex, corner)          # of face corner `corner`, which uses vertex `vertex`
    var view = View(cache.cameras[0].pose(cache.time_to_frame(seconds), aspect), aspect)

The artifact is ludens-core's `AbcArchive` (positions, faces, ids, curve vertex counts; `abc_read` reads it on its own, and
so does any Alembic reader), followed by a block of this module for what that layout has no place for. An archive whose
source had none of it is the `AbcArchive` alone, and reads here with empty attributes.

Every attribute is for the world-space positions beside it. One holds a value per vertex (`GeoScope.vertex`) or per face
corner (`GeoScope.corner`, in the order of `indices`), for every frame, or once when it never changes:

- `normals`: 3 numbers of length 1 (0, 0, 0 where the file has a zero normal, or a transform flattens it).
- `uvs`: 2 numbers, v counted down from the top of the picture, as this engine's textures and glTF have it (Alembic counts
  v up; the importer turns it).
- `velocities`: 3 numbers, metres per second, as the file states them turned into world axes. The motion of a moving
  transform above the object is not added.
- `colours`: 4 numbers, r, g, b, a, as in the file, which does not say whether they are linear; a is 1 when it has none.

A camera looks down its -z axis with +y up, like `CameraPose`. Lengths on the film are in millimetres."""
from std.math import atan2, floor, isfinite
from geometry.abc_file import AbcKind, AbcObject, abc_read
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose

comptime GEO_MAGIC = "LGEOCH01"  # the last 8 bytes of an artifact that has the block
comptime CAMERA_NUMBERS = 17


enum GeoScope(Equatable, ImplicitlyCopyable, Writable):
    case vertex
    case corner


struct GeoAttr(Copyable, Movable):
    """One attribute of an object: no samples when the file has none, one when it never changes, else one per frame."""

    var scope: GeoScope
    var width: Int  # numbers per value
    var samples: List[List[Float32]]

    def __init__(out self, width: Int):
        self.scope = .vertex
        self.width = width
        self.samples = List[List[Float32]]()

    def present(self) -> Bool:
        return len(self.samples) > 0

    def at(self, frame: Int, vertex: Int, corner: Int = 0) raises -> List[Float32]:
        """The value of a face corner at a frame, from the corner or from the vertex it uses. Points and curves have no
        corners: give the vertex alone."""
        if not self.present():
            raise Error("geometry cache: the object has no such attribute")
        ref s = self.samples[max(0, min(frame, len(self.samples) - 1))]
        var i = self.width * (corner if self.scope == .corner else vertex)
        if i < 0 or i + self.width > len(s):
            raise Error("geometry cache: no value " + String(i // self.width) + " of " + String(len(s) // self.width))
        return List[Float32](s[i : i + self.width])


struct GeoObject(Copyable, Movable):
    """A mesh, point set or curve set: `shape` as `abc_read` gives it, and its attributes."""

    var shape: AbcObject
    var normals: GeoAttr
    var uvs: GeoAttr
    var velocities: GeoAttr
    var colours: GeoAttr

    def __init__(out self, var shape: AbcObject):
        self.shape = shape^
        self.normals = GeoAttr(3)
        self.uvs = GeoAttr(2)
        self.velocities = GeoAttr(3)
        self.colours = GeoAttr(4)

    def frames(self) -> Int:
        return len(self.shape.pos)


@fieldwise_init
struct GeoCameraFrame(Copyable, ImplicitlyCopyable, Movable):
    var position: Vec3
    var rotation: Quat
    var focal_length: Float32  # mm
    var film_width: Float32  # mm
    var film_height: Float32  # mm
    var film_offset_x: Float32  # mm, to the right; `GeoCamera.pose` does not apply the offsets
    var film_offset_y: Float32
    var squeeze: Float32  # anamorphic lens: the picture is this many times wider than the film
    var f_stop: Float32
    var focus_distance: Float32  # metres
    var near: Float32
    var far: Float32

    def fov_y(self, aspect: Real) -> Real:
        """The vertical field of view (radians) of a picture `aspect` times as wide as high that shows the film's whole
        width, as Blender renders a camera with its default sensor fit."""
        var half = self.film_width * self.squeeze * 0.5 / max(self.focal_length, 1e-6)
        return Real(2.0 * atan2(Float64(half) / max(Float64(aspect), 1e-6), 1.0))

    def numbers(self) -> List[Float32]:
        return [Float32(self.position[0]), Float32(self.position[1]), Float32(self.position[2]), Float32(self.rotation.x),
                Float32(self.rotation.y), Float32(self.rotation.z), Float32(self.rotation.w), self.focal_length, self.film_width,
                self.film_height, self.film_offset_x, self.film_offset_y, self.squeeze, self.f_stop, self.focus_distance, self.near, self.far]

    @staticmethod
    def of(v: List[Float32]) -> Self:
        return Self(Vec3(v[0], v[1], v[2], 0), Quat(v[3], v[4], v[5], v[6]), v[7], v[8], v[9], v[10], v[11], v[12], v[13], v[14], v[15], v[16])


struct GeoCamera(Copyable, Movable):
    """A camera: one frame when it never changes, else one per frame."""

    var name: String
    var frames: List[GeoCameraFrame]

    def __init__(out self, var name: String):
        self.name = name^
        self.frames = List[GeoCameraFrame]()

    def at(self, frame: Float64) -> GeoCameraFrame:
        """The camera at a frame number with a fraction: every number blended between the two frames around it, the
        rotation along the shorter way. Before the first frame and after the last it stands still."""
        var n = len(self.frames)
        var x = max(0.0, min(frame, Float64(n - 1))) if isfinite(frame) else 0.0
        var i = Int(floor(x))
        var t = Float32(x - Float64(i))
        if t == 0:
            return self.frames[i]
        var a = self.frames[i].numbers()
        var b = self.frames[i + 1].numbers()
        var d = a[3] * b[3] + a[4] * b[4] + a[5] * b[5] + a[6] * b[6]
        for k in range(CAMERA_NUMBERS):
            var to = -b[k] if d < 0 and k >= 3 and k < 7 else b[k]
            a[k] += (to - a[k]) * t
        var out = GeoCameraFrame.of(a)
        out.rotation = out.rotation.normalized()
        return out

    def pose(self, frame: Float64, aspect: Real) -> CameraPose:
        """What `View(pose, aspect)` takes."""
        var c = self.at(frame)
        return CameraPose(c.position, c.rotation, c.fov_y(aspect), aspect, Real(c.near), Real(c.far))


struct GeometryCache(Movable):
    var fps: Float64
    var start: Float64  # seconds of frame 0
    var objects: List[GeoObject]
    var cameras: List[GeoCamera]

    def __init__(out self, fps: Float64, start: Float64):
        self.fps = fps
        self.start = start
        self.objects = List[GeoObject]()
        self.cameras = List[GeoCamera]()

    def find(self, name: String) -> Int:
        """The index of the object called `name`, or -1."""
        for i in range(len(self.objects)):
            if self.objects[i].shape.name == name:
                return i
        return -1

    def frames(self) -> Int:
        """The frames of the longest object or camera."""
        var n = 0
        for ref o in self.objects:
            n = max(n, o.frames())
        for ref c in self.cameras:
            n = max(n, len(c.frames))
        return n

    def time_to_frame(self, seconds: Float64) -> Float64:
        """Where `seconds` (on the file's clock, which starts at `start`) is among the frames, with its fraction."""
        return (seconds - self.start) * self.fps

    def frame_at(self, seconds: Float64) -> Int:
        """The frame nearest to `seconds`, clamped to the clip."""
        var x = self.time_to_frame(seconds)
        if not x > 0:
            return 0
        var last = max(self.frames() - 1, 0)
        return last if x >= Float64(last) else Int(floor(x + 0.5))


# ---------------------------------------------------------------- the block

def _put(mut b: List[UInt8], v: UInt64, n: Int):
    for k in range(n):
        b.append(UInt8((v >> UInt64(8 * k)) & 0xFF))


def _put_floats(mut b: List[UInt8], v: List[Float32]):
    for x in v:
        var y = x
        _put(b, UInt64(Pointer(to=y).unsafe_bitcast[UInt32]()[]), 4)


def _put_attr(mut b: List[UInt8], a: GeoAttr):
    _put(b, UInt64(len(a.samples)), 4)
    if not a.present():
        return
    b.append(UInt8(1) if a.scope == .corner else UInt8(0))
    for ref s in a.samples:
        _put(b, UInt64(len(s)), 4)
        _put_floats(b, s)


def write_geometry_cache(var archive: List[UInt8], objects: List[GeoObject], cameras: List[GeoCamera]) -> List[UInt8]:
    """`archive` (an `AbcArchive`'s bytes) with the attributes of its objects, in its order, and the cameras after it.
    Nothing is added when there are none."""
    var any = len(cameras) > 0
    for ref o in objects:
        any = any or o.normals.present() or o.uvs.present() or o.velocities.present() or o.colours.present()
    if not any:
        return archive^
    var at = len(archive)
    _put(archive, UInt64(len(objects)), 4)
    for ref o in objects:
        _put_attr(archive, o.normals)
        _put_attr(archive, o.uvs)
        _put_attr(archive, o.velocities)
        _put_attr(archive, o.colours)
    _put(archive, UInt64(len(cameras)), 4)
    for ref c in cameras:
        _put(archive, UInt64(c.name.byte_length()), 4)
        for ch in c.name.as_bytes():
            archive.append(ch)
        _put(archive, UInt64(len(c.frames)), 4)
        for f in c.frames:
            _put_floats(archive, f.numbers())
    _put(archive, UInt64(at), 8)
    for ch in String(GEO_MAGIC).as_bytes():
        archive.append(ch)
    return archive^


struct _Reader(Movable):
    var at: Int
    var end: Int

    def __init__(out self, at: Int, end: Int):
        self.at = at
        self.end = end

    def uint(mut self, d: List[UInt8], n: Int) raises -> Int:
        if n > self.end - self.at:
            raise Error("geometry cache: the block ends early")
        var v = UInt64(0)
        for k in range(n):
            v |= UInt64(d[self.at + k]) << UInt64(8 * k)
        self.at += n
        return Int(v)

    def floats(mut self, d: List[UInt8], n: Int) raises -> List[Float32]:
        if n > (self.end - self.at) // 4:
            raise Error("geometry cache: the block ends early")
        var out = List[Float32](capacity=n)
        for _ in range(n):
            var u = UInt32(self.uint(d, 4))
            out.append(Pointer(to=u).unsafe_bitcast[Float32]()[])
        return out^

    def attr(mut self, d: List[UInt8], width: Int, shape: AbcObject) raises -> GeoAttr:
        """An attribute, with its sample and value counts checked against the object's frames."""
        var out = GeoAttr(width)
        var n = self.uint(d, 4)
        var nf = len(shape.pos)
        if n == 0:
            return out^
        if n != 1 and n != nf:
            raise Error("geometry cache: " + shape.name + " has " + String(n) + " samples for " + String(nf) + " frames")
        var scope = self.uint(d, 1)
        if scope > 1 or (scope == 1 and shape.kind != AbcKind.mesh):
            raise Error("geometry cache: " + shape.name + " has an attribute of scope " + String(scope))
        out.scope = .corner if scope == 1 else .vertex
        for i in range(n):
            var count = self.uint(d, 4)
            # one sample stands for every frame, so every frame must have as many values
            for f in range(i, i + 1 if n > 1 else nf):
                var want = len(shape.indices[f]) if scope == 1 else len(shape.pos[f]) // 3
                if count != width * want:
                    raise Error("geometry cache: " + shape.name + " frame " + String(f) + " has " + String(count) + " numbers for " + String(want) + " values")
            out.samples.append(self.floats(d, count))
        return out^


def _archive_time(d: List[UInt8]) raises -> Tuple[Float64, Float64, Int]:
    """The frame rate and start time of an `AbcArchive`, its second time sampling (the fifth child of the archive), and
    where the archive ends: after that group of six children, which `AbcArchive` writes last."""
    var r = _Reader(8, len(d))
    r.at = r.uint(d, 8)
    var end = r.at + 56
    if r.at < 0 or r.at > len(d):
        raise Error("geometry cache: the archive has no root")
    if r.uint(d, 8) != 6:
        raise Error("geometry cache: the archive group has the wrong shape")
    for _ in range(4):
        _ = r.uint(d, 8)
    r.at = r.uint(d, 8) & 0x7FFFFFFFFFFFFFFF
    if r.at > len(d):
        raise Error("geometry cache: the time samplings are outside the file")
    _ = r.uint(d, 8)  # the block's size
    r.at += 24  # the identity sampling: u32 samples, f64 step, u32 times, f64 time
    _ = r.uint(d, 4)
    var step = UInt64(r.uint(d, 8))
    _ = r.uint(d, 4)
    var start = UInt64(r.uint(d, 8))
    var s = Pointer(to=step).unsafe_bitcast[Float64]()[]
    var t = Pointer(to=start).unsafe_bitcast[Float64]()[]
    if not (isfinite(s) and s > 0 and isfinite(t)):
        raise Error("geometry cache: the archive has no frame rate")
    return (1.0 / s, t, end)


def read_geometry_cache(d: List[UInt8]) raises -> GeometryCache:
    """An imported `.abc`, or any bytes of `AbcArchive`. Damaged bytes end in an error."""
    var shapes = abc_read(d)
    var time = _archive_time(d)
    var out = GeometryCache(time[0], time[1])
    for ref s in shapes:
        out.objects.append(GeoObject(s.copy()))
    var n = len(d)
    if n == time[2]:
        return out^
    var magic = String(GEO_MAGIC).as_bytes()
    for k in range(8):
        if d[n - 8 + k] != magic[k]:
            raise Error("geometry cache: the file is cut short or has other bytes behind the archive")
    var foot = _Reader(n - 16, n - 8)
    var at = foot.uint(d, 8)
    if at != time[2] or at > n - 16:
        raise Error("geometry cache: the block does not start where the archive ends")
    var r = _Reader(at, n - 16)
    if r.uint(d, 4) != len(out.objects):
        raise Error("geometry cache: the block is for another number of objects")
    for ref o in out.objects:
        o.normals = r.attr(d, 3, o.shape)
        o.uvs = r.attr(d, 2, o.shape)
        o.velocities = r.attr(d, 3, o.shape)
        o.colours = r.attr(d, 4, o.shape)
    var cams = r.uint(d, 4)
    for _ in range(cams):
        var nl = r.uint(d, 4)
        if nl > r.end - r.at:
            raise Error("geometry cache: the block ends early")
        var cam = GeoCamera(String(from_utf8_lossy=d[r.at : r.at + nl]))
        r.at += nl
        var nf = r.uint(d, 4)
        if nf < 1:
            raise Error("geometry cache: camera " + cam.name + " has no frames")
        for _ in range(nf):
            cam.frames.append(GeoCameraFrame.of(r.floats(d, CAMERA_NUMBERS)))
        out.cameras.append(cam^)
    if r.at != r.end:
        raise Error("geometry cache: " + String(r.end - r.at) + " bytes left over in the block")
    return out^
