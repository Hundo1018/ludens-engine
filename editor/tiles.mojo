"""The tile painter's document (#150): one tile layer over the editor's built-in tile set, the terrain grid autotiling
reads, and each tile's collision rectangles. The map is the runtime's (`game.tilemap`: `TileMap`, `autotile`,
`solid_rects`), and it is saved two ways: as rows of the scene text (below) and as a `.ltilemap` v1 file
(`game.tilemap.ltilemap_bytes`, `ludens-core tilemap <scene> <out>`), the file `parse_ltilemap` reads.

The built-in tile set (`builtin_tileset`, `builtin_atlas`): 16 x 16 pixel tiles drawn in code, so the painter needs no
image file:

    0 stone   full collision        2 plank   collision on its top half (a platform)
    1 brick   full collision        3 spike   no collision
    4 .. 19   grass/<mask>   terrain 1, AUTOTILE_4 (mask bits N=1 E=2 S=4 W=8: the sides that continue), full collision
    20 .. 35  water/<mask>   terrain 2, AUTOTILE_4, no collision

A cell painted with a tile keeps it; a cell painted with a terrain gets the terrain's tile for its neighbours, and its
neighbours are worked out again (`autotile_cells`), so the painter shows the autotile result as it paints.

Scene rows (one map per scene, origin at the world's (0, rows): one tile is one world unit):

    tiles.size = <cols> <rows>
    tiles.row.<r> = <cell> ...         every row, from 0 at the top: -1 empty, else the tile index
    tiles.terrain.<r> = <t> ...        every row, only when some cell has a terrain
    tiles.shape.<tile> = <x> <y> <w> <h>, ...   a tile whose rectangles differ from the built-in ones (`none` = no
                                                rectangle), in tile pixels, y down"""
from embed.scene_io import SceneField
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import DrawLayers
from game.tilemap import AUTOTILE_4, EMPTY, Tile, TileLayer, TileMap, TileRect, TileSet, autotile, ltilemap_bytes

comptime TILE_PX = 16
comptime TERRAIN_GRASS = 1
comptime TERRAIN_WATER = 2
comptime PLAIN_TILES = 4  # stone, brick, plank, spike
comptime TILES_PREFIX = "tiles."
comptime MAX_SIDE = 256  # columns or rows
comptime CELL_PAD = 18  # an atlas cell: the tile and a border of one repeated texel on each side
comptime ATLAS_COLS = 6


def builtin_tileset() -> TileSet:
    var ts = TileSet(TILE_PX, TILE_PX)
    var names = List[String]()
    names.append("stone")
    names.append("brick")
    names.append("plank")
    names.append("spike")
    for n in names:
        _ = ts.add(Tile(n))
    for m in range(16):
        _ = ts.add(Tile("grass/" + String(m), TERRAIN_GRASS, AUTOTILE_4, m))
    for m in range(16):
        _ = ts.add(Tile("water/" + String(m), TERRAIN_WATER, AUTOTILE_4, m))
    for i in range(len(ts.tiles)):
        ts.tiles[i].rects = default_rects(i)
    return ts^


def default_rects(tile: Int) -> List[TileRect]:
    """A built-in tile's collision rectangles, tile pixels, y down."""
    var out = List[TileRect]()
    var full = Float64(TILE_PX)
    if tile == 0 or tile == 1 or (tile >= PLAIN_TILES and tile < PLAIN_TILES + 16):
        out.append(TileRect(0.0, 0.0, full, full))
    elif tile == 2:
        out.append(TileRect(0.0, 0.0, full, full / 2))
    return out^


def _rgba(r: Int, g: Int, b: Int, a: Int = 255) -> SIMD[DType.uint8, 4]:
    return SIMD[DType.uint8, 4](UInt8(r), UInt8(g), UInt8(b), UInt8(a))


def tile_pixel(tile: Int, x: Int, y: Int) -> SIMD[DType.uint8, 4]:
    """The built-in tile's colour at pixel (x, y), y down."""
    var e = TILE_PX - 1
    if tile == 0:  # stone: grey blocks with a dark outline and speckles
        if x == 0 or y == 0 or x == e or y == e:
            return _rgba(70, 72, 80)
        return _rgba(120, 122, 132) if (x * 7 + y * 13) % 11 != 0 else _rgba(96, 98, 108)
    if tile == 1:  # brick: courses of 8 rows, joints offset by half a brick
        var joint = y % 8 == 7 or (x + (4 if (y // 8) % 2 == 1 else 0)) % 8 == 7
        return _rgba(200, 196, 186) if joint else _rgba(166, 74, 52)
    if tile == 2:  # plank: the top half, the bottom half clear
        if y >= TILE_PX // 2:
            return _rgba(0, 0, 0, 0)
        return _rgba(92, 58, 30) if y == 0 or y == TILE_PX // 2 - 1 else _rgba(150, 102, 58)
    if tile == 3:  # spike: three grey teeth on the bottom half
        var col = x % 6
        var height = 6 - abs(col * 2 - 5)
        if y >= TILE_PX - 1 - height * 2 and y >= TILE_PX // 2:
            return _rgba(190, 194, 204)
        return _rgba(0, 0, 0, 0)
    var water = tile >= PLAIN_TILES + 16
    var mask = (tile - PLAIN_TILES) % 16
    var open_n = (mask & 1) == 0
    var open_e = (mask & 2) == 0
    var open_s = (mask & 4) == 0
    var open_w = (mask & 8) == 0
    if water:  # foam on the sides that do not continue
        if (open_n and y < 2) or (open_s and y > e - 2) or (open_w and x < 2) or (open_e and x > e - 2):
            return _rgba(226, 240, 250)
        return _rgba(48, 110, 200) if (x + y * 3) % 9 != 0 else _rgba(72, 138, 220)
    # grass: a light lip on an open top, dirt on the other open sides
    if open_n and y < 3:
        return _rgba(122, 200, 82)
    if (open_s and y > e - 2) or (open_w and x < 2) or (open_e and x > e - 2):
        return _rgba(112, 78, 46)
    return _rgba(70, 150, 60) if (x * 5 + y * 3) % 13 != 0 else _rgba(58, 128, 50)


def builtin_atlas() -> SpriteAtlas:
    """The built-in tiles as an atlas page: frame i is tile i (the HUD's image id), each in an 18 x 18 cell with its
    edge texels repeated around it, so a filtered sample at the edge does not read a neighbour."""
    var ts = builtin_tileset()
    var n = len(ts.tiles)
    var rows = (n + ATLAS_COLS - 1) // ATLAS_COLS
    var at = SpriteAtlas(ATLAS_COLS * CELL_PAD, rows * CELL_PAD)
    for i in range(n):
        var cx = (i % ATLAS_COLS) * CELL_PAD
        var cy = (i // ATLAS_COLS) * CELL_PAD
        for py in range(CELL_PAD):
            for px in range(CELL_PAD):
                var c = tile_pixel(i, min(max(px - 1, 0), TILE_PX - 1), min(max(py - 1, 0), TILE_PX - 1))
                var o = ((cy + py) * at.width + cx + px) * 4
                for k in range(4):
                    at.pixels[o + k] = c[k]
        _ = at.add_frame(ts.tiles[i].name, AtlasFrame(cx + 1, cy + 1, TILE_PX, TILE_PX, 0, 0, 0))
    return at^


def tile_layers() -> DrawLayers:
    """The sort layers a saved map names: the runtime's standard ones; the painter's layer is `world`."""
    return DrawLayers.standard()


struct TileDoc(Copyable, Movable, Equatable):
    """The map being painted; `active` is False until `tiles_new` (a scene with no map)."""

    var active: Bool
    var map: TileMap
    var terrain: List[Int]  # per cell, row 0 first: 0 = none (the cell keeps the tile painted on it)

    def __init__(out self):
        self.active = False
        self.map = TileMap(builtin_tileset())
        self.terrain = List[Int]()

    @staticmethod
    def blank(cols: Int, rows: Int) raises -> Self:
        if cols < 1 or rows < 1 or cols > MAX_SIDE or rows > MAX_SIDE:
            raise Error("a map is 1.." + String(MAX_SIDE) + " columns and rows")
        var d = Self()
        d.active = True
        var l = TileLayer("ground", cols, rows, tile_layers().index("world"))
        l.origin_y = Float64(rows)
        d.map.layers.append(l^)
        d.terrain = List[Int](length=cols * rows, fill=0)
        return d^

    def __eq__(self, other: Self) -> Bool:
        if self.active != other.active:
            return False
        if not self.active:
            return True
        if self.cols() != other.cols() or self.rows() != other.rows() or self.terrain != other.terrain:
            return False
        if self.map.layers[0].cells != other.map.layers[0].cells:
            return False
        for i in range(len(self.map.tileset.tiles)):
            if not _same_rects(self.map.tileset.tiles[i].rects, other.map.tileset.tiles[i].rects):
                return False
        return True

    def cols(self) -> Int:
        return self.map.layers[0].cols if self.active else 0

    def rows(self) -> Int:
        return self.map.layers[0].rows if self.active else 0

    def tile_count(self) -> Int:
        return len(self.map.tileset.tiles)

    def cell(self, c: Int, r: Int) -> Int:
        return self.map.layers[0].get(c, r)

    def inside(self, c: Int, r: Int) -> Bool:
        return self.active and c >= 0 and r >= 0 and c < self.cols() and r < self.rows()

    def paint(mut self, c: Int, r: Int, tile: Int) raises:
        """Put `tile` (EMPTY to erase) on a cell; the cell leaves its terrain and its neighbours are autotiled again."""
        self.map.layers[0].set(c, r, tile)
        self.terrain[r * self.cols() + c] = 0
        self.autotile_cells()

    def paint_terrain(mut self, c: Int, r: Int, t: Int) raises:
        """Give a cell terrain `t` (0 = none: the cell is emptied); the terrain cells are autotiled again."""
        self.terrain[r * self.cols() + c] = t
        if t == 0:
            self.map.layers[0].set(c, r, EMPTY)
        self.autotile_cells()

    def autotile_cells(mut self) raises:
        """Every cell with a terrain gets its terrain's tile for its neighbours (`game.tilemap.autotile`); the others keep
        what was painted on them."""
        var any = False
        for t in self.terrain:
            if t != 0:
                any = True
                break
        if not any:
            return
        var tmp = self.map.layers[0].copy()
        autotile(tmp, self.terrain, self.map.tileset)
        for i in range(len(self.terrain)):
            if self.terrain[i] != 0:
                self.map.layers[0].cells[i] = tmp.cells[i]

    def fill(mut self, c: Int, r: Int, tile: Int) raises -> Int:
        """Flood fill from (c, r): every cell joined to it by sides that holds the same cell value and no terrain gets
        `tile`. Returns how many cells changed."""
        var want = self.cell(c, r)
        if want == tile or self.terrain[r * self.cols() + c] != 0:
            return 0
        var stack = List[Int]()
        stack.append(r * self.cols() + c)
        var n = 0
        var cols = self.cols()
        while len(stack) > 0:
            var i = stack.pop()
            if self.map.layers[0].cells[i] != want or self.terrain[i] != 0:
                continue
            self.map.layers[0].cells[i] = tile
            n += 1
            var cc = i % cols
            var rr = i // cols
            if cc > 0:
                stack.append(i - 1)
            if cc + 1 < cols:
                stack.append(i + 1)
            if rr > 0:
                stack.append(i - cols)
            if rr + 1 < self.rows():
                stack.append(i + cols)
        return n

    def set_shape(mut self, tile: Int, var rects: List[TileRect]):
        self.map.tileset.tiles[tile].rects = rects^

    def rows_out(self) -> List[SceneField]:
        var out = List[SceneField]()
        if not self.active:
            return out^
        out.append(SceneField(String(TILES_PREFIX) + "size", String(self.cols()) + " " + String(self.rows())))
        var any_terrain = False
        for t in self.terrain:
            if t != 0:
                any_terrain = True
        for r in range(self.rows()):
            var line = String()
            for c in range(self.cols()):
                line += (" " if c > 0 else "") + String(self.cell(c, r))
            out.append(SceneField(String(TILES_PREFIX) + "row." + String(r), line))
        if any_terrain:
            for r in range(self.rows()):
                var line = String()
                for c in range(self.cols()):
                    line += (" " if c > 0 else "") + String(self.terrain[r * self.cols() + c])
                out.append(SceneField(String(TILES_PREFIX) + "terrain." + String(r), line))
        for i in range(self.tile_count()):
            ref rects = self.map.tileset.tiles[i].rects
            if _same_rects(rects, default_rects(i)):
                continue
            out.append(SceneField(String(TILES_PREFIX) + "shape." + String(i), rects_text(rects)))
        return out^

    def text(self) -> String:
        var out = String()
        for f in self.rows_out():
            out += f.path + " = " + f.text + "\n"
        return out^

    def ltilemap(self) raises -> List[UInt8]:
        """The map as a `.ltilemap` v1 file (one tile pixel = 1 / 16 world unit)."""
        if not self.active:
            raise Error("tilemap: the scene has no map (tiles_new first)")
        return ltilemap_bytes(self.map, tile_layers(), Float64(TILE_PX))


def _same_rects(a: List[TileRect], b: List[TileRect]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i].x0 != b[i].x0 or a[i].y0 != b[i].y0 or a[i].x1 != b[i].x1 or a[i].y1 != b[i].y1:
            return False
    return True


def rects_text(rects: List[TileRect]) -> String:
    """`x y w h, x y w h` in whole tile pixels, or `none`."""
    if len(rects) == 0:
        return "none"
    var out = String()
    for i in range(len(rects)):
        var q = rects[i]
        out += (", " if i > 0 else "") + String(Int(q.x0)) + " " + String(Int(q.y0)) + " " + String(Int(q.x1 - q.x0)) + " " + String(Int(q.y1 - q.y0))
    return out^


def _whole(text: String, what: String) raises -> Int:
    try:
        return Int(text)
    except:
        raise Error(what + ": `" + text + "` is not a whole number")


def rects_from_words(words: List[String]) raises -> List[TileRect]:
    """`none`, or groups of four whole tile pixels `x y w h` (inside the 16 x 16 tile, w and h > 0)."""
    var out = List[TileRect]()
    if len(words) == 1 and words[0] == "none":
        return out^
    if len(words) == 0 or len(words) % 4 != 0:
        raise Error("a shape is `none` or groups of four numbers x y w h")
    for k in range(0, len(words), 4):
        var x = _whole(words[k], "x")
        var y = _whole(words[k + 1], "y")
        var w = _whole(words[k + 2], "w")
        var h = _whole(words[k + 3], "h")
        if x < 0 or y < 0 or w < 1 or h < 1 or x + w > TILE_PX or y + h > TILE_PX:
            raise Error("rectangle " + String(x) + " " + String(y) + " " + String(w) + " " + String(h) + " is not inside the 16 x 16 tile")
        out.append(TileRect(Float64(x), Float64(y), Float64(x + w), Float64(y + h)))
    return out^


def _numbers(value: String, n: Int, what: String) raises -> List[Int]:
    var out = List[Int]()
    for w in value.split():
        out.append(_whole(String(w), what))
    if len(out) != n:
        raise Error(what + ": " + String(len(out)) + " numbers, want " + String(n))
    return out^


def tiles_from_text(text: String) raises -> TileDoc:
    """The `tiles.` rows of a scene's text (no `tiles.size` row: no map). An error names the line (1-based)."""
    var size_line = -1
    var size = String()
    var lines = text.split("\n")
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.startswith(String(TILES_PREFIX) + "size"):
            var eq = line.find("=")
            size = String(line[byte = eq + 1 :].strip())
            size_line = i + 1
    if size_line < 0:
        return TileDoc()
    var d: TileDoc
    try:
        var wh = _numbers(size, 2, "tiles.size")
        d = TileDoc.blank(wh[0], wh[1])
    except e:
        raise Error("line " + String(size_line) + ": " + String(e))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if not line.startswith(TILES_PREFIX) or line.startswith(String(TILES_PREFIX) + "size"):
            continue
        var eq = line.find("=")
        if eq < 0:
            continue
        var key = String(line[byte = TILES_PREFIX.byte_length() : eq].strip())
        var value = String(line[byte = eq + 1 :].strip())
        try:
            if key.startswith("row.") or key.startswith("terrain."):
                var terrain = key.startswith("terrain.")
                var r = _whole(String(key[byte = (8 if terrain else 4) :]), "row")
                if r < 0 or r >= d.rows():
                    raise Error("row " + String(r) + " is outside 0.." + String(d.rows() - 1))
                var v = _numbers(value, d.cols(), key)
                for c in range(d.cols()):
                    if terrain:
                        if v[c] < 0 or v[c] > TERRAIN_WATER:
                            raise Error("terrain " + String(v[c]) + " is not 0, 1 (grass) or 2 (water)")
                        d.terrain[r * d.cols() + c] = v[c]
                    else:
                        if v[c] < EMPTY or v[c] >= d.tile_count():
                            raise Error("tile " + String(v[c]) + " is not -1 or a tile 0.." + String(d.tile_count() - 1))
                        d.map.layers[0].set(c, r, v[c])
            elif key.startswith("shape."):
                var t = _whole(String(key[byte=6:]), "tile")
                if t < 0 or t >= d.tile_count():
                    raise Error("tile " + String(t) + " is not 0.." + String(d.tile_count() - 1))
                var words = List[String]()
                for w in value.replace(",", " ").split():
                    words.append(String(w))
                d.set_shape(t, rects_from_words(words))
            else:
                raise Error("unknown row `tiles." + key + "`")
        except e:
            raise Error("line " + String(i + 1) + ": " + String(e))
    return d^
