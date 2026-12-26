"""How the editor writes JSON: for the page that draws its panels (`GameMode.page_panel`) and for `state()`, which tests and
scripts read. Each function gives one value as text; the reader is editor/json_lite.mojo. `fixed` is the text of a number."""
from ui.geom import Rect


def json_text(s: String) -> String:
    """`s` as a JSON string, which the reader gives back as it was. Byte by byte, so text that is not ASCII (the controls'
    Chinese labels) passes unchanged."""
    var out = List[UInt8]()
    out.append(34)
    for b in s.as_bytes():
        if b == 34 or b == 92:  # " and \
            out.append(92)
            out.append(b)
        elif b == 10:
            out.append(92)
            out.append(110)
        elif b < 32:  # as \u0009
            for c in "\\u00".as_bytes():
                out.append(c)
            var low = b & 15
            out.append(b // 16 + 48)
            out.append(low + 48 if low < 10 else low + 87)
        else:
            out.append(b)
    out.append(34)
    return String(StringSpan(unsafe_from_utf8=Span(out)))


def fixed(v: Float64) -> String:
    """`v` with two decimals, as the panel writes a number."""
    if not abs(v) < 1e12:  # nothing after the point is left of it; also NaN
        return String(v)
    var n = Int(abs(v) * 100.0 + 0.5)
    var f = n % 100
    return ("-" if v < 0 and n > 0 else "") + String(n // 100) + "." + ("0" if f < 10 else "") + String(f)


def json_number(x: Float64) -> String:
    """A number as JSON has it: no NaN and no infinity there, so both are null."""
    return String(x) if x - x == 0 else String("null")


def json_bool(v: Bool) -> String:
    return "true" if v else "false"


def json_rect(r: Rect) -> String:
    """`[x,y,w,h]`."""
    return "[" + String(r.x) + "," + String(r.y) + "," + String(r.w) + "," + String(r.h) + "]"


def json_rects(rs: List[Rect]) -> String:
    var out = String("[")
    for i in range(len(rs)):
        out += ("," if i > 0 else "") + json_rect(rs[i])
    return out + "]"
