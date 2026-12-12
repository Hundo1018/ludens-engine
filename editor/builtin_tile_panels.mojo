"""The tile painter's panels (#150): the map canvas in the centre and the tools on the right, drawn while the toolbar's
Tiles switch is on (`ed.gui` flag "tiles"; the viewport and the inspector step aside then).

Like the other built-in panels they change nothing themselves: a brush stroke queues one command line a frame naming
every cell the stroke has crossed so far (`tile_paint 1 3 4 4 4 5 4`), under one drag key, so a stroke is one undo step
and one journal line (editor/builtin_tiles.mojo says why that line replays to the same map). Fill, terrain and shape
edits are one line a click.

Tiles are drawn with `Ui.image`: image id i is tile i of the built-in atlas (`editor.tiles.builtin_atlas`, uploaded by
`GameMode.hud_images`)."""
from editor.ext import DOCK_CENTER, DOCK_RIGHT, Panel
from editor.state import Editor, TERRAIN_GRASS, TERRAIN_WATER, TILE_PX
from ui.draw import Color
from ui.geom import Rect
from ui.immediate import Ui

comptime SOURCE = "editor.builtin_tile_panels"
comptime PAD: Float32 = 8.0
comptime BG = Color.rgb(0.10, 0.11, 0.13)
comptime PANEL_BG = Color.rgb(0.13, 0.14, 0.16)
comptime GRID = Color(1.0, 1.0, 1.0, 0.08)
comptime HOVER = Color(1.0, 1.0, 1.0, 0.35)
comptime SOLID = Color(1.0, 0.35, 0.25, 0.9)
comptime PICKED = Color.rgb(0.95, 0.80, 0.20)
comptime TEXT = Color.rgb(0.92, 0.93, 0.95)
comptime DIM = Color.rgb(0.60, 0.62, 0.66)
comptime TOOL_PAINT = 0
comptime TOOL_ERASE = 1
comptime TOOL_FILL = 2
comptime TOOL_TERRAIN = 3
comptime MIN_CELL: Float32 = 6.0
comptime MAX_CELL: Float32 = 48.0
comptime PAL_COLS = 6
comptime PAL_CELL: Float32 = 40.0
comptime NEW_COLS = 20
comptime NEW_ROWS = 12


def tool_names() -> List[String]:
    var out = List[String]()
    out.append("Paint")
    out.append("Erase")
    out.append("Fill")
    out.append("Terrain")
    return out^


def canvas_cell(ed: Editor, area: Rect) -> Float32:
    """The side of one cell on screen: the map fits the area, whole pixels, MIN_CELL..MAX_CELL."""
    var cols = Float32(ed.tiles.cols())
    var rows = Float32(ed.tiles.rows())
    var s = min((area.w - 2 * PAD) / cols, (area.h - 2 * PAD) / rows)
    s = Float32(Int(s))
    return max(MIN_CELL, min(MAX_CELL, s))


def canvas_origin(ed: Editor, area: Rect, cell: Float32) -> Tuple[Float32, Float32]:
    """The top-left corner of the map on screen: centred in the area."""
    var w = cell * Float32(ed.tiles.cols())
    var h = cell * Float32(ed.tiles.rows())
    return (Float32(Int(area.x + (area.w - w) / 2)), Float32(Int(area.y + (area.h - h) / 2)))


def cell_under(ed: Editor, area: Rect, x: Float32, y: Float32) -> Tuple[Int, Int]:
    """The (column, row) under screen point (x, y), or (-1, -1)."""
    if not ed.tiles.active or not area.contains(x, y):
        return (-1, -1)
    var cell = canvas_cell(ed, area)
    var o = canvas_origin(ed, area, cell)
    if x < o[0] or y < o[1]:
        return (-1, -1)
    var c = Int((x - o[0]) / cell)
    var r = Int((y - o[1]) / cell)
    if not ed.tiles.inside(c, r):
        return (-1, -1)
    return (c, r)


def stroke_line(ed: Editor) -> String:
    """The command the current tool sends for a stroke, without its cells."""
    var tool = Int(ed.gui.get("tiles.tool"))
    if tool == TOOL_ERASE:
        return "tile_erase"
    if tool == TOOL_TERRAIN:
        return "terrain_paint " + ("water" if Int(ed.gui.get("tiles.terrain", 1.0)) == TERRAIN_WATER else "grass")
    return "tile_paint " + String(Int(ed.gui.get("tiles.tile")))


struct TileCanvas(Panel):
    """The map, cell by cell, with a grid, the cell under the pointer and, when the Collision switch is on, every tile's
    collision rectangles. A press and drag paints with the current tool; Fill fills on a click."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tile_canvas"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_CENTER

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        if not ed.gui.flag("tiles"):
            ed.gui.set_flag("tiles.stroke", False)
            return
        ui.list.fill(area, BG)
        if not ed.tiles.active:
            ui.list.text(Rect(area.x + PAD, area.y + PAD, area.w - 2 * PAD, 22), "No tile map in this scene", DIM, 14)
            if ui.button(Rect(area.x + PAD, area.y + 36, 160, 28), "New " + String(NEW_COLS) + " x " + String(NEW_ROWS), not ed.playing):
                ed.request("tiles_new " + String(NEW_COLS) + " " + String(NEW_ROWS))
            return
        var cell = canvas_cell(ed, area)
        var o = canvas_origin(ed, area, cell)
        var cols = ed.tiles.cols()
        var rows = ed.tiles.rows()
        ui.list.fill(Rect(o[0], o[1], cell * Float32(cols), cell * Float32(rows)), Color.rgb(0.16, 0.18, 0.22))
        var solid = ed.gui.flag("tiles.solid")
        var k = cell / Float32(TILE_PX)
        for r in range(rows):
            for c in range(cols):
                var t = ed.tiles.cell(c, r)
                if t < 0:
                    continue
                var x = o[0] + Float32(c) * cell
                var y = o[1] + Float32(r) * cell
                ui.image(Rect(x, y, cell, cell), t)
                if solid:
                    for q in ed.tiles.map.tileset.tiles[t].rects:
                        ui.list.stroke(Rect(x + Float32(q.x0) * k, y + Float32(q.y0) * k, Float32(q.x1 - q.x0) * k, Float32(q.y1 - q.y0) * k), SOLID, 1)
        for c in range(cols + 1):
            ui.list.fill(Rect(o[0] + Float32(c) * cell, o[1], 1, cell * Float32(rows)), GRID)
        for r in range(rows + 1):
            ui.list.fill(Rect(o[0], o[1] + Float32(r) * cell, cell * Float32(cols), 1), GRID)
        var hover = cell_under(ed, area, ui.mx, ui.my)
        if hover[0] >= 0:
            ui.list.stroke(Rect(o[0] + Float32(hover[0]) * cell, o[1] + Float32(hover[1]) * cell, cell, cell), HOVER, 2)
        if ed.playing:
            return
        var tool = Int(ed.gui.get("tiles.tool"))
        var pressed = ui.down and not ui.was_down
        if tool == TOOL_FILL:
            if pressed and hover[0] >= 0:
                ed.request("tile_fill " + String(Int(ed.gui.get("tiles.tile"))) + " " + String(hover[0]) + " " + String(hover[1]))
            return
        if pressed and hover[0] >= 0:
            ed.gui.set_flag("tiles.stroke", True)
            ed.gui.set("drag.key", ed.gui.get("drag.key") + 1.0)
            ed.gui.set_text("tiles.cells", String())
        if not ed.gui.flag("tiles.stroke"):
            return
        if not ui.down:
            ed.gui.set_flag("tiles.stroke", False)
            return
        if hover[0] < 0:
            return
        var here = " " + String(hover[0]) + " " + String(hover[1])
        var cells = ed.gui.text("tiles.cells")
        if (cells + " ").find(here + " ") >= 0:
            return  # crossed already: nothing new to send
        cells += here
        ed.gui.set_text("tiles.cells", cells)
        ed.request(stroke_line(ed) + cells, Int(ed.gui.get("drag.key")))


struct TileTools(Panel):
    """The tools (Paint, Erase, Fill, Terrain), the palette of every built-in tile, the two terrains, the Collision
    switch, the picked tile's collision shape (Full, Top half, None) and New map."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "tile_tools"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_RIGHT

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        if not ed.gui.flag("tiles"):
            return
        ui.list.fill(area, PANEL_BG)
        var x = area.x + PAD
        var y = area.y + 4
        var w = area.w - 2 * PAD
        var on = not ed.playing
        var picked = Int(ed.gui.get("tiles.tile"))
        var tool = Int(ed.gui.get("tiles.tool"))
        var status = String("Tiles")
        if ed.tiles.active:
            status += "   " + String(ed.tiles.cols()) + " x " + String(ed.tiles.rows()) + "   tile " + ed.tiles.map.tileset.tiles[picked].name
        ui.list.text(Rect(x, y, w, 22), status, TEXT, 15)
        y += 28
        var names = tool_names()
        var bw = (w - 3 * 4) / 4
        for i in range(4):
            var r = Rect(x + Float32(i) * (bw + 4), y, bw, 26)
            if ui.button(r, names[i], on):
                ed.gui.set("tiles.tool", Float64(i))
            if i == tool:
                ui.list.stroke(r, PICKED, 2)
        y += 34
        var n = ed.tiles.tile_count()
        for i in range(n):
            var r = Rect(x + Float32(i % PAL_COLS) * (PAL_CELL + 4), y + Float32(i // PAL_COLS) * (PAL_CELL + 4), PAL_CELL, PAL_CELL)
            if ui.image_button(r, i, on):
                ed.gui.set("tiles.tile", Float64(i))
                if tool != TOOL_FILL:
                    ed.gui.set("tiles.tool", Float64(TOOL_PAINT))
            if i == picked:
                ui.list.stroke(r, PICKED, 2)
        y += Float32((n + PAL_COLS - 1) // PAL_COLS) * (PAL_CELL + 4) + 4
        var terrain = Int(ed.gui.get("tiles.terrain", 1.0))
        var hw = (w - 4) / 2
        var tr = List[Rect]()
        tr.append(Rect(x, y, hw, 26))
        tr.append(Rect(x + hw + 4, y, hw, 26))
        for i in range(2):
            if ui.button(tr[i], "Grass" if i == 0 else "Water", on):
                ed.gui.set("tiles.terrain", Float64(TERRAIN_GRASS if i == 0 else TERRAIN_WATER))
                ed.gui.set("tiles.tool", Float64(TOOL_TERRAIN))
            if tool == TOOL_TERRAIN and terrain == (TERRAIN_GRASS if i == 0 else TERRAIN_WATER):
                ui.list.stroke(tr[i], PICKED, 2)
        y += 32
        ed.gui.set_flag("tiles.solid", ui.checkbox(Rect(x, y, w, 26), "Collision", ed.gui.flag("tiles.solid")))
        y += 32
        ui.list.text(Rect(x, y, 52, 26), "Shape", DIM, 14)
        var sw = (w - 56 - 8) / 3
        var shape = "tile_shape " + String(picked) + " "
        var half = String(TILE_PX // 2)
        var full = String(TILE_PX)
        var can_shape = on and ed.tiles.active
        if ui.button(Rect(x + 56, y, sw, 26), "Full", can_shape):
            ed.request(shape + "0 0 " + full + " " + full)
        if ui.button(Rect(x + 56 + sw + 4, y, sw, 26), "Top", can_shape):
            ed.request(shape + "0 0 " + full + " " + half)
        if ui.button(Rect(x + 56 + 2 * (sw + 4), y, sw, 26), "None", can_shape):
            ed.request(shape + "none")
        y += 34
        if ui.button(Rect(x, y, w, 26), "New " + String(NEW_COLS) + " x " + String(NEW_ROWS) + " map", on):
            ed.request("tiles_new " + String(NEW_COLS) + " " + String(NEW_ROWS))
