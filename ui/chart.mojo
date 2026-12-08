"""Simple charts into a `DrawList` (ludens-engine #213): bars and a stepped line over values the caller gives, with the
mapping from values to pixels as its own function (`chart_points`) for a renderer that draws real lines. No axes, labels
or legend: a game adds what it needs with `DrawList.text`.

    bar_chart(dl, Rect(10, 10, 200, 80), fps_history, Color.rgb(0.3, 0.7, 1.0))
    step_chart(dl, Rect(10, 100, 200, 80), memory_mb, Color.rgb(1, 0.6, 0.2), lo=0, hi=512)

`lo` / `hi` fix the value range; when `hi <= lo` the range is the data's own minimum (or 0, whichever is lower) to maximum.
A value outside the range is drawn at the edge. Standard library and `ui` only.
"""
from ui.draw import Color, DrawList
from ui.geom import Rect


def value_range(values: List[Float32], lo: Float32, hi: Float32) -> Tuple[Float32, Float32]:
    if hi > lo:
        return (lo, hi)
    var a = Float32(0)
    var b = Float32(0)
    for i in range(len(values)):
        a = min(a, values[i])
        b = max(b, values[i])
    if b <= a:
        b = a + 1
    return (a, b)


def chart_points(rect: Rect, values: List[Float32], lo: Float32 = 0, hi: Float32 = 0) -> List[Tuple[Float32, Float32]]:
    """The pixel position of each value: x at the centre of its column, y from the bottom (lo) to the top (hi)."""
    var r = value_range(values, lo, hi)
    var out = List[Tuple[Float32, Float32]]()
    var n = len(values)
    if n == 0:
        return out^
    var cw = rect.w / Float32(n)
    for i in range(n):
        var t = (values[i] - r[0]) / (r[1] - r[0])
        t = Float32(0) if t < 0 else (Float32(1) if t > 1 else t)
        out.append((rect.x + (Float32(i) + 0.5) * cw, rect.y + rect.h - t * rect.h))
    return out^


def bar_chart(mut dl: DrawList, rect: Rect, values: List[Float32], c: Color, lo: Float32 = 0, hi: Float32 = 0, gap: Float32 = 1):
    """One bar per value from the zero line (or `lo` when the range is all above zero), `gap` pixels apart."""
    var n = len(values)
    if n == 0:
        return
    var r = value_range(values, lo, hi)
    var base = Float32(0) if (r[0] <= 0 and r[1] >= 0) else r[0]
    var y0 = rect.y + rect.h - (base - r[0]) / (r[1] - r[0]) * rect.h
    var pts = chart_points(rect, values, lo, hi)
    var cw = rect.w / Float32(n)
    for i in range(n):
        var y = pts[i][1]
        var top = y if y < y0 else y0
        var h = (y0 - y) if y < y0 else (y - y0)
        if h > 0:
            dl.fill(Rect(rect.x + Float32(i) * cw + gap * 0.5, top, cw - gap, h), c)


def step_chart(mut dl: DrawList, rect: Rect, values: List[Float32], c: Color, lo: Float32 = 0, hi: Float32 = 0, width: Float32 = 2):
    """A stepped line: a `width`-pixel horizontal run per value across its column, joined by vertical runs."""
    var pts = chart_points(rect, values, lo, hi)
    var n = len(pts)
    if n == 0:
        return
    var cw = rect.w / Float32(n)
    for i in range(n):
        var y = pts[i][1]
        dl.fill(Rect(rect.x + Float32(i) * cw, y - width * 0.5, cw, width), c)
        if i > 0:
            var py = pts[i - 1][1]
            var top = py if py < y else y
            var h = (y - py) if py < y else (py - y)
            if h > 0:
                dl.fill(Rect(rect.x + Float32(i) * cw - width * 0.5, top, width, h), c)
