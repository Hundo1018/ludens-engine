"""Tile painter commands (#150): make the scene's tile map, paint, erase and flood fill cells, paint terrain (autotiled)
and change a tile's collision rectangles. Registered through `editor.ext` like any plugin's commands; each is one undo
step (`Editor.tiles_commit`), and a brush stroke in the GUI (one merge key) is one step however many cells it painted.

    tiles_new <cols> <rows>                  a new empty map, 1..256 each side (replaces the old one)
    tile_paint <tile> <c> <r> [<c> <r> ...]  tile index 0.., or its name (`brick`, `grass/5`)
    tile_erase <c> <r> [<c> <r> ...]
    tile_fill <tile|-1> <c> <r>              4-connected flood fill of the cells holding the same tile and no terrain
    terrain_paint <grass|water|none> <c> <r> [<c> <r> ...]   the cells and their neighbours get the terrain's tile
                                                             for their sides

A brush stroke in the GUI sends one line per frame naming every cell the stroke has crossed so far, under one drag key:
painting a cell twice gives what painting it once does, so the undo history keeps one step and the journal keeps the
stroke's last line, which replayed from before the stroke paints the same cells in the same order.
    tile_shape <tile> none | <x> <y> <w> <h> ...   collision rectangles in tile pixels (16 x 16, y down)"""
from editor.ext import Command
from editor.state import Editor, TERRAIN_GRASS, TERRAIN_WATER, TileDoc, rects_from_words


def _int(text: String, what: String) raises -> Int:
    try:
        return Int(text)
    except:
        raise Error(what + ": `" + text + "` is not a whole number")


def _cells(d: TileDoc, args: List[String], first: Int, cmd: String) raises -> List[Tuple[Int, Int]]:
    """The (column, row) pairs in args[first:], each inside the map."""
    if not d.active:
        raise Error(cmd + ": the scene has no map (tiles_new <cols> <rows> first)")
    var out = List[Tuple[Int, Int]]()
    for k in range(first, len(args) - 1, 2):
        var c = _int(args[k], cmd + " column")
        var r = _int(args[k + 1], cmd + " row")
        if not d.inside(c, r):
            raise Error(cmd + ": cell " + String(c) + " " + String(r) + " is outside the " + String(d.cols()) + " x " + String(d.rows()) + " map")
        out.append((c, r))
    return out^


def tile_of(d: TileDoc, text: String, cmd: String) raises -> Int:
    """A tile by index or by name."""
    var i: Int
    try:
        i = Int(text)
    except:
        for k in range(d.tile_count()):
            if d.map.tileset.tiles[k].name == text:
                return k
        raise Error(cmd + ": no tile `" + text + "`")
    if i < 0 or i >= d.tile_count():
        raise Error(cmd + ": tile " + String(i) + " is not 0.." + String(d.tile_count() - 1))
    return i


def terrain_of(text: String) raises -> Int:
    if text == "grass" or text == String(TERRAIN_GRASS):
        return TERRAIN_GRASS
    if text == "water" or text == String(TERRAIN_WATER):
        return TERRAIN_WATER
    if text == "none" or text == "0":
        return 0
    raise Error("terrain_paint: `" + text + "` is not grass, water or none")


struct TilesNew(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tiles_new"

    @staticmethod
    def source() -> String:
        return "editor.builtin_tiles"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """tiles_new <cols> <rows>: an empty map; the old map, if any, is replaced (undo brings it back)."""
        if len(args) != 2:
            raise Error("tiles_new: expected <cols> <rows>")
        ed.tiles_commit(TileDoc.blank(_int(args[0], "tiles_new cols"), _int(args[1], "tiles_new rows")))


struct TilePaint(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tile_paint"

    @staticmethod
    def source() -> String:
        return "editor.builtin_tiles"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """tile_paint <tile> <c> <r> [<c> <r> ...]: put a tile on each cell, in order (a cell loses its terrain)."""
        if len(args) < 3 or len(args) % 2 != 1:
            raise Error("tile_paint: expected <tile> <c> <r> [<c> <r> ...]")
        var d = ed.tiles.copy()
        var t = tile_of(d, args[0], "tile_paint")
        for cr in _cells(d, args, 1, "tile_paint"):
            d.paint(cr[0], cr[1], t)
        ed.tiles_commit(d^)


struct TileErase(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tile_erase"

    @staticmethod
    def source() -> String:
        return "editor.builtin_tiles"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """tile_erase <c> <r> [<c> <r> ...]: empty each cell and drop its terrain."""
        if len(args) < 2 or len(args) % 2 != 0:
            raise Error("tile_erase: expected <c> <r> [<c> <r> ...]")
        var d = ed.tiles.copy()
        for cr in _cells(d, args, 0, "tile_erase"):
            d.paint(cr[0], cr[1], -1)
        ed.tiles_commit(d^)


struct TileFill(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tile_fill"

    @staticmethod
    def source() -> String:
        return "editor.builtin_tiles"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """tile_fill <tile|-1> <c> <r>: flood fill the region of equal cells (sides only; a cell with a terrain stops it)."""
        if len(args) != 3:
            raise Error("tile_fill: expected <tile|-1> <c> <r>")
        var d = ed.tiles.copy()
        var cr = _cells(d, args, 1, "tile_fill")[0]
        var t = -1 if args[0] == "-1" else tile_of(d, args[0], "tile_fill")
        var n = d.fill(cr[0], cr[1], t)
        ed.tiles_commit(d^)
        ed.messages.append("tile_fill: " + String(n) + " cells")


struct TerrainPaint(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "terrain_paint"

    @staticmethod
    def source() -> String:
        return "editor.builtin_tiles"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """terrain_paint <grass|water|none> <c> <r> [<c> <r> ...]: the terrain cells are autotiled again after each cell
        (none empties the cell)."""
        if len(args) < 3 or len(args) % 2 != 1:
            raise Error("terrain_paint: expected <grass|water|none> <c> <r> [<c> <r> ...]")
        var d = ed.tiles.copy()
        var t = terrain_of(args[0])
        for cr in _cells(d, args, 1, "terrain_paint"):
            d.paint_terrain(cr[0], cr[1], t)
        ed.tiles_commit(d^)


struct TileShape(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tile_shape"

    @staticmethod
    def source() -> String:
        return "editor.builtin_tiles"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """tile_shape <tile> none | <x> <y> <w> <h> ...: the tile's collision rectangles, tile pixels, y down."""
        if len(args) < 2:
            raise Error("tile_shape: expected <tile> none | <x> <y> <w> <h> ...")
        var d = ed.tiles.copy()
        if not d.active:
            raise Error("tile_shape: the scene has no map (tiles_new <cols> <rows> first)")
        var t = tile_of(d, args[0], "tile_shape")
        var words = List[String]()
        for k in range(1, len(args)):
            words.append(args[k])
        try:
            d.set_shape(t, rects_from_words(words))
        except e:
            raise Error("tile_shape: " + String(e))
        ed.tiles_commit(d^)
