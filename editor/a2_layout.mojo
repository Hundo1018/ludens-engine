"""Where the A2 editor's controls sit on a phone held in landscape (plan step 3; the boards are 844 x 390 dp).

`A2Layout(width, height, px_per_dp, insets, panel_open)` places every control of this step in window pixels, from
sizes in dp (`px_per_dp` window pixels per dp: the web shell's devicePixelRatio, Android's density / 160):

- the rail at the left edge, inside the safe area (the camera cut-out): 選取, 畫筆, 框選, 復原, 重做, 試玩, one under
  the other, `TARGET_DP` tall and as wide as the rail (試玩 square), `RAIL_PITCH_DP` apart; the first one goes up to the
  window's edge, as every control of the top row does, so that all of them are in one line. A window too short for six
  (less than 366 dp) shrinks the pitch, then the buttons, down to `MIN_TARGET_DP` (Android's 48 dp). Below 318 dp (a
  phone browser's bars leave about 280 of 360 dp) the last ones, 試玩 first of all, start the top row; `fits` is False
  when there is no room there either;
- the top row right of the rail (step 3b): 顯示與鎖定 (the eye), 更多, the status chip and, while playing, 暫停 (`TOP_*`),
  side by side on one `bar` that joins the rail and the window's top edge.
  Where the row does not fit between the rail and the panel or the strip, items are left out in the order 暫停, status,
  the eye; 更多 goes last;
- the panel along the right edge when it is open (`panel_dp` wide: `PANEL_W_DP` for the tabs, more for the editing pages, the three tabs and a close button on its top row,
  the tab's content under them);
- the asset strip along the right edge when `strip_open` (step 3b; the editor opens it when no panel, list or menu is
  open and it is not hidden): `STRIP_COUNT` buttons one under the other, sized like the rail's;
- `handles`, with something selected: 移動, 旋轉, 縮放 side by side at the scene's bottom edge, by the rail, clear of its middle; a window
  without room for three of `MIN_TARGET_DP` under the top row has none;
- `scene`: what is left, where the world shows and the camera gestures work.

`mirror` (left-hand mode) puts everything the other way round: the rail at the right edge, the strip and the panel at
the left; every rect is the right-hand one reflected, laid out against the reflected safe area.

A window taller than wide is `portrait`: the editor then places nothing and shows only "請轉成橫向" (`notice`).

`hit(x, y)` says whether the scene or a control is under a window pixel (a `UiHit`). A finger that goes down on
a control belongs to the controls until it lifts; anywhere else it belongs to the scene (editor/editor_mode.mojo).
The rail, the top row, the strip, the tabs, the close button and the timeline are drawn by the page, from these places
(editor/bars.mojo).
Nothing here depends on the world, so tests/editor_layout.mojo can lay out any window size without a module."""
from ui.geom import Insets, Rect

comptime TARGET_DP = Float32(56)  # the boards' smallest target
comptime MIN_TARGET_DP = Float32(48)  # Android's minimum touch target
comptime RAIL_W_DP = Float32(76)
comptime RAIL_PAD_DP = Float32(10)
comptime RAIL_PITCH_DP = Float32(60)
comptime EDGE_DP = Float32(6)  # space above the first control
comptime GAP_DP = Float32(8)
comptime STATUS_W_DP = Float32(128)
comptime STRIP_W_DP = Float32(76)
comptime PANEL_W_DP = Float32(347)
comptime SHEET_W_DP = Float32(428)  # the event sheet and the dialogue
comptime BOARD_W_DP = Float32(544)  # a state machine or a node graph
comptime TAB_PITCH_DP = Float32(57)
comptime CONTENT_TOP_DP = Float32(70)
comptime NOTICE_W_DP = Float32(300)
comptime HANDLE_W_DP = Float32(64)  # 移動, 旋轉, 縮放: as wide as this where the scene has the room
comptime ROW_DP = Float32(56)  # a list row (the hit list, the entity list)

comptime RAIL_COUNT = 6
comptime TAB_COUNT = 3
comptime TOP_COUNT = 4
comptime STRIP_COUNT = 6  # five assets and 匯入
comptime HANDLE_COUNT = 3
comptime RAIL_SELECT = 0
comptime RAIL_BRUSH = 1
comptime RAIL_MARQUEE = 2
comptime RAIL_UNDO = 3
comptime RAIL_REDO = 4
comptime RAIL_PLAY = 5
comptime TOP_FILTER = 0
comptime TOP_FREEZE = 1
comptime TOP_STATUS = 2
comptime TOP_MORE = 3


enum Tab(Equatable, ImplicitlyCopyable, Writable):
    """The panel's tabs, in the order of `A2Layout.tabs`."""

    case props
    case entities
    case assets

    def code(self) -> Int:
        """The tab's place in `A2Layout.tabs`, and the number `state()` prints."""
        match self:
            case .props:
                return 0
            case .entities:
                return 1
            case .assets:
                return 2


enum Tool(Equatable, ImplicitlyCopyable, Writable):
    """What a finger on the scene does."""

    case select
    case brush  # places the asset of the strip
    case marquee  # draws a box, selects what it holds

    def code(self) -> Int:
        """The rail button that picks the tool, and the number `state()` prints."""
        match self:
            case .select:
                return RAIL_SELECT
            case .brush:
                return RAIL_BRUSH
            case .marquee:
                return RAIL_MARQUEE


enum UiHit(Equatable, ImplicitlyCopyable, Writable):
    """What is under a window pixel."""

    case scene  # no control: the world
    case panel  # a control: the rail, the bar, the strip, the panel, the timeline or a menu; the page draws most of them


def _in(r: Rect, x: Float32, y: Float32) -> Bool:
    return r.w > 0 and r.h > 0 and x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h


def _flip(r: Rect, width: Float32) -> Rect:
    """`r` reflected across the window's vertical middle."""
    return Rect(width - r.x - r.w, r.y, r.w, r.h)


def _column(top: Float32, height: Float32, x: Float32, col_w: Float32, k: Float32, count: Int, mut out: List[Rect]) -> Float32:
    """`count` buttons one under the other, as wide as their column (`col_w`) from `top`, `height` tall: `TARGET_DP` tall
    and `RAIL_PITCH_DP` apart, the pitch then the height shrunk to fit, never under `MIN_TARGET_DP`; the first also takes
    the `EDGE_DP` above it; a button that does not fit gets w = 0. Returns the height."""
    var avail = height - EDGE_DP * k
    var pitch = min(RAIL_PITCH_DP * k, avail / Float32(count))
    var side = min(TARGET_DP * k, pitch - 4 * k)
    if side < MIN_TARGET_DP * k:
        side = MIN_TARGET_DP * k
        pitch = side + 4 * k
    for i in range(count):
        var by = top + EDGE_DP * k + Float32(i) * pitch
        if by + side > top + height + Float32(0.001):
            out.append(Rect(x, by, 0, 0))
        elif i == 0:
            out.append(Rect(x, top, col_w, by - top + side))
        else:
            out.append(Rect(x, by, col_w, side))
    return side


struct A2Layout(Copyable, Movable):
    var width: Float32  # window pixels
    var height: Float32
    var k: Float32  # window pixels per dp
    var portrait: Bool
    var fits: Bool  # every rail button is inside the window, in the rail or in the top row
    var target: Float32  # the height of a rail button, window pixels
    var safe: Rect
    var rail: Rect
    var rail_buttons: List[Rect]  # RAIL_COUNT; the ones the rail has no room for are in the top row, or have w = 0
    var status: Rect  # the chip, = top[TOP_STATUS]
    var top: List[Rect]  # TOP_COUNT; an item left out has w = 0
    var bar: Rect  # behind the top row, from the window's top edge; w = 0: the row is empty
    var panel: Rect  # w = 0: closed
    var strip: Rect  # w = 0: closed
    var strip_buttons: List[Rect]  # STRIP_COUNT when open
    var mirror: Bool
    var tabs: List[Rect]
    var close: Rect
    var content: Rect
    var scene: Rect
    var notice: Rect  # portrait only
    var handles: Rect  # w = 0 without a selection
    var handle_buttons: List[Rect]
    var timeline: Rect  # while playing: the play frames along the scene's bottom edge; w = 0 otherwise

    def __init__(out self, width: Float32, height: Float32, px_per_dp: Float32, insets: Insets, panel_open: Bool,
                 strip_open: Bool = False, mirror: Bool = False, playing: Bool = False, panel_dp: Float32 = PANEL_W_DP, handles: Bool = False):
        self.width = max(width, Float32(0))
        self.height = max(height, Float32(0))
        self.k = px_per_dp if px_per_dp > 0 else Float32(1)
        self.portrait = self.height > self.width
        self.fits = True
        self.target = TARGET_DP * self.k
        var l = max(insets.right if mirror else insets.left, Float32(0))  # mirrored: laid out right-handed, then flipped
        var t = max(insets.top, Float32(0))
        var r = max(insets.left if mirror else insets.right, Float32(0))
        var b = max(insets.bottom, Float32(0))
        self.safe = Rect(l, t, max(self.width - l - r, Float32(0)), max(self.height - t - b, Float32(0)))
        self.rail = Rect(0, 0, 0, 0)
        self.rail_buttons = List[Rect]()
        self.status = Rect(0, 0, 0, 0)
        self.top = List[Rect]()
        self.bar = Rect(0, 0, 0, 0)
        self.panel = Rect(0, 0, 0, 0)
        self.strip = Rect(0, 0, 0, 0)
        self.strip_buttons = List[Rect]()
        self.mirror = mirror
        self.tabs = List[Rect]()
        self.close = Rect(0, 0, 0, 0)
        self.content = Rect(0, 0, 0, 0)
        self.scene = Rect(0, 0, self.width, self.height)
        self.notice = Rect(0, 0, 0, 0)
        self.handles = Rect(0, 0, 0, 0)
        self.handle_buttons = List[Rect]()
        self.timeline = Rect(0, 0, 0, 0)
        if self.portrait or self.width == 0:
            var nw = min(NOTICE_W_DP * self.k, self.width)
            var nh = TARGET_DP * 2 * self.k
            self.notice = Rect((self.width - nw) / 2, (self.height - nh) / 2, nw, nh)
            self.scene = Rect(0, 0, 0, 0)
            self.fits = self.width > 0
            return
        var k = self.k
        # the rail: full height (its background reaches the window's edges), buttons inside the safe area
        self.rail = Rect(0, 0, self.safe.x + RAIL_W_DP * k, self.height)
        self.target = _column(self.safe.y, self.safe.h, self.safe.x, RAIL_W_DP * k, k, RAIL_COUNT, self.rail_buttons)
        ref go = self.rail_buttons[RAIL_PLAY]
        if go.w > 0:  # an action, not a tool: a square button with the rail around it
            go = Rect(go.x + (go.w - go.h) / 2, go.y, go.h, go.h)
        var right = self.safe.x + self.safe.w
        var x0 = self.rail.w + GAP_DP * k
        if panel_open:
            var pw = min(panel_dp * k + (self.width - right), self.width - x0)
            if pw >= self.width - x0:  # a page that takes the whole window leaves no strip of scene beside the rail
                pw = self.width - self.rail.w
            self.panel = Rect(self.width - pw, 0, pw, self.height)
            var px = self.panel.x + 10 * k  # in line with the content below
            var th = (EDGE_DP + TARGET_DP) * k
            for i in range(TAB_COUNT):
                self.tabs.append(Rect(px + Float32(i) * TAB_PITCH_DP * k, self.safe.y, TARGET_DP * k, th))
            self.close = Rect(max(px + Float32(TAB_COUNT) * TAB_PITCH_DP * k, right - 60 * k), self.safe.y, TARGET_DP * k, th)
            var cx = self.panel.x + 10 * k
            var cy = self.safe.y + CONTENT_TOP_DP * k
            self.content = Rect(cx, cy, max(right - cx - 10 * k, Float32(0)), max(min(self.safe.y + self.safe.h, self.height - EDGE_DP * k) - cy, Float32(0)))
        elif strip_open:
            var sw = min(STRIP_W_DP * k + (self.width - right), self.width - x0)
            self.strip = Rect(self.width - sw, 0, sw, self.height)
            _ = _column(self.safe.y, self.safe.h, self.strip.x, right - self.strip.x, k, STRIP_COUNT, self.strip_buttons)
        var scene_right = self.width
        if self.panel.w > 0:
            scene_right = self.panel.x
        elif self.strip.w > 0:
            scene_right = self.strip.x
        self.scene = Rect(self.rail.w, 0, max(scene_right - self.rail.w, Float32(0)), self.height)
        # the top row starts with the rail's buttons that do not fit; without room for all of them, 試玩 is the last to go
        var tx = self.rail.w
        var bar_h = (EDGE_DP + TARGET_DP) * k
        var avail_w = scene_right - tx - GAP_DP * k
        var slot = TARGET_DP * k
        var tall = self.safe.h >= bar_h
        var moved = List[Int]()  # the rail's buttons that are up here
        for i in range(RAIL_COUNT):
            if self.rail_buttons[i].w > 0:
                continue
            if tall and tx - self.rail.w + Float32(RAIL_COUNT - i) * slot + 2 * GAP_DP * k <= avail_w:  # room for it and for those after it
                if i == RAIL_PLAY:  # the bar shows on every side of it
                    tx += GAP_DP * k
                    bar_h += EDGE_DP * k
                self.rail_buttons[i] = Rect(tx, self.safe.y + EDGE_DP * k, slot, slot)
                tx += slot + (GAP_DP * k if i == RAIL_PLAY else Float32(0))
                moved.append(i)
            else:
                self.fits = False
        for i in moved:
            if i != RAIL_PLAY:
                self.rail_buttons[i] = Rect(self.rail_buttons[i].x, self.safe.y, slot, bar_h)
        # then: drop items in this order until the rest fit between them and the panel or strip
        var widths: List[Float32] = [TARGET_DP, TARGET_DP, STATUS_W_DP, TARGET_DP]
        var keep: List[Bool] = [True, playing, True, True]
        avail_w -= tx - self.rail.w
        var order: List[Int] = [TOP_FREEZE, TOP_STATUS, TOP_FILTER, TOP_MORE]
        for d in range(len(order) + 1):
            var need = Float32(0)
            for i in range(TOP_COUNT):
                if keep[i]:
                    need += widths[i] * k
            if need <= avail_w or d == len(order):
                break
            keep[order[d]] = False
        self.top = List[Rect](length=TOP_COUNT, fill=Rect(0, 0, 0, 0))
        var place: List[Int] = [TOP_FILTER, TOP_MORE, TOP_STATUS, TOP_FREEZE]  # 暫停 last: nothing moves when play starts
        for i in place:
            if keep[i]:
                self.top[i] = Rect(tx, self.safe.y, widths[i] * k, bar_h)
                tx += widths[i] * k
        self.status = self.top[TOP_STATUS]
        if tx > self.rail.w:
            self.bar = Rect(self.rail.w, 0, tx - self.rail.w, self.safe.y + bar_h)
        if playing:
            var tl = x0
            var tr = min(scene_right, self.safe.x + self.safe.w) - GAP_DP * k
            var th = TARGET_DP * k
            self.timeline = Rect(tl, self.safe.y + self.safe.h - th - EDGE_DP * k, max(tr - tl, Float32(0)), th)
        if handles:
            var left = max(self.scene.x, self.safe.x) + GAP_DP * k
            var room = min(scene_right, right) - GAP_DP * k - left
            var each = min(HANDLE_W_DP * k, room / HANDLE_COUNT)
            var th = MIN_TARGET_DP * k
            var ty = self.safe.y + self.safe.h - th - GAP_DP * k
            if each >= MIN_TARGET_DP * k and ty >= self.safe.y + bar_h + GAP_DP * k:
                self.handles = Rect(left, ty, each * HANDLE_COUNT, th)
                for i in range(HANDLE_COUNT):
                    self.handle_buttons.append(Rect(self.handles.x + Float32(i) * each, ty, each, th))
        if mirror:
            var w = self.width
            self.safe = _flip(self.safe, w)
            self.rail = _flip(self.rail, w)
            for i in range(len(self.rail_buttons)):
                self.rail_buttons[i] = _flip(self.rail_buttons[i], w)
            for i in range(len(self.top)):
                self.top[i] = _flip(self.top[i], w)
            self.status = _flip(self.status, w)
            self.bar = _flip(self.bar, w)
            self.panel = _flip(self.panel, w)
            for i in range(len(self.tabs)):
                self.tabs[i] = _flip(self.tabs[i], w)
            self.close = _flip(self.close, w)
            self.content = _flip(self.content, w)
            self.strip = _flip(self.strip, w)
            for i in range(len(self.strip_buttons)):
                self.strip_buttons[i] = _flip(self.strip_buttons[i], w)
            self.scene = _flip(self.scene, w)
            self.timeline = _flip(self.timeline, w)
            self.handles = _flip(self.handles, w)
            for i in range(len(self.handle_buttons)):
                self.handle_buttons[i] = _flip(self.handle_buttons[i], w)

    def dp(self, v: Float32) -> Float32:
        """`v` dp in window pixels."""
        return v * self.k

    def hit(self, x: Float32, y: Float32, popup: Rect = Rect(0, 0, 0, 0)) -> UiHit:
        """What is under window pixel (x, y); `popup` is where a menu is open. In portrait only the scene."""
        if self.portrait:
            return UiHit.scene
        for r in [popup, self.rail, self.bar, self.strip, self.timeline, self.handles, self.panel]:
            if _in(r, x, y):
                return UiHit.panel
        return UiHit.scene

    def popup_at(self, x: Float32, y: Float32, rows: Int, width_dp: Float32 = 300) -> Rect:
        """A list of `rows` rows (`ROW_DP`, at most what fits) next to the finger at (x, y): to its right, or to its left
        when that side has no room, inside the scene and the safe area; over a page that leaves no scene, beside the tools."""
        var k = self.k
        var room = self.scene
        if room.w <= 0:
            var left = self.safe.x if self.mirror else self.rail.x + self.rail.w
            room = Rect(left, 0, max((self.rail.x if self.mirror else self.safe.x + self.safe.w) - left, Float32(0)), self.height)
        var w = min(width_dp * k, room.w)
        var n = max(rows, 1)
        var top = self.safe.y + EDGE_DP * k
        var bottom = self.safe.y + self.safe.h
        var fit = max(Int((bottom - top - 16 * k) / (ROW_DP * k)), 1)
        var h = Float32(min(n, fit)) * ROW_DP * k + 16 * k
        var px = x + 24 * k
        if px + w > room.x + room.w:
            px = x - 24 * k - w
        px = max(min(px, room.x + room.w - w), room.x)
        var py = min(max(y - h / 2, top), max(bottom - h, top))
        return Rect(px, py, w, h)

    def corner_menu(self, width_dp: Float32, height_dp: Float32) -> Rect:
        """A menu in the corner of the tools and the top row, over them where the window is too small for it beside them."""
        var k = self.k
        var w = min(width_dp * k, self.safe.w - 16 * k)
        var left = self.safe.x + 8 * k
        var x = min(max(self.rail.x - w if self.mirror else self.rail.x + self.rail.w, left), max(self.safe.x + self.safe.w - 8 * k - w, left))
        return Rect(x, self.bar.h, w, min(height_dp * k, self.safe.y + self.safe.h - self.bar.h - 6 * k))

    def scene_share(self) -> Float32:
        """The part of the window the scene shows in (0 .. 1); the rail's strip counts as covered."""
        if self.width <= 0 or self.height <= 0:
            return 0
        return (self.scene.w * self.scene.h) / (self.width * self.height)
