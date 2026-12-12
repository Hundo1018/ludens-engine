"""The ui/ draw list and immediate-mode widgets (ludens-engine #17). Standard library only.

Every case feeds the toolkit a scripted sequence of frames (pointer position, button, key) and checks what it
reports: clicks, values, focus, and the draw list's hash.

Build and run: `pixi run -e wasm test-ui`."""
from ui.draw import CMD_FILL, CMD_STROKE, CMD_TEXT, Color, DrawList
from ui.geom import Rect
from ui.immediate import KEY_BACKSPACE, KEY_DELETE, KEY_END, KEY_HOME, KEY_ENTER, KEY_DOWN, KEY_LEFT, KEY_NONE, KEY_RIGHT, KEY_SPACE, KEY_UP, MIN_TOUCH_DP, Theme, Ui
from ui.sdf_font import FontMetrics, Glyph
from ui.testing import check_min_target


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

    def near(mut self, got: Float32, want: Float32, label: String):
        var d = got - want
        if d < 0:
            d = -d
        self.ok(d <= 1e-5, label + " (got " + String(got) + " want " + String(want) + ")")

    def eq(mut self, got: Int, want: Int, label: String):
        self.ok(got == want, label + " (got " + String(got) + " want " + String(want) + ")")


struct World:
    """What the scene under test keeps between frames."""
    var music: Bool
    var volume: Float32

    def __init__(out self):
        self.music = False
        self.volume = 0.5


def frame(mut ui: Ui, mut w: World, mx: Float32, my: Float32, down: Bool, key: Int = KEY_NONE) -> Int:
    """One frame of a small screen: A and B buttons, a disabled C, a checkbox, a slider. Returns a bit per clicked button."""
    ui.begin_frame(mx, my, down, key)
    var out = 0
    if ui.button(Rect(0, 0, 100, 30), "A"):
        out |= 1
    if ui.button(Rect(120, 0, 100, 30), "B"):
        out |= 2
    if ui.button(Rect(240, 0, 100, 30), "C", False):
        out |= 4
    w.music = ui.checkbox(Rect(0, 50, 160, 24), "Music", w.music)
    w.volume = ui.slider(Rect(0, 90, 200, 20), w.volume, 0, 1)
    return out


def click_at(mut ui: Ui, mut w: World, x: Float32, y: Float32) -> Int:
    """Move there, press, release: the OR of everything clicked."""
    var got = frame(ui, w, x, y, False)
    got |= frame(ui, w, x, y, True)
    got |= frame(ui, w, x, y, False)
    return got


def main() raises:
    var c = Check()

    # 1. Pointer: a click is press and release on the same widget; only the release frame reports it.
    var ui = Ui(Theme.dark())
    var w = World()
    c.eq(frame(ui, w, 10, 10, False), 0, "hover: no click")
    c.eq(ui.hot, 0, "hover: widget 0 is hot")
    c.eq(frame(ui, w, 10, 10, True), 0, "press: not a click yet")
    c.eq(ui.active, 0, "press: widget 0 is active")
    c.eq(frame(ui, w, 10, 10, False), 1, "release on the same widget: clicked")
    c.eq(ui.active, -1, "release: nothing is active")
    c.eq(frame(ui, w, 10, 10, False), 0, "the click is reported once")

    # 2. Pressing inside and releasing outside, or pressing outside and dragging in, is not a click.
    var u2 = Ui(Theme.dark())
    var w2 = World()
    _ = frame(u2, w2, 10, 10, False)
    _ = frame(u2, w2, 10, 10, True)
    c.eq(frame(u2, w2, 500, 500, False), 0, "press inside, release outside: no click")
    c.eq(u2.active, -1, "...and the widget is no longer active")
    var u3 = Ui(Theme.dark())
    var w3 = World()
    _ = frame(u3, w3, 500, 500, False)
    _ = frame(u3, w3, 500, 500, True)
    _ = frame(u3, w3, 10, 10, True)
    c.eq(frame(u3, w3, 10, 10, False), 0, "press outside, drag in, release: no click")

    # 3. A disabled button takes no input and draws dimmed.
    var u4 = Ui(Theme.dark())
    var w4 = World()
    c.eq(click_at(u4, w4, 250, 10), 0, "disabled button: no click")
    c.eq(u4.focus, -1, "...and it does not take focus")
    _ = frame(u4, w4, 600, 600, False)
    var third = u4.list.cmds[6].copy()  # fill of the third button: A, B take three commands each
    c.ok(third.kind == CMD_FILL and third.color.r == u4.theme.fill_disabled.r and third.color.g == u4.theme.fill_disabled.g, "disabled button: filled with the disabled colour")

    # 4. Keyboard: Enter and Space activate the focused widget; arrows move focus; disabled widgets are skipped.
    var u5 = Ui(Theme.dark())
    var w5 = World()
    c.eq(click_at(u5, w5, 10, 10), 1, "click A")
    c.eq(u5.focus, 0, "A has focus")
    _ = frame(u5, w5, 600, 600, False)
    c.eq(frame(u5, w5, 600, 600, False, KEY_ENTER), 1, "Enter activates the focused button")
    c.eq(frame(u5, w5, 600, 600, False, KEY_SPACE), 1, "Space activates it too")
    c.eq(frame(u5, w5, 600, 600, False, KEY_LEFT), 0, "another key does nothing to a button")
    _ = frame(u5, w5, 600, 600, False, KEY_RIGHT)
    c.eq(u5.focus, 1, "Right moves focus from A to B")
    c.eq(frame(u5, w5, 600, 600, False, KEY_ENTER), 2, "Enter now activates B")
    _ = frame(u5, w5, 600, 600, False, KEY_RIGHT)
    c.eq(u5.focus, 1, "Right from B stays on B: C is disabled and nothing else lies to the right")
    _ = frame(u5, w5, 600, 600, False, KEY_DOWN)
    c.eq(u5.focus, 3, "Down from B goes to the checkbox (widget 3)")
    _ = frame(u5, w5, 600, 600, False, KEY_UP)
    c.eq(u5.focus, 0, "Up from the checkbox goes back to A (the nearest above it)")
    u5.wrap = True
    _ = frame(u5, w5, 600, 600, False, KEY_RIGHT)
    _ = frame(u5, w5, 600, 600, False, KEY_RIGHT)
    c.eq(u5.focus, 0, "with wrap, Right from B continues from the left end of the row")

    # 5. Checkbox and slider.
    var u6 = Ui(Theme.dark())
    var w6 = World()
    c.ok(not w6.music, "music starts off")
    _ = click_at(u6, w6, 10, 60)
    c.ok(w6.music, "a click turns the checkbox on")
    _ = click_at(u6, w6, 10, 60)
    c.ok(not w6.music, "...and off again")

    var u7 = Ui(Theme.dark())
    var w7 = World()
    _ = frame(u7, w7, 50, 95, False)
    _ = frame(u7, w7, 50, 95, True)
    c.near(w7.volume, 0.25, "press at a quarter of the slider sets 0.25")
    _ = frame(u7, w7, 150, 95, True)
    c.near(w7.volume, 0.75, "dragging to three quarters sets 0.75")
    _ = frame(u7, w7, 500, 95, True)
    c.near(w7.volume, 1.0, "dragging past the end clamps to the top")
    _ = frame(u7, w7, -50, 95, True)
    c.near(w7.volume, 0.0, "dragging past the start clamps to the bottom")
    _ = frame(u7, w7, 100, 95, True)
    _ = frame(u7, w7, 100, 95, False)
    c.near(w7.volume, 0.5, "release keeps the value")
    var focused = u7.focus
    _ = frame(u7, w7, 600, 600, False, KEY_RIGHT)
    c.near(w7.volume, 0.55, "Right on a focused slider is a step of a twentieth")
    c.eq(u7.focus, focused, "...and does not move focus")
    _ = frame(u7, w7, 600, 600, False, KEY_LEFT)
    _ = frame(u7, w7, 600, 600, False, KEY_LEFT)
    c.near(w7.volume, 0.45, "Left steps back")
    _ = frame(u7, w7, 600, 600, False, KEY_UP)
    c.ok(u7.focus != focused, "Up still moves focus away from a slider")

    # 6. The draw list: what a frame contains, and that its hash tracks every difference.
    var u8 = Ui(Theme.dark())
    var w8 = World()
    _ = frame(u8, w8, 600, 600, False)
    c.eq(u8.list.count(), 16, "an idle frame: 3 buttons x 3 + checkbox 4 + slider 3 commands")
    var fills = 0
    var strokes = 0
    var texts = 0
    for i in range(u8.list.count()):
        if u8.list.cmds[i].kind == CMD_FILL:
            fills += 1
        elif u8.list.cmds[i].kind == CMD_STROKE:
            strokes += 1
        elif u8.list.cmds[i].kind == CMD_TEXT:
            texts += 1
    c.eq(fills + strokes + texts, 16, "every command is a fill, a stroke or a text")
    c.eq(texts, 4, "four text runs: A, B, C and Music")
    var h_idle = u8.list.hash()
    var u9 = Ui(Theme.dark())
    var w9 = World()
    _ = frame(u9, w9, 600, 600, False)
    c.ok(u9.list.hash() == h_idle, "the same frame gives the same hash")
    var u10 = Ui(Theme.dark())
    var w10 = World()
    _ = frame(u10, w10, 10, 10, False)
    c.ok(u10.list.hash() != h_idle, "hovering a button changes the hash")
    var u11 = Ui(Theme.dark())
    var w11 = World()
    w11.music = True
    _ = frame(u11, w11, 600, 600, False)
    c.ok(u11.list.hash() != h_idle and u11.list.count() == 17, "a checked box adds a command and changes the hash")

    # 7. Text field: click focuses, typed code points insert at the caret, edit keys, UTF-8, Left / Right stay in the field.
    var tf = Ui(Theme.dark())
    var text = String("ab")
    var field = Rect(0, 0, 200, 24)
    var none = List[Int]()

    def tf_frame(mut ui: Ui, mut text: String, x: Float32, y: Float32, down: Bool, key: Int, typed: List[Int]):
        ui.begin_frame_typed(x, y, down, key, typed)
        text = ui.text_field(Rect(0, 0, 200, 24), text)

    tf_frame(tf, text, 10, 10, False, KEY_NONE, none)
    tf_frame(tf, text, 10, 10, True, KEY_NONE, none)
    tf_frame(tf, text, 10, 10, False, KEY_NONE, none)
    c.eq(tf.focus, 0, "a click focuses the text field")
    c.eq(tf.caret, 2, "...and puts the caret at the end")
    var typed = List[Int]()
    typed.append(0x63)
    tf_frame(tf, text, 600, 600, False, KEY_NONE, typed)
    c.ok(text == "abc" and tf.caret == 3, "typing c appends")
    tf_frame(tf, text, 600, 600, False, KEY_LEFT, none)
    tf_frame(tf, text, 600, 600, False, KEY_LEFT, none)
    c.eq(tf.caret, 1, "Left twice moves the caret and keeps focus in the field")
    c.eq(tf.focus, 0, "...focus did not move")
    var z = List[Int]()
    z.append(0x7A)
    tf_frame(tf, text, 600, 600, False, KEY_NONE, z)
    c.ok(text == "azbc" and tf.caret == 2, "typing z inserts at the caret")
    tf_frame(tf, text, 600, 600, False, KEY_BACKSPACE, none)
    c.ok(text == "abc" and tf.caret == 1, "Backspace removes the character before the caret")
    tf_frame(tf, text, 600, 600, False, KEY_DELETE, none)
    c.ok(text == "ac" and tf.caret == 1, "Delete removes the character at the caret")
    tf_frame(tf, text, 600, 600, False, KEY_HOME, none)
    tf_frame(tf, text, 600, 600, False, KEY_BACKSPACE, none)
    c.ok(text == "ac" and tf.caret == 0, "Backspace at the start does nothing")
    tf_frame(tf, text, 600, 600, False, KEY_END, none)
    c.eq(tf.caret, 2, "End moves the caret to the end")
    var cjk = List[Int]()
    cjk.append(0x4E2D)  # U+4E2D, 3 bytes in UTF-8
    cjk.append(0x6587)
    tf_frame(tf, text, 600, 600, False, KEY_NONE, cjk)
    c.ok(text == "ac中文" and tf.caret == 4, "CJK code points insert as whole characters")
    tf_frame(tf, text, 600, 600, False, KEY_BACKSPACE, none)
    c.ok(text == "ac中" and tf.caret == 3, "Backspace removes a whole 3-byte character")
    var ctl = List[Int]()
    ctl.append(0x07)
    ctl.append(0x7F)
    tf_frame(tf, text, 600, 600, False, KEY_NONE, ctl)
    c.ok(text == "ac中", "control characters are not inserted")
    var other = Ui(Theme.dark())
    var untouched = String("hi")
    tf_frame(other, untouched, 600, 600, False, KEY_NONE, z)
    c.ok(untouched == "hi", "an unfocused field ignores typed text")

    # 8. List box: click selects, Up / Down move the selection (and keep focus in the list), the view follows it.
    var lb = Ui(Theme.dark())
    var items = List[String]()
    for i in range(10):
        items.append("row " + String(i))
    var sel = -1
    var top = 0

    def lb_frame(mut ui: Ui, items: List[String], mut sel: Int, mut top: Int, x: Float32, y: Float32, down: Bool, key: Int):
        ui.begin_frame(x, y, down, key)
        sel = ui.list_box(Rect(0, 0, 100, 72), items, sel, top)  # 72 px / 24 px rows = 3 visible

    lb_frame(lb, items, sel, top, 10, 30, False, KEY_NONE)
    lb_frame(lb, items, sel, top, 10, 30, True, KEY_NONE)
    lb_frame(lb, items, sel, top, 10, 30, False, KEY_NONE)
    c.eq(sel, 1, "a click on the second row selects it")
    c.eq(lb.focus, 0, "...and focuses the list")
    lb_frame(lb, items, sel, top, 600, 600, False, KEY_DOWN)
    lb_frame(lb, items, sel, top, 600, 600, False, KEY_DOWN)
    c.eq(sel, 3, "Down twice selects row 3")
    c.eq(top, 1, "the view scrolled by one row to keep row 3 visible")
    c.eq(lb.focus, 0, "Down moved the selection, not the focus")
    lb_frame(lb, items, sel, top, 600, 600, False, KEY_END)
    c.ok(sel == 9 and top == 7, "End selects the last row and shows it")
    lb_frame(lb, items, sel, top, 600, 600, False, KEY_DOWN)
    c.eq(sel, 9, "Down at the last row stays")
    lb_frame(lb, items, sel, top, 600, 600, False, KEY_HOME)
    c.ok(sel == 0 and top == 0, "Home returns to the first row")
    lb_frame(lb, items, sel, top, 10, 60, False, KEY_NONE)
    lb_frame(lb, items, sel, top, 10, 60, True, KEY_NONE)
    c.eq(sel, 2, "with the view at the top, a click at y = 60 selects row 2")
    var empty = List[String]()
    var es = -1
    var et = 0
    lb_frame(lb, empty, es, et, 10, 10, True, KEY_NONE)
    c.ok(es == -1 and et == 0, "an empty list selects nothing")

    # 9. The wheel scrolls a list without changing its selection and clamps at both ends.
    var wl = Ui(Theme.dark())
    var wsel = 1
    var wtop = 0
    var no_keys = List[Int]()
    wl.begin_frame_input(10, 30, False, KEY_NONE, no_keys, 2)
    wsel = wl.list_box(Rect(0, 0, 100, 72), items, wsel, wtop)
    c.ok(wtop == 2 and wsel == 1, "two notches down scroll the view by two rows, the selection stays")
    wl.begin_frame_input(10, 30, False, KEY_NONE, no_keys, 50)
    wsel = wl.list_box(Rect(0, 0, 100, 72), items, wsel, wtop)
    c.eq(wtop, 7, "a long scroll clamps at the last full page (10 rows, 3 visible)")
    wl.begin_frame_input(10, 30, False, KEY_NONE, no_keys, -50)
    wsel = wl.list_box(Rect(0, 0, 100, 72), items, wsel, wtop)
    c.eq(wtop, 0, "...and at the top")
    wl.begin_frame_input(600, 600, False, KEY_NONE, no_keys, 3)
    wsel = wl.list_box(Rect(0, 0, 100, 72), items, wsel, wtop)
    c.eq(wtop, 0, "the wheel over another place does nothing to this list")

    # 10. The caret with a font's advances, and an IME composition shown at the caret until it is committed.
    var glyphs = List[Glyph]()
    glyphs.append(Glyph(0, 0, 0, 0, 0, 0, 0, 50))  # the box
    glyphs.append(Glyph(0x61, 0, 0, 0, 0, 0, 0, 30))  # a: 30 at em 100
    glyphs.append(Glyph(0x69, 0, 0, 0, 0, 0, 0, 10))  # i: 10
    glyphs.append(Glyph(0x4E2D, 0, 0, 0, 0, 0, 0, 100))  # 中: a full em
    glyphs.append(Glyph(0x6587, 0, 0, 0, 0, 0, 0, 100))  # 文
    var fm = FontMetrics(glyphs^, 100, 8, 80, 20, 0)
    var mt = Ui(Theme.dark())  # font size 14: a = 4.2 px, i = 1.4 px, 中 = 14 px
    mt.set_metrics(fm)
    var mtext = String("aii")
    tf_frame(mt, mtext, 10, 10, False, KEY_NONE, none)
    tf_frame(mt, mtext, 10, 10, True, KEY_NONE, none)
    tf_frame(mt, mtext, 10, 10, False, KEY_NONE, none)
    c.near(mt.text_input_rect().x, 4 + 4.2 + 1.4 + 1.4, "caret after `aii` with real advances: 4 + 4.2 + 1.4 + 1.4 px")
    c.ok(mt.wants_text(), "a focused text field asks the host for text input")
    var plain = Ui(Theme.dark())
    var ptext = String("aii")
    tf_frame(plain, ptext, 10, 10, False, KEY_NONE, none)
    tf_frame(plain, ptext, 10, 10, True, KEY_NONE, none)
    tf_frame(plain, ptext, 10, 10, False, KEY_NONE, none)
    c.near(plain.text_input_rect().x, 4 + 3 * 14 * 0.6, "without metrics the caret stays at 0.6 em per character")
    tf_frame(mt, mtext, 600, 600, False, KEY_HOME, none)
    tf_frame(mt, mtext, 600, 600, False, KEY_RIGHT, none)  # caret after `a`
    mt.compose("中文", 1)
    tf_frame(mt, mtext, 600, 600, False, KEY_BACKSPACE, none)
    c.ok(mtext == "aii", "while composing, the value is unchanged and Backspace belongs to the IME")
    var shown = String()
    var underline = False
    for i in range(mt.list.count()):
        if mt.list.cmds[i].kind == CMD_TEXT:
            shown = mt.list.cmds[i].text
        if mt.list.cmds[i].kind == CMD_FILL and mt.list.cmds[i].rect.h == 1:
            underline = abs(mt.list.cmds[i].rect.w - 28) < 1e-4 and abs(mt.list.cmds[i].rect.x - 8.2) < 1e-4
    c.ok(shown == "a中文ii", "the composition is drawn at the caret: a + 中文 + ii (got " + shown + ")")
    c.ok(underline, "...underlined over its 28 px (two 14 px glyphs), from x = 8.2")
    c.near(mt.text_input_rect().x, 4 + 4.2 + 14, "the caret is inside the composition, after its first character")
    var commit = List[Int]()
    commit.append(0x4E2D)
    commit.append(0x6587)
    tf_frame(mt, mtext, 600, 600, False, KEY_NONE, commit)
    c.ok(mtext == "a中文ii" and mt.caret == 3 and mt.preedit == "", "the commit inserts 中文 at the caret and ends the composition")
    c.near(mt.text_input_rect().x, 4 + 4.2 + 28, "...the caret follows the committed text")
    mt.compose("x", 1)
    mt.compose("", 0)
    tf_frame(mt, mtext, 600, 600, False, KEY_NONE, none)
    c.ok(mtext == "a中文ii", "a cancelled composition leaves the value as it was")
    var away = Ui(Theme.dark())
    away.begin_frame(0, 0, False, KEY_NONE)
    _ = away.button(Rect(0, 0, 60, 60), "x")
    c.ok(not away.wants_text(), "no text field focused: the host closes text input")

    # 10b. The on-screen keyboard (#17): a 600 px tall window, a field at y 500 (24 tall), a 300 px keyboard.
    var kb = Ui(Theme.dark())
    var ktext = String("ab")

    def kb_frame(mut ui: Ui, mut text: String, x: Float32, y: Float32, down: Bool):
        ui.begin_frame(x, y, down, KEY_NONE)
        _ = ui.button(Rect(0, 0, 100, 30), "top")
        text = ui.text_field(Rect(0, 500, 200, 24), text)

    kb.set_keyboard(600, 300)
    kb_frame(kb, ktext, 10, 510, False)
    c.near(kb.keyboard_shift(), 0, "no field focused: nothing moves, even with the keyboard up")
    kb_frame(kb, ktext, 10, 510, True)
    kb_frame(kb, ktext, 10, 510, False)
    c.ok(kb.wants_text(), "a click focuses the field")
    kb_frame(kb, ktext, 10, 290, False)
    c.near(kb.keyboard_shift(), 232, "the frame moves up 500 + 24 + 8 - (600 - 300) = 232 px")
    var field_y = Float32(-1)
    var button_y = Float32(-1)
    for i in range(kb.list.count()):
        if kb.list.cmds[i].kind == CMD_FILL and kb.list.cmds[i].rect.w == 200:
            field_y = kb.list.cmds[i].rect.y
        if kb.list.cmds[i].kind == CMD_FILL and kb.list.cmds[i].rect.w == 100:
            button_y = kb.list.cmds[i].rect.y
    c.near(field_y, 268, "the field is drawn at 500 - 232 = 268: its bottom 292 is 8 px above the keyboard's top 300")
    c.near(button_y, -232, "the rest of the frame moves with it")
    c.near(kb.text_input_rect().y, 268, "the caret reported to the IME is where the field is on the screen")
    kb_frame(kb, ktext, 10, 280, True)  # a press on the field where it is drawn now
    kb_frame(kb, ktext, 10, 280, False)
    c.ok(kb.wants_text() and kb.focus == 1, "the pointer is moved with the frame: a press at y 280 lands on the field")
    c.near(kb.keyboard_shift(), 232, "a steady field keeps the same shift (no oscillation)")
    kb.set_keyboard(600, 60)
    kb_frame(kb, ktext, 10, 280, False)
    c.near(kb.keyboard_shift(), 0, "a 60 px keyboard leaves the field (bottom 524 + 8) visible: no shift")
    kb.set_keyboard(600, 590)
    kb_frame(kb, ktext, 10, 280, False)
    c.near(kb.keyboard_shift(), 500, "a keyboard taller than the room above: the field's top stops at the window's top")
    kb.set_keyboard(600, 300)
    kb.focus = -1  # the game drops focus (a screen does on a press outside, app/os_input_probe.mojo)
    kb_frame(kb, ktext, 400, 590, False)
    kb_frame(kb, ktext, 400, 590, False)
    c.ok(not kb.wants_text(), "focus leaves the field")
    c.near(kb.keyboard_shift(), 0, "...and the frame moves back down")
    var dl = DrawList()
    dl.fill(Rect(0, -0.0, 1, 1), Color(1, 1, 1, 1))
    c.ok(dl.cmds[0].rect.y.to_bits() == Float32(-0.0).to_bits(), "a list without a shift keeps its rectangles bit for bit")

    # 11. Theme file: read, written back, swapped at the next frame; a bad file names its line and changes nothing.
    var light = Theme.from_text("# a light theme\nfill = #f0f0f0\ntext = #101010\naccent = #3070ffcc\nfont_size = 18\n", Theme.dark())
    c.near(light.fill.r, Float32(0xF0) / 255, "fill read from #f0f0f0")
    c.near(light.accent.a, Float32(0xCC) / 255, "an alpha byte is read")
    c.near(light.font_size, 18, "font_size read")
    c.near(light.border.r, Theme.dark().border.r, "a row the file does not name keeps the base value")
    var back = Theme.from_text(light.to_text(), Theme.dark())
    c.ok(back.to_text() == light.to_text(), "to_text then from_text gives the same theme")
    var bad_line = 0
    try:
        _ = Theme.from_text("fill = #ffffff\nfil = #000000\n", Theme.dark())
    except e:
        bad_line = 2 if String(e).startswith("theme line 2") else -1
    c.eq(bad_line, 2, "an unknown name is reported with its line")
    var bad_hex = False
    try:
        _ = Theme.from_text("fill = #ff00\n", Theme.dark())
    except e:
        bad_hex = String(e).startswith("theme line 1")
    c.ok(bad_hex, "a malformed color is reported with its line")
    var th = Ui(Theme.dark())
    var tw = World()
    _ = frame(th, tw, 600, 600, False)
    var h_dark = th.list.hash()
    th.set_theme(light)
    c.ok(th.theme.font_size == 14, "set_theme waits for the next frame")
    _ = frame(th, tw, 600, 600, False)
    var h_light = th.list.hash()
    c.ok(h_light != h_dark and th.theme.font_size == 18, "the next frame is drawn with the new theme")
    th.set_theme(Theme.dark())
    _ = frame(th, tw, 600, 600, False)
    c.ok(th.list.hash() == h_dark, "swapping back draws the same commands as before")

    # 12. Touch targets: Android's 48 x 48 dp minimum.
    c.near(MIN_TOUCH_DP, 48, "MIN_TOUCH_DP is 48")
    var tt = Ui(Theme.dark())
    var tw2 = World()
    _ = frame(tt, tw2, 600, 600, False)  # the small screen above: 100 x 30 buttons, a 160 x 24 box, a 200 x 20 slider
    var small = tt.small_targets(1)
    c.eq(len(small), 4, "four interactive widgets of the small screen are under 48 dp (the disabled C is not counted)")
    var big = Ui(Theme.dark())
    big.begin_frame(600, 600, False, KEY_NONE)
    _ = big.button(Rect(0, 0, 120, 48), "Play")
    _ = big.checkbox(Rect(0, 60, 200, 48), "Music", True)
    _ = big.slider(Rect(0, 120, 240, 48), 0.5, 0, 1)
    c.eq(len(big.small_targets(1)), 0, "a 48 px tall menu passes at 1 px per dp")
    c.eq(len(big.small_targets(2)), 3, "...and fails at 2 px per dp (canvas pixels on a 2x screen)")

    # pointer cancel (#203): press A, then the platform cancels; the release is no click
    var cu = Ui(Theme.dark())
    var cw = World()
    _ = frame(cu, cw, 10, 10, False)
    _ = frame(cu, cw, 10, 10, True)
    cu.begin_frame(10, 10, False, KEY_NONE)
    cu.cancel_pointer()
    var cancelled_click = cu.button(Rect(0, 0, 100, 30), "A")
    c.ok(not cancelled_click and cu.active == -1, "press then cancel: no click, nothing active")
    _ = frame(cu, cw, 10, 10, True)
    c.eq(frame(cu, cw, 10, 10, False), 1, "the next press and release clicks as before")

    # hit_pad: a 20 x 20 button answers 8 px outside what it draws
    var hp = Ui(Theme.dark())
    var near_clicks = 0
    for k in range(3):
        hp.begin_frame(27, 5, k == 1, KEY_NONE)
        hp.hit_pad = 8
        if hp.button(Rect(0, 0, 20, 20), "x"):
            near_clicks += 1
        hp.hit_pad = 0
    c.eq(near_clicks, 1, "hit_pad 8: a click 7 px right of a 20 px button counts")
    var hp0 = Ui(Theme.dark())
    near_clicks = 0
    for k in range(3):
        hp0.begin_frame(27, 5, k == 1, KEY_NONE)
        if hp0.button(Rect(0, 0, 20, 20), "x"):
            near_clicks += 1
    c.eq(near_clicks, 0, "without hit_pad it does not")

    # check_min_target: the 20 px button fails 44 px until hit_pad makes it 44
    var mtg = Ui(Theme.dark())
    mtg.begin_frame(0, 0, False, KEY_NONE)
    _ = mtg.button(Rect(0, 0, 20, 20), "small_hit")
    _ = mtg.button(Rect(0, 40, 120, 48), "big")
    var small_hit = check_min_target(mtg, 44)
    c.ok(len(small_hit) == 1 and small_hit[0] == 0, "check_min_target(44): the 20 px button, not the 48 px one")
    mtg.begin_frame(0, 0, False, KEY_NONE)
    mtg.hit_pad = 12
    _ = mtg.button(Rect(0, 0, 20, 20), "small_hit")
    c.ok(len(check_min_target(mtg, 44)) == 0, "with hit_pad 12 it is 44 px")

    # hover time and pointer speed
    var hv = Ui(Theme.dark())
    hv.dt_ms = 10
    for k in range(6):
        hv.begin_frame(10 + Float32(k), 10, False, KEY_NONE)
        _ = hv.button(Rect(0, 0, 100, 30), "A")
    c.ok(hv.hover_ms(0) == 40, "hover_ms after 6 frames of 10 ms on A: 40 ms up to this frame's start (" + String(hv.hover_ms(0)) + ")")
    c.ok(hv.pointer_speed() == 100, "1 px per 10 ms frame is 100 px/s (" + String(hv.pointer_speed()) + ")")
    hv.begin_frame(500, 10, False, KEY_NONE)
    _ = hv.button(Rect(0, 0, 100, 30), "A")
    hv.begin_frame(500, 10, False, KEY_NONE)
    c.ok(hv.hover_ms(0) == 0, "off the widget: 0")

    print("ui_widgets:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_widgets: " + String(c.failed) + " checks failed")
