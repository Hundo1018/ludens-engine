"""The editor GUI's built-in panels (#10): toolbar, scene tree, inspector, log, timeline and the viewport's picking and
handles.

They are registered like any plugin's panels (`editor.ext.Panel`, layout rule R4): they read the `Editor` they are
handed and change nothing themselves. An edit is a command line queued with `ed.request` (`select 3`,
`move_body 3 0.5 1 0`, `undo`), which the GUI (editor/gui.mojo) runs through the command registry after every panel
has drawn, so what a person does in the GUI is a script `ludens script` replays to the same world hash.

What a panel keeps between frames (the scroll position, the field being dragged, the orbit camera) is in `ed.gui`."""
from editor.ext import DOCK_BOTTOM, DOCK_CENTER, DOCK_LEFT, DOCK_RIGHT, DOCK_STRIP, DOCK_TOP, Panel
from editor.state import Editor, kind_name, next_kind
from embed.scene_io import BODY_BOX, BODY_SPHERE, body_record
from game.camera_view import View, ViewRay
from std.math import cos, sin
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from ui.draw import Color
from ui.geom import Rect
from ui.immediate import KEY_BACKSPACE, KEY_ENTER, KEY_ESCAPE, Ui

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
comptime BTN_W: Float32 = 64.0
comptime BTN_STEP: Float32 = 70.0
comptime HANDLE: Float32 = 12.0  # the side of a handle's square, pixels
comptime HANDLE_REACH: Float32 = 9.0  # a press this close to a handle's centre takes it
comptime GIZMO_FRAC = 0.15  # an axis handle is this fraction of the camera distance long
comptime RING_R: Float32 = 46.0  # the rotate handle's ring, pixels
comptime ROT_STEP = 0.01  # radians per pixel of a rotate drag
comptime AXIS_X = Color.rgb(0.90, 0.25, 0.25)
comptime AXIS_Y = Color.rgb(0.30, 0.80, 0.30)
comptime AXIS_Z = Color.rgb(0.30, 0.50, 0.95)
comptime RING = Color.rgb(0.95, 0.80, 0.20)
comptime SCALE_AT = 0.6  # a scale handle sits this fraction of an arrow's length out along the body's own axis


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


def dot_line(mut ui: Ui, x0: Float32, y0: Float32, x1: Float32, y1: Float32, c: Color):
    """A line of 3 px squares every 3 px (the draw list has rectangles only)."""
    var n = Int(max(abs(x1 - x0), abs(y1 - y0)) / 3) + 1
    for i in range(n + 1):
        var t = Float32(i) / Float32(n)
        ui.list.fill(Rect(x0 + (x1 - x0) * t - 1.5, y0 + (y1 - y0) * t - 1.5, 3, 3), c)


def axis_param(ray: ViewRay, p0: Vec3, e: Vec3) -> Tuple[Real, Bool]:
    """The t of the point p0 + t e (|e| = 1) nearest the ray; False when the ray runs along the axis."""
    var w0 = p0 - ray.origin
    var b = e[0] * ray.dir[0] + e[1] * ray.dir[1] + e[2] * ray.dir[2]
    var d = e[0] * w0[0] + e[1] * w0[1] + e[2] * w0[2]
    var f = ray.dir[0] * w0[0] + ray.dir[1] * w0[1] + ray.dir[2] * w0[2]
    var den = 1.0 - b * b
    if den < 1e-6:
        return (Real(0), False)
    return ((b * f - d) / den, True)


def round3(v: Float64) -> Float64:
    """Millimetres: what a drag writes, so the command line it leaves in the journal reads back to the same number."""
    var k = v * 1000.0
    var r = Float64(Int(k + 0.5)) if k >= 0 else -Float64(Int(-k + 0.5))
    return r / 1000.0


def typed_number(text: String) -> Tuple[Float64, Bool]:
    """The number a field's typed text reads as; False when it is not one (empty, `-`, `1.2.3`)."""
    if text.byte_length() == 0 or text == "-" or text == "." or text == "-.":
        return (0.0, False)
    try:
        var v = Float64(text)
        return (v, v == v and v - v == 0.0)  # finite
    except:
        return (0.0, False)


def drag_field(
    mut ui: Ui, mut ed: Editor, key: String, r: Rect, label: String, value: Float64, enabled: Bool
) -> Tuple[Float64, Bool]:
    """A number dragged sideways with the pointer, or clicked and typed: returns the value to show (the dragged one while
    the drag goes on) and True in the frame a typed value is committed (Enter, or a press elsewhere). `ed.gui[key]` is
    1 while this field is the one being dragged; `drag.start` is its value when the press began. A press released
    within CLICK_SLOP pixels is a click: the field then takes digits, `-` and `.` (the first one replaces the shown
    value), Backspace, Enter and Escape (cancels); `ed.gui` text "edit" names the field being typed into."""
    ui.list.text(Rect(r.x, r.y, 22, r.h), label, DIM, 14)
    var box = Rect(r.x + 24, r.y + 2, r.w - 24, r.h - 4)
    var editing = enabled and ed.gui.text("edit") == key
    var commit = False
    var shown = value
    if editing:
        var text = ed.gui.text("edit.text")
        var fresh = ed.gui.flag("edit.fresh")
        for cp in ui.typed:
            if (cp >= 48 and cp <= 57) or cp == 45 or cp == 46:
                if fresh:
                    text = String()
                    fresh = False
                text += chr(cp)
        if ui.key == KEY_BACKSPACE:
            text = String() if fresh or text.byte_length() == 0 else String(text[byte = 0 : text.byte_length() - 1])
            fresh = False
        var done = ui.key == KEY_ENTER or (ui.down and not ui.was_down and not box.contains(ui.press_x, ui.press_y))
        if done:
            var v = typed_number(text)
            if v[1]:
                shown = round3(v[0])
                commit = shown != value
            ed.gui.set_text("edit", String())
        elif ui.key == KEY_ESCAPE or not enabled:
            ed.gui.set_text("edit", String())
        else:
            ed.gui.set_text("edit.text", text)
            ed.gui.set_flag("edit.fresh", fresh)
            ui.list.fill(box, FIELD_ACTIVE)
            ui.list.text(Rect(box.x + 6, box.y, box.w - 6, box.h), text + "|", TEXT, 14)
            return (value, False)
    var active = ed.gui.flag(key)
    if enabled and ui.down and not ui.was_down and box.contains(ui.press_x, ui.press_y):
        ed.gui.set_flag(key, True)
        ed.gui.set("drag.start", value)
        ed.gui.set("drag.key", ed.gui.get("drag.key") + 1.0)
        active = True
    if active:
        if ui.down:
            if abs(ui.mx - ui.press_x) >= CLICK_SLOP:  # within the slop it is still a click: no change
                shown = round3(ed.gui.get("drag.start") + Float64(ui.mx - ui.press_x) * DRAG_STEP)
        else:
            ed.gui.set_flag(key, False)
            active = False
            if abs(ui.mx - ui.press_x) < CLICK_SLOP and abs(ui.my - ui.press_y) < CLICK_SLOP:
                ed.gui.set_text("edit", key)
                ed.gui.set_text("edit.text", String(round3(value)))
                ed.gui.set_flag("edit.fresh", True)
    ui.list.fill(box, FIELD_ACTIVE if active else FIELD_BG)
    ui.list.text(Rect(box.x + 6, box.y, box.w - 6, box.h), String(round3(shown)), TEXT if enabled else DIM, 14)
    return (shown, commit)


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
        var editing = not ed.playing
        if ui.button(Rect(x, y, BTN_W, h), "Stop" if ed.playing else "Play"):
            ed.request("stop" if ed.playing else "play")
        x += BTN_STEP
        if ui.button(Rect(x, y, BTN_W, h), "Undo", ed.can_undo() and editing):
            ed.request("undo")
        x += BTN_STEP
        if ui.button(Rect(x, y, BTN_W, h), "Redo", ed.can_redo() and editing):
            ed.request("redo")
        x += BTN_STEP
        if ui.button(Rect(x, y, BTN_W, h), "Box", editing):
            ed.request("add_box 0 4 0 0.5 0.5 0.5 1")
        x += BTN_STEP
        if ui.button(Rect(x, y, BTN_W, h), "Sphere", editing):
            ed.request("add_sphere 0 4 0 0.4 1")
        x += BTN_STEP
        if ui.button(Rect(x, y, BTN_W, h), "Delete", editing and len(ed.selection) > 0):
            for s in ed.selection:
                ed.request("delete_body " + String(s))
        x += BTN_STEP
        if ui.button(Rect(x, y, BTN_W, h), "Save", editing):
            ed.request("save")
        x += BTN_STEP
        var tiles = ed.gui.flag("tiles")
        if ui.button(Rect(x, y, BTN_W, h), "3D" if tiles else "Tiles"):  # the tile painter (#150) in place of the viewport
            ed.gui.set_flag("tiles", not tiles)
        x += BTN_STEP + 8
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
    """The selected body: its shape and mass, its position as three fields dragged sideways (one undo step a drag), and
    its material (`material_section`)."""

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
        if ed.gui.flag("tiles"):  # the tile tools have the right dock
            return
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
        var fx = drag_field(ui, ed, "insp.x", Rect(x, y, w, ROW_H), "x", Float64(rec.pos[0]), editable)
        var fy = drag_field(ui, ed, "insp.y", Rect(x, y + ROW_H + 4, w, ROW_H), "y", Float64(rec.pos[1]), editable)
        var fz = drag_field(ui, ed, "insp.z", Rect(x, y + 2 * (ROW_H + 4), w, ROW_H), "z", Float64(rec.pos[2]), editable)
        var px = fx[0]
        var py = fy[0]
        var pz = fz[0]
        var dragging = ed.gui.flag("insp.x") or ed.gui.flag("insp.y") or ed.gui.flag("insp.z")
        var typed = fx[1] or fy[1] or fz[1]
        var moved = px != Float64(rec.pos[0]) or py != Float64(rec.pos[1]) or pz != Float64(rec.pos[2])
        if (dragging or typed) and moved:
            var line = "move_body " + String(h) + " " + String(px) + " " + String(py) + " " + String(pz)
            ed.request(line, Int(ed.gui.get("drag.key")) if dragging else 0)
        y += 3 * (ROW_H + 4) + 8
        ui.list.text(Rect(x, y, w, 22), "Velocity", TEXT, 14)
        y += 24
        ui.list.text(Rect(x, y, w, 22), String(round3(Float64(rec.vel[0]))) + "  " + String(round3(Float64(rec.vel[1]))) + "  " + String(round3(Float64(rec.vel[2]))), DIM, 14)
        y += 32
        material_section(ui, ed, h, x, y, w, editable)


def free_material_name(ed: Editor) -> String:
    """`mat1`, `mat2`, ...: the first one no material has."""
    var i = 1
    while ed.materials.find("mat" + String(i)) >= 0:
        i += 1
    return "mat" + String(i)


def unit_field(mut ui: Ui, mut ed: Editor, key: String, bx: Float32, y: Float32, bw: Float32, value: Float64,
               enabled: Bool) -> Tuple[Float64, Bool]:
    """A drag_field whose box is `bx`, `bw` wide (its label drawn by the caller), its value kept in 0..1; True when
    this frame's value is to be sent."""
    var f = drag_field(ui, ed, key, Rect(bx - 24, y, bw + 24, ROW_H), "", value, enabled)
    var v = min(1.0, max(0.0, f[0]))
    return (v, (ed.gui.flag(key) or f[1]) and v != value)


def material_section(mut ui: Ui, mut ed: Editor, h: Int64, x: Float32, y0: Float32, w: Float32, editable: Bool) raises:
    """The selected body's material (#16): `<` / `>` step through none and every material, New makes one for this
    body; the material's kind (a button that steps color, uv, triplanar, pbr), colour, roughness, metallic and texture
    layer. Every change is a `material_set` / `body_material` line; a drag is one undo step."""
    var y = y0
    ui.list.text(Rect(x, y, w, 22), "Material", TEXT, 14)
    y += 26
    var names = List[String]()
    names.append("none")
    for d in ed.materials.defs:
        names.append(d.name)
    var cur = ed.materials.of_body(h)
    var n = len(names)
    if ui.button(Rect(x, y, 28, ROW_H), "<", editable and n > 1):
        ed.request("body_material " + String(h) + " " + names[(cur + n) % n])
    ui.list.text(Rect(x + 36, y, w - 36 - 100, ROW_H), names[cur + 1], TEXT, 14)
    if ui.button(Rect(x + w - 96, y, 28, ROW_H), ">", editable and n > 1):
        ed.request("body_material " + String(h) + " " + names[(cur + 2) % n])
    if ui.button(Rect(x + w - 60, y, 60, ROW_H), "New", editable):
        var name = free_material_name(ed)
        ed.request("material_new " + name + " pbr")
        ed.request("body_material " + String(h) + " " + name)
    y += ROW_H + 6
    if cur < 0:
        return
    var d = ed.materials.defs[cur].copy()
    var set = "material_set " + d.name + " "
    if ui.button(Rect(x, y, w, ROW_H), "kind: " + kind_name(d.kind), editable):
        ed.request(set + "kind " + kind_name(next_kind(d.kind)))
    y += ROW_H + 4
    var drag = Int(ed.gui.get("drag.key"))
    var lw: Float32 = 46  # the labels' column
    var fw = (w - lw - 8) / 3
    ui.list.text(Rect(x, y, lw, ROW_H), "color", DIM, 14)
    var fr = unit_field(ui, ed, "mat.r", x + lw, y, fw, d.r, editable)
    var fg = unit_field(ui, ed, "mat.g", x + lw + fw + 4, y, fw, d.g, editable)
    var fb = unit_field(ui, ed, "mat.b", x + lw + 2 * (fw + 4), y, fw, d.b, editable)
    if fr[1] or fg[1] or fb[1]:
        var dragging = ed.gui.flag("mat.r") or ed.gui.flag("mat.g") or ed.gui.flag("mat.b")
        ed.request(set + "color " + String(fr[0]) + " " + String(fg[0]) + " " + String(fb[0]), drag if dragging else 0)
    y += ROW_H + 4
    var hw = (w - 2 * lw - 8) / 2
    ui.list.text(Rect(x, y, lw, ROW_H), "rough", DIM, 14)
    var fro = unit_field(ui, ed, "mat.rough", x + lw, y, hw, d.roughness, editable)
    if fro[1]:
        ed.request(set + "roughness " + String(fro[0]), drag if ed.gui.flag("mat.rough") else 0)
    ui.list.text(Rect(x + lw + hw + 8, y, lw, ROW_H), "metal", DIM, 14)
    var fme = unit_field(ui, ed, "mat.metal", x + 2 * lw + hw + 8, y, hw, d.metallic, editable)
    if fme[1]:
        ed.request(set + "metallic " + String(fme[0]), drag if ed.gui.flag("mat.metal") else 0)
    y += ROW_H + 4
    ui.list.text(Rect(x, y, lw, ROW_H), "layer", DIM, 14)
    var fl = drag_field(ui, ed, "mat.layer", Rect(x + lw - 24, y, w - lw + 24, ROW_H), "", Float64(d.layer), editable)
    var layer = min(255, max(0, Int(fl[0] + 0.5)))
    if (ed.gui.flag("mat.layer") or fl[1]) and layer != d.layer:
        ed.request(set + "layer " + String(layer), drag if ed.gui.flag("mat.layer") else 0)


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


struct Timeline(Panel):
    """While playing: Pause / Resume, and the frames played so far as a track; dragging along it seeks (`seek <frame>`,
    one journal line a drag) and pauses, so the world shows the frame under the pointer."""

    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "timeline"

    @staticmethod
    def source() -> String:
        return SOURCE

    @staticmethod
    def dock() -> Int:
        return DOCK_STRIP

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        ui.list.fill(area, PANEL_BG)
        var paused = ed.gui.flag("paused")
        var x = area.x + PAD
        var y = area.y + 5
        var h = area.h - 10
        if ui.button(Rect(x, y, BTN_W + 16, h), "Resume" if paused else "Pause", ed.playing):
            ed.gui.set_flag("paused", not paused)
        var track = Rect(x + BTN_W + 16 + PAD, y + 4, area.w - (BTN_W + 16 + 3 * PAD) - 120, h - 8)
        var label = Rect(track.right() + PAD, y, 120, h)
        ui.list.fill(track, FIELD_BG)
        if not ed.playing:
            ui.list.text(label, "not playing", DIM, 13)
            return
        var n = ed.play_len
        if ed.gui.flag("timeline.drag"):
            if ui.down:
                var t = (ui.mx - track.x) / track.w if track.w > 0 else Float32(0)
                t = Float32(0) if t < 0 else (Float32(1) if t > 1 else t)
                var k = Int(t * Float32(n) + 0.5)
                if k != ed.play_frame:
                    ed.request("seek " + String(k), Int(ed.gui.get("drag.key")))
            else:
                ed.gui.set_flag("timeline.drag", False)
        elif ui.down and not ui.was_down and track.contains(ui.press_x, ui.press_y) and n > 0:
            ed.gui.set_flag("timeline.drag", True)
            ed.gui.set_flag("paused", True)
            ed.gui.set("drag.key", ed.gui.get("drag.key") + 1.0)
        var f = Float32(ed.play_frame) / Float32(n) if n > 0 else Float32(0)
        ui.list.fill(Rect(track.x, track.y, track.w * f, track.h), FIELD_ACTIVE)
        ui.list.fill(Rect(track.x + track.w * f - 2, track.y - 3, 4, track.h + 6), TEXT)
        ui.list.text(label, "frame " + String(ed.play_frame) + " / " + String(n), TEXT, 13)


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
        if ed.playing or ed.gui.flag("tiles"):  # the tile canvas has the centre
            ed.gui.set("giz.axis", 0.0)
            return
        var w = ed.gui.get("canvas.w", 1280.0)
        var h = ed.gui.get("canvas.h", 720.0)
        var view = View(ed.orbit_camera(Real(w / h)), Real(w / h))
        if self.gizmo(ui, area, ed, view, w, h):
            return
        if not (ui.was_down and not ui.down):
            return
        if not area.contains(ui.press_x, ui.press_y) or not area.contains(ui.mx, ui.my):
            return
        if abs(ui.mx - ui.press_x) > CLICK_SLOP or abs(ui.my - ui.press_y) > CLICK_SLOP:
            return
        var ray = view.unproject(Real(ui.mx), Real(ui.my), Real(w), Real(h))
        var hit = ed.world.raycast(ray.origin, ray.dir, 1000.0)
        if hit.body >= 0:
            if not (len(ed.selection) == 1 and ed.selection[0] == hit.body):
                ed.request("select " + String(hit.body))
        elif len(ed.selection) > 0:
            ed.request("deselect")

    def gizmo(self, mut ui: Ui, area: Rect, mut ed: Editor, view: View, w: Float64, h: Float64) raises -> Bool:
        """The selected body's handles: an arrow per world axis (drag along it to move), a ring (drag sideways to turn
        about the vertical) and a hollow square per axis of the body's own (a box's three, a sphere's one: drag it out or
        in to scale that half extent, or the radius, by the ratio of the distances from the centre). Returns True while a handle has the pointer (the press, the drag and its release), so the click
        that ends a drag does not also pick. One drag is one undo step and one journal line (`ed.request(..., drag)`)."""
        var axis = Int(ed.gui.get("giz.axis"))
        if len(ed.selection) != 1 or not ed.world.is_alive(ed.selection[0]):
            ed.gui.set("giz.axis", 0.0)
            return False
        var body = ed.selection[0]
        var st = ed.world.state(body)
        var c = view.screen(st.pos, Real(w), Real(h))
        if not c[2]:
            return axis != 0
        var cx = Float32(c[0])
        var cy = Float32(c[1])
        var length = Real(ed.gui.get("cam.dist", 22.0) * GIZMO_FRAC)
        var tips = List[Tuple[Float32, Float32]]()
        var colors = List[Color]()
        colors.append(AXIS_X)
        colors.append(AXIS_Y)
        colors.append(AXIS_Z)
        for k in range(3):
            var e = Vec3(Real(1.0) if k == 0 else 0.0, Real(1.0) if k == 1 else 0.0, Real(1.0) if k == 2 else 0.0, 0.0)
            var t = view.screen(st.pos + e * length, Real(w), Real(h))
            tips.append((Float32(t[0]), Float32(t[1])))
            dot_line(ui, cx, cy, Float32(t[0]), Float32(t[1]), colors[k])
            ui.list.fill(Rect(Float32(t[0]) - HANDLE / 2, Float32(t[1]) - HANDLE / 2, HANDLE, HANDLE), colors[k])
        for i in range(32):
            var a = Float64(i) * 6.283185307179586 / 32.0
            ui.list.fill(Rect(cx + RING_R * Float32(cos(a)) - 1, cy + RING_R * Float32(sin(a)) - 1, 2, 2), RING)
        tips.append((cx + RING_R, cy))
        ui.list.fill(Rect(cx + RING_R - HANDLE / 2, cy - HANDLE / 2, HANDLE, HANDLE), RING)
        var rec = body_record(ed.world, body)
        var n_scale = 3 if rec.kind == BODY_BOX else (1 if rec.kind == BODY_SPHERE else 0)
        for k in range(n_scale):
            var e = st.rot.rotate(Vec3(Real(1.0) if k == 0 else 0.0, Real(1.0) if k == 1 else 0.0, Real(1.0) if k == 2 else 0.0, 0.0))
            var t = view.screen(st.pos + e * (length * SCALE_AT), Real(w), Real(h))
            tips.append((Float32(t[0]), Float32(t[1])))
            ui.list.stroke(Rect(Float32(t[0]) - HANDLE / 2, Float32(t[1]) - HANDLE / 2, HANDLE, HANDLE), colors[k], 2)
        if ui.down and not ui.was_down and area.contains(ui.press_x, ui.press_y):
            for k in range(len(tips)):
                if abs(ui.press_x - tips[k][0]) <= HANDLE_REACH and abs(ui.press_y - tips[k][1]) <= HANDLE_REACH:
                    axis = k + 1
                    ed.gui.set("giz.axis", Float64(axis))
                    ed.gui.set("giz.px", Float64(st.pos[0]))
                    ed.gui.set("giz.py", Float64(st.pos[1]))
                    ed.gui.set("giz.pz", Float64(st.pos[2]))
                    ed.gui.set("giz.qx", Float64(st.rot.x))
                    ed.gui.set("giz.qy", Float64(st.rot.y))
                    ed.gui.set("giz.qz", Float64(st.rot.z))
                    ed.gui.set("giz.qw", Float64(st.rot.w))
                    for i in range(3):
                        ed.gui.set("giz.s" + String(i), Float64(rec.size[i]))
                    ed.gui.set("drag.key", ed.gui.get("drag.key") + 1.0)
                    break
        if axis == 0:
            return False
        if not ui.down:
            ed.gui.set("giz.axis", 0.0)
            return True
        var key = Int(ed.gui.get("drag.key"))
        var dx = ui.mx - ui.press_x
        if axis == 4:
            var q0 = Quat(Real(ed.gui.get("giz.qx")), Real(ed.gui.get("giz.qy")), Real(ed.gui.get("giz.qz")), Real(ed.gui.get("giz.qw")))
            var q = Quat.from_axis_angle(Vec3(0.0, 1.0, 0.0, 0.0), Real(Float64(dx) * ROT_STEP)) * q0
            if dx != 0:
                ed.request("rotate_body " + String(body) + " " + String(q.x) + " " + String(q.y) + " " + String(q.z) + " " + String(q.w), key)
            return True
        var start = Vec3(Real(ed.gui.get("giz.px")), Real(ed.gui.get("giz.py")), Real(ed.gui.get("giz.pz")), 0.0)
        if axis >= 5:
            # scale: the ratio of where the pointer's ray meets the body's axis now and at the press, from the centre
            var q0 = Quat(Real(ed.gui.get("giz.qx")), Real(ed.gui.get("giz.qy")), Real(ed.gui.get("giz.qz")), Real(ed.gui.get("giz.qw")))
            var k = axis - 5
            var el = q0.rotate(Vec3(Real(1.0) if k == 0 else 0.0, Real(1.0) if k == 1 else 0.0, Real(1.0) if k == 2 else 0.0, 0.0))
            var s_press = axis_param(view.unproject(Real(ui.press_x), Real(ui.press_y), Real(w), Real(h)), start, el)
            var s_now = axis_param(view.unproject(Real(ui.mx), Real(ui.my), Real(w), Real(h)), start, el)
            if not s_press[1] or not s_now[1] or abs(Float64(s_press[0])) < 1e-6 or (dx == 0 and ui.my == ui.press_y):
                return True
            var f = Float64(s_now[0]) / Float64(s_press[0])
            f = 0.05 if f < 0.05 else (20.0 if f > 20.0 else f)
            var vals = List[Float64]()
            for i in range(3 if rec.kind == BODY_BOX else 1):
                var v = ed.gui.get("giz.s" + String(i))
                vals.append(max(0.01, round3(v * f)) if i == k else v)
            var line = "resize_body " + String(body)
            var same = True
            for i in range(len(vals)):
                line += " " + String(vals[i])
                same = same and Float32(vals[i]) == Float32(rec.size[i])
            if not same:
                ed.request(line, key)
            return True
        # where the pointer's ray passes closest to the axis line, now and at the press: the difference is the move
        var e = Vec3(Real(1.0) if axis == 1 else 0.0, Real(1.0) if axis == 2 else 0.0, Real(1.0) if axis == 3 else 0.0, 0.0)
        var t_press = axis_param(view.unproject(Real(ui.press_x), Real(ui.press_y), Real(w), Real(h)), start, e)
        var t_now = axis_param(view.unproject(Real(ui.mx), Real(ui.my), Real(w), Real(h)), start, e)
        if not t_press[1] or not t_now[1]:
            return True
        var t = Float64(t_now[0] - t_press[0])
        var p = List[Float64]()
        p.append(ed.gui.get("giz.px"))
        p.append(ed.gui.get("giz.py"))
        p.append(ed.gui.get("giz.pz"))
        p[axis - 1] = round3(p[axis - 1] + t)
        if p[axis - 1] != Float64(st.pos[axis - 1]):
            ed.request("move_body " + String(body) + " " + String(p[0]) + " " + String(p[1]) + " " + String(p[2]), key)
        return True
