"""Keyed widget ids and the screen stack (ludens-engine #202). Standard library only.

Scripted frames: a list of rows keyed by item id keeps focus on the same item after it is sorted again and after a row is
inserted above it (call-order ids lose it); a modal dialog keeps arrow-key focus and the pointer inside it and gives focus
back to the button that opened it; a second page pushed and popped leaves the first page's focus and scroll as they were.

Build and run: `pixi run -e wasm test-ui`."""
from ui.geom import Rect
from ui.immediate import EditKey, Theme, Ui
from ui.screen import ScreenStack

comptime MAIN = 0
comptime DIALOG = 1
comptime PAGE2 = 2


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


def rows(mut ui: Ui, items: List[Int], keyed: Bool, key: Optional[EditKey] = None, mx: Float32 = -1, my: Float32 = -1, down: Bool = False) -> Int:
    """One frame of a column of buttons, one per item; returns the item clicked (-1 none)."""
    ui.begin_frame(mx, my, down, key)
    var clicked = -1
    for i in range(len(items)):
        if keyed:
            ui.push_id(UInt64(items[i]))
        if ui.button(Rect(0, Float32(i) * 30, 100, 28), "item " + String(items[i])):
            clicked = items[i]
        if keyed:
            ui.pop_id()
    return clicked


def focused_item(ui: Ui, items: List[Int]) -> Int:
    for i in range(len(items)):
        if ui.focus == ui.id_for(UInt64(items[i])):
            return items[i]
    return -1


struct Menu:
    var opened: Int
    var confirmed: Int
    var cancelled: Int

    def __init__(out self):
        self.opened = 0
        self.confirmed = 0
        self.cancelled = 0


def screens_frame(mut ui: Ui, mut st: ScreenStack, mut m: Menu, key: Optional[EditKey] = None, mx: Float32 = -1, my: Float32 = -1, down: Bool = False) raises:
    """Main: three buttons in a row (Play, Options, Quit); Quit opens a modal dialog with Yes / No at the centre; Options
    opens a second page with two buttons."""
    ui.begin_frame(mx, my, down, key)
    st.begin(ui)
    var push_dialog = False
    var push_page = False
    var pop = False
    for i in range(st.count()):
        var id = st.at(i).id
        ui.begin_layer(id)
        if id == MAIN:
            _ = ui.button(Rect(0, 0, 100, 30), "Play")
            if ui.button(Rect(120, 0, 100, 30), "Options"):
                push_page = True
            if ui.button(Rect(240, 0, 100, 30), "Quit"):
                push_dialog = True
        elif id == DIALOG:
            if ui.button(Rect(100, 100, 60, 30), "Yes"):
                m.confirmed += 1
                pop = True
            if ui.button(Rect(180, 100, 60, 30), "No"):
                m.cancelled += 1
                pop = True
        elif id == PAGE2:
            _ = ui.button(Rect(0, 200, 100, 30), "Back")
            _ = ui.button(Rect(0, 240, 100, 30), "Other")
        ui.end_layer()
    if push_dialog:
        m.opened += 1
        st.push(ui, DIALOG, modal=True, initial_focus=ui.layer_id(DIALOG, 1))
    elif push_page:
        st.push(ui, PAGE2)
    elif pop:
        _ = st.pop(ui)


def main() raises:
    var c = Check()

    # ---- without push_id: ids are the call order, as before
    var plain = Ui(Theme.dark())
    _ = rows(plain, [10, 20, 30], False)
    c.ok(plain.ids[0] == 0 and plain.ids[1] == 1 and plain.ids[2] == 2, "no push_id: ids 0, 1, 2 (call order)")

    # ---- keyed rows: focus stays on item 20 after a sort and an insert
    var ui = Ui(Theme.dark())
    var items: List[Int] = [10, 20, 30]
    _ = rows(ui, items, True)
    _ = rows(ui, items, True, EditKey.down)  # focus the first
    _ = rows(ui, items, True, EditKey.down)  # the second: item 20
    c.ok(focused_item(ui, items) == 20, "keyed: arrow keys focus item 20")
    var sorted_items: List[Int] = [30, 20, 10]
    _ = rows(ui, sorted_items, True)
    c.ok(focused_item(ui, sorted_items) == 20, "after sorting the list again, focus is still on item 20")
    var inserted: List[Int] = [5, 30, 20, 10]
    _ = rows(ui, inserted, True)
    c.ok(focused_item(ui, inserted) == 20, "after a row is inserted above it, still item 20")
    c.ok(rows(ui, inserted, True, EditKey.enter) == 20, "Enter clicks item 20, now the third row")
    # the same with call-order ids: focus stays on the second row, which is now another item
    var order = Ui(Theme.dark())
    _ = rows(order, items, False)
    _ = rows(order, items, False, EditKey.down)
    _ = rows(order, items, False, EditKey.down)
    c.ok(rows(order, inserted, False, EditKey.enter) == 30, "call-order ids: after the insert Enter clicks item 30 (the old position)")
    # the pointer: press on item 20, the list is sorted again before the release, the click still goes to item 20
    var p = Ui(Theme.dark())
    _ = rows(p, items, True, None, 50, 45, False)
    _ = rows(p, items, True, None, 50, 45, True)  # press on row 1 = item 20
    var moved: List[Int] = [20, 10, 30]
    c.ok(rows(p, moved, True, None, 50, 15, False) == 20, "press on item 20, list re-sorted, release on it at its new row: a click on item 20")
    c.ok(ui.id_for(UInt64(20)) >= (1 << 61), "keyed ids never meet call-order ids")

    # ---- screens: modal dialog
    var u = Ui(Theme.dark())
    var st = ScreenStack()
    var m = Menu()
    st.push(u, MAIN)
    screens_frame(u, st, m)
    screens_frame(u, st, m, EditKey.right)  # Play
    screens_frame(u, st, m, EditKey.right)  # Options
    screens_frame(u, st, m, EditKey.right)  # Quit
    var quit_id = u.layer_id(MAIN, 2)
    c.ok(u.focus == quit_id, "focus on Quit")
    screens_frame(u, st, m, EditKey.enter)
    c.ok(m.opened == 1 and st.top_id() == DIALOG and u.modal_layer == DIALOG, "Enter on Quit opens the modal dialog")
    c.ok(u.focus == u.layer_id(DIALOG, 1), "initial focus: No")
    screens_frame(u, st, m)
    var stays = True
    for key in [EditKey.up, EditKey.up, EditKey.right, EditKey.down, EditKey.right]:
        screens_frame(u, st, m, key)
        if u.focus != u.layer_id(DIALOG, 0) and u.focus != u.layer_id(DIALOG, 1):
            stays = False
    c.ok(stays, "arrow keys never take focus out of the dialog (up, up, right, down, right)")
    # a click on Play under the dialog does nothing
    screens_frame(u, st, m, None, 50, 15, False)
    screens_frame(u, st, m, None, 50, 15, True)
    screens_frame(u, st, m, None, 50, 15, False)
    c.ok(u.hot == -1 and st.top_id() == DIALOG, "the pointer on Play under the modal dialog: nothing hot, nothing clicked")
    # click No
    screens_frame(u, st, m, None, 200, 115, False)
    screens_frame(u, st, m, None, 200, 115, True)
    screens_frame(u, st, m, None, 200, 115, False)
    c.ok(m.cancelled == 1 and st.top_id() == MAIN and u.modal_layer == -1, "No closes the dialog")
    c.ok(u.focus == quit_id, "focus is back on Quit, the button that opened it")
    screens_frame(u, st, m, EditKey.left)
    c.ok(u.focus == u.layer_id(MAIN, 1), "and arrow keys move on the main screen again (left: Options)")

    # ---- a second page: focus and scroll of the first are kept
    st.top().set_scroll(0, 120)
    st.top().state = 3
    screens_frame(u, st, m, EditKey.enter)  # Options
    c.ok(st.top_id() == PAGE2 and u.modal_layer == -1, "Options opens page 2 (not modal)")
    screens_frame(u, st, m)
    screens_frame(u, st, m, EditKey.down)
    st.top().set_scroll(0, 40)
    c.ok(st.top().get_scroll(0) == 40, "page 2 keeps its own scroll")
    c.ok(st.pop(u), "back")
    c.ok(u.focus == u.layer_id(MAIN, 1) and st.top().get_scroll(0) == 120 and st.top().state == 3, "page 1: focus on Options, scroll 120 and state 3 as they were")
    c.ok(not st.pop(u), "the bottom screen is not popped")
    var raised = False
    try:
        st.push(u, MAIN)
    except:
        raised = True
    c.ok(raised, "a screen already open cannot be pushed again")

    print("ui_screen:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_screen failed")
