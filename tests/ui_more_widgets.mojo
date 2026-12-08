"""Tabs, dropdown, tooltip, drag and drop, the toast queue and the charts (ludens-engine #213). Standard library only.

Each widget gets scripted frames by mouse (hover, press, release), by touch (a press with no hover before it, the pointer
jumping to the finger) and by keys (arrows and Enter, what a gamepad sends through the action map).

Build and run: `pixi run -e wasm test-ui`."""
from ui.chart import bar_chart, chart_points, step_chart
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.immediate import DRAG_KEYS, DRAG_NONE, DRAG_POINTER, KEY_DOWN, KEY_ENTER, KEY_ESCAPE, KEY_LEFT, KEY_NONE, KEY_RIGHT, KEY_UP, Theme, Ui
from ui.toast import ToastQueue


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def tabs_frame(mut ui: Ui, sel: Int, mx: Float32, my: Float32, down: Bool, key: Int = KEY_NONE) -> Int:
    ui.begin_frame(mx, my, down, key)
    var labels: List[String] = ["Video", "Audio", "Controls"]
    var r = ui.tabs(Rect(0, 0, 300, 30), labels, sel)
    ui.end_frame()
    return r


struct Form:
    var sel: Int
    var other_clicks: Int

    def __init__(out self):
        self.sel = 0
        self.other_clicks = 0


def dd_frame(mut ui: Ui, mut f: Form, mx: Float32, my: Float32, down: Bool, key: Int = KEY_NONE, y: Float32 = 10):
    """A dropdown of 4 items at (10, y), and a button below it that the open list covers."""
    ui.begin_frame(mx, my, down, key)
    var items: List[String] = ["Low", "Medium", "High", "Ultra"]
    f.sel = ui.dropdown(Rect(10, y, 120, 24), items, f.sel)
    if ui.button(Rect(10, y + 40, 120, 24), "Apply"):
        f.other_clicks += 1
    ui.end_frame()


struct Inventory:
    var slots: List[Int]  # item in each of 3 slots, -1 empty

    def __init__(out self):
        self.slots = [7, -1, -1]


def inv_frame(mut ui: Ui, mut inv: Inventory, mx: Float32, my: Float32, down: Bool, key: Int = KEY_NONE):
    """Three slots in a row, 60 px apart: each is a source when it holds an item and a target when it is empty."""
    ui.begin_frame(mx, my, down, key)
    for i in range(3):
        var r = Rect(Float32(i) * 60, 0, 50, 50)
        if inv.slots[i] >= 0:
            _ = ui.drag_source(r, inv.slots[i], "item")
        else:
            var got = ui.drop_target(r)
            if got >= 0:
                for k in range(3):
                    if inv.slots[k] == got:
                        inv.slots[k] = -1
                inv.slots[i] = got
    ui.end_frame()


def main() raises:
    var c = Check()

    # ---- tabs: mouse, touch, keys
    var t = Ui(Theme.dark())
    var sel = 0
    sel = tabs_frame(t, sel, 150, 15, False)
    sel = tabs_frame(t, sel, 150, 15, True)
    sel = tabs_frame(t, sel, 150, 15, False)
    c.ok(sel == 1, "tabs, mouse: a click on the middle tab selects Audio")
    sel = tabs_frame(t, sel, 250, 15, True)  # touch: no hover frame before the press
    sel = tabs_frame(t, sel, 250, 15, False)
    c.ok(sel == 2, "tabs, touch: a tap on Controls")
    sel = tabs_frame(t, sel, -1, -1, False, KEY_LEFT)
    sel = tabs_frame(t, sel, -1, -1, False, KEY_ENTER)
    c.ok(sel == 1, "tabs, keys: Left then Enter selects Audio")

    # ---- dropdown
    var d = Ui(Theme.dark())
    var f = Form()
    dd_frame(d, f, 50, 20, False)
    dd_frame(d, f, 50, 20, True)
    dd_frame(d, f, 50, 20, False)
    c.ok(d.dropdown_open >= 0 and d.modal_layer >= 0, "dropdown, mouse: a click opens it (modal)")
    dd_frame(d, f, 50, 20 + 24 + 2 * 24 + 12, False)  # the third row, High; it covers the Apply button
    dd_frame(d, f, 50, 82, True)
    dd_frame(d, f, 50, 82, False)
    c.ok(f.sel == 2 and d.dropdown_open == -1 and f.other_clicks == 0, "a click on High picks it and closes; the covered Apply button gets no click")
    c.ok(d.modal_layer == -1, "closed: no modal layer")
    # keys
    d.focus = d.ids[0]
    dd_frame(d, f, -1, -1, False, KEY_ENTER)
    c.ok(d.dropdown_open >= 0, "dropdown, keys: Enter opens it")
    dd_frame(d, f, -1, -1, False)
    var stays = True
    for k in [KEY_DOWN, KEY_DOWN, KEY_DOWN, KEY_DOWN, KEY_UP]:
        dd_frame(d, f, -1, -1, False, k)
        if d.focus != d.layer_id(0x7FFF0000, 0) and d.focus != d.layer_id(0x7FFF0000, 1) and d.focus != d.layer_id(0x7FFF0000, 2) and d.focus != d.layer_id(0x7FFF0000, 3):
            stays = False
    c.ok(stays, "arrow keys stay in the open list (down x 4, up)")
    dd_frame(d, f, -1, -1, False, KEY_ENTER)
    c.ok(f.sel == 2 and d.dropdown_open == -1, "Enter picks High (from High: down to Ultra, the end, up to High)")
    c.ok(d.focus == d.ids[0], "focus is back on the box")
    dd_frame(d, f, -1, -1, False, KEY_ENTER)
    dd_frame(d, f, -1, -1, False, KEY_DOWN)
    dd_frame(d, f, -1, -1, False, KEY_ESCAPE)
    c.ok(f.sel == 2 and d.dropdown_open == -1, "Escape closes it unchanged")
    # touch: tap the box, tap outside
    dd_frame(d, f, 60, 15, True)
    dd_frame(d, f, 60, 15, False)
    dd_frame(d, f, 300, 300, True)
    dd_frame(d, f, 300, 300, False)
    c.ok(f.sel == 2 and d.dropdown_open == -1, "dropdown, touch: a tap opens it, a tap outside closes it unchanged")
    # placement: no room below
    var low = Ui(Theme.dark())
    low.screen = Rect(0, 0, 400, 200)
    var f2 = Form()
    low.focus = -1
    dd_frame(low, f2, 50, 175, False, KEY_NONE, 170)
    dd_frame(low, f2, 50, 175, True, KEY_NONE, 170)
    dd_frame(low, f2, 50, 175, False, KEY_NONE, 170)
    dd_frame(low, f2, 50, 160, False, KEY_NONE, 170)
    var rows_above = 0
    for i in range(len(low.rects)):
        if low.rects[i].w == 120 and low.rects[i].y < 170 and low.rects[i].y >= 170 - 4 * 24:
            rows_above += 1
    c.ok(low.dropdown_open >= 0 and rows_above == 4, "near the bottom of the screen the list opens above the box (4 rows above y 170)")

    # ---- tooltip: hover, held touch, focus; placement
    var tt = Ui(Theme.dark())
    tt.screen = Rect(0, 0, 320, 180)
    var shown = -1
    for k in range(40):
        tt.begin_frame(20, 20, False, KEY_NONE)
        _ = tt.button(Rect(10, 10, 80, 24), "Save")
        tt.tooltip(tt.ids[0], "Write the game to slot 1", 500)
        if shown < 0 and tt.tooltip_rect.w > 0:
            shown = k
        tt.end_frame()
    print("  tooltip after", shown, "frames of hover (500 ms at 16.7 ms)")
    c.ok(shown == 30 or shown == 31, "tooltip, mouse: shown after 500 ms of hover, not before")
    c.ok(tt.tooltip_rect.y >= 34 and tt.tooltip_rect.x == 10, "placed under the widget")
    var corner = Ui(Theme.dark())
    corner.screen = Rect(0, 0, 320, 180)
    for _ in range(35):
        corner.begin_frame(300, 170, False, KEY_NONE)
        _ = corner.button(Rect(280, 160, 40, 20), "?")
        corner.tooltip(corner.ids[0], "A long explanation of this setting", 500)
        corner.end_frame()
    var b = corner.tooltip_rect
    c.ok(b.w > 0 and b.y + b.h <= 160 and b.x + b.w <= 320 and b.x >= 0, "near the corner: above the widget and inside the screen")
    var touch = Ui(Theme.dark())
    var tshown = False
    for k in range(35):
        touch.begin_frame(30, 20, k > 0, KEY_NONE)  # the finger lands at frame 1 and stays
        _ = touch.button(Rect(10, 10, 80, 24), "Save")
        touch.tooltip(touch.ids[0], "Write the game", 500)
        tshown = tshown or touch.tooltip_rect.w > 0
        touch.end_frame()
    c.ok(tshown, "tooltip, touch: a held press shows it")
    var kf = Ui(Theme.dark())
    var kshown = False
    for k in range(35):
        kf.begin_frame(-1, -1, False, KEY_DOWN if k == 1 else KEY_NONE)
        _ = kf.button(Rect(10, 10, 80, 24), "Save")
        kf.tooltip(kf.ids[0], "Write the game", 500)
        kshown = kshown or kf.tooltip_rect.w > 0
        kf.end_frame()
    c.ok(kshown, "tooltip, keys: focus held for 500 ms shows it")

    # ---- drag and drop: mouse, touch, keys (gamepad)
    var dd = Ui(Theme.dark())
    var inv = Inventory()
    inv_frame(dd, inv, 25, 25, False)
    inv_frame(dd, inv, 25, 25, True)
    inv_frame(dd, inv, 30, 25, True)  # 5 px: still under drag_slop
    c.ok(dd.drag_mode == DRAG_NONE, "a 5 px move is not a drag yet")
    inv_frame(dd, inv, 60, 25, True)
    c.ok(dd.drag_mode == DRAG_POINTER and dd.drag_payload == 7, "mouse: past 6 px it carries item 7")
    inv_frame(dd, inv, 145, 25, True)
    inv_frame(dd, inv, 145, 25, False)
    c.ok(inv.slots[2] == 7 and inv.slots[0] == -1 and dd.drag_mode == DRAG_NONE, "dropped on slot 3")
    # touch, let go over nothing
    inv_frame(dd, inv, 145, 25, True)
    inv_frame(dd, inv, 145, 120, True)
    inv_frame(dd, inv, 145, 120, False)
    inv_frame(dd, inv, 145, 120, False)
    c.ok(inv.slots[2] == 7 and dd.drag_mode == DRAG_NONE and dd.drag_cancels == 1, "touch: let go over no slot, the item stays and the cancel is counted")
    # keys / gamepad: focus slot 3, Enter, Left x 2, Enter
    var g = Ui(Theme.dark())
    var inv2 = Inventory()
    inv2.slots = [-1, -1, 7]
    inv_frame(g, inv2, -1, -1, False)
    g.focus = g.ids[2]
    inv_frame(g, inv2, -1, -1, False, KEY_ENTER)
    c.ok(g.drag_mode == DRAG_KEYS and g.drag_payload == 7, "keys: Enter on slot 3 picks item 7 up")
    inv_frame(g, inv2, -1, -1, False, KEY_LEFT)
    inv_frame(g, inv2, -1, -1, False, KEY_LEFT)
    inv_frame(g, inv2, -1, -1, False, KEY_ENTER)
    c.ok(inv2.slots[0] == 7 and inv2.slots[2] == -1 and g.drag_mode == DRAG_NONE, "Left, Left, Enter drops it on slot 1: a gamepad can drag and drop")

    # ---- toasts
    var q = ToastQueue(2, 4)
    q.push("a", 0, 1000)
    q.push("b", 0, 1000)
    q.push("urgent", 2, 500)
    var v = q.visible()
    c.ok(len(v) == 2 and v[0].text == "urgent" and v[1].text == "a", "at most 2 visible, higher priority first, then oldest")
    q.push("c", 0, 1000)
    q.push("d", 0, 1000)
    c.ok(q.count() == 4 and q.dropped == 1 and q.visible()[1].text == "b", "a full queue drops its oldest low-priority notice (a) and counts it")
    for _ in range(31):
        q.step(1000.0 / 60.0)
    c.ok(q.visible()[0].text == "b" and q.count() == 3, "after 500 ms the urgent notice is gone; b moves up")
    for _ in range(40):
        q.step(1000.0 / 60.0)
    c.ok(q.visible()[0].text == "c", "b has had its 1000 ms on screen; c waited and gets its whole time")
    var tdl = DrawList()
    q.draw(tdl, Rect(10, 10, 200, 0), Theme.dark())
    c.ok(tdl.count() == 2 * 3, "draw: a fill, a border and a text per visible notice")

    # ---- charts
    var vals: List[Float32] = [1, 3, -1, 4]
    var pts = chart_points(Rect(0, 0, 100, 50), vals)
    c.ok(pts[0][0] == 12.5 and pts[3][1] == 0 and pts[2][1] == 50, "points: column centres; the maximum at the top, the minimum at the bottom")
    var cdl = DrawList()
    bar_chart(cdl, Rect(0, 0, 100, 50), vals, Color.rgb(1, 1, 1))
    c.ok(cdl.count() == 4, "a bar per value")
    var neg = cdl.cmds[2].rect
    c.ok(neg.y == 40 and neg.h == 10, "the negative bar hangs from the zero line (y 40) down 10 px")
    var sdl = DrawList()
    step_chart(sdl, Rect(0, 0, 100, 50), vals, Color.rgb(1, 1, 1))
    c.ok(sdl.count() == 4 + 3, "step chart: a run per value and a riser per change")

    # ---- a screen without the new widgets: popup empty, list unchanged
    var plain = Ui(Theme.dark())
    plain.begin_frame(10, 10, False, KEY_NONE)
    _ = plain.button(Rect(0, 0, 100, 30), "A")
    var h0 = plain.list.hash()
    plain.end_frame()
    c.ok(plain.list.hash() == h0, "end_frame with nothing in popup leaves the list as it was")

    print("ui_more_widgets:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_more_widgets failed")
