"""Lines with markup, variables and effects: emphasis, colour, size, pauses, speed, a typewriter reveal, wave and shake
(ludens-engine #167).

Markup, in the text of a string table entry (so it survives translation as tags; `markup_problems` compares a
translation's tags and variables with the source's):

| markup | meaning |
|---|---|
| `[em]...[/em]` | the style's emphasis colour |
| `[color=#rrggbb]...[/color]` | a colour |
| `[size=1.5]...[/size]` | a size factor |
| `[wave]...[/wave]`, `[shake]...[/shake]` | motion on those characters (off with reduced motion) |
| `[speed=2]...[/speed]` | reveal speed factor |
| `[pause=400]` | the reveal waits 400 ms here |
| `{name}` | a variable's text |
| `{n:plural:key}` | `Localizer.plural(key, n)`: the form for the variable's number in the current locale |
| `{g:select:f=She,m=He,other=They}` | the form named by the variable's text (`other` when none matches) |
| `[[`, `{{` | a literal `[`, `{` |

`parse(text, vars, loc, style)` gives a `RichText`: one `RichGlyph` per code point with its colour, size factor, effects and
the millisecond at which the reveal shows it (`style.cps` characters a second times the speed factor, plus pauses).
`Typewriter` counts milliseconds on the fixed step (`advance(ms)`), `skip()` shows everything at once, `visible()` is
the number of glyphs shown. `layout(...)` wraps at spaces to a width with the font's advances, aligns runs of different
sizes on one baseline and appends `DrawList.text` runs: consecutive glyphs with the same colour and size and no motion
share a run; a glyph with wave or shake is its own run, moved by `effect_offset` (a sine for wave, a hash of glyph and
frame for shake, both 0 with `reduce_motion`, `Access.reduce_motion`).

An unknown tag or variable is drawn as written and counted in `RichText.unknown`, so a test can assert it is 0.
Standard library, ui/ and game/camera_shake.mojo's noise."""
from std.math import sin
from game.camera_shake import shake_noise
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.loc import Localizer
from ui.sdf_font import FontMetrics
from ui.text import decode_utf8

comptime FX_WAVE = 1
comptime FX_SHAKE = 2


struct RichStyle(Copyable, Movable):
    var color: Color
    var emphasis: Color
    var size: Float32  # em height in pixels
    var cps: Float32  # reveal: characters a second at speed 1
    var wave_px: Float32  # wave amplitude at size factor 1
    var wave_hz: Float32
    var shake_px: Float32

    def __init__(out self, size: Float32 = 20.0, cps: Float32 = 40.0):
        self.color = Color(1, 1, 1, 1)
        self.emphasis = Color(1.0, 0.85, 0.3, 1.0)
        self.size = size
        self.cps = cps
        self.wave_px = 3.0
        self.wave_hz = 1.5
        self.shake_px = 1.5


@fieldwise_init
struct RichGlyph(Copyable, Movable):
    var cp: Int
    var color: Color
    var scale: Float32
    var fx: Int  # FX_WAVE | FX_SHAKE
    var reveal_ms: Float32


struct RichText(Movable):
    var glyphs: List[RichGlyph]
    var end_ms: Float32  # when the last glyph shows
    var unknown: Int  # unknown tags and variables, drawn as written
    var plain: String  # the text without markup, variables filled

    def __init__(out self):
        self.glyphs = List[RichGlyph]()
        self.end_ms = 0
        self.unknown = 0
        self.plain = String()


struct Vars(Copyable, Movable):
    """Variables by name: text, and a number for plural forms."""
    var names: List[String]
    var texts: List[String]
    var numbers: List[Int]

    def __init__(out self):
        self.names = List[String]()
        self.texts = List[String]()
        self.numbers = List[Int]()

    def set(mut self, name: String, text: String):
        self._put(name, text, 0)

    def set_int(mut self, name: String, n: Int):
        self._put(name, String(n), n)

    def _put(mut self, name: String, text: String, n: Int):
        for i in range(len(self.names)):
            if self.names[i] == name:
                self.texts[i] = text
                self.numbers[i] = n
                return
        self.names.append(name)
        self.texts.append(text)
        self.numbers.append(n)

    def find(self, name: String) -> Optional[Int]:
        for i in range(len(self.names)):
            if self.names[i] == name:
                return i
        return None


def _hex(s: String) -> Optional[Int]:
    var v = 0
    for c in s.as_bytes():
        var d = Int(c)
        if d >= 48 and d <= 57:
            v = v * 16 + d - 48
        elif d >= 97 and d <= 102:
            v = v * 16 + d - 87
        elif d >= 65 and d <= 70:
            v = v * 16 + d - 55
        else:
            return None
    return v


def _num(s: String) -> Float32:
    """A non-negative decimal such as `1.5` or `400`; -1 when it is not one."""
    var v = Float32(0)
    var frac = Float32(0)
    var seen = False
    for c in s.as_bytes():
        var d = Int(c)
        if d == 46 and frac == 0:
            frac = 0.1
        elif d >= 48 and d <= 57:
            seen = True
            if frac == 0:
                v = v * 10 + Float32(d - 48)
            else:
                v += Float32(d - 48) * frac
                frac *= 0.1
        else:
            return -1
    return v if seen else -1


def _split(s: String, sep: String) -> List[String]:
    var out = List[String]()
    for p in s.split(sep):
        out.append(String(p))
    return out^


struct _State(Copyable, Movable):
    var colors: List[Color]
    var scales: List[Float32]
    var speeds: List[Float32]
    var wave: Int
    var shake: Int

    def __init__(out self, c: Color):
        self.colors = [c]
        self.scales = [Float32(1)]
        self.speeds = [Float32(1)]
        self.wave = 0
        self.shake = 0


def _emit(mut rt: RichText, text: String, st: _State, mut t: Float32, ms_per_char: Float32):
    for cp in decode_utf8(text):
        var fx = (FX_WAVE if st.wave > 0 else 0) | (FX_SHAKE if st.shake > 0 else 0)
        rt.glyphs.append(RichGlyph(cp.value, st.colors[len(st.colors) - 1], st.scales[len(st.scales) - 1], fx, t))
        if cp.value != 32 and cp.value != 10:
            t += ms_per_char / st.speeds[len(st.speeds) - 1]
    rt.plain += text


def _variable(body: String, vars: Vars, mut loc: Localizer, mut unknown: Int) -> String:
    var parts = _split(body, ":")
    guard case .some(v) = vars.find(parts[0]) else:
        unknown += 1
        return "{" + body + "}"
    if len(parts) == 1:
        return vars.texts[v]
    if len(parts) == 3 and parts[1] == "plural":
        return loc.plural(parts[2], vars.numbers[v])
    if len(parts) == 3 and parts[1] == "select":
        var other = String()
        for opt in _split(parts[2], ","):
            var kv = _split(opt, "=")
            if len(kv) != 2:
                continue
            if kv[0] == vars.texts[v]:
                return kv[1]
            if kv[0] == "other":
                other = kv[1]
        return other
    unknown += 1
    return "{" + body + "}"


def parse(text: String, vars: Vars, mut loc: Localizer, style: RichStyle) -> RichText:
    """The glyphs of `text` with markup applied and variables filled (see the module docstring)."""
    var rt = RichText()
    var st = _State(style.color)
    var t = Float32(0)
    var ms = Float32(1000) / (style.cps if style.cps > 0 else Float32(1e9))
    var b = text.as_bytes()
    var n = len(b)
    var i = 0
    var start = 0
    while i < n:
        var c = Int(b[i])
        if (c == 91 or c == 123) and i + 1 < n and Int(b[i + 1]) == c:  # [[ or {{
            _emit(rt, String(text[byte=start:i + 1]), st, t, ms)
            i += 2
            start = i
            continue
        if c != 91 and c != 123:
            i += 1
            continue
        var close = 93 if c == 91 else 125
        var j = i + 1
        while j < n and Int(b[j]) != close:
            j += 1
        if j >= n:  # no closing bracket: literal
            i += 1
            continue
        if i > start:
            _emit(rt, String(text[byte=start:i]), st, t, ms)
        var body = String(text[byte=i + 1:j])
        if c == 123:
            _emit(rt, _variable(body, vars, loc, rt.unknown), st, t, ms)
        else:
            var known = True
            if body == "em":
                st.colors.append(style.emphasis)
            elif body.startswith("color=#") and body.byte_length() == 13 and _hex(String(body[byte=7:])) is not None:
                var h = _hex(String(body[byte=7:])).value()
                st.colors.append(Color(Float32((h >> 16) & 255) / 255, Float32((h >> 8) & 255) / 255, Float32(h & 255) / 255, 1))
            elif body.startswith("size=") and _num(String(body[byte=5:])) > 0:
                st.scales.append(_num(String(body[byte=5:])))
            elif body.startswith("speed=") and _num(String(body[byte=6:])) > 0:
                st.speeds.append(_num(String(body[byte=6:])))
            elif body.startswith("pause=") and _num(String(body[byte=6:])) >= 0:
                t += _num(String(body[byte=6:]))
            elif body == "wave":
                st.wave += 1
            elif body == "shake":
                st.shake += 1
            elif (body == "/em" or body == "/color") and len(st.colors) > 1:
                _ = st.colors.pop()
            elif body == "/size" and len(st.scales) > 1:
                _ = st.scales.pop()
            elif body == "/speed" and len(st.speeds) > 1:
                _ = st.speeds.pop()
            elif body == "/wave" and st.wave > 0:
                st.wave -= 1
            elif body == "/shake" and st.shake > 0:
                st.shake -= 1
            else:
                known = False
            if not known:
                rt.unknown += 1
                _emit(rt, "[" + body + "]", st, t, ms)
        i = j + 1
        start = i
    if start < n:
        _emit(rt, String(text[byte=start:n]), st, t, ms)
    rt.end_ms = rt.glyphs[len(rt.glyphs) - 1].reveal_ms if len(rt.glyphs) > 0 else 0
    return rt^


struct Typewriter(Copyable, Movable):
    var ms: Float32
    var skipped: Bool

    def __init__(out self):
        self.ms = 0
        self.skipped = False

    def advance(mut self, ms: Float32):
        """Advance the reveal by `ms` (one fixed tick's worth, so a replay reveals the same way)."""
        self.ms += ms

    def skip(mut self):
        """The player pressed skip: show everything."""
        self.skipped = True

    def visible(self, rt: RichText) -> Int:
        if self.skipped:
            return len(rt.glyphs)
        var n = 0
        for i in range(len(rt.glyphs)):
            if rt.glyphs[i].reveal_ms <= self.ms:
                n = i + 1
            else:
                break
        return n

    def done(self, rt: RichText) -> Bool:
        return self.skipped or self.ms >= rt.end_ms


def tag_list(text: String) -> List[String]:
    """The markup tags and variables of `text` in order (`[em]`, `[/em]`, `{player}`, ...), escapes skipped. A
    variable's select or plural options are not included, only its name and kind (`{g:select}`)."""
    var out = List[String]()
    var b = text.as_bytes()
    var n = len(b)
    var i = 0
    while i < n:
        var c = Int(b[i])
        if (c == 91 or c == 123) and i + 1 < n and Int(b[i + 1]) == c:
            i += 2
            continue
        if c == 91 or c == 123:
            var close = 93 if c == 91 else 125
            var j = i + 1
            while j < n and Int(b[j]) != close:
                j += 1
            if j < n:
                var body = String(text[byte=i + 1:j])
                if c == 123:
                    var parts = _split(body, ":")
                    out.append("{" + parts[0] + (":" + parts[1] if len(parts) > 1 else "") + "}")
                else:
                    out.append("[" + body + "]")
                i = j + 1
                continue
        i += 1
    return out^


def markup_problems(source: String, translation: String) -> List[String]:
    """What a translation changed in the source's markup: tags (with their values, so `[pause=400]` must stay 400) in
    any order, and variables. Empty when they match. For the localization check (#158)."""
    var a = tag_list(source)
    var b = tag_list(translation)
    var out = List[String]()
    var used = List[Bool](length=len(b), fill=False)
    for i in range(len(a)):
        var found = False
        for j in range(len(b)):
            if not used[j] and b[j] == a[i]:
                used[j] = True
                found = True
                break
        if not found:
            out.append("missing " + a[i])
    for j in range(len(b)):
        if not used[j]:
            out.append("extra " + b[j])
    return out^


def effect_offset(g: RichGlyph, index: Int, time_s: Float32, frame: UInt64, style: RichStyle, reduce_motion: Bool) -> Tuple[Float32, Float32]:
    """The (dx, dy) in pixels that wave and shake move glyph `index` by at `time_s` / `frame`; (0, 0) with reduced motion."""
    if reduce_motion or g.fx == 0:
        return (Float32(0), Float32(0))
    var dx = Float32(0)
    var dy = Float32(0)
    if g.fx & FX_WAVE:
        dy += style.wave_px * g.scale * sin(Float32(6.2831853) * (style.wave_hz * time_s - Float32(index) * 0.12))
    if g.fx & FX_SHAKE:
        dx += style.shake_px * g.scale * shake_noise(UInt64(index), frame, 0)
        dy += style.shake_px * g.scale * shake_noise(UInt64(index), frame, 1)
    return (dx, dy)


@fieldwise_init
struct PlacedGlyph(Copyable, Movable):
    var x: Float32  # pen position, pixels
    var line: Int
    var width: Float32


def place(rt: RichText, m: FontMetrics, style: RichStyle, max_width: Float32) -> List[PlacedGlyph]:
    """Pen position and line of every glyph: words wrap at spaces when a line would pass `max_width` (> 0), `\\n` breaks."""
    var out = List[PlacedGlyph]()
    var k = style.size / m.em
    var pen = Float32(0)
    var line = 0
    var word_start = 0  # index of the first glyph of the current word
    var i = 0
    while i < len(rt.glyphs):
        ref g = rt.glyphs[i]
        if g.cp == 10:
            out.append(PlacedGlyph(pen, line, 0))
            line += 1
            pen = 0
            word_start = i + 1
            i += 1
            continue
        var w = m.advance(g.cp) * k * g.scale
        if g.cp == 32:
            word_start = i + 1
        elif max_width > 0 and pen + w > max_width and word_start < i and out[word_start].line == line and out[word_start].x > 0:
            # move the word to the next line
            var shift = out[word_start].x
            for j in range(word_start, i):
                out[j].x -= shift
                out[j].line = line + 1
            line += 1
            pen -= shift
        out.append(PlacedGlyph(pen, line, w))
        pen += w
        i += 1
    return out^


def layout(
    mut dl: DrawList, rt: RichText, m: FontMetrics, style: RichStyle, rect: Rect, visible: Int,
    time_s: Float32 = 0, frame: UInt64 = 0, reduce_motion: Bool = False,
) -> Int:
    """Append text runs for the first `visible` glyphs inside `rect` (wrapped to `rect.w`); returns the number of runs.
    Runs share one baseline per line, `line_height` apart at the style size times the line's largest size factor."""
    var placed = place(rt, m, style, rect.w)
    var n = min(visible, len(rt.glyphs))
    var lines = 0
    for i in range(len(placed)):
        lines = max(lines, placed[i].line + 1)
    var line_scale = List[Float32](length=lines, fill=1)
    for i in range(len(placed)):
        line_scale[placed[i].line] = max(line_scale[placed[i].line], rt.glyphs[i].scale)
    var baseline = List[Float32](length=lines, fill=0)
    var y = Float32(0)
    var k = style.size / m.em
    for l in range(lines):
        y += m.ascent * k * line_scale[l]
        baseline[l] = y
        y += (m.descent + m.line_gap) * k * line_scale[l]
    var runs = 0
    var i = 0
    while i < n:
        ref g = rt.glyphs[i]
        if g.cp == 10 or g.cp < 0x20:
            i += 1
            continue
        var j = i + 1
        var text = String(chr(g.cp))
        if g.fx == 0:
            while j < n and rt.glyphs[j].fx == 0 and rt.glyphs[j].scale == g.scale and placed[j].line == placed[i].line \
                    and rt.glyphs[j].cp >= 0x20 and rt.glyphs[j].color.r == g.color.r and rt.glyphs[j].color.g == g.color.g \
                    and rt.glyphs[j].color.b == g.color.b and rt.glyphs[j].color.a == g.color.a:
                text += chr(rt.glyphs[j].cp)
                j += 1
        var off = effect_offset(g, i, time_s, frame, style, reduce_motion)
        var size = style.size * g.scale
        var top = rect.y + baseline[placed[i].line] - m.ascent * size / m.em
        dl.text(Rect(rect.x + placed[i].x + off[0], top + off[1], 0, size), text, g.color, size)
        runs += 1
        i = j
    return runs
