"""2D sprites and draw layers (#191): the order sprites are drawn in, and the instance records a sprite pass uploads.

Draw order does not read z. It is the tuple

    (sort layer, order within the layer, y if the layer sorts by y, entity id)

compared left to right. Sort layers are a named, ordered list (`DrawLayers.add("background")`, then `"world"`, ...);
a layer can be hidden as a whole and has a parallax factor (1 moves with the world, 0 stays on screen, 0.5 scrolls at
half speed: a far background). In a y-sorted layer a sprite lower on screen (smaller y; y is up) is drawn later, so
it covers what stands behind it. The entity id breaks the remaining ties, so the order is total: the same sprites
give the same order whatever order they were added in, natively and in the wasm64 module.

`SpriteBatch.build` walks the sprites in that order and writes one record of `SPRITE_FLOATS` floats per visible sprite;
consecutive sprites with the same atlas and blend mode form one draw (`SpriteDraw`), so a scene drawn from one atlas
is one draw call per run of sprites that a sprite of another atlas does not interrupt.

Pixel-perfect: `PixelGrid` gives the integer scale and letterbox of a virtual resolution in a window, and
`SpriteBatch.build(..., snap=True)` rounds each sprite's pivot and the camera to whole virtual pixels.

Meshes (#218): a sprite with `mesh >= 0` draws triangles from a `SpriteMeshes` list instead of its frame's quad (a
skinned part of a 2D skeleton). It keeps its place in the draw order; consecutive mesh sprites of the same atlas and
blend mode and lighting are one draw of `MESH_FLOATS`-float vertices in `SpriteBatch.mesh_verts`, and a mesh between
two quads splits their run. A mesh on a lit layer is lit like a sprite.

Record layout, 4 x vec4<f32> per sprite:

    [0] pivot x, pivot y (world, after parallax and snapping), half width, half height (world units)
    [1] u0, v0, u1, v1 (v down; swapped for a flipped sprite)
    [2] tint r, g, b, a
    [3] quad centre minus pivot x, y (world, before rotation), rotation (radians, counter-clockwise), atlas slot
"""
from std.math import floor
from diag.bytes import FNV_OFFSET, fold

from game.sprite_atlas import SpriteAtlas

comptime SPRITE_FLOATS = 16
comptime MESH_FLOATS = 8  # per mesh vertex in SpriteBatch.mesh_verts


enum Blend(Equatable, ImplicitlyCopyable, Writable):
    """How a sprite or a trail meets the picture under it; `code()` is the number in a .lskel file."""

    case alpha  # premultiplied-free alpha blending: src * a + dst * (1 - a)
    case add  # additive: glows, sparks

    def code(self) -> Int:
        match self:
            case .alpha:
                return 0
            case .add:
                return 1

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .alpha
            case 1:
                return .add
            case _:
                raise Error(String("blend mode ", code))



struct DrawLayers(Copyable, Movable):
    """The sort layers of a 2D scene, back to front."""

    var names: List[String]
    var visible: List[Bool]
    var parallax_x: List[Float64]
    var parallax_y: List[Float64]
    var y_sort: List[Bool]
    var lit: List[Bool]  # 2D lights reach this layer (game/lights2d.mojo); off by default

    def __init__(out self):
        self.names = List[String]()
        self.visible = List[Bool]()
        self.parallax_x = List[Float64]()
        self.parallax_y = List[Float64]()
        self.y_sort = List[Bool]()
        self.lit = List[Bool]()

    @staticmethod
    def standard() -> Self:
        """`background`, `world` (sorted by y), `fx`, `ui`."""
        var l = Self()
        _ = l.add("background")
        _ = l.add("world", y_sort=True)
        _ = l.add("fx")
        _ = l.add("ui", parallax_x=0.0, parallax_y=0.0)
        return l^

    def add(mut self, var name: String, y_sort: Bool = False, parallax_x: Float64 = 1.0, parallax_y: Float64 = 1.0) -> Int:
        """Appends a layer in front of the existing ones; returns its index (what `Sprite.layer` holds)."""
        self.names.append(name^)
        self.visible.append(True)
        self.parallax_x.append(parallax_x)
        self.parallax_y.append(parallax_y)
        self.y_sort.append(y_sort)
        self.lit.append(False)
        return len(self.names) - 1

    def index(self, name: String) raises -> Int:
        for i in range(len(self.names)):
            if self.names[i] == name:
                return i
        raise Error("draw layers: no layer named '" + name + "'")

    def count(self) -> Int:
        return len(self.names)

    def set_visible(mut self, layer: Int, on: Bool):
        self.visible[layer] = on

    def set_parallax(mut self, layer: Int, px: Float64, py: Float64):
        self.parallax_x[layer] = px
        self.parallax_y[layer] = py

    def set_y_sort(mut self, layer: Int, on: Bool):
        self.y_sort[layer] = on

    def set_lit(mut self, layer: Int, on: Bool):
        """Whether the 2D lights (game/lights2d.mojo) shade this layer. Unlit layers draw exactly as without lights."""
        self.lit[layer] = on


struct Sprite(Copyable, ImplicitlyCopyable, Movable):
    """One sprite: a frame of an atlas at a world position. Size comes from the frame's pixels and `ppu`."""

    var id: Int  # entity id: the last tie-break of the draw order
    var x: Float64  # the pivot's world position, y up
    var y: Float64
    var z: Float64  # kept for games that mix 2D and 3D; the draw order never reads it
    var layer: Int  # index into DrawLayers
    var order: Int  # order within the layer, smaller first
    var atlas: Int  # index into the atlas list given to SpriteBatch.build
    var frame: Int  # frame index in that atlas
    var scale_x: Float64
    var scale_y: Float64
    var angle: Float64  # radians, counter-clockwise, about the pivot
    var flip_x: Bool
    var flip_y: Bool
    var r: Float32
    var g: Float32
    var b: Float32
    var a: Float32
    var blend: Blend
    var visible: Bool
    var use_sort_y: Bool  # a y-sorted layer sorts by sort_y instead of y (the parts of one skeleton share their root's)
    var sort_y: Float64
    var mesh: Int  # -1: a quad from the frame; else a mesh in the SpriteMeshes given to build (x, y is its pivot)

    def __init__(out self, id: Int, x: Float64, y: Float64, layer: Int, atlas: Int, frame: Int, order: Int = 0):
        self.id = id
        self.x = x
        self.y = y
        self.z = 0.0
        self.layer = layer
        self.order = order
        self.atlas = atlas
        self.frame = frame
        self.scale_x = 1.0
        self.scale_y = 1.0
        self.angle = 0.0
        self.flip_x = False
        self.flip_y = False
        self.r = 1.0
        self.g = 1.0
        self.b = 1.0
        self.a = 1.0
        self.blend = .alpha
        self.visible = True
        self.use_sort_y = False
        self.sort_y = 0.0
        self.mesh = -1


def _float_key(v: Float64) -> Int:
    """An integer with the same order as v (for finite v; -0.0 and 0.0 map to the same key)."""
    var b = Int((v + 0.0).to_bits())  # + 0.0 turns -0.0 into 0.0
    return b if b >= 0 else b ^ 0x7FFFFFFFFFFFFFFF


@fieldwise_init
struct _Key(Copyable, ImplicitlyCopyable, Movable):
    var major: Int  # layer * 2^32 + order + 2^31
    var y: Int  # _float_key(-y) in a y-sorted layer, else 0
    var id: Int
    var index: Int  # into the sprite list


def _key_less(a: _Key, b: _Key) -> Bool:
    if a.major != b.major:
        return a.major < b.major
    if a.y != b.y:
        return a.y < b.y
    return a.id < b.id


def _merge_pass(src: List[_Key], mut dst: List[_Key], width: Int, n: Int):
    """One bottom-up pass: merges each pair of runs of `width` from src into dst. A pair already in order is copied."""
    var lo = 0
    while lo < n:
        var mid = min(lo + width, n)
        var hi = min(lo + 2 * width, n)
        if mid >= hi or not _key_less(src[mid], src[mid - 1]):
            for k in range(lo, hi):
                dst[k] = src[k]
            lo += 2 * width
            continue
        var a = lo
        var b = mid
        var o = lo
        while a < mid and b < hi:
            if _key_less(src[b], src[a]):
                dst[o] = src[b]
                b += 1
            else:
                dst[o] = src[a]
                a += 1
            o += 1
        while a < mid:
            dst[o] = src[a]
            a += 1
            o += 1
        while b < hi:
            dst[o] = src[b]
            b += 1
            o += 1
        lo += 2 * width


def draw_order(sprites: List[Sprite], layers: DrawLayers, hint: List[Int] = List[Int]()) -> List[Int]:
    """Indices of the sprites to draw, back to front. Hidden sprites and sprites on hidden layers are left out.

    Bottom-up merge sort over a total order: the result does not depend on the input order unless two sprites share an
    id and every other key. Each sprite's keys are packed into one 32-byte record first (y as an integer with the same
    order). A merge of two runs that are already in order is skipped, so input that is nearly sorted costs little:
    `hint` is an earlier result (`SpriteBatch` passes last frame's order); the keys are laid out in that order first,
    then the sprites it does not name. The hint changes the time, never the result."""
    var keys = List[_Key](capacity=len(sprites))
    var seen = List[Bool](length=len(sprites), fill=False)
    for h in range(len(hint) + len(sprites)):
        var i = hint[h] if h < len(hint) else h - len(hint)
        if i < 0 or i >= len(sprites) or seen[i]:
            continue
        seen[i] = True
        ref s = sprites[i]
        if s.visible and s.layer >= 0 and s.layer < layers.count() and layers.visible[s.layer]:
            var yk = _float_key(-(s.sort_y if s.use_sort_y else s.y)) if layers.y_sort[s.layer] else 0
            keys.append(_Key(s.layer * 4294967296 + (s.order + 2147483648), yk, s.id, i))
    var n = len(keys)
    var tmp = List[_Key](length=n, fill=_Key(0, 0, 0, 0))
    var width = 1
    var in_keys = True  # where the last pass wrote: keys or tmp
    while width < n:
        if in_keys:
            _merge_pass(keys, tmp, width, n)
        else:
            _merge_pass(tmp, keys, width, n)
        in_keys = not in_keys
        width *= 2
    var order = List[Int](capacity=n)
    for i in range(n):
        order.append(keys[i].index if in_keys else tmp[i].index)
    return order^


@fieldwise_init
struct PixelGrid(Copyable, ImplicitlyCopyable, Movable):
    """A virtual resolution shown at a whole-number scale, centred in the window (letterbox / pillarbox bars)."""

    var scale: Int  # window pixels per virtual pixel, at least 1
    var x: Int  # the viewport's left edge in the window
    var y: Int  # its top edge
    var w: Int  # its size in window pixels: virtual size * scale
    var h: Int

    @staticmethod
    def fit(virtual_w: Int, virtual_h: Int, window_w: Int, window_h: Int) -> Self:
        var s = max(1, min(window_w // max(virtual_w, 1), window_h // max(virtual_h, 1)))
        var w = virtual_w * s
        var h = virtual_h * s
        return Self(s, (window_w - w) // 2, (window_h - h) // 2, w, h)


def snap(v: Float64, ppu: Float64) -> Float64:
    """v rounded to the nearest whole virtual pixel (ppu pixels per world unit); halves round up."""
    return floor(v * ppu + 0.5) / ppu


struct SpriteDraw(Copyable, ImplicitlyCopyable, Movable):
    """One draw call: `count` records from `first`, all with the same atlas, blend mode and lighting (`lit`: on a layer
    that 2D lights reach, game/lights2d.mojo); or for a mesh draw `count` vertices (whole triangles) from vertex
    `first` of `SpriteBatch.mesh_verts`."""

    var atlas: Int
    var blend: Blend
    var first: Int
    var count: Int
    var lit: Bool
    var mesh: Bool

    def __init__(out self, atlas: Int, blend: Blend, first: Int, count: Int, lit: Bool = False, mesh: Bool = False):
        self.atlas = atlas
        self.blend = blend
        self.first = first
        self.count = count
        self.lit = lit
        self.mesh = mesh


struct SpriteMeshes(Copyable, Movable, Sized):
    """Triangle meshes for sprites (skinned skeleton parts, #218): per mesh a run of vertices, three per triangle,
    each x, y (world, y up, before parallax) and u, v (atlas texture coordinates, v down). A sprite with
    `mesh = index` draws that mesh instead of its frame's quad, at the sprite's place in the draw order; its x, y is
    the point parallax and snapping move, and every vertex moves with it. `clear` once per frame keeps capacity."""

    var verts: List[Float32]
    var first: List[Int]  # first vertex of each mesh
    var count: List[Int]  # its vertex count, a multiple of 3

    def __init__(out self):
        self.verts = List[Float32]()
        self.first = List[Int]()
        self.count = List[Int]()

    def clear(mut self):
        self.verts.clear()
        self.first.clear()
        self.count.clear()

    def __len__(self) -> Int:
        return len(self.first)

    def begin(mut self) -> Int:
        """Start a mesh; vertices `add`ed until the next `begin` belong to it. Returns its index."""
        self.first.append(len(self.verts) // 4)
        self.count.append(0)
        return len(self.first) - 1

    def add(mut self, x: Float64, y: Float64, u: Float32, v: Float32):
        self.verts.append(Float32(x))
        self.verts.append(Float32(y))
        self.verts.append(u)
        self.verts.append(v)
        self.count[len(self.count) - 1] += 1


struct SpriteBatch(Movable):
    """The records and draws of one frame. Reuse one batch across frames: `build` keeps the lists' capacity."""

    var records: List[Float32]
    var draws: List[SpriteDraw]
    var ids: List[Int]  # the entity id of each record and mesh, in draw order (what the ordering tests compare)
    var order: List[Int]  # the sprite indices of the last build, in draw order: the next build's sort hint
    var mesh_verts: List[Float32]  # MESH_FLOATS per vertex: x, y (world, after parallax and snapping), u, v, r, g, b, a

    def __init__(out self):
        self.order = List[Int]()
        self.records = List[Float32]()
        self.draws = List[SpriteDraw]()
        self.ids = List[Int]()
        self.mesh_verts = List[Float32]()

    def record_count(self) -> Int:
        return len(self.records) // SPRITE_FLOATS

    def mesh_vertex_count(self) -> Int:
        return len(self.mesh_verts) // MESH_FLOATS

    def sprite_count(self) -> Int:
        return len(self.ids)

    def clear(mut self):
        self.records.clear()
        self.draws.clear()
        self.ids.clear()
        self.mesh_verts.clear()

    def push_record(
        mut self, px: Float64, py: Float64, hw: Float64, hh: Float64, u0: Float32, v0: Float32, u1: Float32, v1: Float32,
        r: Float32, g: Float32, b: Float32, a: Float32, ox: Float64, oy: Float64, angle: Float64, atlas: Int, blend: Blend, id: Int,
        lit: Bool = False,
    ):
        """Appends one record (layout in the module docstring) and extends the last draw or starts a new one."""
        var k = self.record_count()
        self.records.append(Float32(px))
        self.records.append(Float32(py))
        self.records.append(Float32(hw))
        self.records.append(Float32(hh))
        self.records.append(u0)
        self.records.append(v0)
        self.records.append(u1)
        self.records.append(v1)
        self.records.append(r)
        self.records.append(g)
        self.records.append(b)
        self.records.append(a)
        self.records.append(Float32(ox))
        self.records.append(Float32(oy))
        self.records.append(Float32(angle))
        self.records.append(Float32(atlas))
        self.ids.append(id)
        var nd = len(self.draws)
        if nd > 0 and not self.draws[nd - 1].mesh and self.draws[nd - 1].atlas == atlas and self.draws[nd - 1].blend == blend and self.draws[nd - 1].lit == lit:
            self.draws[nd - 1].count += 1
        else:
            self.draws.append(SpriteDraw(atlas, blend, k, 1, lit))

    def push_sprite(
        mut self, s: Sprite, layers: DrawLayers, atlases: List[SpriteAtlas], cx: Float64, cy: Float64, ppu: Float64,
        snap_pixels: Bool, meshes: SpriteMeshes = SpriteMeshes(),
    ) raises:
        """One sprite's record, or its mesh's vertices. cx, cy: the camera, already snapped if snap_pixels."""
        if s.atlas < 0 or s.atlas >= len(atlases):
            raise Error("sprite " + String(s.id) + ": atlas " + String(s.atlas) + " of " + String(len(atlases)))
        ref at = atlases[s.atlas]
        if s.frame < 0 or s.frame >= len(at.frames):
            raise Error("sprite " + String(s.id) + ": frame " + String(s.frame) + " of " + String(len(at.frames)))
        var f = at.frames[s.frame]
        var px = s.x + cx * (1.0 - layers.parallax_x[s.layer])
        var py = s.y + cy * (1.0 - layers.parallax_y[s.layer])
        if snap_pixels:
            px = snap(px, ppu)
            py = snap(py, ppu)
        if s.mesh >= 0:
            self.push_mesh(s, meshes, px - s.x, py - s.y, layers.lit[s.layer])
            return
        var inv = 1.0 / ppu
        var sx = s.scale_x * inv
        var sy = s.scale_y * inv
        var hw = Float64(f.w) * 0.5 * sx
        var hh = Float64(f.h) * 0.5 * sy
        # the quad centre relative to the pivot: the pivot is (pivot_x, pivot_y) pixels from the top-left, y down
        var ox = (Float64(f.w) * 0.5 - Float64(f.pivot_x)) * sx
        var oy = (Float64(f.pivot_y) - Float64(f.h) * 0.5) * sy
        if s.flip_x:
            ox = -ox
        if s.flip_y:
            oy = -oy
        var uv = at.uv(s.frame)
        var u0 = uv[0]
        var v0 = uv[1]
        var u1 = uv[2]
        var v1 = uv[3]
        if s.flip_x:
            u0, u1 = u1, u0
        if s.flip_y:
            v0, v1 = v1, v0
        self.push_record(
            px, py, hw, hh, u0, v0, u1, v1, s.r, s.g, s.b, s.a, ox, oy, s.angle, s.atlas, s.blend, s.id, layers.lit[s.layer],
        )

    def push_mesh(mut self, s: Sprite, meshes: SpriteMeshes, dx: Float64, dy: Float64, lit: Bool = False) raises:
        """The sprite's mesh, moved by (dx, dy) (parallax and snapping of its pivot) and tinted, as one mesh draw or an
        extension of the last one."""
        if s.mesh >= len(meshes):
            raise Error("sprite " + String(s.id) + ": mesh " + String(s.mesh) + " of " + String(len(meshes)))
        var mf = meshes.first[s.mesh]
        var mc = meshes.count[s.mesh]
        var v0 = self.mesh_vertex_count()
        for vi in range(mf, mf + mc):
            var o = vi * 4
            self.mesh_verts.append(Float32(Float64(meshes.verts[o]) + dx))
            self.mesh_verts.append(Float32(Float64(meshes.verts[o + 1]) + dy))
            self.mesh_verts.append(meshes.verts[o + 2])
            self.mesh_verts.append(meshes.verts[o + 3])
            self.mesh_verts.append(s.r)
            self.mesh_verts.append(s.g)
            self.mesh_verts.append(s.b)
            self.mesh_verts.append(s.a)
        self.ids.append(s.id)
        var md = len(self.draws)
        if md > 0 and self.draws[md - 1].mesh and self.draws[md - 1].atlas == s.atlas and self.draws[md - 1].blend == s.blend and self.draws[md - 1].lit == lit:
            self.draws[md - 1].count += mc
        else:
            self.draws.append(SpriteDraw(s.atlas, s.blend, v0, mc, lit, True))

    def build(
        mut self,
        sprites: List[Sprite],
        layers: DrawLayers,
        atlases: List[SpriteAtlas],
        cam_x: Float64,
        cam_y: Float64,
        ppu: Float64,
        snap_pixels: Bool = False,
        meshes: SpriteMeshes = SpriteMeshes(),
    ) raises:
        """Orders the sprites and writes their records. `ppu` is atlas pixels per world unit; the camera position is
        what parallax is relative to (a layer with parallax p is shifted by cam * (1 - p)). A sprite with `mesh >= 0`
        writes that mesh of `meshes` to `mesh_verts` instead of a record. Tilemaps join the same order through
        `game/tilemap.mojo` `build_scene`."""
        self.clear()
        self.order = draw_order(sprites, layers, self.order)
        var cx = snap(cam_x, ppu) if snap_pixels else cam_x
        var cy = snap(cam_y, ppu) if snap_pixels else cam_y
        for k in range(len(self.order)):
            self.push_sprite(sprites[self.order[k]], layers, atlases, cx, cy, ppu, snap_pixels, meshes)


def ids_hash(ids: List[Int]) -> UInt64:
    """FNV-1a over the ids, for comparing a draw order across targets."""
    var h = FNV_OFFSET
    for i in range(len(ids)):
        h = fold(h, UInt64(ids[i]))
    return h
