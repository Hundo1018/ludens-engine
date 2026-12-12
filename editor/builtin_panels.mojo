"""The editor GUI's built-in panels (#10): toolbar, scene tree, inspector, log and the viewport's picking.

They are registered like any plugin's panels (`editor.ext.Panel`, layout rule R4): they read the `Editor` they are
handed and change nothing themselves. An edit is a command line queued with `ed.request` (`select 3`,
`move_body 3 0.5 1 0`, `undo`), which the GUI (editor/gui.mojo) runs through the command registry after every panel
has drawn, so what a person does in the GUI is a script `ludens script` replays to the same world hash.

What a panel keeps between frames (the scroll position, the field being dragged, the orbit camera) is in `ed.gui`."""
from editor.ext import DOCK_BOTTOM, DOCK_CENTER, DOCK_LEFT, DOCK_RIGHT, DOCK_TOP, Panel
from editor.state import Editor
from embed.scene_io import BODY_BOX, BODY_SPHERE, body_record
from game.camera_view import View
from geometry.vec import Real
from ui.draw import Color
from ui.geom import Rect
from ui.immediate import Ui

comptime PAD: Float32 = 8.0
comptime ROW_H: Float32 = 26.0
comptime DRAG_STEP = 0.02  # metres per pixel of a field drag
comptime CLICK_SLOP: Float32 = 4.0  # a press that moves less than this before its release is a click

comptime PANEL_BG = Color.rgb(0.13, 0.14, 0.16)
comptime FIELD_BG = Color.rgb(0.20, 0.22, 0.26)
comptime FIELD_ACTIVE = Color.rgb(0.14, 0.45, 0.80)
comptime TEXT = Color.rgb(0.92, 0.93, 0.95)
comptime DIM = Color.rgb(0.60, 0.62, 0.66)
comptime SOURCE = "editor.builtin_panels"


def hex16(v: UInt64) -> String:
    var digits = String("0123456789abcdef")
    var out = String()
    for i in range(15, -1, -1):
        out += String(digits[byte=Int((v >> UInt64(i * 4)) & 15)])
    return out^


def body_label(ed: Editor, i: Int, h: Int64) -> String:
    """`#<i> box` / `#<i> sphere`, `static` when it does not move."""
    var kind = String("body")
    var fixed = False
    try:
        var rec = body_record(ed.world, h)
        kind = String("box") if rec.kind == BODY_BOX else (String("sphere") if rec.kind == BODY_SPHERE else String("capsule"))
        fixed = rec.is_static
    except:
        pass
    return "#" + String(i) + " " + kind + (" (static)" if fixed else "")


def round3(v: Float64) -> Float64:
    """Millimetres: what a drag writes, so the command line it leaves in the journal reads back to the same number."""
    var k = v * 1000.0
    var r = Float64(Int(k + 0.5)) if k >= 0 else -Float64(Int(-k + 0.5))
    return r / 1000.0


def drag_field(mut ui: Ui, mut ed: Editor, key: String, r: Rect, label: String, value: Float64, enabled: Bool) -> Float64:
    """A number dragged sideways with the pointer: returns the value to show (the dragged one while the drag goes on).
    `ed.gui[key]` is 1 while this field is the one being dragged; `drag.start` is its value when the press began."""
    ui.list.text(Rect(r.x, r.y, 22, r.h), label, DIM, 14)
    var box = Rect(r.x + 24, r.y + 2, r.w - 24, r.h - 4)
    var active = ed.gui.flag(key)
    if enabled and ui.down and not ui.was_down and box.contains(ui.press_x, ui.press_y):
        ed.gui.set_flag(key, True)
        ed.gui.set("drag.start", value)
        ed.gui.set("drag.key", ed.gui.get("drag.key") + 1.0)
        active = True
    var shown = value
    if active:
        if ui.down:
            shown = round3(ed.gui.get("drag.start") + Float64(ui.mx - ui.press_x) * DRAG_STEP)
        else:
            ed.gui.set_flag(key, False)
            active = False
    ui.list.fill(box, FIELD_ACTIVE if active else FIELD_BG)
    ui.list.text(Rect(box.x + 6, box.y, box.w - 6, box.h), String(round3(shown)), TEXT if enabled else DIM, 14)
    return shown


struct Toolbar(Panel):
    """Play / Stop, Undo, Redo, and the world's hash and tick."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "toolbar"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_TOP

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        ui.list.fill(area, PANEL_BG)
        var x = area.x + PAD
        var y = area.y + 6
        var h = area.h - 12
        if ui.button(Rect(x, y, 72, h), "Stop" if ed.playing else "Play"):
            ed.request("stop" if ed.playing else "play")
        x += 80
        if ui.button(Rect(x, y, 72, h), "Undo", ed.can_undo() and not ed.playing):
            ed.request("undo")
        x += 80
        if ui.button(Rect(x, y, 72, h), "Redo", ed.can_redo() and not ed.playing):
            ed.request("redo")
        x += 88
        var info = "hash " + hex16(ed.world.hash()) + "   bodies " + String(len(ed.world.bodies())) + "   tick " + String(ed.world.tick)
        if ed.playing:
            info += "   playing"
        ui.list.text(Rect(x, y, area.right() - x - PAD, h), info, TEXT, 14)


struct SceneTree(Panel):
    """Every body of the world, in handle order; a click selects one."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "scene_tree"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_LEFT

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        ui.list.fill(area, PANEL_BG)
        ui.list.text(Rect(area.x + PAD, area.y + 4, area.w - 2 * PAD, 22), "Scene", TEXT, 15)
        var hs = ed.world.bodies()
        var items = List[String]()
        var selected = -1
        for i in range(len(hs)):
            items.append(body_label(ed, i, hs[i]))
            if selected < 0 and ed.is_selected(hs[i]):
                selected = i
        var top = Int(ed.gui.get("tree.top"))
        var r = Rect(area.x + PAD, area.y + 30, area.w - 2 * PAD, area.h - 30 - PAD)
        var picked = ui.list_box(r, items, selected, top, ROW_H, not ed.playing)
        ed.gui.set("tree.top", Float64(top))
        if picked >= 0 and picked != selected:
            ed.request("select " + String(hs[picked]))


struct Inspector(Panel):
    """The selected body: its shape and mass, and its position as three fields dragged sideways (one undo step a drag)."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "inspector"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_RIGHT

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        ui.list.fill(area, PANEL_BG)
        ui.list.text(Rect(area.x + PAD, area.y + 4, area.w - 2 * PAD, 22), "Inspector", TEXT, 15)
        var x = area.x + PAD
        var w = area.w - 2 * PAD
        var y = area.y + 34
        if len(ed.selection) == 0:
            ui.list.text(Rect(x, y, w, 22), "Nothing selected", DIM, 14)
            return
        var h = ed.selection[0]
        if not ed.world.is_alive(h):
            return
        var rec = body_record(ed.world, h)
        var kind = String("box") if rec.kind == BODY_BOX else (String("sphere") if rec.kind == BODY_SPHERE else String("capsule"))
        ui.list.text(Rect(x, y, w, 22), "handle " + String(h) + "   " + kind, TEXT, 14)
        y += 24
        var size = (
            "half " + String(round3(Float64(rec.size[0]))) + " " + String(round3(Float64(rec.size[1]))) + " " + String(round3(Float64(rec.size[2])))
        ) if rec.kind == BODY_BOX else "radius " + String(round3(Float64(rec.size[0])))
        ui.list.text(Rect(x, y, w, 22), size, DIM, 14)
        y += 24
        ui.list.text(Rect(x, y, w, 22), "static" if rec.is_static else "mass " + String(round3(Float64(rec.mass))), DIM, 14)
        y += 32
        ui.list.text(Rect(x, y, w, 22), "Position", TEXT, 14)
        y += 26
        var editable = not ed.playing
        var px = drag_field(ui, ed, "insp.x", Rect(x, y, w, ROW_H), "x", Float64(rec.pos[0]), editable)
        var py = drag_field(ui, ed, "insp.y", Rect(x, y + ROW_H + 4, w, ROW_H), "y", Float64(rec.pos[1]), editable)
        var pz = drag_field(ui, ed, "insp.z", Rect(x, y + 2 * (ROW_H + 4), w, ROW_H), "z", Float64(rec.pos[2]), editable)
        var dragging = ed.gui.flag("insp.x") or ed.gui.flag("insp.y") or ed.gui.flag("insp.z")
        var moved = px != Float64(rec.pos[0]) or py != Float64(rec.pos[1]) or pz != Float64(rec.pos[2])
        if dragging and moved:
            var line = "move_body " + String(h) + " " + String(px) + " " + String(py) + " " + String(pz)
            ed.request(line, Int(ed.gui.get("drag.key")))
        y += 3 * (ROW_H + 4) + 8
        ui.list.text(Rect(x, y, w, 22), "Velocity", TEXT, 14)
        y += 24
        ui.list.text(Rect(x, y, w, 22), String(round3(Float64(rec.vel[0]))) + "  " + String(round3(Float64(rec.vel[1]))) + "  " + String(round3(Float64(rec.vel[2]))), DIM, 14)


struct LogPanel(Panel):
    """The latest messages: refused commands and their reasons."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "log"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_BOTTOM

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        ui.list.fill(area, PANEL_BG)
        var rows = Int((area.h - PAD) / 20)
        var first = len(ed.messages) - rows
        if first < 0:
            first = 0
        var y = area.y + 4
        if len(ed.messages) == 0:
            ui.list.text(Rect(area.x + PAD, y, area.w - 2 * PAD, 20), "Click a body to select it; drag a position field sideways to move it.", DIM, 13)
        for i in range(first, len(ed.messages)):
            ui.list.text(Rect(area.x + PAD, y, area.w - 2 * PAD, 20), ed.messages[i], TEXT, 13)
            y += 20


struct Viewport(Panel):
    """The 3D view between the panels: the host draws the world there; a click picks the body under the pointer."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "viewport"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_CENTER

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        if ed.playing or not (ui.was_down and not ui.down):
            return
        if not area.contains(ui.press_x, ui.press_y) or not area.contains(ui.mx, ui.my):
            return
        if abs(ui.mx - ui.press_x) > CLICK_SLOP or abs(ui.my - ui.press_y) > CLICK_SLOP:
            return
        var w = ed.gui.get("canvas.w", 1280.0)
        var h = ed.gui.get("canvas.h", 720.0)
        var view = View(ed.orbit_camera(Real(w / h)), Real(w / h))
        var ray = view.unproject(Real(ui.mx), Real(ui.my), Real(w), Real(h))
        var hit = ed.world.raycast(ray.origin, ray.dir, 1000.0)
        if hit.body >= 0:
            if not (len(ed.selection) == 1 and ed.selection[0] == hit.body):
                ed.request("select " + String(hit.body))
        elif len(ed.selection) > 0:
            ed.request("deselect")
