"""How the A2 editor looks (#10): the design boards' colours, text sizes and button kinds, for `Ui.face`.

Every length is in dp and is multiplied by `k` (window pixels per dp); text sizes also by the player's text scale. The
colours are the boards' (`C` in their generator): four surface greys, one blue for what is on or starts play, a light
blue for the chosen tool, amber for warnings, and red, green and blue for the names of the axes.

    self.ui.face(r, "選取", tool_look(self.skin, IC_SELECT, on))
"""
from editor.icons import icon_id
from ui.draw import Color
from ui.immediate import Look, TextAlign, Theme

comptime BG = Color(0.0863, 0.0902, 0.1020, 1.0)  # #16171A: the rail and the strip
comptime SURF = Color(0.1373, 0.1451, 0.1608, 1.0)  # #232529: the panel and menus
comptime SURF2 = Color(0.1686, 0.1765, 0.1922, 1.0)  # #2B2D31: buttons and value cells on the panel
comptime SURF3 = Color(0.2275, 0.2392, 0.2667, 1.0)  # #3A3D44: the chosen tool, tab or row
comptime LINE2 = Color(0.2902, 0.3020, 0.3294, 1.0)  # #4A4D54: borders of menus and cards
comptime INK = Color(0.9255, 0.9294, 0.9333, 1.0)  # #ECEDEE
comptime MUTED = Color(0.7216, 0.7333, 0.7569, 1.0)  # #B8BBC1
comptime BLUE = Color(0.6118, 0.7608, 1.0, 1.0)  # #9CC2FF: the chosen tool's icon and label, links
comptime PRIMARY = Color(0.1843, 0.4353, 0.8392, 1.0)  # #2F6FD6: 試玩, the chosen part of a segmented control
comptime GLASS = Color(0.0863, 0.0902, 0.1020, 0.9)  # controls over the scene
comptime AMBER = Color(1.0, 0.7216, 0.4196, 1.0)  # #FFB86B: warnings
comptime RED = Color(1.0, 0.4784, 0.4392, 1.0)
comptime STOP = Color(0.7804, 0.2275, 0.2078, 1.0)  # 停止: the scene is playing
comptime GREEN = Color(0.4706, 0.8392, 0.5647, 1.0)
comptime AXIS_X = Color(1.0, 0.4549, 0.4392, 1.0)  # #FF7470: the names of x, y and z, as 3D editors colour the axes
comptime AXIS_Y = Color(0.5529, 0.8353, 0.3843, 1.0)  # #8DD562
comptime AXIS_Z = Color(0.4353, 0.6588, 1.0, 1.0)  # #6FA8FF

comptime TEXT_TOOL = Float32(11)  # under an icon
comptime TEXT_SMALL = Float32(12)  # captions, notes
comptime TEXT_BODY = Float32(14)
comptime TEXT_ROW = Float32(15)
comptime TEXT_VALUE = Float32(16)
comptime TEXT_TITLE = Float32(17)


def editor_theme() -> Theme:
    return Theme(SURF2, SURF3, SURF3, SURF, INK, MUTED, LINE2, BLUE, PRIMARY, TEXT_BODY)


struct Skin(Copyable, ImplicitlyCopyable, Movable):
    """The frame's scale: `k` for lengths, `t` for text."""
    var k: Float32
    var t: Float32

    def __init__(out self, k: Float32 = 1, text_scale: Float32 = 1):
        self.k = k
        self.t = k * max(text_scale, Float32(0.5))


def _look(s: Skin, icon: Optional[Int], icon_dp: Float32, size: Float32) -> Look:
    var l = Look()
    l.icon_px = icon_dp * s.k
    if case .some(ic) = icon:
        l.icon = icon_id(ic, l.icon_px)
    l.size = size * s.t
    l.note_size = TEXT_SMALL * s.t
    l.note_ink = MUTED
    l.ink = INK
    l.radius = 10 * s.k
    return l^


def tool_look(s: Skin, icon: Int, on: Bool = False, primary: Bool = False) -> Look:
    """The icon over its label: the rail, the tabs, the strip."""
    var l = _look(s, icon, 22, TEXT_TOOL)
    l.column = True
    l.radius = 14 * s.k
    if primary:
        l.fill = PRIMARY
        l.ink = Color(1, 1, 1, 1)
    elif on:
        l.fill = SURF3
        l.ink = BLUE
    return l^


def glass_look(s: Skin, icon: Int, on: Bool = False) -> Look:
    """A button over the scene."""
    var l = _look(s, icon, 22, 13)
    l.radius = 16 * s.k
    l.fill = SURF3 if on else GLASS
    if on:
        l.ink = BLUE
    return l^


def button_look(s: Skin, icon: Optional[Int] = None, on: Bool = False) -> Look:
    """A button on the panel; `on`: filled blue."""
    var l = _look(s, icon, 20, TEXT_BODY)
    l.fill = PRIMARY if on else SURF2
    if on:
        l.ink = Color(1, 1, 1, 1)
    return l^


def plain_look(s: Skin, icon: Optional[Int] = None) -> Look:
    """No background: close, a link."""
    var l = _look(s, icon, 22, TEXT_BODY)
    return l^


def row_look(s: Skin, icon: Optional[Int] = None, var note: String = String(), on: Bool = False) -> Look:
    """A menu or list row: icon and name at the left, a muted note at the right end."""
    var l = _look(s, icon, 20, TEXT_ROW)
    l.align = TextAlign.left
    l.note = note^
    l.pad = 14 * s.k
    if on:
        l.fill = SURF3
        l.bold = True
        l.ink = Color(1, 1, 1, 1)
    return l^


def card_look(s: Skin, var note: String = String(), on: Bool = False) -> Look:
    """A bordered card of two lines: the name, what it does under it."""
    var l = _look(s, None, 20, TEXT_ROW)
    l.align = TextAlign.left
    l.note = note^
    l.under = True
    l.bold = True
    l.pad = 14 * s.k
    l.fill = SURF2
    l.edge = BLUE if on else LINE2
    l.edge_px = (Float32(2) if on else Float32(1)) * s.k
    l.radius = 12 * s.k
    return l^


def axis_ink(axis: Int) -> Color:
    """The colour of the name of x (0), y (1) or z (2); any other value's name is muted."""
    return AXIS_X if axis == 0 else (AXIS_Y if axis == 1 else (AXIS_Z if axis == 2 else MUTED))


def cell_look(s: Skin, var caption: String) -> Look:
    """A value: its name small over the number."""
    var l = _look(s, None, 14, TEXT_VALUE)
    l.align = TextAlign.left
    l.note = caption^
    l.over = True
    l.bold = True
    l.pad = 12 * s.k
    l.fill = SURF2
    return l^


def segment_look(s: Skin, on: Bool) -> Look:
    """One choice of a segmented control (its dark track is drawn behind)."""
    var l = _look(s, None, 20, TEXT_BODY)
    if on:
        l.fill = PRIMARY
        l.ink = Color(1, 1, 1, 1)
        l.bold = True
    return l^
