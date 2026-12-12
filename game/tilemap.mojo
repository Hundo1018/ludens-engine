"""Tilemaps (#191): grids of atlas frames drawn by the sprite pass, autotiling, and collision rectangles for ludens-core.

A `TileLayer` is a grid of cells, row 0 at the top. A cell holds a tile index into the map's `TileSet` (`EMPTY` for
none) with optional flip bits. The layer belongs to a sort layer of `DrawLayers` and has an `order` like a sprite; in
the draw order it comes before the sprites with the same (sort layer, order), and its tiles draw row by row from the
top. `SpriteBatch.build(..., tiles=...)` writes only the tiles inside the camera's view (plus one tile of margin).

    origin (ox, oy) = the layer's top-left corner in the world, y up
    cell (c, r) covers x in [ox + c * tw, ox + (c + 1) * tw] and y in [oy - (r + 1) * th, oy - r * th]

where tw, th are the tile size in world units (tile pixels / ppu).

Autotiling: a tile can carry a terrain id and a neighbour mask. `autotile` rewrites the cells of a layer from a grid of
terrain ids: each cell gets the tile of its terrain whose mask matches its same-terrain neighbours. Two rule kinds:
`AUTOTILE_4` (bits N=1, E=2, S=4, W=8; 16 tiles) and `AUTOTILE_BLOB` (the 8 neighbours, N=1 NE=2 E=4 SE=8 S=16 SW=32
W=64 NW=128, a corner counting only when both of its edges are set: 47 distinct masks). A mask with no tile falls back
to the terrain's tile with mask 0... then to the first tile of the terrain.

Collision: each tile has a list of rectangles in tile pixels (y down; a full tile is one rectangle). `solid_rects`
returns the layer's solid area in world units: runs of full tiles merged into as few rectangles as a greedy row-then-
column merge finds, other rectangles one per tile. `add_to_world` adds them to a ludens-core `EmbedWorld` as static
boxes `depth` deep along z, with a collision category and mask (`EmbedWorld.set_layer`).

Binary file: `.ltilemap` v1, written by `scripts/assets/convert_tilemap.py` from a Tiled map (`.tmj`) and by
`ltilemap_bytes` (the editor's tile painter, #150):

    magic b"LTMP", u32 version = 1, u32 tile count, u32 layer count, u32 tile width px, u32 tile height px
    each tile:  u32 name length, name (the atlas frame), u32 terrain (0 = none), u32 rule kind, u32 mask,
                u32 rectangle count, each rectangle i32 x, y, w, h (tile pixels, y down)
    each layer: u32 name length, name, u32 sort layer name length, sort layer name, i32 order,
                i32 origin x, origin y (in tile pixels, y up), u32 columns, u32 rows,
                columns * rows x u32 cells, row 0 first: 0 = empty, else tile index + 1, bit 31 flip x, bit 30 flip y
"""
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from std.math import floor

from game.sprite_atlas import SpriteAtlas
from game.sprites import BLEND_ALPHA, DrawLayers, Sprite, SpriteBatch, SpriteMeshes, draw_order, snap

comptime EMPTY = -1
comptime FLIP_X = 1 << 29  # cell bits above the tile index
comptime FLIP_Y = 1 << 30
comptime TILE_MASK = (1 << 29) - 1

comptime AUTOTILE_NONE = 0
comptime AUTOTILE_4 = 1
comptime AUTOTILE_BLOB = 2

comptime LTILEMAP_VERSION = 1


@fieldwise_init
struct TileRect(Copyable, ImplicitlyCopyable, Movable):
    """A rectangle: in tile pixels (y down) on a tile, in world units (x0 < x1, y0 < y1, y up) from solid_rects."""

    var x0: Float64
    var y0: Float64
    var x1: Float64
    var y1: Float64


struct Tile(Copyable, Movable):
    var name: String  # the atlas frame
    var frame: Int  # its index in the bound atlas (TileSet.bind), -1 before
    var terrain: Int
    var rule: Int
    var mask: Int
    var rects: List[TileRect]  # collision, tile pixels, y down

    def __init__(out self, var name: String, terrain: Int = 0, rule: Int = AUTOTILE_NONE, mask: Int = 0):
        self.name = name^
        self.frame = -1
        self.terrain = terrain
        self.rule = rule
        self.mask = mask
        self.rects = List[TileRect]()


struct TileSet(Copyable, Movable):
    var tiles: List[Tile]
    var tile_w: Int  # pixels
    var tile_h: Int
    var atlas: Int  # index into the sprite pass's atlases, set by bind

    def __init__(out self, tile_w: Int, tile_h: Int):
        self.tiles = List[Tile]()
        self.tile_w = tile_w
        self.tile_h = tile_h
        self.atlas = -1

    def add(mut self, var t: Tile) -> Int:
        self.tiles.append(t^)
        return len(self.tiles) - 1

    def bind(mut self, atlas_index: Int, atlas: SpriteAtlas) raises:
        """Resolves every tile's frame name in the atlas; raises naming the first that is missing."""
        self.atlas = atlas_index
        for i in range(len(self.tiles)):
            self.tiles[i].frame = atlas.frame_index(self.tiles[i].name)

    def is_full(self, tile: Int) -> Bool:
        """One collision rectangle covering the whole tile."""
        if tile < 0 or tile >= len(self.tiles) or len(self.tiles[tile].rects) != 1:
            return False
        var r = self.tiles[tile].rects[0]
        return r.x0 <= 0.0 and r.y0 <= 0.0 and r.x1 >= Float64(self.tile_w) and r.y1 >= Float64(self.tile_h)


struct TileLayer(Copyable, Movable):
    var name: String
    var cols: Int
    var rows: Int
    var cells: List[Int]  # row 0 first; EMPTY or tile index | FLIP_X | FLIP_Y
    var layer: Int  # sort layer (index into DrawLayers)
    var order: Int
    var origin_x: Float64  # top-left corner, world units
    var origin_y: Float64
    var visible: Bool

    def __init__(out self, var name: String, cols: Int, rows: Int, layer: Int, order: Int = 0):
        self.name = name^
        self.cols = cols
        self.rows = rows
        self.cells = List[Int](length=cols * rows, fill=EMPTY)
        self.layer = layer
        self.order = order
        self.origin_x = 0.0
        self.origin_y = 0.0
        self.visible = True

    def get(self, c: Int, r: Int) -> Int:
        if c < 0 or r < 0 or c >= self.cols or r >= self.rows:
            return EMPTY
        return self.cells[r * self.cols + c]

    def set(mut self, c: Int, r: Int, cell: Int):
        if c >= 0 and r >= 0 and c < self.cols and r < self.rows:
            self.cells[r * self.cols + c] = cell

    def cell_at(self, x: Float64, y: Float64, tw: Float64, th: Float64) -> Tuple[Int, Int]:
        """The (column, row) containing the world point; may be outside the grid."""
        var c = Int((x - self.origin_x) / tw // 1.0)
        var r = Int((self.origin_y - y) / th // 1.0)
        return (c, r)


struct TileMap(Copyable, Movable):
    var tileset: TileSet
    var layers: List[TileLayer]

    def __init__(out self, var tileset: TileSet):
        self.tileset = tileset^
        self.layers = List[TileLayer]()

    def layer_index(self, name: String) raises -> Int:
        for i in range(len(self.layers)):
            if self.layers[i].name == name:
                return i
        raise Error("tilemap: no layer named '" + name + "'")


# ------------------------------------------------------------------ autotiling

def blob_reduce(mask8: Int) -> Int:
    """Drops each corner bit whose two edges are not both set: 256 masks -> 47."""
    var m = mask8 & 0x55  # N E S W
    if (mask8 & 2) != 0 and (mask8 & 1) != 0 and (mask8 & 4) != 0:
        m |= 2
    if (mask8 & 8) != 0 and (mask8 & 4) != 0 and (mask8 & 16) != 0:
        m |= 8
    if (mask8 & 32) != 0 and (mask8 & 16) != 0 and (mask8 & 64) != 0:
        m |= 32
    if (mask8 & 128) != 0 and (mask8 & 64) != 0 and (mask8 & 1) != 0:
        m |= 128
    return m


def _neighbour_mask(terrain: List[Int], cols: Int, rows: Int, c: Int, r: Int, rule: Int) -> Int:
    var t = terrain[r * cols + c]

    def same(dc: Int, dr: Int) capturing -> Bool:
        var cc = c + dc
        var rr = r + dr
        if cc < 0 or rr < 0 or cc >= cols or rr >= rows:
            return True  # the map's edge continues the terrain, so a filled border has no seam
        return terrain[rr * cols + cc] == t

    if rule == AUTOTILE_4:
        return (1 if same(0, -1) else 0) | (2 if same(1, 0) else 0) | (4 if same(0, 1) else 0) | (8 if same(-1, 0) else 0)
    var m = 0
    if same(0, -1):
        m |= 1
    if same(1, -1):
        m |= 2
    if same(1, 0):
        m |= 4
    if same(1, 1):
        m |= 8
    if same(0, 1):
        m |= 16
    if same(-1, 1):
        m |= 32
    if same(-1, 0):
        m |= 64
    if same(-1, -1):
        m |= 128
    return blob_reduce(m)


def autotile(mut layer: TileLayer, terrain: List[Int], tileset: TileSet) raises:
    """Rewrites every cell from a grid of terrain ids (same size as the layer, 0 = leave the cell empty)."""
    if len(terrain) != layer.cols * layer.rows:
        raise Error("autotile: terrain grid has " + String(len(terrain)) + " cells, the layer " + String(layer.cols * layer.rows))
    for r in range(layer.rows):
        for c in range(layer.cols):
            var t = terrain[r * layer.cols + c]
            if t == 0:
                layer.set(c, r, EMPTY)
                continue
            var first = -1
            var zero = -1
            var hit = -1
            var rule = AUTOTILE_NONE
            for i in range(len(tileset.tiles)):
                ref tl = tileset.tiles[i]
                if tl.terrain != t:
                    continue
                if first < 0:
                    first = i
                    rule = tl.rule
                if tl.mask == 0 and zero < 0:
                    zero = i
            if first < 0:
                raise Error("autotile: no tile has terrain " + String(t))
            var want = _neighbour_mask(terrain, layer.cols, layer.rows, c, r, rule) if rule != AUTOTILE_NONE else 0
            for i in range(len(tileset.tiles)):
                ref tl = tileset.tiles[i]
                if tl.terrain == t and tl.mask == want:
                    hit = i
                    break
            layer.set(c, r, hit if hit >= 0 else (zero if zero >= 0 else first))


# ------------------------------------------------------------------ collision

def solid_rects(layer: TileLayer, tileset: TileSet, ppu: Float64) -> List[TileRect]:
    """The layer's collision area in world units. Full tiles: each row's runs, then runs with the same columns on
    consecutive rows merged into one rectangle. Partial tiles: their rectangles one by one."""
    var tw = Float64(tileset.tile_w) / ppu
    var th = Float64(tileset.tile_h) / ppu
    var out = List[TileRect]()
    # open[c0 * (cols + 1) + c1] would be sparse; keep the runs of the previous row instead
    var prev_c0 = List[Int]()
    var prev_c1 = List[Int]()
    var prev_r0 = List[Int]()
    for r in range(layer.rows + 1):
        var cur_c0 = List[Int]()
        var cur_c1 = List[Int]()
        if r < layer.rows:
            var c = 0
            while c < layer.cols:
                var cell = layer.get(c, r)
                if cell != EMPTY and tileset.is_full(cell & TILE_MASK):
                    var c0 = c
                    while c < layer.cols and layer.get(c, r) != EMPTY and tileset.is_full(layer.get(c, r) & TILE_MASK):
                        c += 1
                    cur_c0.append(c0)
                    cur_c1.append(c)
                else:
                    c += 1
        var cur_r0 = List[Int]()
        for i in range(len(cur_c0)):
            var start = r
            for j in range(len(prev_c0)):
                if prev_c0[j] == cur_c0[i] and prev_c1[j] == cur_c1[i]:
                    start = prev_r0[j]
                    prev_r0[j] = -1  # continued
            cur_r0.append(start)
        for j in range(len(prev_c0)):
            if prev_r0[j] >= 0:  # ended at row r - 1
                out.append(TileRect(
                    layer.origin_x + Float64(prev_c0[j]) * tw, layer.origin_y - Float64(r) * th,
                    layer.origin_x + Float64(prev_c1[j]) * tw, layer.origin_y - Float64(prev_r0[j]) * th,
                ))
        prev_c0 = cur_c0^
        prev_c1 = cur_c1^
        prev_r0 = cur_r0^
    for r in range(layer.rows):
        for c in range(layer.cols):
            var cell = layer.get(c, r)
            if cell == EMPTY or tileset.is_full(cell & TILE_MASK):
                continue
            var ti = cell & TILE_MASK
            if ti >= len(tileset.tiles):
                continue
            for k in range(len(tileset.tiles[ti].rects)):
                var q = tileset.tiles[ti].rects[k]
                var x0 = q.x0
                var x1 = q.x1
                var y0 = q.y0
                var y1 = q.y1
                if (cell & FLIP_X) != 0:
                    x0 = Float64(tileset.tile_w) - q.x1
                    x1 = Float64(tileset.tile_w) - q.x0
                if (cell & FLIP_Y) != 0:
                    y0 = Float64(tileset.tile_h) - q.y1
                    y1 = Float64(tileset.tile_h) - q.y0
                var left = layer.origin_x + Float64(c) * tw
                var top = layer.origin_y - Float64(r) * th
                out.append(TileRect(left + x0 / ppu, top - y1 / ppu, left + x1 / ppu, top - y0 / ppu))
    return out^


def add_to_world(mut world: EmbedWorld, rects: List[TileRect], depth: Float64, category: UInt32 = 1, mask: UInt32 = 0xFFFFFFFF) raises -> List[Int64]:
    """Each rectangle as a static box centred on z = 0, `depth` deep; returns the body handles."""
    var out = List[Int64]()
    for i in range(len(rects)):
        var q = rects[i]
        var h = world.add_box(
            Vec3(Real((q.x0 + q.x1) * 0.5), Real((q.y0 + q.y1) * 0.5), Real(0.0), Real(0.0)),
            Vec3(Real((q.x1 - q.x0) * 0.5), Real((q.y1 - q.y0) * 0.5), Real(depth * 0.5), Real(0.0)),
            Real(0.0), True,
        )
        world.set_layer(h, category, mask)
        out.append(h)
    return out^


# ------------------------------------------------------------------ .ltilemap

def _u32(b: List[UInt8], off: Int) raises -> Int:
    if off + 4 > len(b):
        raise Error("ltilemap: read past the end")
    return Int(UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24))


def _i32(b: List[UInt8], off: Int) raises -> Int:
    var u = _u32(b, off)
    return u - 4294967296 if u >= 2147483648 else u


def _name(b: List[UInt8], mut pos: Int) raises -> String:
    var n = _u32(b, pos)
    pos += 4
    if pos + n > len(b):
        raise Error("ltilemap: a name runs past the end")
    var s = String()
    for i in range(n):
        s += chr(Int(b[pos + i]))
    pos += n
    return s^


def parse_ltilemap(b: List[UInt8], layers: DrawLayers, ppu: Float64) raises -> TileMap:
    """The map in a `.ltilemap` v1 file. Each tile layer's sort layer is looked up by name in `layers`; origins are
    converted from tile pixels to world units with `ppu`."""
    if len(b) < 24 or b[0] != UInt8(76) or b[1] != UInt8(84) or b[2] != UInt8(77) or b[3] != UInt8(80):
        raise Error("ltilemap: bad magic (want LTMP)")
    if _u32(b, 4) != LTILEMAP_VERSION:
        raise Error("ltilemap: version " + String(_u32(b, 4)) + ", this reader knows 1")
    var nt = _u32(b, 8)
    var nl = _u32(b, 12)
    var ts = TileSet(_u32(b, 16), _u32(b, 20))
    var pos = 24
    for _ in range(nt):
        var t = Tile(_name(b, pos), _u32(b, pos), _u32(b, pos + 4), _u32(b, pos + 8))
        var nr = _u32(b, pos + 12)
        pos += 16
        for _ in range(nr):
            t.rects.append(TileRect(Float64(_i32(b, pos)), Float64(_i32(b, pos + 4)), Float64(_i32(b, pos) + _i32(b, pos + 8)), Float64(_i32(b, pos + 4) + _i32(b, pos + 12))))
            pos += 16
        _ = ts.add(t^)
    var map = TileMap(ts^)
    for _ in range(nl):
        var name = _name(b, pos)
        var sort = _name(b, pos)
        var order = _i32(b, pos)
        var ox = _i32(b, pos + 4)
        var oy = _i32(b, pos + 8)
        var cols = _u32(b, pos + 12)
        var rows = _u32(b, pos + 16)
        pos += 20
        var l = TileLayer(name^, cols, rows, layers.index(sort), order)
        l.origin_x = Float64(ox) / ppu
        l.origin_y = Float64(oy) / ppu
        for i in range(cols * rows):
            var v = _u32(b, pos + 4 * i)
            if v == 0:
                continue
            var idx = (v & 0x3FFFFFFF) - 1
            if idx >= nt:
                raise Error("ltilemap: layer '" + l.name + "' names tile " + String(idx) + " of " + String(nt))
            l.cells[i] = idx | (FLIP_X if (v & 0x80000000) != 0 else 0) | (FLIP_Y if (v & 0x40000000) != 0 else 0)
        pos += 4 * cols * rows
        map.layers.append(l^)
    if pos != len(b):
        raise Error("ltilemap: " + String(len(b) - pos) + " bytes after the last layer")
    return map^


def _put_u32(mut b: List[UInt8], v: Int):
    var u = UInt32(v & 0xFFFFFFFF)
    for k in range(4):
        b.append(UInt8((u >> UInt32(8 * k)) & 255))


def _put_name(mut b: List[UInt8], name: String):
    _put_u32(b, name.byte_length())
    for c in name.as_bytes():
        b.append(c)


def _px(v: Float64) -> Int:
    """A world or tile-pixel coordinate as the file's whole tile pixels (nearest)."""
    return Int(floor(v + 0.5))


def ltilemap_bytes(map: TileMap, layers: DrawLayers, ppu: Float64) raises -> List[UInt8]:
    """The map as a `.ltilemap` v1 file, the format `parse_ltilemap` reads and `scripts/assets/convert_tilemap.py` writes
    (the editor's tile painter, #150, saves through it). Each layer's sort layer is written by its name in `layers`;
    origins are converted from world units to tile pixels with `ppu`. Collision rectangles are written in whole tile
    pixels, as the format holds them."""
    var b = List[UInt8]()
    for c in "LTMP".as_bytes():
        b.append(c)
    _put_u32(b, LTILEMAP_VERSION)
    _put_u32(b, len(map.tileset.tiles))
    _put_u32(b, len(map.layers))
    _put_u32(b, map.tileset.tile_w)
    _put_u32(b, map.tileset.tile_h)
    for t in map.tileset.tiles:
        _put_name(b, t.name)
        _put_u32(b, t.terrain)
        _put_u32(b, t.rule)
        _put_u32(b, t.mask)
        _put_u32(b, len(t.rects))
        for q in t.rects:
            _put_u32(b, _px(q.x0))
            _put_u32(b, _px(q.y0))
            _put_u32(b, _px(q.x1 - q.x0))
            _put_u32(b, _px(q.y1 - q.y0))
    for l in map.layers:
        if l.layer < 0 or l.layer >= layers.count():
            raise Error("ltilemap: layer '" + l.name + "' has sort layer " + String(l.layer) + " of " + String(layers.count()))
        _put_name(b, l.name)
        _put_name(b, layers.names[l.layer])
        _put_u32(b, l.order)
        _put_u32(b, _px(l.origin_x * ppu))
        _put_u32(b, _px(l.origin_y * ppu))
        _put_u32(b, l.cols)
        _put_u32(b, l.rows)
        for cell in l.cells:
            if cell == EMPTY:
                _put_u32(b, 0)
                continue
            var v = UInt32((cell & TILE_MASK) + 1)
            if (cell & FLIP_X) != 0:
                v |= 0x80000000
            if (cell & FLIP_Y) != 0:
                v |= 0x40000000
            _put_u32(b, Int(v))
    return b^

# ------------------------------------------------------------------ drawing

def push_tiles(
    mut batch: SpriteBatch, map: TileMap, li: Int, layers: DrawLayers, atlases: List[SpriteAtlas], cx: Float64,
    cy: Float64, ppu: Float64, snap_pixels: Bool, half_w: Float64, half_h: Float64,
) raises:
    """The records of one tile layer's cells inside the view (camera +- half_w, half_h, plus a tile), row 0 first.
    half_w <= 0 draws every cell. The tile set must be bound (TileSet.bind)."""
    ref l = map.layers[li]
    ref ts = map.tileset
    if ts.atlas < 0 or ts.atlas >= len(atlases):
        raise Error("tilemap layer '" + l.name + "': the tile set is not bound to an atlas")
    ref at = atlases[ts.atlas]
    var tw = Float64(ts.tile_w) / ppu
    var th = Float64(ts.tile_h) / ppu
    var px = layers.parallax_x[l.layer]
    var py = layers.parallax_y[l.layer]
    var shift_x = cx * (1.0 - px)
    var shift_y = cy * (1.0 - py)
    var c0 = 0
    var c1 = l.cols
    var r0 = 0
    var r1 = l.rows
    if half_w > 0.0:
        # the view in the layer's own frame: a point drawn at x was placed at x - shift_x
        var vx0 = cx - half_w - shift_x
        var vx1 = cx + half_w - shift_x
        var vy0 = cy - half_h - shift_y
        var vy1 = cy + half_h - shift_y
        c0 = max(0, Int(floor((vx0 - l.origin_x) / tw)) - 1)
        c1 = min(l.cols, Int(floor((vx1 - l.origin_x) / tw)) + 2)
        r0 = max(0, Int(floor((l.origin_y - vy1) / th)) - 1)
        r1 = min(l.rows, Int(floor((l.origin_y - vy0) / th)) + 2)
    for r in range(r0, r1):
        for c in range(c0, c1):
            var cell = l.cells[r * l.cols + c]
            if cell == EMPTY:
                continue
            var ti = cell & TILE_MASK
            var fi = ts.tiles[ti].frame
            if fi < 0:
                raise Error("tilemap: tile " + String(ti) + " ('" + ts.tiles[ti].name + "') is not bound")
            var f = at.frames[fi]
            var x = l.origin_x + (Float64(c) + 0.5) * tw + shift_x
            var y = l.origin_y - (Float64(r) + 0.5) * th + shift_y
            if snap_pixels:
                x = snap(x, ppu)
                y = snap(y, ppu)
            var uv = at.uv(fi)
            var u0 = uv[0]
            var v0 = uv[1]
            var u1 = uv[2]
            var v1 = uv[3]
            if (cell & FLIP_X) != 0:
                u0, u1 = u1, u0
            if (cell & FLIP_Y) != 0:
                v0, v1 = v1, v0
            batch.push_record(
                x, y, Float64(f.w) * 0.5 / ppu, Float64(f.h) * 0.5 / ppu, u0, v0, u1, v1, 1.0, 1.0, 1.0, 1.0,
                0.0, 0.0, 0.0, ts.atlas, BLEND_ALPHA, -1, layers.lit[l.layer],
            )


def build_scene(
    mut batch: SpriteBatch, sprites: List[Sprite], maps: List[TileMap], layers: DrawLayers, atlases: List[SpriteAtlas],
    cam_x: Float64, cam_y: Float64, ppu: Float64, snap_pixels: Bool = False, half_w: Float64 = 0.0, half_h: Float64 = 0.0,
    meshes: SpriteMeshes = SpriteMeshes(),
) raises:
    """`SpriteBatch.build` with tile layers in the same order: a tile layer is drawn before the sprites with the same
    (sort layer, order); tile layers among themselves by (sort layer, order, map, layer index). Hidden tile layers and
    tile layers on hidden sort layers are skipped. Tile records carry the id -1."""
    batch.clear()
    batch.order = draw_order(sprites, layers, batch.order)
    var cx = snap(cam_x, ppu) if snap_pixels else cam_x
    var cy = snap(cam_y, ppu) if snap_pixels else cam_y
    # the visible tile layers as (key, map, layer), sorted by key with an insertion sort (a handful of layers)
    var tkey = List[Int]()
    var tmap = List[Int]()
    var tlay = List[Int]()
    for m in range(len(maps)):
        for li in range(len(maps[m].layers)):
            ref l = maps[m].layers[li]
            if not l.visible or l.layer < 0 or l.layer >= layers.count() or not layers.visible[l.layer]:
                continue
            var key = l.layer * 4294967296 + (l.order + 2147483648)
            var at = len(tkey)
            tkey.append(key)
            tmap.append(m)
            tlay.append(li)
            while at > 0 and tkey[at - 1] > key:
                tkey[at] = tkey[at - 1]
                tmap[at] = tmap[at - 1]
                tlay[at] = tlay[at - 1]
                tkey[at - 1] = key
                tmap[at - 1] = m
                tlay[at - 1] = li
                at -= 1
    var t = 0
    for k in range(len(batch.order)):
        ref s = sprites[batch.order[k]]
        var skey = s.layer * 4294967296 + (s.order + 2147483648)
        while t < len(tkey) and tkey[t] <= skey:
            push_tiles(batch, maps[tmap[t]], tlay[t], layers, atlases, cx, cy, ppu, snap_pixels, half_w, half_h)
            t += 1
        batch.push_sprite(s, layers, atlases, cx, cy, ppu, snap_pixels, meshes)
    while t < len(tkey):
        push_tiles(batch, maps[tmap[t]], tlay[t], layers, atlases, cx, cy, ppu, snap_pixels, half_w, half_h)
        t += 1
