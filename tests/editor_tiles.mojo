"""The tile painter (#150) through the editor GUI on a 1280 x 720 canvas: the Tiles switch, New map, a brush stroke
(one undo step, one journal line), terrain painting with its autotile masks, flood fill, erase, collision shapes; the
journal through the CLI entry; the scene rows and the `.ltilemap` file read back; collision rectangles; bad lines."""
from editor.command import Standard, StandardPanels
from editor.demo_scene import demo
from editor.entry import cli_run_in
from editor.gui import EditorGui, words
from editor.gui_mode import EditorMode
from editor.reload import world_from_text
from editor.scene_file import scene_text_of
from editor.state import Editor
from editor.tiles import TileDoc, builtin_atlas, tile_layers, tiles_from_text, TILE_PX
from game.tilemap import EMPTY, parse_ltilemap, solid_rects
from ui.draw import CMD_IMAGE, CMD_TEXT
from ui.immediate import KEY_NONE

comptime W: Float32 = 1280
comptime H: Float32 = 720
comptime BAR_Y: Float32 = 22
comptime UNDO_X: Float32 = 110
comptime TILES_X: Float32 = 530  # the toolbar's Tiles switch: 8 + 7 * 70 + 32
comptime NEW_X: Float32 = 328  # the canvas's New button when the scene has no map: 240 + 8 + 80
comptime NEW_Y: Float32 = 94
# a 20 x 12 map in the 740 x 544 centre: 36 px cells from (250, 100)
comptime CELL: Float32 = 36
comptime MAP_X: Float32 = 250
comptime MAP_Y: Float32 = 100
# the tools panel (x 980..1280): tool buttons, a 6-column palette of 40 px buttons, terrains, Collision, Shape
comptime TOOL_Y: Float32 = 89
comptime PAL_X: Float32 = 1008  # the centre of palette column 0: 988 + 20
comptime PAL_Y: Float32 = 130
comptime GRASS_X: Float32 = 1058
comptime TERRAIN_Y: Float32 = 391
comptime SHAPE_Y: Float32 = 455
comptime SHAPE_NONE_X: Float32 = 1235


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def frame(mut gui: EditorGui, mut ed: Editor, x: Float32, y: Float32, down: Bool) raises -> Int:
    var dl = gui.frame[Standard, StandardPanels](ed, x, y, down, KEY_NONE, W, H)
    var images = 0
    for cmd in dl.cmds:
        if cmd.kind == CMD_IMAGE:
            images += 1
    return images


def click(mut gui: EditorGui, mut ed: Editor, x: Float32, y: Float32) raises:
    _ = frame(gui, ed, x, y, False)
    _ = frame(gui, ed, x, y, True)
    _ = frame(gui, ed, x, y, False)


def cx(c: Int) -> Float32:
    return MAP_X + CELL * Float32(c) + CELL / 2


def cy(r: Int) -> Float32:
    return MAP_Y + CELL * Float32(r) + CELL / 2


def stroke(mut gui: EditorGui, mut ed: Editor, c0: Int, r0: Int, c1: Int, r1: Int, steps: Int) raises:
    """Press on cell (c0, r0), drag to (c1, r1) in `steps` frames, release."""
    _ = frame(gui, ed, cx(c0), cy(r0), False)
    _ = frame(gui, ed, cx(c0), cy(r0), True)
    for i in range(1, steps + 1):
        var t = Float32(i) / Float32(steps)
        _ = frame(gui, ed, cx(c0) + (cx(c1) - cx(c0)) * t, cy(r0) + (cy(r1) - cy(r0)) * t, True)
    _ = frame(gui, ed, cx(c1), cy(r1), False)


def pal(i: Int) -> Tuple[Float32, Float32]:
    return (PAL_X + Float32(i % 6) * 44, PAL_Y + Float32(i // 6) * 44)


def replay(script: List[String]) raises -> Editor:
    var ed = demo()
    for line in script:
        var w = words(line)
        if w[0] == "undo":
            _ = ed.undo()
        elif w[0] == "redo":
            _ = ed.redo()
        else:
            cli_run_in[Standard](ed, w)
    return ed^


def main() raises:
    var c = Check()
    StandardPanels.check()
    c.ok(len(StandardPanels.names()) == 8, "eight built-in panels (six + tile_canvas, tile_tools), no name twice")

    var ed = demo()
    var gui = EditorGui()
    click(gui, ed, TILES_X, BAR_Y)
    c.ok(ed.gui.flag("tiles"), "the toolbar's Tiles switch opens the tile painter")
    var said = False
    _ = frame(gui, ed, 600, 300, False)
    for cmd in gui.ui.list.cmds:
        if cmd.kind == CMD_TEXT and cmd.text == "No tile map in this scene":
            said = True
        if cmd.kind == CMD_TEXT and cmd.text == "Inspector":
            said = False
    c.ok(said, "with no map the canvas says so, and the inspector steps aside")
    click(gui, ed, NEW_X, NEW_Y)
    c.ok(ed.tiles.active and ed.tiles.cols() == 20 and ed.tiles.rows() == 12, "New: a 20 x 12 map")
    c.ok(gui.journal[len(gui.journal) - 1] == "tiles_new 20 12", "the journal has `tiles_new 20 12`")

    # ---- a brush stroke: brick across cells (0, 0) .. (4, 0), one undo step and one journal line
    var b = pal(1)
    click(gui, ed, b[0], b[1])
    c.ok(Int(ed.gui.get("tiles.tile")) == 1, "a click on palette tile 1 picks brick")
    var steps = len(ed.order)
    var lines = len(gui.journal)
    stroke(gui, ed, 0, 0, 4, 0, 12)
    var bricks = 0
    for k in range(5):
        if ed.tiles.cell(k, 0) == 1:
            bricks += 1
    c.ok(bricks == 5 and ed.tiles.cell(5, 0) == EMPTY, "the stroke painted cells 0..4 of row 0 brick (" + String(bricks) + ")")
    c.ok(len(ed.order) == steps + 1, "the stroke is one undo step (" + String(len(ed.order) - steps) + ")")
    c.ok(len(gui.journal) == lines + 1 and gui.journal[len(gui.journal) - 1] == "tile_paint 1 0 0 1 0 2 0 3 0 4 0",
         "and one journal line: " + gui.journal[len(gui.journal) - 1])
    var images = frame(gui, ed, 600, 300, False)
    c.ok(images >= 5 + 36, "the canvas draws the 5 tiles and the palette its 36 (" + String(images) + " images)")

    # ---- terrain: grass along row 5 (cells 2..6) and down column 4 (rows 4..7); autotile picks each cell's sides
    click(gui, ed, GRASS_X, TERRAIN_Y)
    c.ok(Int(ed.gui.get("tiles.tool")) == 3, "Grass picks the terrain tool")
    stroke(gui, ed, 2, 5, 6, 5, 10)
    stroke(gui, ed, 4, 4, 4, 7, 8)
    # mask bits N=1 E=2 S=4 W=8; grass/<m> is tile 4 + m
    c.ok(ed.tiles.cell(4, 5) == 4 + 15, "the crossing has all four sides: grass/15 (" + String(ed.tiles.cell(4, 5)) + ")")
    c.ok(ed.tiles.cell(2, 5) == 4 + 2, "the west end continues east only: grass/2 (" + String(ed.tiles.cell(2, 5)) + ")")
    c.ok(ed.tiles.cell(6, 5) == 4 + 8, "the east end continues west only: grass/8 (" + String(ed.tiles.cell(6, 5)) + ")")
    c.ok(ed.tiles.cell(4, 4) == 4 + 4 and ed.tiles.cell(4, 7) == 4 + 1, "the top end grass/4 (south), the bottom end grass/1 (north)")
    c.ok(ed.tiles.cell(3, 5) == 4 + 10, "a middle cell of the row continues east and west: grass/10")

    # ---- flood fill: stone into the empty region, then undo
    click(gui, ed, 988 + 2 * 72 + 34, TOOL_Y)  # Fill
    c.ok(Int(ed.gui.get("tiles.tool")) == 2, "the Fill button picks fill")
    var s0 = pal(0)
    click(gui, ed, s0[0], s0[1])
    c.ok(Int(ed.gui.get("tiles.tool")) == 2 and Int(ed.gui.get("tiles.tile")) == 0, "picking stone keeps the fill tool")
    var before_fill = ed.tiles.copy()
    click(gui, ed, cx(10), cy(10))
    var stones = 0
    for r in range(12):
        for k in range(20):
            if ed.tiles.cell(k, r) == 0:
                stones += 1
    c.ok(stones == 240 - 5 - 8, "the fill turned every empty cell stone: 227 (" + String(stones) + ")")
    c.ok(gui.journal[len(gui.journal) - 1] == "tile_fill 0 10 10" and ed.messages[len(ed.messages) - 1] == "tile_fill: 227 cells",
         "one line, and the log counts the cells: " + ed.messages[len(ed.messages) - 1])
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.tiles == before_fill, "Undo takes the whole fill back")

    # ---- erase and shapes
    click(gui, ed, 988 + 72 + 34, TOOL_Y)  # Erase
    stroke(gui, ed, 0, 0, 1, 0, 4)
    c.ok(ed.tiles.cell(0, 0) == EMPTY and ed.tiles.cell(1, 0) == EMPTY and ed.tiles.cell(2, 0) == 1, "an erase stroke over cells 0..1 empties them")
    var p2 = pal(2)
    click(gui, ed, p2[0], p2[1])
    click(gui, ed, SHAPE_NONE_X, SHAPE_Y)
    c.ok(len(ed.tiles.map.tileset.tiles[2].rects) == 0 and gui.journal[len(gui.journal) - 1] == "tile_shape 2 none", "Shape None: plank has no collision")
    var p0 = pal(0)
    click(gui, ed, p0[0], p0[1])
    click(gui, ed, SHAPE_NONE_X - 2 * 77, SHAPE_Y)  # Full on stone: the built-in shape, so no row is written
    click(gui, ed, SHAPE_NONE_X - 77, SHAPE_Y)  # Top: stone collides on its top half
    var q = ed.tiles.map.tileset.tiles[0].rects.copy()
    c.ok(len(q) == 1 and q[0].y1 == Float64(TILE_PX // 2), "Shape Top: stone's rectangle is the top half")

    # ---- the journal through the CLI entry gives the same map
    var cli = replay(gui.journal)
    c.ok(cli.tiles == ed.tiles and cli.tiles.text() == ed.tiles.text(), "the journal through the CLI entry gives the same tile rows")
    print("  journal:", len(gui.journal), "lines")

    # ---- save and load: the rows come back, and the world still loads (the rows are skipped as editor rows)
    ed.request("tile_paint 3 9 9")  # spike
    _ = frame(gui, ed, 600, 300, False)
    var text = scene_text_of(ed)
    var loaded = tiles_from_text(text)
    c.ok(loaded == ed.tiles, "the saved scene's tile rows load back to the same map")
    var w = world_from_text(text)
    c.ok(w.hash() == ed.world.hash(), "and the world loads from the same text to the same hash")
    print(ed.tiles.text())

    # ---- .ltilemap: the file parse_ltilemap reads, with the same cells, shapes and origin
    var file = ed.tiles.ltilemap()
    var m = parse_ltilemap(file, tile_layers(), Float64(TILE_PX))
    var same = len(m.layers) == 1 and m.layers[0].cells == ed.tiles.map.layers[0].cells and len(m.tileset.tiles) == 36
    for i in range(len(m.tileset.tiles)):
        var a = m.tileset.tiles[i].rects.copy()
        var e = ed.tiles.map.tileset.tiles[i].rects.copy()
        same = same and len(a) == len(e) and m.tileset.tiles[i].name == ed.tiles.map.tileset.tiles[i].name
        for k in range(min(len(a), len(e))):
            same = same and a[k].x0 == e[k].x0 and a[k].y0 == e[k].y0 and a[k].x1 == e[k].x1 and a[k].y1 == e[k].y1
    c.ok(same and m.layers[0].origin_y == 12.0 and m.layers[0].origin_x == 0.0,
         "ltilemap_bytes -> parse_ltilemap: same cells, tile names and shapes, origin (0, 12); " + String(len(file)) + " bytes")
    var again = TileDoc.blank(20, 12)
    again.map = m.copy()
    c.ok(again.ltilemap() == file, "written again from what was read: the same bytes")

    # ---- collision: grass is solid, stone the top half, bricks merge into one run
    var rects = solid_rects(ed.tiles.map.layers[0], ed.tiles.map.tileset, Float64(TILE_PX))
    var brick_run = False
    for r in rects:
        if r.x0 == 2.0 and r.x1 == 5.0 and r.y1 == 12.0 and r.y0 == 11.0:
            brick_run = True
    c.ok(brick_run, "solid_rects: the 3 bricks left in row 0 are one rectangle x 2..5, y 11..12 (" + String(len(rects)) + " rectangles)")

    # ---- bad lines are refused and change nothing
    var keep = ed.tiles.copy()
    var n_order = len(ed.order)
    var bad = List[String]()
    bad.append("tile_paint 36 0 0")
    bad.append("tile_paint lava 0 0")
    bad.append("tile_paint 1 20 0")
    bad.append("tile_paint 1 0")
    bad.append("tile_erase 0 -1")
    bad.append("tile_fill 1 0")
    bad.append("terrain_paint lava 0 0")
    bad.append("tiles_new 0 5")
    bad.append("tiles_new 257 1")
    bad.append("tile_shape 0 0 0 17 1")
    bad.append("tile_shape 0 1 2 3")
    var refused = gui.refused
    for l in bad:
        ed.request(l)
    _ = frame(gui, ed, 600, 300, False)
    c.ok(gui.refused == refused + len(bad) and ed.tiles == keep and len(ed.order) == n_order,
         String(len(bad)) + " bad tile lines refused, nothing changed: " + ed.messages[len(ed.messages) - 1])
    var bad_rows = 0
    var rows_bad = List[String]()
    rows_bad.append("tiles.size = 2 2\ntiles.row.0 = 0 0\ntiles.row.2 = 0 0\n")
    rows_bad.append("tiles.size = 2 2\ntiles.row.0 = 0 99\n")
    rows_bad.append("tiles.size = 2 2\ntiles.row.0 = 0\n")
    rows_bad.append("tiles.size = 2 2\ntiles.terrain.0 = 0 7\n")
    rows_bad.append("tiles.size = 2 2\ntiles.shape.0 = 0 0 20 4\n")
    rows_bad.append("tiles.size = 2 2\ntiles.colour = 1\n")
    for t in rows_bad:
        try:
            _ = tiles_from_text(t)
        except:
            bad_rows += 1
    c.ok(bad_rows == len(rows_bad), "tiles_from_text refuses " + String(bad_rows) + " of " + String(len(rows_bad)) + " bad row sets")

    # ---- the editor mode: its HUD images are the tiles; ?scene=tiles opens the painter on an empty map
    var mode = EditorMode(demo())
    var at = mode.hud_images()
    c.ok(len(at.frames) == 36 and at.width == 108 and at.height == 108, "hud_images: 36 tiles in a 108 x 108 atlas")
    _ = mode.reset(0, "tiles")
    c.ok(mode.ed.tiles.active and mode.ed.tiles.cols() == 20 and mode.ed.gui.flag("tiles"), "?scene=tiles: a 20 x 12 map, painter open")
    var mx = builtin_atlas()
    var px = mx.pixels[((1 + 1) * mx.width + 18 + 1) * 4]  # brick's texel (0, 1)
    c.ok(px == 166, "the atlas holds the drawn tiles (brick texel red " + String(px) + ")")

    print("editor_tiles:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_tiles failed")
