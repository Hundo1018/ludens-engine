"""Text legibility and fit of a finished HUD (issue #215, the Steam Deck check): every text of a `DrawList` is at least a
given height on screen and its ink stays inside the screen.

Valve's Steam Deck review asks that the smallest text be at least 9 px tall at 1280x800 and recommends 12 px
(Steamworks "Steam Deck compatibility review", Text legibility). `legibility(dl, metrics, w, h)` takes the cap height
(the height of a capital letter: `FontMetrics.cap_height` scaled to the text's size) as a text's height, the strictest
reading for Latin text; a font without heights (a v1 `.lfont`) falls back to 0.7 em. It returns a `Legibility` with the
smallest height found and one line per problem:

    `text "Jumps: 3" is 7.4 px tall (cap height), under 9`
    `text "Paused" ink 1240..1302 x 20..44 leaves the 1280x800 screen`
    `fill 1200..1320 x 0..40 leaves the 1280x800 screen`

A text's ink is the glyphs' outline wrapped to the text's rect width (`FontMetrics.ink_bounds`), not its rect, so a rect
wider than the text does not count. Standard library only."""
from ui.draw import DrawList
from ui.sdf_font import FontMetrics

comptime DECK_W: Float32 = 1280
comptime DECK_H: Float32 = 800
comptime DECK_MIN_PX: Float32 = 9  # Valve's floor
comptime DECK_GOOD_PX: Float32 = 12  # Valve's recommendation


struct Legibility(Copyable, Movable):
    var problems: List[String]
    var smallest_px: Float32  # the smallest text height found; 0 when there is no text
    var texts: Int

    def __init__(out self):
        self.problems = List[String]()
        self.smallest_px = 0
        self.texts = 0

    def ok(self) -> Bool:
        return len(self.problems) == 0


def _r1(v: Float32) -> String:
    var t = Int(v * 10 + (Float32(0.5) if v >= 0 else Float32(-0.5)))
    var s = String("-") if t < 0 else String()
    t = abs(t)
    return s + String(t // 10) + "." + String(t % 10)


def _span(x0: Float32, x1: Float32, y0: Float32, y1: Float32) -> String:
    return String(Int(x0)) + ".." + String(Int(x1)) + " x " + String(Int(y0)) + ".." + String(Int(y1))


def text_px(metrics: FontMetrics, size: Float32) -> Float32:
    """The on-screen height of a capital letter of text drawn at `size` pixels per em."""
    var cap = metrics.cap_height if metrics.cap_height > 0 else metrics.em * 0.7
    return cap * size / metrics.em


def legibility(dl: DrawList, metrics: FontMetrics, w: Float32, h: Float32, min_px: Float32 = DECK_MIN_PX) -> Legibility:
    var out = Legibility()
    var screen = String(Int(w)) + "x" + String(Int(h))
    for i in range(len(dl.cmds)):
        ref cmd = dl.cmds[i]
        if case .fill(r, _) = cmd:
            if r.x < -0.5 or r.y < -0.5 or r.x + r.w > w + 0.5 or r.y + r.h > h + 0.5:
                out.problems.append("fill " + _span(r.x, r.x + r.w, r.y, r.y + r.h) + " leaves the " + screen + " screen")
            continue
        guard case .text(r, _, size, text, style) = cmd else:
            continue
        if text.byte_length() == 0:
            continue
        out.texts += 1
        var px = text_px(metrics, size)
        if out.texts == 1 or px < out.smallest_px:
            out.smallest_px = px
        if px < min_px:
            out.problems.append("text \"" + text + "\" is " + _r1(px) + " px tall (cap height), under " + _r1(min_px))
        var ink = metrics.ink_bounds(text, size, r.w, style.flags())
        if ink.w <= 0 or ink.h <= 0:
            continue
        var x0 = r.x + ink.x
        var y0 = r.y + ink.y
        var x1 = x0 + ink.w
        var y1 = y0 + ink.h
        if x0 < -0.5 or y0 < -0.5 or x1 > w + 0.5 or y1 > h + 0.5:
            out.problems.append("text \"" + text + "\" ink " + _span(x0, x1, y0, y1) + " leaves the " + screen + " screen")
    return out^
