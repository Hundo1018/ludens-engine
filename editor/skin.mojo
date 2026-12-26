"""How the A2 editor looks (#10), as far as the module draws it: the colours and sizes of the design boards that the panel's ground,
the marks in the scene and the messages use. The page's are in editor/web/panel.css.

Every length is in dp and is multiplied by `k` (window pixels per dp), a text size also by the player's text scale
(`Skin`). A box that stands alone has corners of `CORNER_DP`; what fills a bar, a list or a grid is square."""
from ui.draw import Color
from ui.immediate import Theme

comptime BG = Color(0.0863, 0.0902, 0.1020, 1.0)  # #16171A: a field, a plot, the window in portrait; the page's bars have it too
comptime SURF = Color(0.1373, 0.1451, 0.1608, 1.0)  # #232529: the panel and menus
comptime SURF2 = Color(0.1961, 0.2078, 0.2275, 1.0)  # #32353A: buttons and value cells on the panel
comptime SURF3 = Color(0.2275, 0.2392, 0.2667, 1.0)  # #3A3D44: the chosen tool, row, cell or part; lines
comptime LINE2 = Color(0.2902, 0.3020, 0.3294, 1.0)  # #4A4D54: borders of menus and cards
comptime INK = Color(0.9255, 0.9294, 0.9333, 1.0)  # #ECEDEE
comptime MUTED = Color(0.7216, 0.7333, 0.7569, 1.0)  # #B8BBC1
comptime BLUE = Color(0.6118, 0.7608, 1.0, 1.0)  # #9CC2FF: the icon and label of what is chosen, links
comptime PRIMARY = Color(0.1843, 0.4353, 0.8392, 1.0)  # #2F6FD6: a page's main button, never what is only chosen

comptime CORNER_DP = Float32(4)

comptime TEXT_BODY = Float32(14)


def editor_theme() -> Theme:
    return Theme(SURF2, SURF3, SURF3, SURF, INK, MUTED, LINE2, BLUE, PRIMARY, TEXT_BODY)


struct Skin(Copyable, ImplicitlyCopyable, Movable):
    """The frame's scale: `k` for lengths, `t` for text."""
    var k: Float32
    var t: Float32

    def __init__(out self, k: Float32 = 1, text_scale: Float32 = 1):
        self.k = k
        self.t = k * max(text_scale, Float32(0.5))
