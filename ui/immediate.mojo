"""Immediate-mode widgets (ludens-engine #17): the caller describes the UI again every frame.

    ui.begin_frame(pointer_x, pointer_y, pointer_down, key)
    if ui.button(Rect(10, 10, 120, 32), "Play"):
        start_game()
    music = ui.checkbox(Rect(10, 52, 160, 24), "Music", music)
    volume = ui.slider(Rect(10, 84, 200, 20), volume, 0, 1)
    draw(ui.list)                       # the DrawList of this frame

Widgets are identified by the order they are called in, which is stable from frame to frame. That needs no widget
objects, no stored callbacks and no tree: a good fit for Mojo, which cannot keep functions in structs.

Pointer: a click is a press and a release both on the same widget; pressing elsewhere and dragging onto a widget is
not a click. Keyboard: Enter and Space activate the focused widget, the arrow keys move focus to the nearest widget in
that direction (`ui.focus`, one frame behind: the rectangles come from the previous frame, as in any immediate-mode
toolkit), and a slider takes Left / Right as steps. A disabled widget draws dimmed, takes no pointer or key input and
is skipped by focus movement.

Text fields: with a font's metrics (`set_metrics`), the caret sits after the real glyph advances; without, at 0.6 em per
character. An IME's composition string (`compose(text, cursor)`, from the host's text input events) is drawn at the caret,
underlined, until it is committed (the committed text arrives as typed code points) or cancelled (`compose("", 0)`).
`wants_text()` and `text_input_rect()` tell the host when to open text input and where the caret is, so the IME's
candidate window opens next to it (app/os_text.mojo does this over the os_text_input_* imports).

Themes: `Theme.from_text` reads `name = #rrggbb` / `font_size = 14` rows (the names of `Theme`'s fields), and
`set_theme` swaps the theme at the next `begin_frame`, so a theme file can be edited and reloaded while the game runs.

Touch targets: `MIN_TOUCH_DP` is Android's minimum (48 x 48 dp); `small_targets(px_per_dp)` lists this frame's
interactive widgets that are smaller, for a test of a layout.

Images (#210): `image`, `image_button` and `progress_bar` draw from the host's ImageAtlas (ui/image.mojo) by image id."""
from ui.draw import Color, DrawList
from ui.focus import DIR_DOWN, DIR_LEFT, DIR_RIGHT, DIR_UP, focus_next
from ui.geom import Insets, Rect
from ui.sdf_font import FontMetrics
from ui.text import decode_utf8

comptime KEY_NONE = 0
comptime KEY_ENTER = 1
comptime KEY_SPACE = 2
comptime KEY_LEFT = 3
comptime KEY_RIGHT = 4
comptime KEY_UP = 5
comptime KEY_DOWN = 6
comptime KEY_BACKSPACE = 7
comptime KEY_DELETE = 8
comptime KEY_HOME = 9
comptime KEY_END = 10
comptime MIN_TOUCH_DP = Float32(48)  # Android's minimum touch target, 48 x 48 dp (ui/README.md cites the guideline)
comptime CARET_EM_FALLBACK = Float32(0.6)  # caret step per character when no font metrics are set

comptime _THEME_COLORS = 9


def _hex_digit(b: UInt8) -> Int:
    if b >= 48 and b <= 57:
        return Int(b) - 48
    if b >= 97 and b <= 102:
        return Int(b) - 87
    if b >= 65 and b <= 70:
        return Int(b) - 55
    return -1


def _color_from_hex(t: String) raises -> Color:
    """`#rrggbb` or `#rrggbbaa`."""
    var b = t.as_bytes()
    if not ((len(b) == 7 or len(b) == 9) and b[0] == 35):
        raise Error("expected #rrggbb or #rrggbbaa, got `" + t + "`")
    var ch = List[Float32]()
    var i = 1
    while i < len(b):
        var hi = _hex_digit(b[i])
        var lo = _hex_digit(b[i + 1])
        if hi < 0 or lo < 0:
            raise Error("expected #rrggbb or #rrggbbaa, got `" + t + "`")
        ch.append(Float32(hi * 16 + lo) / 255)
        i += 2
    return Color(ch[0], ch[1], ch[2], ch[3] if len(ch) == 4 else Float32(1))


def _hex2(v: Float32) -> String:
    var n = Int(v * 255 + 0.5)
    n = 0 if n < 0 else (255 if n > 255 else n)
    var d = String("0123456789abcdef")
    return String(d[byte = n // 16 : n // 16 + 1]) + String(d[byte = n % 16 : n % 16 + 1])


def _color_to_hex(c: Color) -> String:
    var out = "#" + _hex2(c.r) + _hex2(c.g) + _hex2(c.b)
    if c.a < 1:
        out += _hex2(c.a)
    return out^


@fieldwise_init
struct Theme(Copyable, Movable):
    var fill: Color
    var fill_hot: Color
    var fill_active: Color
    var fill_disabled: Color
    var text: Color
    var text_disabled: Color
    var border: Color
    var focus_ring: Color
    var accent: Color
    var font_size: Float32

    @staticmethod
    def dark() -> Self:
        return Self(
            Color.rgb(0.20, 0.22, 0.26), Color.rgb(0.27, 0.30, 0.36), Color.rgb(0.14, 0.45, 0.80), Color.rgb(0.16, 0.17, 0.19),
            Color.rgb(0.92, 0.93, 0.95), Color.rgb(0.50, 0.52, 0.55), Color.rgb(0.35, 0.38, 0.44), Color.rgb(1.00, 0.80, 0.20),
            Color.rgb(0.25, 0.60, 0.95), 14,
        )

    @staticmethod
    def names() -> List[String]:
        """The row names of a theme file, in field order."""
        return ["fill", "fill_hot", "fill_active", "fill_disabled", "text", "text_disabled", "border", "focus_ring", "accent", "font_size"]

    def _color(self, i: Int) -> Color:
        if i == 0:
            return self.fill
        if i == 1:
            return self.fill_hot
        if i == 2:
            return self.fill_active
        if i == 3:
            return self.fill_disabled
        if i == 4:
            return self.text
        if i == 5:
            return self.text_disabled
        if i == 6:
            return self.border
        if i == 7:
            return self.focus_ring
        return self.accent

    def _set_color(mut self, i: Int, c: Color):
        if i == 0:
            self.fill = c
        elif i == 1:
            self.fill_hot = c
        elif i == 2:
            self.fill_active = c
        elif i == 3:
            self.fill_disabled = c
        elif i == 4:
            self.text = c
        elif i == 5:
            self.text_disabled = c
        elif i == 6:
            self.border = c
        elif i == 7:
            self.focus_ring = c
        else:
            self.accent = c

    @staticmethod
    def from_text(text: String, base: Theme) raises -> Theme:
        """A theme file over `base`: `name = #rrggbb[aa]` for a color, `font_size = 14` (4 to 200); `#` at the start of a
        line is a comment. Rows it does not name keep `base`'s value. An error names the line (1-based) and nothing is
        applied, so a bad edit leaves the running theme as it was."""
        var out = base.copy()
        var names = Theme.names()
        var lines = text.split("\n")
        for li in range(len(lines)):
            var line = String(lines[li].strip())
            if line.byte_length() == 0 or line.startswith("#"):
                continue
            var eq = line.find("=")
            if eq < 0:
                raise Error("theme line " + String(li + 1) + ": expected `name = value`")
            var key = String(line[byte=:eq].strip())
            var value = String(line[byte = eq + 1 :].strip())
            var idx = -1
            for k in range(len(names)):
                if names[k] == key:
                    idx = k
            if idx < 0:
                raise Error("theme line " + String(li + 1) + ": unknown name `" + key + "`")
            try:
                if idx == _THEME_COLORS:
                    var v = Float32(atof(value))
                    if not (v >= 4 and v <= 200):
                        raise Error("font_size must be 4 to 200, got " + value)
                    out.font_size = v
                else:
                    out._set_color(idx, _color_from_hex(value))
            except e:
                raise Error("theme line " + String(li + 1) + ": " + String(e))
        return out^

    def to_text(self) -> String:
        """Every row, in field order; `from_text` reads it back to the same theme (colors to 8 bits per channel)."""
        var names = Theme.names()
        var out = String()
        for i in range(_THEME_COLORS):
            out += names[i] + " = " + _color_to_hex(self._color(i)) + "\n"
        out += "font_size = " + String(self.font_size) + "\n"
        return out^


struct Ui(Movable):
    var list: DrawList
    var theme: Theme
    var wrap: Bool
    var mx: Float32
    var my: Float32
    var down: Bool
    var was_down: Bool
    var key: Int
    var hot: Int
    var active: Int
    var focus: Int
    var counter: Int
    var rects: List[Rect]  # focusable widgets of this frame
    var ids: List[Int]
    var prev_rects: List[Rect]
    var prev_ids: List[Int]
    var sliders: List[Int]  # ids of this frame's sliders: they keep Left / Right for themselves
    var prev_sliders: List[Int]
    var vlists: List[Int]  # ids of this frame's list boxes: they keep Up / Down for themselves
    var prev_vlists: List[Int]
    var wheel: Float32  # scroll wheel notches this frame, > 0 = down (`begin_frame_input`)
    var typed: List[Int]  # code points typed this frame (`begin_frame_typed`)
    var caret: Int  # in code points, for the focused text field
    var metrics: Optional[FontMetrics]  # glyph advances for the caret; none = 0.6 em per character
    var preedit: String  # the IME's composition string, shown at the caret of the focused text field
    var preedit_cursor: Int  # in code points, inside `preedit`
    var pending_theme: Optional[Theme]  # swapped in at the next begin_frame (`set_theme`)
    var text_rect: Rect  # the caret rectangle of the focused text field this frame
    var text_focus: Bool  # a text field has focus this frame

    def __init__(out self, var theme: Theme):
        self.list = DrawList()
        self.theme = theme^
        self.wrap = False
        self.mx = 0
        self.my = 0
        self.down = False
        self.was_down = False
        self.key = KEY_NONE
        self.hot = -1
        self.active = -1
        self.focus = -1
        self.counter = 0
        self.rects = List[Rect]()
        self.ids = List[Int]()
        self.prev_rects = List[Rect]()
        self.prev_ids = List[Int]()
        self.sliders = List[Int]()
        self.prev_sliders = List[Int]()
        self.vlists = List[Int]()
        self.prev_vlists = List[Int]()
        self.wheel = 0
        self.typed = List[Int]()
        self.caret = 0
        self.metrics = None
        self.preedit = String()
        self.preedit_cursor = 0
        self.pending_theme = None
        self.text_rect = Rect(0, 0, 0, 0)
        self.text_focus = False

    def set_metrics(mut self, metrics: FontMetrics):
        """Place the text field's caret with this font's advances (`SdfFont` or a game's `FontMetrics`)."""
        self.metrics = metrics.copy()

    def set_theme(mut self, theme: Theme):
        """Use `theme` from the next `begin_frame` on: a frame is drawn with one theme."""
        self.pending_theme = theme.copy()

    def compose(mut self, text: String, cursor: Int):
        """The IME's current composition (empty = none) and its cursor in code points. Shown in the focused text field,
        not part of its value; committed text arrives as typed code points (`begin_frame_typed`)."""
        self.preedit = text
        self.preedit_cursor = cursor

    def wants_text(self) -> Bool:
        """A text field had focus in the last frame: the host should have text input (and the IME) open."""
        return self.text_focus

    def text_input_rect(self) -> Rect:
        """The caret of the focused text field in the last frame (where the IME's candidate window goes)."""
        return self.text_rect

    def text_width(self, text: String) -> Float32:
        """The width of `text` at the theme's font size: the metrics' advances, or 0.6 em per character."""
        if self.metrics:
            return self.metrics.value().measure(text, self.theme.font_size)
        return Float32(len(decode_utf8(text))) * self.theme.font_size * CARET_EM_FALLBACK

    def small_targets(self, px_per_dp: Float32) -> List[Int]:
        """The ids of this frame's interactive widgets narrower or shorter than `MIN_TOUCH_DP` at `px_per_dp` pixels per dp
        (1 for CSS pixels on a phone's browser, `devicePixelRatio` for canvas pixels)."""
        var min_px = MIN_TOUCH_DP * px_per_dp
        var out = List[Int]()
        for i in range(len(self.rects)):
            if self.rects[i].w < min_px or self.rects[i].h < min_px:
                out.append(self.ids[i])
        return out^

    def begin_frame_input(mut self, mx: Float32, my: Float32, down: Bool, key: Int, typed: List[Int], wheel: Float32):
        """`begin_frame_typed` plus the scroll wheel: notches since the last frame, positive = scroll down."""
        self.begin_frame_typed(mx, my, down, key, typed)
        self.wheel = wheel

    def begin_frame_typed(mut self, mx: Float32, my: Float32, down: Bool, key: Int, typed: List[Int]):
        """`begin_frame` plus the code points the user typed since the last frame (what a text field inserts)."""
        self.begin_frame(mx, my, down, key)
        self.typed = typed.copy()
        self.wheel = 0

    def begin_frame(mut self, mx: Float32, my: Float32, down: Bool, key: Int):
        if self.pending_theme:
            self.theme = self.pending_theme.take()
        self.text_focus = False
        self.typed = List[Int]()
        self.was_down = self.down
        self.mx = mx
        self.my = my
        self.down = down
        self.key = key
        self.hot = -1
        self.counter = 0
        self.list = DrawList()
        self.prev_rects = self.rects^
        self.prev_ids = self.ids^
        self.prev_sliders = self.sliders^
        self.prev_vlists = self.vlists^
        self.vlists = List[Int]()
        self.rects = List[Rect]()
        self.ids = List[Int]()
        self.sliders = List[Int]()
        var dir = -1
        if key == KEY_LEFT:
            dir = DIR_LEFT
        elif key == KEY_RIGHT:
            dir = DIR_RIGHT
        elif key == KEY_UP:
            dir = DIR_UP
        elif key == KEY_DOWN:
            dir = DIR_DOWN
        var on_slider = False
        for i in range(len(self.prev_sliders)):
            if self.prev_sliders[i] == self.focus:
                on_slider = True
        if on_slider and (dir == DIR_LEFT or dir == DIR_RIGHT):
            dir = -1  # a focused slider takes Left / Right as steps
        for i in range(len(self.prev_vlists)):
            if self.prev_vlists[i] == self.focus and (dir == DIR_UP or dir == DIR_DOWN):
                dir = -1  # a focused list box takes Up / Down to move its selection
        if dir >= 0 and len(self.prev_rects) > 0:
            var at = -1
            for i in range(len(self.prev_ids)):
                if self.prev_ids[i] == self.focus:
                    at = i
            var to = focus_next(self.prev_rects, at, dir, self.wrap)
            if to >= 0:
                self.focus = self.prev_ids[to]

    def pressed(self) -> Bool:
        return self.down and not self.was_down

    def released(self) -> Bool:
        return self.was_down and not self.down

    def _begin_widget(mut self, rect: Rect, enabled: Bool) -> Int:
        var id = self.counter
        self.counter += 1
        if enabled:
            self.rects.append(rect)
            self.ids.append(id)
            if rect.contains(self.mx, self.my):
                self.hot = id
        return id

    def _clicked(mut self, id: Int, rect: Rect, enabled: Bool) -> Bool:
        """Pointer and keyboard interaction of widget `id`: True on the frame it is activated."""
        if not enabled:
            if self.active == id:
                self.active = -1
            return False
        var clicked = False
        if self.pressed() and self.hot == id:
            self.active = id
            self.focus = id
        if self.released() and self.active == id:
            clicked = self.hot == id
            self.active = -1
        if self.focus == id and (self.key == KEY_ENTER or self.key == KEY_SPACE):
            clicked = True
        return clicked

    def _chrome(mut self, id: Int, rect: Rect, enabled: Bool):
        """The background and the focus ring shared by buttons and boxes."""
        var c = self.theme.fill
        if not enabled:
            c = self.theme.fill_disabled
        elif self.active == id and self.down:
            c = self.theme.fill_active
        elif self.hot == id:
            c = self.theme.fill_hot
        self.list.fill(rect, c)
        self.list.stroke(rect, self.theme.border, 1)
        if enabled and self.focus == id:
            self.list.stroke(rect, self.theme.focus_ring, 2)

    def button(mut self, rect: Rect, label: String, enabled: Bool = True) -> Bool:
        var id = self._begin_widget(rect, enabled)
        var clicked = self._clicked(id, rect, enabled)
        self._chrome(id, rect, enabled)
        self.list.text(rect, label, self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        return clicked

    def checkbox(mut self, rect: Rect, label: String, value: Bool, enabled: Bool = True) -> Bool:
        """Returns the new value: `music = ui.checkbox(r, "Music", music)`."""
        var id = self._begin_widget(rect, enabled)
        var clicked = self._clicked(id, rect, enabled)
        var next = (not value) if clicked else value
        self._chrome(id, rect, enabled)
        var box = Rect(rect.x + 4, rect.y + (rect.h - 14) * 0.5, 14, 14)
        self.list.stroke(box, self.theme.border, 1)
        if next:
            self.list.fill(Rect(box.x + 3, box.y + 3, 8, 8), self.theme.accent)
        self.list.text(Rect(rect.x + 24, rect.y, rect.w - 24, rect.h), label, self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        return next

    def slider(mut self, rect: Rect, value: Float32, lo: Float32, hi: Float32, enabled: Bool = True) -> Float32:
        """Returns the new value. Drag with the pointer, or Left / Right when focused (a twentieth of the range)."""
        var id = self._begin_widget(rect, enabled)
        if enabled:
            self.sliders.append(id)
        _ = self._clicked(id, rect, enabled)
        var next = value
        if enabled:
            if self.active == id and self.down and rect.w > 0:
                var t = (self.mx - rect.x) / rect.w
                t = Float32(0) if t < 0 else (Float32(1) if t > 1 else t)
                next = lo + t * (hi - lo)
            elif self.focus == id and self.key == KEY_RIGHT:
                next = value + (hi - lo) / 20
            elif self.focus == id and self.key == KEY_LEFT:
                next = value - (hi - lo) / 20
            next = lo if next < lo else (hi if next > hi else next)
        self._chrome(id, rect, enabled)
        var t = (next - lo) / (hi - lo) if hi > lo else Float32(0)
        self.list.fill(Rect(rect.x, rect.y, rect.w * t, rect.h), self.theme.accent)
        return next

    def text_field(mut self, rect: Rect, value: String, enabled: Bool = True) -> String:
        """Returns the new text: `name = ui.text_field(r, name)`. A click focuses it and puts the caret at the end;
        typed code points insert at the caret; Backspace / Delete remove; Left / Right / Home / End move the caret
        (the field keeps Left / Right for itself, like a slider). Enter and Space are not inserted: Space arrives as
        a typed code point, Enter is for the caller."""
        var id = self._begin_widget(rect, enabled)
        if enabled:
            self.sliders.append(id)
        var was_focus = self.focus == id
        _ = self._clicked(id, rect, enabled)
        var cps = decode_utf8(value)
        if enabled and self.focus == id and not was_focus:
            self.caret = len(cps)
        var next = value
        var composing = self.preedit.byte_length() > 0
        if enabled and self.focus == id:
            if self.caret > len(cps):
                self.caret = len(cps)
            var bytes = List[UInt8]()
            for b in value.as_bytes():
                bytes.append(b)
            var at = cps[self.caret].start if self.caret < len(cps) else len(bytes)
            if composing:
                pass  # the IME owns the edit keys while it composes
            elif self.key == KEY_BACKSPACE and self.caret > 0:
                var from_b = cps[self.caret - 1].start
                var out = List[UInt8]()
                for i in range(len(bytes)):
                    if i < from_b or i >= at:
                        out.append(bytes[i])
                bytes = out^
                self.caret -= 1
            elif self.key == KEY_DELETE and self.caret < len(cps):
                var to_b = cps[self.caret].end
                var out = List[UInt8]()
                for i in range(len(bytes)):
                    if i < at or i >= to_b:
                        out.append(bytes[i])
                bytes = out^
            elif self.key == KEY_LEFT and self.caret > 0:
                self.caret -= 1
            elif self.key == KEY_RIGHT and self.caret < len(cps):
                self.caret += 1
            elif self.key == KEY_HOME:
                self.caret = 0
            elif self.key == KEY_END:
                self.caret = len(cps)
            if len(self.typed) > 0:
                var ins = List[UInt8]()
                var added = 0
                for cp in self.typed:
                    if cp >= 0x20 and cp != 0x7F:
                        for b in String(chr(cp)).as_bytes():
                            ins.append(b)
                        added += 1
                var out = List[UInt8]()
                for i in range(at):
                    out.append(bytes[i])
                for b in ins:
                    out.append(b)
                for i in range(at, len(bytes)):
                    out.append(bytes[i])
                if (self.key == KEY_BACKSPACE or self.key == KEY_DELETE) and not composing:
                    pass  # an edit key and typed text in one frame: keep the edit, ignore the text
                else:
                    bytes = out^
                    self.caret += added
                    if composing:
                        self.preedit = String()  # a commit ends the composition
                        self.preedit_cursor = 0
                        composing = False
            next = String(unsafe_from_utf8=bytes)
        self._chrome(id, rect, enabled)
        var color = self.theme.text if enabled else self.theme.text_disabled
        var tx = rect.x + 4
        if enabled and self.focus == id:
            var ncps = decode_utf8(next)
            var nb = next.as_bytes()
            var split = ncps[self.caret].start if self.caret < len(ncps) else len(nb)
            var head = String(unsafe_from_utf8=nb[:split])
            var head_w = self.text_width(head)
            var cx = tx + head_w
            if composing:
                # value before the caret, the composition underlined, the rest after it; the caret inside the composition
                var tail = String(unsafe_from_utf8=nb[split:])
                var pre_w = self.text_width(self.preedit)
                var pcps = decode_utf8(self.preedit)
                var pc = self.preedit_cursor
                pc = 0 if pc < 0 else (len(pcps) if pc > len(pcps) else pc)
                var pb = self.preedit.as_bytes()
                var pcut = pcps[pc].start if pc < len(pcps) else len(pb)
                var shown = head + self.preedit + tail
                self.list.text(Rect(tx, rect.y, rect.w - 8, rect.h), shown, color, self.theme.font_size)
                self.list.fill(Rect(cx, rect.y + rect.h - 4, pre_w, 1), self.theme.accent)
                cx += self.text_width(String(unsafe_from_utf8=pb[:pcut]))
            else:
                self.list.text(Rect(tx, rect.y, rect.w - 8, rect.h), next, color, self.theme.font_size)
            self.list.fill(Rect(cx, rect.y + 3, 1, rect.h - 6), self.theme.accent)
            self.text_focus = True
            self.text_rect = Rect(cx, rect.y, 1, rect.h)
        else:
            self.list.text(Rect(tx, rect.y, rect.w - 8, rect.h), next, color, self.theme.font_size)
        return next

    def list_box(mut self, rect: Rect, items: List[String], selected: Int, mut top: Int, row_h: Float32 = 24, enabled: Bool = True) -> Int:
        """Returns the selected row (-1 = none). `top` is the first visible row, kept by the caller; it follows the
        selection so the selected row stays visible. A click on a row selects it; Up / Down move the selection when
        the list has focus. Rows that do not fit are clipped, not drawn."""
        var id = self._begin_widget(rect, enabled)
        if enabled:
            self.vlists.append(id)
        _ = self._clicked(id, rect, enabled)
        var visible = Int(rect.h / row_h)
        if visible < 1:
            visible = 1
        var next = selected
        if enabled:
            if self.pressed() and self.hot == id:
                var row = top + Int((self.my - rect.y) / row_h)
                if row >= 0 and row < len(items):
                    next = row
            elif self.focus == id and self.key == KEY_DOWN and next < len(items) - 1:
                next += 1
            elif self.focus == id and self.key == KEY_UP and next > 0:
                next -= 1
            elif self.focus == id and self.key == KEY_HOME and len(items) > 0:
                next = 0
            elif self.focus == id and self.key == KEY_END and len(items) > 0:
                next = len(items) - 1
        if next >= len(items):
            next = len(items) - 1
        if enabled and self.hot == id and self.wheel != 0:
            top += Int(self.wheel)  # the wheel moves the view without changing the selection
        elif next >= 0 and next != selected:
            if next < top:
                top = next
            elif next >= top + visible:
                top = next - visible + 1
        elif next >= 0 and (next < top or next >= top + visible) and self.wheel == 0 and self.focus == id:
            top = next if next < top else next - visible + 1
        if top > len(items) - visible:
            top = len(items) - visible
        if top < 0:
            top = 0
        self._chrome(id, rect, enabled)
        self.list.push_clip(rect)
        for k in range(visible):
            var i = top + k
            if i >= len(items):
                break
            var r = Rect(rect.x, rect.y + Float32(k) * row_h, rect.w, row_h)
            if i == next:
                self.list.fill(r, self.theme.accent)
            self.list.text(Rect(r.x + 4, r.y, r.w - 8, r.h), items[i], self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        self.list.pop_clip()
        return next

    def label(mut self, rect: Rect, text: String):
        self.counter += 1
        self.list.text(rect, text, self.theme.text, self.theme.font_size)

    def image(mut self, rect: Rect, image_id: Int, tint: Color = Color(1, 1, 1, 1)):
        """An image of the host's ImageAtlas (#210); not focusable."""
        self.counter += 1
        self.list.image(rect, image_id, tint)

    def image_button(mut self, rect: Rect, image_id: Int, enabled: Bool = True) -> Bool:
        """A button that is an image: dimmed when disabled, brighter when hot, darker while pressed, with the focus
        ring of the other buttons. Returns True on the frame it is clicked."""
        var id = self._begin_widget(rect, enabled)
        var clicked = self._clicked(id, rect, enabled)
        var k = Float32(1)
        if not enabled:
            k = 0.45
        elif self.active == id and self.down:
            k = 0.75
        elif self.hot == id:
            k = 1.15
        self.list.image(rect, image_id, Color(k, k, k, 1))
        if enabled and self.focus == id:
            self.list.stroke(rect, self.theme.focus_ring, 2)
        return clicked

    def progress_bar(
        mut self, rect: Rect, value: Float32, lo: Float32, hi: Float32, back_image: Int = -1, fill_image: Int = -1,
        insets: Insets = Insets(0, 0, 0, 0),
    ):
        """A bar filled from the left to (value - lo) / (hi - lo), clamped. With images: the back and the fill are
        nine-slice panels of `insets`, the fill cut by a clip so its right end does not squash; without, theme fills."""
        self.counter += 1
        var t = (value - lo) / (hi - lo) if hi > lo else Float32(0)
        t = Float32(0) if t < 0 else (Float32(1) if t > 1 else t)
        if back_image >= 0:
            self.list.nine_slice(rect, back_image, insets)
        else:
            self.list.fill(rect, self.theme.fill)
            self.list.stroke(rect, self.theme.border, 1)
        if t <= 0:
            return
        if fill_image >= 0:
            self.list.push_clip(Rect(rect.x, rect.y, rect.w * t, rect.h))
            self.list.nine_slice(rect, fill_image, insets)
            self.list.pop_clip()
        else:
            self.list.fill(Rect(rect.x, rect.y, rect.w * t, rect.h), self.theme.accent)
