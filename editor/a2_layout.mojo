"""Where the A2 editor's controls sit on a phone held in landscape (plan step 3; the boards are 844 x 390 dp).

`A2Layout(width, height, px_per_dp, insets, panel_open)` places every control of this step in window pixels, from
sizes in dp (`px_per_dp` window pixels per dp: the web shell's devicePixelRatio, Android's density / 160):

- the rail at the left edge, inside the safe area (the camera cut-out): 選取, 畫筆, 框選, 復原, 重做, 試玩, one under
  the other, `TARGET_DP` square, `RAIL_PITCH_DP` apart. A window too short for six (less than 366 dp) shrinks the pitch,
  then the buttons, down to `MIN_TARGET_DP` (Android's 48 dp); below that `fits` is False and the last ones fall off;
- the status chip right of the rail, at the top;
- the panel along the right edge when it is open (`PANEL_W_DP` wide, the five tabs and a close button on its top row,
  the tab's content under them);
- `scene`: what is left, where the world shows and the camera gestures work.

A window taller than wide is `portrait`: the editor then places nothing and shows only "請轉成橫向" (`notice`).

`hit(x, y)` names the control under a window pixel (`HIT_*`, `HIT_RAIL + i`, `HIT_TAB + i`). A finger that goes down on
a control belongs to the controls until it lifts; anywhere else it belongs to the scene (editor/editor_mode.mojo).
Nothing here depends on the world, so tests/editor_layout.mojo can lay out any window size without a module."""
from ui.geom import Insets, Rect

comptime TARGET_DP = Float32(56)  # the boards' smallest target
comptime MIN_TARGET_DP = Float32(48)  # Android's minimum touch target
comptime RAIL_W_DP = Float32(76)
comptime RAIL_PAD_DP = Float32(10)
comptime RAIL_PITCH_DP = Float32(60)
comptime EDGE_DP = Float32(6)  # space above the first control
comptime GAP_DP = Float32(8)
comptime STATUS_W_DP = Float32(150)
comptime PANEL_W_DP = Float32(347)
comptime TAB_PITCH_DP = Float32(57)
comptime CONTENT_TOP_DP = Float32(70)
comptime NOTICE_W_DP = Float32(300)
comptime ROW_DP = Float32(56)  # a list row (the hit list, the entity list)

comptime RAIL_COUNT = 6
comptime TAB_COUNT = 5
comptime RAIL_SELECT = 0
comptime RAIL_BRUSH = 1
comptime RAIL_MARQUEE = 2
comptime RAIL_UNDO = 3
comptime RAIL_REDO = 4
comptime RAIL_PLAY = 5
comptime TAB_PROPS = 0
comptime TAB_ENTITIES = 1
comptime TAB_ASSETS = 2
comptime TAB_CHANGES = 3
comptime TAB_LAYERS = 4

comptime HIT_NONE = -1  # the scene
comptime HIT_STATUS = 1
comptime HIT_CLOSE = 2
comptime HIT_PANEL = 3  # the panel's content area
comptime HIT_POPUP = 4  # an open popup (the hit list): editor_mode places it, `hit` is told with `popup`
comptime HIT_RAIL = 10  # + the button's index
comptime HIT_TAB = 20  # + the tab's index


def _in(r: Rect, x: Float32, y: Float32) -> Bool:
    return r.w > 0 and r.h > 0 and x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h


struct A2Layout(Copyable, Movable):
    var width: Float32  # window pixels
    var height: Float32
    var k: Float32  # window pixels per dp
    var portrait: Bool
    var fits: Bool  # every rail button is inside the window
    var target: Float32  # the side of a rail button, window pixels
    var safe: Rect
    var rail: Rect
    var rail_buttons: List[Rect]  # RAIL_COUNT; a button that does not fit has w = 0
    var status: Rect
    var panel: Rect  # w = 0: closed
    var tabs: List[Rect]
    var close: Rect
    var content: Rect
    var scene: Rect
    var notice: Rect  # portrait only

    def __init__(out self, width: Float32, height: Float32, px_per_dp: Float32, insets: Insets, panel_open: Bool):
        self.width = max(width, Float32(0))
        self.height = max(height, Float32(0))
        self.k = px_per_dp if px_per_dp > 0 else Float32(1)
        self.portrait = self.height > self.width
        self.fits = True
        self.target = TARGET_DP * self.k
        var l = max(insets.left, Float32(0))
        var t = max(insets.top, Float32(0))
        var r = max(insets.right, Float32(0))
        var b = max(insets.bottom, Float32(0))
        self.safe = Rect(l, t, max(self.width - l - r, Float32(0)), max(self.height - t - b, Float32(0)))
        self.rail = Rect(0, 0, 0, 0)
        self.rail_buttons = List[Rect]()
        self.status = Rect(0, 0, 0, 0)
        self.panel = Rect(0, 0, 0, 0)
        self.tabs = List[Rect]()
        self.close = Rect(0, 0, 0, 0)
        self.content = Rect(0, 0, 0, 0)
        self.scene = Rect(0, 0, self.width, self.height)
        self.notice = Rect(0, 0, 0, 0)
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
        var avail = self.safe.h - EDGE_DP * k
        var pitch = min(RAIL_PITCH_DP * k, avail / Float32(RAIL_COUNT))
        var side = min(TARGET_DP * k, pitch - 4 * k)
        if side < MIN_TARGET_DP * k:
            side = MIN_TARGET_DP * k
            pitch = side + 4 * k
        self.target = side
        var bx = self.safe.x + (RAIL_W_DP * k - side) / 2
        for i in range(RAIL_COUNT):
            var by = self.safe.y + EDGE_DP * k + Float32(i) * pitch
            if by + side > self.safe.y + self.safe.h + Float32(0.001):
                self.fits = False
                self.rail_buttons.append(Rect(bx, by, 0, 0))
            else:
                self.rail_buttons.append(Rect(bx, by, side, side))
        var right = self.safe.x + self.safe.w
        var x0 = self.rail.w + GAP_DP * k
        if panel_open:
            var pw = min(PANEL_W_DP * k + (self.width - right), self.width - x0)
            self.panel = Rect(self.width - pw, 0, pw, self.height)
            var px = self.panel.x + 2 * k
            var ty = self.safe.y + EDGE_DP * k
            for i in range(TAB_COUNT):
                self.tabs.append(Rect(px + Float32(i) * TAB_PITCH_DP * k, ty, TARGET_DP * k, TARGET_DP * k))
            self.close = Rect(px + Float32(TAB_COUNT) * TAB_PITCH_DP * k, ty, TARGET_DP * k, TARGET_DP * k)
            var cx = self.panel.x + 10 * k
            var cy = self.safe.y + CONTENT_TOP_DP * k
            self.content = Rect(cx, cy, max(right - cx - 10 * k, Float32(0)), max(self.safe.y + self.safe.h - cy, Float32(0)))
        var scene_right = self.panel.x if self.panel.w > 0 else self.width
        self.scene = Rect(self.rail.w, 0, max(scene_right - self.rail.w, Float32(0)), self.height)
        var sw = min(STATUS_W_DP * k, max(scene_right - x0 - GAP_DP * k, Float32(0)))
        if sw < MIN_TARGET_DP * k:
            sw = 0  # no room between the rail and the panel: no chip
        self.status = Rect(x0, self.safe.y + EDGE_DP * k, sw, TARGET_DP * k)

    def dp(self, v: Float32) -> Float32:
        """`v` dp in window pixels."""
        return v * self.k

    def hit(self, x: Float32, y: Float32, popup: Rect = Rect(0, 0, 0, 0)) -> Int:
        """The control under window pixel (x, y): `HIT_POPUP` inside `popup` first, then the rail, its buttons, the
        status chip, the tabs, the close button and the panel; `HIT_NONE` for the scene (and everything in portrait)."""
        if self.portrait:
            return HIT_NONE
        if _in(popup, x, y):
            return HIT_POPUP
        for i in range(len(self.rail_buttons)):
            if _in(self.rail_buttons[i], x, y):
                return HIT_RAIL + i
        if _in(self.rail, x, y):
            return HIT_PANEL  # the rail's background: a control area, not the scene
        if _in(self.status, x, y):
            return HIT_STATUS
        for i in range(len(self.tabs)):
            if _in(self.tabs[i], x, y):
                return HIT_TAB + i
        if _in(self.close, x, y):
            return HIT_CLOSE
        if _in(self.panel, x, y):
            return HIT_PANEL
        return HIT_NONE

    def popup_at(self, x: Float32, y: Float32, rows: Int, width_dp: Float32 = 300) -> Rect:
        """A list of `rows` rows (`ROW_DP`, at most what fits) next to the finger at (x, y): to its right, or to its left
        when that side has no room, inside the scene and the safe area."""
        var k = self.k
        var w = min(width_dp * k, self.scene.w)
        var n = max(rows, 1)
        var top = self.safe.y + EDGE_DP * k
        var bottom = self.safe.y + self.safe.h
        var fit = max(Int((bottom - top - 16 * k) / (ROW_DP * k)), 1)
        var h = Float32(min(n, fit)) * ROW_DP * k + 16 * k
        var px = x + 24 * k
        if px + w > self.scene.x + self.scene.w:
            px = x - 24 * k - w
        px = max(px, self.scene.x)
        var py = min(max(y - h / 2, top), max(bottom - h, top))
        return Rect(px, py, w, h)

    def scene_share(self) -> Float32:
        """The part of the window the scene shows in (0 .. 1); the rail's strip counts as covered."""
        if self.width <= 0 or self.height <= 0:
            return 0
        return (self.scene.w * self.scene.h) / (self.width * self.height)
