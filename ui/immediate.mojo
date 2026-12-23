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

Touch (#203): `Ui.hit_pad` grows the area a widget answers the pointer in past what it draws (the widgets after it is set);
`Ui.cancel_pointer()` after `begin_frame`, in a frame where the platform cancelled the press (`pointercancel`), lets go of the
pressed widget without a click. `Ui.hover_ms(id)` is how long the pointer has stayed on a widget (`Ui.dt_ms` per frame) and
`Ui.pointer_speed()` how fast it moves, in pixels a second: what a game needs to decide when to open a tooltip or a submenu.
`ui/testing.mojo` `check_min_target(ui, min_px)` lists the widgets of a frame whose pointer area is smaller than `min_px`.

Keyed ids and layers (#202): `push_id(key)` / `pop_id()` around the widgets of one data item make their ids a hash of the key
stack and their order inside it, so a list that is sorted again or gets a row inserted keeps focus and the pressed state on
the same item (`id_for(key)` is the id the first widget under `key` gets). Without `push_id` ids are the call order, as
before. `begin_layer(layer)` / `end_layer()` put widgets on a layer (a screen of `ui/screen.mojo`'s `ScreenStack`, which also
keys them by the layer); while `modal_layer` is set, only that layer's widgets take the pointer and arrow-key focus.

Scroll areas (#201): `top = Ui.begin_scroll(rect, state, content_h)` ... widgets at `top + y` ... `Ui.end_scroll()`. A press
that moves more than `scroll_slop` pixels inside the area becomes a drag of the content (the widget it started on lets go with no
click), the wheel scrolls it, and `state.step` runs once a frame there; widgets outside the visible part take no pointer.

More widgets (#213): `tabs`, `dropdown` (its open list is modal: arrow keys and the pointer stay in it, Escape or a press
outside closes it), `tooltip` (after `delay_ms` of hover, of a held touch, or of keyboard focus; placed below the widget, above
it when that would leave `screen`, kept inside `screen`, which the caller sets to the safe area), and drag and drop
(`drag_source` / `drop_target`: a pointer press moved past `drag_slop`, or Enter on a source then Enter on a target, so a gamepad
can do it). The open list, tooltips and the dragged ghost go to `popup`; `end_frame()` appends them to `list` so they draw on
top. A screen that uses none of these has an empty `popup`, and its `list` is what it was.

Skin (#10): with `skin` on (`use_skin(disc, dp)`), every widget is drawn flat with rounded corners, its text centred on its
height, buttons centred both ways and the focus ring only while keys move the focus; the defaults draw what they always drew.
`face(rect, label, look)` is a button with a `Look`: an icon beside or over the label, a second line or a right-hand note,
its own fill, text size and weight. `text_in` places one line of text in a rectangle, cut with … where it does not fit.

Images (#210): `image`, `image_button` and `progress_bar` draw from the host's ImageAtlas (ui/image.mojo) by image id."""
from std.math import sqrt
from ui.draw import Color, DrawList, TextStyle
from ui.focus import Dir, focus_next
from ui.geom import Insets, Rect
from ui.scroll import ScrollState
from ui.sdf_font import FontMetrics
from ui.text import decode_utf8


enum EditKey(Equatable, ImplicitlyCopyable, Writable):
    """A key a widget reacts to; `None` where a frame has none."""

    case enter
    case space
    case left
    case right
    case up
    case down
    case backspace
    case delete
    case home
    case end
    case escape  # closes an open dropdown

    @staticmethod
    def from_code(code: Int) -> Optional[Self]:
        """The key of a scripted frame: 1 = enter .. 11 = escape in the order above, any other number is no key."""
        var all = [Self.enter, Self.space, Self.left, Self.right, Self.up, Self.down, Self.backspace, Self.delete, Self.home, Self.end, Self.escape]
        if code < 1 or code > 11:
            return None
        return all[code - 1]


comptime MIN_TOUCH_DP = Float32(48)  # Android's minimum touch target, 48 x 48 dp (ui/README.md cites the guideline)
comptime CARET_EM_FALLBACK = Float32(0.6)  # caret step per character when no font metrics are set

comptime _THEME_COLORS = 9


def _whole(v: Float32) -> Float32:
    """`v` on a whole pixel, so an icon's texels land on pixels."""
    return Float32(Int(v + 0.5))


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
comptime _DROPDOWN_LAYER = 0x7FFF0000  # the layer of an open dropdown's rows

enum DragMode(Equatable, ImplicitlyCopyable, Writable):
    """How an item is carried; `None` while nothing is."""

    case pointer
    case keys  # picked up with Enter, carried by moving focus

comptime _ROOT_SCOPE = UInt64(0xCBF29CE484222325)
def _mix_key(scope: UInt64, key: UInt64) -> UInt64:
    """FNV-1a over the 16 bytes of (scope, key)."""
    var h = scope
    for i in range(8):
        h = (h ^ ((key >> UInt64(8 * i)) & 0xFF)) * UInt64(0x100000001B3)
    for i in range(8):
        h = (h ^ ((scope >> UInt64(8 * i)) & 0xFF)) * UInt64(0x100000001B3)
    return h
def keyed_id(scope: UInt64, index: Int) -> Int:
    """The widget id of the `index`-th widget under a key scope: 2^61 or more, so it never meets a call-order id."""
    return Int((_mix_key(scope, UInt64(index)) >> 3) | (UInt64(1) << 61))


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
            var eq = line.find("=").or_else(-1)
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


enum TextAlign(Equatable, ImplicitlyCopyable, Writable):
    """Where a line of text sits in its rectangle."""

    case left
    case center
    case right


comptime CLEAR = Color(0, 0, 0, 0)


struct Look(Copyable, Movable, Defaultable):
    """How `Ui.face` draws a button. Lengths are window pixels; 0 takes the skin's value."""
    var icon: Optional[Int]  # an image id, drawn in `ink`
    var icon_px: Float32
    var column: Bool  # the icon over the label (a tool button); False: beside it
    var align: TextAlign  # of the label and icon when not `column`
    var fill: Color  # alpha 0: no background until pressed
    var ink: Color
    var size: Float32  # the label's text size
    var bold: Bool
    var note: String  # muted text: at the right end, or under the label when `under`
    var under: Bool
    var over: Bool  # the note is a small caption above the label (a value cell)
    var note_ink: Color
    var note_size: Float32
    var radius: Optional[Float32]  # None: the skin's
    var edge: Color  # a border, alpha 0 = none
    var edge_px: Float32
    var pad: Float32  # inside, left and right

    def __init__(out self):
        self.icon = None
        self.icon_px = 0
        self.column = False
        self.align = TextAlign.center
        self.fill = CLEAR
        self.ink = CLEAR
        self.size = 0
        self.bold = False
        self.note = String()
        self.under = False
        self.over = False
        self.note_ink = CLEAR
        self.note_size = 0
        self.radius = None
        self.edge = CLEAR
        self.edge_px = 0
        self.pad = 0


struct Ui(Movable):
    var list: DrawList
    var skin: Bool  # draw widgets rounded and centred (`use_skin`)
    var disc: Optional[Int]  # the image id of a white disc for `DrawList.round_fill`
    var dp: Float32  # window pixels per dp, for the skin's lengths
    var corner: Float32  # the skin's corner radius, window pixels
    var keys_lead: Bool  # the focus was last moved by a key: the skin shows its ring
    var theme: Theme
    var wrap: Bool
    var mx: Float32
    var my: Float32
    var down: Bool
    var was_down: Bool
    var key: Optional[EditKey]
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
    var keyboard_h: Float32  # window pixels the on-screen keyboard covers from the bottom (`set_keyboard`), 0 = none
    var view_h: Float32  # the window's height in the same pixels
    var keyboard_margin: Float32  # pixels kept between the focused text field and the keyboard
    var kb_shift: Float32  # how far up this frame is drawn so the focused text field stays above the keyboard
    var hit_pad: Float32  # pixels the pointer area of the next widgets reaches past their drawn rectangle on every side
    var cancelled: Bool  # this frame's release is a cancel: no click (`cancel_pointer`)
    var dt_ms: Float64  # the frame's length, for `hover_ms` and `pointer_speed` (1000 / 60 unless the caller sets it)
    var hover_id: Int  # the widget the pointer was on last frame, and for how long
    var hover_for: Float64
    var speed: Float64  # pixels a second, last frame to this
    var hits: List[Rect]  # the pointer area of each focusable widget of this frame (with hit_pad), parallel to `ids`
    var scopes: List[UInt64]  # the key stack (`push_id`), innermost last
    var outer_counters: List[Int]  # the call-order counter of each enclosing scope, restored by `pop_id`
    var layer: Int  # the layer of the next widgets (`begin_layer`), -1 = none
    var layer_stack: List[Int]
    var modal_layer: Int  # >= 0: only this layer's widgets take the pointer and focus movement
    var layers: List[Int]  # parallel to `ids`
    var prev_layers: List[Int]
    var time_ms: Float32  # the sum of `dt_ms` over the frames, for scroll drag samples
    var scroll_slop: Float32  # pixels a press moves before a scroll area takes it as a drag
    var scroll_drag: Int  # the scroll area being dragged, -1 = none
    var scroll_last: Float32  # the pointer's y at the last drag sample
    var press_x: Float32
    var press_y: Float32
    var clips: List[Rect]  # the visible part of each open scroll area
    var popup: DrawList  # drawn over `list` by `end_frame`: an open dropdown, tooltips, the dragged ghost
    var screen: Rect  # where popups must stay (the safe area); w = 0: no limit
    var focus_seen: Int  # the widget focused last frame, and for how long
    var focus_for: Float64
    var dropdown_open: Int  # the id of the dropdown whose list is open, -1 = none
    var dropdown_prev_modal: Int
    var tooltip_rect: Rect  # where the last tooltip was placed (w = 0: none this frame)
    var drag_mode: Optional[DragMode]
    var drag_payload: Int
    var drag_from: Int  # the source widget's id
    var drag_pending: Int  # a source pressed but not yet moved past drag_slop
    var drag_slop: Float32
    var drag_cancels: Int  # drags let go over no target

    def __init__(out self, var theme: Theme):
        self.list = DrawList()
        self.theme = theme^
        self.skin = False
        self.disc = None
        self.dp = 1
        self.corner = 4
        self.keys_lead = False
        self.wrap = False
        self.mx = 0
        self.my = 0
        self.down = False
        self.was_down = False
        self.key = None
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
        self.keyboard_h = 0
        self.view_h = 0
        self.keyboard_margin = 8
        self.kb_shift = 0
        self.hit_pad = 0
        self.cancelled = False
        self.dt_ms = 1000.0 / 60.0
        self.hover_id = -1
        self.hover_for = 0
        self.speed = 0
        self.hits = List[Rect]()
        self.scopes = List[UInt64]()
        self.outer_counters = List[Int]()
        self.layer = -1
        self.layer_stack = List[Int]()
        self.modal_layer = -1
        self.layers = List[Int]()
        self.prev_layers = List[Int]()
        self.time_ms = 0
        self.scroll_slop = 8
        self.scroll_drag = -1
        self.scroll_last = 0
        self.press_x = 0
        self.press_y = 0
        self.clips = List[Rect]()
        self.popup = DrawList()
        self.screen = Rect(0, 0, 0, 0)
        self.focus_seen = -1
        self.focus_for = 0
        self.dropdown_open = -1
        self.dropdown_prev_modal = -1
        self.tooltip_rect = Rect(0, 0, 0, 0)
        self.drag_mode = None
        self.drag_payload = -1
        self.drag_from = -1
        self.drag_pending = -1
        self.drag_slop = 6
        self.drag_cancels = 0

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
        """The caret of the focused text field in the last frame (where the IME's candidate window goes), where it is on
        the screen: moved up by `keyboard_shift`."""
        return Rect(self.text_rect.x, self.text_rect.y - self.kb_shift, self.text_rect.w, self.text_rect.h)

    def set_keyboard(mut self, view_h: Float32, keyboard_h: Float32):
        """The on-screen keyboard covers `keyboard_h` pixels at the bottom of a `view_h` tall window (the web shell's
        `visualViewport`, Android's IME inset; `UiEnv.keyboard`). From the next `begin_frame` on, while a text field has
        focus and would be under the keyboard, the whole frame is drawn higher (`keyboard_shift`) so the field's bottom is
        `keyboard_margin` above the keyboard, and the pointer is moved by the same amount, so widgets are called with the
        rectangles of the unshifted layout."""
        self.view_h = view_h
        self.keyboard_h = max(keyboard_h, Float32(0))

    def keyboard_shift(self) -> Float32:
        """Pixels this frame is drawn higher than its layout to keep the focused text field above the keyboard."""
        return self.kb_shift

    def _keyboard_shift(self) -> Float32:
        """From the last frame's focused text field (layout coordinates): how far up to draw so its bottom clears the
        keyboard, but never so far that its top leaves the window."""
        if not self.text_focus or self.keyboard_h <= 0 or self.view_h <= 0:
            return 0
        var r = self.text_rect
        var over = r.y + r.h + self.keyboard_margin - (self.view_h - self.keyboard_h)
        return max(Float32(0), min(over, r.y))

    def text_width(self, text: String) -> Float32:
        """The width of `text` at the theme's font size: the metrics' advances, or 0.6 em per character."""
        if self.metrics:
            return self.metrics.value().measure(text, self.theme.font_size)
        if self.skin:  # the frames before the font is loaded: an ideograph is one em wide, the rest about half
            var em = Float32(0)
            for cp in decode_utf8(text):
                em += Float32(1) if cp.value >= 0x2E80 else Float32(0.55)
            return em * self.theme.font_size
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

    def begin_frame_input(mut self, mx: Float32, my: Float32, down: Bool, key: Optional[EditKey], typed: List[Int], wheel: Float32):
        """`begin_frame_typed` plus the scroll wheel: notches since the last frame, positive = scroll down."""
        self.begin_frame_typed(mx, my, down, key, typed)
        self.wheel = wheel

    def begin_frame_typed(mut self, mx: Float32, my: Float32, down: Bool, key: Optional[EditKey], typed: List[Int]):
        """`begin_frame` plus the code points the user typed since the last frame (what a text field inserts)."""
        self.begin_frame(mx, my, down, key)
        self.typed = typed.copy()
        self.wheel = 0

    def begin_frame(mut self, mx: Float32, screen_y: Float32, down: Bool, key: Optional[EditKey]):
        if self.pending_theme:
            self.theme = self.pending_theme.take()
        self.kb_shift = self._keyboard_shift()
        var my = screen_y + self.kb_shift  # the pointer in layout coordinates
        self.text_focus = False
        self.typed = List[Int]()
        self.cancelled = False
        if self.hot >= 0 and self.hot == self.hover_id:
            self.hover_for += self.dt_ms
        else:
            self.hover_id = self.hot
            self.hover_for = 0
        if self.dt_ms > 0:
            var ddx = Float64(mx - self.mx)
            var ddy = Float64(my - self.my)
            self.speed = sqrt(ddx * ddx + ddy * ddy) * 1000.0 / self.dt_ms
        self.time_ms += Float32(self.dt_ms)
        self.clips = List[Rect]()
        self.popup = DrawList()
        self.popup.dy = -self.kb_shift
        self.tooltip_rect = Rect(0, 0, 0, 0)
        if self.focus >= 0 and self.focus == self.focus_seen:
            self.focus_for += self.dt_ms
        else:
            self.focus_seen = self.focus
            self.focus_for = 0
        self.was_down = self.down
        self.mx = mx
        self.my = my
        self.down = down
        self.key = key
        if key is not None:
            self.keys_lead = True
        if down and not self.was_down:
            self.keys_lead = False
            self.press_x = mx
            self.press_y = my
        if self.drag_mode == DragMode.pointer and not down and not self.was_down:
            self._end_drag(True)  # released last frame over no target
        if not down:
            self.drag_pending = -1
            if not self.was_down:
                self.scroll_drag = -1  # the area that a finger dragged was not there any more when it was lifted
        self.hot = -1
        self.counter = 0
        self.list = DrawList()
        self.list.dy = -self.kb_shift
        self.prev_rects = self.rects^
        self.prev_ids = self.ids^
        self.prev_sliders = self.sliders^
        self.prev_vlists = self.vlists^
        self.prev_layers = self.layers^
        self.layers = List[Int]()
        self.scopes = List[UInt64]()
        self.outer_counters = List[Int]()
        self.layer = -1
        self.layer_stack = List[Int]()
        self.vlists = List[Int]()
        self.rects = List[Rect]()
        self.ids = List[Int]()
        self.hits = List[Rect]()
        self.sliders = List[Int]()
        var dir: Optional[Dir] = None
        if key == EditKey.left:
            dir = Dir.left
        elif key == EditKey.right:
            dir = Dir.right
        elif key == EditKey.up:
            dir = Dir.up
        elif key == EditKey.down:
            dir = Dir.down
        var on_slider = False
        for i in range(len(self.prev_sliders)):
            if self.prev_sliders[i] == self.focus:
                on_slider = True
        if on_slider and (dir == Dir.left or dir == Dir.right):
            dir = None  # a focused slider takes Left / Right as steps
        for i in range(len(self.prev_vlists)):
            if self.prev_vlists[i] == self.focus and (dir == Dir.up or dir == Dir.down):
                dir = None  # a focused list box takes Up / Down to move its selection
        if dir is not None and len(self.prev_rects) > 0 and self.modal_layer < 0:
            var at = -1
            for i in range(len(self.prev_ids)):
                if self.prev_ids[i] == self.focus:
                    at = i
            var to = focus_next(self.prev_rects, at, dir.value(), self.wrap)
            if to >= 0:
                self.focus = self.prev_ids[to]
        elif dir is not None and len(self.prev_rects) > 0:
            # a modal layer: focus moves only among its own widgets of the last frame
            var rects = List[Rect]()
            var ids = List[Int]()
            var at = -1
            for i in range(len(self.prev_ids)):
                if i < len(self.prev_layers) and self.prev_layers[i] == self.modal_layer:
                    if self.prev_ids[i] == self.focus:
                        at = len(ids)
                    rects.append(self.prev_rects[i])
                    ids.append(self.prev_ids[i])
            var to = focus_next(rects, at, dir.value(), self.wrap)
            if to >= 0:
                self.focus = ids[to]

    def push_id(mut self, key: UInt64):
        """Key the widgets up to the matching `pop_id` by `key` (and the keys around it) instead of their call order."""
        var scope = self.scopes[len(self.scopes) - 1] if len(self.scopes) > 0 else _ROOT_SCOPE
        self.scopes.append(_mix_key(scope, key))
        self.outer_counters.append(self.counter)
        self.counter = 0

    def pop_id(mut self):
        if len(self.scopes) == 0:
            return
        _ = self.scopes.pop()
        self.counter = self.outer_counters.pop()

    def id_for(self, key: UInt64, index: Int = 0) -> Int:
        """The id the `index`-th widget under `push_id(key)` gets at the current key depth (for setting `focus`)."""
        var scope = self.scopes[len(self.scopes) - 1] if len(self.scopes) > 0 else _ROOT_SCOPE
        return keyed_id(_mix_key(scope, key), index)

    def begin_layer(mut self, layer: Int):
        """The next widgets belong to `layer` (>= 0) and are keyed by it, so two screens never share an id."""
        self.layer_stack.append(self.layer)
        self.layer = layer
        self.push_id(UInt64(layer) | (UInt64(1) << 63))

    def end_layer(mut self):
        if len(self.layer_stack) == 0:
            return
        self.pop_id()
        self.layer = self.layer_stack.pop()

    def layer_id(self, layer: Int, index: Int = 0) -> Int:
        """The id of the `index`-th widget drawn directly in `layer` (outside any `push_id`)."""
        return keyed_id(_mix_key(_ROOT_SCOPE, UInt64(layer) | (UInt64(1) << 63)), index)

    def pressed(self) -> Bool:
        return self.down and not self.was_down

    def released(self) -> Bool:
        return self.was_down and not self.down

    def cancel_pointer(mut self):
        """The platform cancelled this frame's press (a `pointercancel`, a system gesture): the pressed widget lets go and
        nothing is clicked. Call it after `begin_frame`."""
        self.cancelled = True
        self.active = -1

    def hover_ms(self, id: Int) -> Float64:
        """How long the pointer has stayed on widget `id` up to the start of this frame; 0 when it is not on it."""
        return self.hover_for if id == self.hover_id and id >= 0 else 0.0

    def pointer_speed(self) -> Float64:
        """How fast the pointer moved from the last frame to this one, in pixels a second."""
        return self.speed

    def _begin_widget(mut self, rect: Rect, enabled: Bool) -> Int:
        var id = self.counter if len(self.scopes) == 0 else keyed_id(self.scopes[len(self.scopes) - 1], self.counter)
        self.counter += 1
        var blocked = self.modal_layer >= 0 and self.layer != self.modal_layer  # under a modal layer: no pointer, no focus moves to it
        if enabled:
            var hit = rect if self.hit_pad <= 0 else Rect(rect.x - self.hit_pad, rect.y - self.hit_pad, rect.w + 2 * self.hit_pad, rect.h + 2 * self.hit_pad)
            self.rects.append(rect)
            self.ids.append(id)
            self.layers.append(self.layer)
            self.hits.append(hit)
            var clipped_out = len(self.clips) > 0 and not self.clips[len(self.clips) - 1].contains(self.mx, self.my)
            if hit.contains(self.mx, self.my) and not blocked and not clipped_out:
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
            clicked = self.hot == id and not self.cancelled
            self.active = -1
        if self.focus == id and (self.key == EditKey.enter or self.key == EditKey.space):
            clicked = True
        return clicked

    def _chrome(mut self, id: Int, rect: Rect, enabled: Bool):
        """The background and the focus ring shared by buttons and boxes."""
        if self.skin:
            var plate = Color(copy=self.theme.fill)
            self._plate(id, rect, enabled, plate, self.corner, CLEAR, 0)
            return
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

    def use_skin(mut self, disc: Int, dp: Float32, corner_dp: Float32 = 4):
        """Draw rounded and centred from now on: `disc` is a white disc in the HUD's images, `dp` window pixels per dp,
        `corner_dp` the corner radius of what has no `Look.radius` of its own."""
        self.skin = True
        self.disc = disc
        self.dp = dp
        self.corner = corner_dp * dp

    def _plate(mut self, id: Int, rect: Rect, enabled: Bool, fill: Color, radius: Float32, edge: Color, edge_px: Float32):
        """The skin's background: `fill` (nothing at alpha 0) with a border, lighter while hot or pressed, and the ring of
        a focus that keys moved."""
        if enabled and self.focus == id and self.keys_lead:
            var o = 2 * self.dp
            self.list.round_fill(Rect(rect.x - o, rect.y - o, rect.w + 2 * o, rect.h + 2 * o), radius + o if radius > 0 else 0, self.theme.focus_ring, self.disc)
            if fill.a < 1:
                self.list.round_fill(rect, radius, Color(self.theme.fill_disabled.r, self.theme.fill_disabled.g, self.theme.fill_disabled.b, 1), self.disc)
        var inner = rect
        if edge.a > 0 and edge_px > 0:
            self.list.round_fill(rect, radius, edge, self.disc)
            inner = Rect(rect.x + edge_px, rect.y + edge_px, rect.w - 2 * edge_px, rect.h - 2 * edge_px)
        if fill.a > 0:
            self.list.round_fill(inner, radius - (edge_px if edge.a > 0 else 0), fill, self.disc)  # not enabled: only the ink is dimmed
        if enabled and self.hot == id:
            var lift: Float32 = 0.14 if self.active == id and self.down else 0.05
            self.list.round_fill(inner, radius - (edge_px if edge.a > 0 else 0), Color(1, 1, 1, lift), self.disc)

    def cut(self, text: String, size: Float32, w: Float32) -> String:
        """`text`, or as much of its start as fits in `w` pixels with … after it."""
        var k = size / self.theme.font_size if self.theme.font_size > 0 else Float32(1)
        if self.text_width(text) * k <= w:
            return text
        var cps = decode_utf8(text)
        var b = text.as_bytes()
        var lo = 0  # code points kept
        var hi = len(cps)
        while lo < hi:
            var mid = (lo + hi + 1) // 2
            var end = cps[mid - 1].end
            if self.text_width(String(unsafe_from_utf8=b[:end]) + "…") * k <= w:
                lo = mid
            else:
                hi = mid - 1
        return (String(unsafe_from_utf8=b[: cps[lo - 1].end]) if lo > 0 else String()) + "…"

    def text_in(mut self, rect: Rect, text: String, size: Float32, ink: Color, align: TextAlign = TextAlign.left, bold: Bool = False):
        """One line in `rect`: centred on its height by the capitals' and ideographs' middle, cut with … where too long.
        Takes no widget id."""
        if text.byte_length() == 0 or rect.w <= 0:
            return
        var shown = self.cut(text, size, rect.w)
        var k = size / self.theme.font_size if self.theme.font_size > 0 else Float32(1)
        var w = self.text_width(shown) * k
        var x = rect.x
        if align == TextAlign.center:
            x += (rect.w - w) / 2
        elif align == TextAlign.right:
            x += rect.w - w
        var base = self.metrics.value().baseline(size) if self.metrics else size * 1.16  # as the CJK fonts' ascent
        var y = rect.y + rect.h / 2 + 0.36 * size - base
        var r = Rect(x, y, 0, size * 1.4)  # w = 0: never wrapped
        if bold:
            var st = TextStyle()
            st.outline_px = size * 0.011
            st.outline_color = ink
            self.list.text_styled(r, shown, ink, size, st)
        else:
            self.list.text(r, shown, ink, size)

    def face(mut self, rect: Rect, label: String, look: Look, enabled: Bool = True) -> Bool:
        """A button drawn as `look` says. Returns True on the frame it is clicked."""
        var id = self._begin_widget(rect, enabled)
        var clicked = self._clicked(id, rect, enabled)
        var radius = look.radius.or_else(self.corner)
        self._plate(id, rect, enabled, look.fill, radius, look.edge, look.edge_px)
        var ink = Color(copy=look.ink if look.ink.a > 0 else self.theme.text)
        var quiet = Color(copy=look.note_ink if look.note_ink.a > 0 else self.theme.text_disabled)
        if not enabled:
            ink = Color(ink.r, ink.g, ink.b, ink.a * 0.5)
            quiet = Color(quiet.r, quiet.g, quiet.b, quiet.a * 0.6)
        var size = look.size if look.size > 0 else self.theme.font_size
        var note_size = look.note_size if look.note_size > 0 else self.theme.font_size * 0.8
        var ipx = look.icon_px if look.icon_px > 0 else 22 * self.dp
        if look.column:
            var gap = 3 * self.dp
            var block = ipx + (gap + size if label.byte_length() > 0 else 0)
            var y = rect.y + (rect.h - block) / 2
            if case .some(icon) = look.icon:
                self.list.image(Rect(_whole(rect.x + (rect.w - ipx) / 2), _whole(y), ipx, ipx), icon, ink)
            self.text_in(Rect(rect.x, y + ipx + gap, rect.w, size), label, size, ink, TextAlign.center, look.bold)
            return clicked
        var pad = look.pad if look.pad > 0 else (6 * self.dp if look.align == TextAlign.center else 12 * self.dp)
        var x = rect.x + pad
        var w = rect.w - 2 * pad
        if case .some(icon) = look.icon:
            var gap = 8 * self.dp if label.byte_length() > 0 else Float32(0)
            var k = size / self.theme.font_size if self.theme.font_size > 0 else Float32(1)
            if look.align == TextAlign.center:
                var tw = min(self.text_width(label) * k, max(w - ipx - gap, Float32(0)))
                x = rect.x + (rect.w - ipx - gap - tw) / 2
                w = ipx + gap + tw + 1
            self.list.image(Rect(_whole(x), _whole(rect.y + (rect.h - ipx) / 2), ipx, ipx), icon, ink)
            x += ipx + gap
            w -= ipx + gap
        var has_note = look.note.byte_length() > 0
        if has_note and (look.under or look.over):
            var gap = 5 * self.dp
            var top = rect.y + (rect.h - size - note_size - gap) / 2
            var first = note_size if look.over else size
            var a = Rect(x, top, w, first)
            var b = Rect(x, top + first + gap, w, size + note_size - first)
            self.text_in(b if look.over else a, label, size, ink, look.align, look.bold)
            self.text_in(a if look.over else b, look.note, note_size, quiet, look.align)
            return clicked
        if has_note:
            var nw = min(self.text_width(look.note) * note_size / self.theme.font_size, w * 0.6)
            self.text_in(Rect(x + w - nw, rect.y, nw + 1, rect.h), look.note, note_size, quiet, TextAlign.right)
            w -= nw + 8 * self.dp
        self.text_in(Rect(x, rect.y, w, rect.h), label, size, ink, look.align, look.bold)
        return clicked

    def button(mut self, rect: Rect, label: String, enabled: Bool = True) -> Bool:
        if self.skin:
            var look = Look()
            look.fill = self.theme.fill
            return self.face(rect, label, look, enabled)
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
            elif self.focus == id and self.key == EditKey.right:
                next = value + (hi - lo) / 20
            elif self.focus == id and self.key == EditKey.left:
                next = value - (hi - lo) / 20
            next = lo if next < lo else (hi if next > hi else next)
        var t = (next - lo) / (hi - lo) if hi > lo else Float32(0)
        if self.skin:  # a thin track, the part before the value coloured, and a round handle on it
            var mid = rect.y + rect.h / 2
            var th = 4 * self.dp
            var d = 22 * self.dp
            self.list.round_fill(Rect(rect.x, mid - th / 2, rect.w, th), th / 2, self.theme.border, self.disc)
            if t > 0:
                self.list.round_fill(Rect(rect.x, mid - th / 2, max(rect.w * t, th), th), th / 2, self.theme.accent, self.disc)
            self.list.image(Rect(rect.x + rect.w * t - d / 2, mid - d / 2, d, d), self.disc.value(), self.theme.text)
        else:
            self._chrome(id, rect, enabled)
            self.list.fill(Rect(rect.x, rect.y, rect.w * t, rect.h), self.theme.accent)
        return next

    def text_field(mut self, rect: Rect, value: String, enabled: Bool = True, pad: Float32 = -1) -> String:
        """Returns the new text: `name = ui.text_field(r, name)`. `pad`: how far from the left edge the text starts, for a
        field with an icon there (by default 12 dp with a skin, else 4). A click focuses it and puts the caret at the end;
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
            elif self.key == EditKey.backspace and self.caret > 0:
                var from_b = cps[self.caret - 1].start
                var out = List[UInt8]()
                for i in range(len(bytes)):
                    if i < from_b or i >= at:
                        out.append(bytes[i])
                bytes = out^
                self.caret -= 1
            elif self.key == EditKey.delete and self.caret < len(cps):
                var to_b = cps[self.caret].end
                var out = List[UInt8]()
                for i in range(len(bytes)):
                    if i < at or i >= to_b:
                        out.append(bytes[i])
                bytes = out^
            elif self.key == EditKey.left and self.caret > 0:
                self.caret -= 1
            elif self.key == EditKey.right and self.caret < len(cps):
                self.caret += 1
            elif self.key == EditKey.home:
                self.caret = 0
            elif self.key == EditKey.end:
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
                if (self.key == EditKey.backspace or self.key == EditKey.delete) and not composing:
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
        var tx = rect.x + (pad if pad >= 0 else (12 * self.dp if self.skin else 4))
        var ty = rect.y
        if self.skin:
            var base = self.metrics.value().baseline(self.theme.font_size) if self.metrics else self.theme.font_size
            ty = rect.y + rect.h / 2 + 0.36 * self.theme.font_size - base
        if self.skin:
            self.list.push_clip(rect)  # one line, cut at the field's edge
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
                self.list.text(Rect(tx, ty, 0 if self.skin else rect.w - 8, rect.h), shown, color, self.theme.font_size)
                self.list.fill(Rect(cx, rect.y + rect.h - 4, pre_w, 1), self.theme.accent)
                cx += self.text_width(String(unsafe_from_utf8=pb[:pcut]))
            else:
                self.list.text(Rect(tx, ty, 0 if self.skin else rect.w - 8, rect.h), next, color, self.theme.font_size)
            self.list.fill(Rect(cx, rect.y + 3, 1, rect.h - 6) if not self.skin else Rect(cx, rect.y + rect.h * 0.22, 2 * self.dp, rect.h * 0.56), self.theme.accent)
            self.text_focus = True
            self.text_rect = Rect(cx, rect.y, 1, rect.h)
        else:
            self.list.text(Rect(tx, ty, 0 if self.skin else rect.w - 8, rect.h), next, color, self.theme.font_size)
        if self.skin:
            self.list.pop_clip()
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
            elif self.focus == id and self.key == EditKey.down and next < len(items) - 1:
                next += 1
            elif self.focus == id and self.key == EditKey.up and next > 0:
                next -= 1
            elif self.focus == id and self.key == EditKey.home and len(items) > 0:
                next = 0
            elif self.focus == id and self.key == EditKey.end and len(items) > 0:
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
            if self.skin:
                if i == next:
                    self.list.round_fill(Rect(r.x + 4 * self.dp, r.y + 2 * self.dp, r.w - 8 * self.dp, r.h - 4 * self.dp), self.corner, self.theme.fill_active, self.disc)
                var ink = Color(copy=self.theme.text if enabled else self.theme.text_disabled)
                self.text_in(Rect(r.x + 16 * self.dp, r.y, r.w - 32 * self.dp, r.h), items[i], self.theme.font_size, ink, TextAlign.left, i == next)
                continue
            if i == next:
                self.list.fill(r, self.theme.accent)
            self.list.text(Rect(r.x + 4, r.y, r.w - 8, r.h), items[i], self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        self.list.pop_clip()
        return next

    def begin_scroll(mut self, rect: Rect, mut state: ScrollState, content_h: Float32) -> Float32:
        """Open a vertical scroll area: handles the drag, the wheel and the frame step of `state`, clips what follows to
        `rect`, and returns the y of the content's top (`rect.y - state.pos`). Close it with `end_scroll`."""
        var id = self.counter if len(self.scopes) == 0 else keyed_id(self.scopes[len(self.scopes) - 1], self.counter)
        self.counter += 1
        state.set_extent(content_h, rect.h)
        var blocked = self.modal_layer >= 0 and self.layer != self.modal_layer
        var inside = rect.contains(self.mx, self.my) and not blocked
        if self.scroll_drag == id:
            if self.down and not self.cancelled:
                state.drag(self.scroll_last - self.my, self.time_ms)
                self.scroll_last = self.my
            else:
                state.release(self.time_ms)
                self.scroll_drag = -1
        elif self.down and self.scroll_drag < 0 and rect.contains(self.press_x, self.press_y) and not blocked:
            var dy = self.my - self.press_y
            if dy > self.scroll_slop or dy < -self.scroll_slop:
                self.scroll_drag = id
                self.active = -1  # the widget under the press lets go: no click
                state.drag(self.press_y - self.my, self.time_ms)
                self.scroll_last = self.my
        if inside and self.wheel != 0:
            state.wheel(self.wheel * 40)
        state.step(Float32(self.dt_ms))
        self.list.push_clip(rect)
        var visible = rect
        if len(self.clips) > 0:
            ref o = self.clips[len(self.clips) - 1]
            var x0 = max(o.x, rect.x)
            var y0 = max(o.y, rect.y)
            var x1 = min(o.x + o.w, rect.x + rect.w)
            var y1 = min(o.y + o.h, rect.y + rect.h)
            visible = Rect(x0, y0, max(Float32(0), x1 - x0), max(Float32(0), y1 - y0))
        self.clips.append(visible)
        return rect.y - state.pos

    def end_scroll(mut self):
        if len(self.clips) > 0:
            _ = self.clips.pop()
            self.list.pop_clip()

    def end_frame(mut self):
        """Append `popup` (open dropdown, tooltips, the dragged ghost) to `list`, so it is drawn over everything else."""
        self.list.extend(self.popup)
        self.popup = DrawList()

    def _to_popup(mut self, start: Int):
        """Move what was drawn into `list` from command `start` on to `popup`."""
        self.popup.take_from(self.list, start)

    def tabs(mut self, rect: Rect, labels: List[String], selected: Int, enabled: Bool = True) -> Int:
        """A row of tabs of equal width; returns the selected index. Click or Enter selects; arrow keys move focus between
        tabs. The selected tab has an accent bar under it."""
        var n = len(labels)
        var next = selected
        if n == 0:
            return -1
        var w = rect.w / Float32(n)
        for i in range(n):
            var r = Rect(rect.x + Float32(i) * w, rect.y, w, rect.h)
            var id = self._begin_widget(r, enabled)
            if self._clicked(id, r, enabled):
                next = i
            self._chrome(id, r, enabled)
            self.list.text(Rect(r.x + 6, r.y, r.w - 12, r.h), labels[i], self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        if next >= 0 and next < n:
            self.list.fill(Rect(rect.x + Float32(next) * w, rect.y + rect.h - 3, w, 3), self.theme.accent)
        return next

    def dropdown(mut self, rect: Rect, items: List[String], selected: Int, row_h: Float32 = 24, enabled: Bool = True) -> Int:
        """A closed box showing `items[selected]`; a click or Enter opens the list (below the box, above it when `screen`
        has no room below). The open list is modal: Up / Down move focus in it, Enter or a click picks a row and closes it,
        Escape or a press outside closes it unchanged; focus returns to the box. Returns the selected index."""
        var id = self._begin_widget(rect, enabled)
        var clicked = self._clicked(id, rect, enabled)
        var next = selected
        var label = items[selected] if selected >= 0 and selected < len(items) else String()
        self._chrome(id, rect, enabled)
        self.list.text(Rect(rect.x + 6, rect.y, rect.w - 24, rect.h), label, self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        self.list.fill(Rect(rect.x + rect.w - 14, rect.y + rect.h * 0.5 - 2, 8, 4), self.theme.border)
        var just_opened = False
        if clicked and self.dropdown_open != id and len(items) > 0:
            self.dropdown_open = id
            self.dropdown_prev_modal = self.modal_layer
            self.modal_layer = _DROPDOWN_LAYER
            self.focus = self.layer_id(_DROPDOWN_LAYER, selected if selected >= 0 else 0)
            just_opened = True
        if self.dropdown_open != id:
            return next
        var total = row_h * Float32(len(items))
        var y = rect.y + rect.h
        if self.screen.w > 0 and y + total > self.screen.y + self.screen.h and rect.y - total >= self.screen.y:
            y = rect.y - total
        var close = False
        var any_hot = False
        var start = len(self.list.cmds)
        self.begin_layer(_DROPDOWN_LAYER)
        for i in range(len(items)):
            var r = Rect(rect.x, y + Float32(i) * row_h, rect.w, row_h)
            var rid = self._begin_widget(r, True)
            if self.hot == rid:
                any_hot = True
            if self._clicked(rid, r, True) and not just_opened:
                next = i
                close = True
            self._chrome(rid, r, True)
            if i == next:
                self.list.fill(Rect(r.x, r.y, 3, r.h), self.theme.accent)
            self.list.text(Rect(r.x + 6, r.y, r.w - 12, r.h), items[i], self.theme.text, self.theme.font_size)
        self.end_layer()
        self._to_popup(start)
        if not just_opened and ((self.pressed() and not any_hot) or self.key == EditKey.escape):
            close = True
        if close:
            self.dropdown_open = -1
            self.modal_layer = self.dropdown_prev_modal
            self.focus = id
            self.active = -1
        return next

    def tooltip(mut self, id: Int, text: String, delay_ms: Float64 = 500, text_w: Float32 = -1):
        """Show `text` beside widget `id` (drawn this frame) once the pointer has rested on it, a touch has been held on
        it, or it has had keyboard focus, for `delay_ms`. `text_w` is the text's measured width (`FontMetrics.measure`);
        < 0 estimates 0.6 em a character."""
        var show = self.hover_ms(id) >= delay_ms or (self.focus == id and self.focus_seen == id and self.focus_for >= delay_ms)
        if not show:
            return
        var at = -1
        for i in range(len(self.ids)):
            if self.ids[i] == id:
                at = i
        if at < 0:
            return
        var r = self.rects[at]
        var tw = text_w if text_w >= 0 else Float32(len(decode_utf8(text))) * self.theme.font_size * 0.6
        var w = tw + 12
        var h = self.theme.font_size + 10
        var x = r.x
        var y = r.y + r.h + 4
        if self.screen.w > 0:
            if y + h > self.screen.y + self.screen.h:
                y = r.y - 4 - h
            if x + w > self.screen.x + self.screen.w:
                x = self.screen.x + self.screen.w - w
            if x < self.screen.x:
                x = self.screen.x
            if y < self.screen.y:
                y = self.screen.y
        var box = Rect(x, y, w, h)
        self.tooltip_rect = box
        self.popup.fill(box, self.theme.fill)
        self.popup.stroke(box, self.theme.border, 1)
        self.popup.text(Rect(x + 6, y, w - 12, h), text, self.theme.text, self.theme.font_size)

    def dragging(self) -> Bool:
        return self.drag_mode is not None

    def _end_drag(mut self, cancelled: Bool):
        if cancelled:
            self.drag_cancels += 1
        self.drag_mode = None
        self.drag_payload = -1
        self.drag_from = -1

    def drag_source(mut self, rect: Rect, payload: Int, label: String = String(), enabled: Bool = True) -> Bool:
        """Something that can be picked up, carrying `payload` (>= 0). Pointer or touch: press and move past `drag_slop`.
        Keys or gamepad: Enter picks it up, focus moves to a target, Enter there drops it; Enter on the source again puts
        it back. True while this source's payload is being carried."""
        var id = self._begin_widget(rect, enabled)
        if enabled:
            if self.pressed() and self.hot == id and self.drag_mode is None:
                self.drag_pending = id
                self.focus = id
            if self.drag_pending == id and self.down:
                var dx = self.mx - self.press_x
                var dy = self.my - self.press_y
                if dx * dx + dy * dy > self.drag_slop * self.drag_slop:
                    self.drag_mode = DragMode.pointer
                    self.drag_payload = payload
                    self.drag_from = id
                    self.drag_pending = -1
                    self.active = -1
            if self.focus == id and self.key == EditKey.enter:
                if self.drag_mode == DragMode.keys and self.drag_from == id:
                    self._end_drag(True)
                elif self.drag_mode is None:
                    self.drag_mode = DragMode.keys
                    self.drag_payload = payload
                    self.drag_from = id
        self._chrome(id, rect, enabled)
        if label.byte_length() > 0:
            self.list.text(Rect(rect.x + 6, rect.y, rect.w - 12, rect.h), label, self.theme.text if enabled else self.theme.text_disabled, self.theme.font_size)
        var carried = self.drag_from == id and self.drag_mode is not None
        if carried:
            self.list.stroke(rect, self.theme.accent, 2)
            if self.drag_mode == DragMode.pointer:
                var g = Rect(self.mx - rect.w * 0.5, self.my - rect.h * 0.5, rect.w, rect.h)
                self.popup.fill(g, Color(self.theme.fill.r, self.theme.fill.g, self.theme.fill.b, 0.8))
                self.popup.stroke(g, self.theme.accent, 2)
                if label.byte_length() > 0:
                    self.popup.text(Rect(g.x + 6, g.y, g.w - 12, g.h), label, self.theme.text, self.theme.font_size)
        return carried

    def drop_target(mut self, rect: Rect, enabled: Bool = True) -> Int:
        """A place to drop on: returns the payload dropped on it this frame, -1 otherwise."""
        var id = self._begin_widget(rect, enabled)
        var got = -1
        if enabled and self.drag_mode == DragMode.pointer and self.released() and self.hot == id:
            got = self.drag_payload
            self._end_drag(False)
        elif enabled and self.drag_mode == DragMode.keys and self.focus == id and self.key == EditKey.enter and self.drag_from != id:
            got = self.drag_payload
            self._end_drag(False)
        if enabled and self.pressed() and self.hot == id:
            self.focus = id
        self._chrome(id, rect, enabled)
        if enabled and self.drag_mode is not None and (self.hot == id or self.focus == id):
            self.list.stroke(rect, self.theme.accent, 2)
        return got

    def label(mut self, rect: Rect, text: String):
        self.counter += 1
        if self.skin and rect.h > 0 and self.text_width(text) <= rect.w:
            var ink = Color(copy=self.theme.text)
            self.text_in(rect, text, self.theme.font_size, ink)
            return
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
