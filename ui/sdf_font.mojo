"""A signed-distance-field font (ludens-engine #116): the `.lfont` atlas written by scripts/assets/convert_font.py, glyph
lookup, text layout, and the glyph quads a renderer draws.

A glyph is a cell of an 8-bit atlas; a texel is `128 + 128 * d / spread` with d the distance in atlas pixels to the
outline, positive inside. The renderer samples it bilinearly and turns the distance into coverage
(`coverage`), so one atlas serves any size (`size` is the em height in pixels; the atlas holds `em` pixels per em).

- `SdfFont` implements `GlyphMetrics`, so `ui.text.break_lines` wraps with real advances. Code point 0 of the file is a
  box outline: a code point the atlas does not hold draws as that box and is counted in `SdfFont.missing`
  (`append_text` increments it, `first_missing` keeps the first one).
- `append_text` turns a string into glyph quads: 6 vertices each, 9 floats per vertex (`x y u v r g b a bias`, `u v` in
  atlas texels, `bias` in screen pixels added to the coverage: 0 for a glyph, `outline_px` for its outline), cut to a clip
  rectangle. The same function feeds the GPU (app/hud.mojo) and `render_text`, a software
  rasteriser that uses the arithmetic of the fragment shader (only + - * / and floor), so native and wasm64 produce the same bytes.

Typography (#198): `.lfont` v2 adds the cap height, the x height and a kerning table for the Latin glyphs. A
`ui.draw.TextStyle` turns on kerning (`FontMetrics.kern`), same-width digits, an outline and a shadow; the default style
takes the code paths and produces the bytes that text had before it. `FontMetrics.ink_bounds` is the box of the drawn
glyphs (for optical centring), `baseline` the distance from a run's top to its first baseline. Version 1 files still load
(no kerning, heights 0).

Standard library only; the file's bytes come from the caller (a file natively, the page in wasm).
"""
from std.memory import bitcast
from ui.draw import Color, TextStyle
from ui.geom import Rect
from ui.text import TEXT_KERN, TEXT_TABULAR, GlyphMetrics, Line, break_lines, decode_utf8

comptime MISSING_CP = 0
comptime GLYPH_VERT_FLOATS = 9
comptime GLYPH_QUAD_VERTS = 6
comptime _HEADER = 48
comptime _RECORD = 20
comptime _KERN_RECORD = 12


@fieldwise_init
struct KernPair(Copyable, ImplicitlyCopyable, Movable):
    var key: Int  # left code point << 21 | right code point
    var adjust: Float32  # px at em, added to the left glyph's advance


@fieldwise_init
struct Glyph(Copyable, ImplicitlyCopyable, Movable):
    var cp: Int
    var x: Int  # the cell in the atlas, texels
    var y: Int
    var w: Int  # 0 = no image (a space)
    var h: Int
    var xoff: Int  # cell top-left relative to the pen on the baseline, at the atlas em
    var yoff: Int
    var advance: Float32


def _u16(b: List[UInt8], o: Int) -> Int:
    return Int(b[o]) | (Int(b[o + 1]) << 8)


def _i16(b: List[UInt8], o: Int) -> Int:
    var v = _u16(b, o)
    return v - 65536 if v >= 32768 else v


def _u32(b: List[UInt8], o: Int) -> Int:
    return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)


def _f32(b: List[UInt8], o: Int) -> Float32:
    return bitcast[DType.float32, 1](SIMD[DType.uint32, 1](UInt32(_u32(b, o)))).__getitem__(0)


def _floor(v: Float32) -> Int:
    var i = Int(v)  # truncates toward zero
    return i - 1 if Float32(i) > v else i


struct FontMetrics(GlyphMetrics, Copyable, Movable):
    """The glyph table of a font without its atlas: what layout needs (advances, line height, wrapping). About 180 KB for
    the 5984-glyph Traditional Chinese font with its 3351 kerning pairs, so a game can keep its own copy
    (`GameMode.set_font_metrics`)."""
    var glyphs: List[Glyph]  # sorted by code point; glyphs[0] is the box (code point 0)
    var em: Float32  # pixels per em in the atlas
    var spread: Float32  # distance range in atlas pixels
    var ascent: Float32  # at em
    var descent: Float32
    var line_gap: Float32
    var cap_height: Float32  # at em; 0 when the file has none (v1)
    var x_height: Float32
    var kerns: List[KernPair]  # sorted by key
    var digit_advance: Float32  # the widest of 0-9, for TEXT_TABULAR

    def __init__(
        out self, var glyphs: List[Glyph], em: Float32, spread: Float32, ascent: Float32, descent: Float32, line_gap: Float32,
        cap_height: Float32 = 0, x_height: Float32 = 0, var kerns: List[KernPair] = List[KernPair](),
    ):
        self.glyphs = glyphs^
        self.em = em
        self.spread = spread
        self.ascent = ascent
        self.descent = descent
        self.line_gap = line_gap
        self.cap_height = cap_height
        self.x_height = x_height
        self.kerns = kerns^
        self.digit_advance = 0
        for d in range(0x30, 0x3A):
            var a = self.advance(d)
            if a > self.digit_advance:
                self.digit_advance = a

    def kern(self, left: Int, right: Int) -> Float32:
        """The pair adjustment at the atlas em when `right` follows `left` (negative = closer), 0 for no pair."""
        var key = (left << 21) | right
        var lo = 0
        var hi = len(self.kerns) - 1
        while lo <= hi:
            var mid = (lo + hi) // 2
            var v = self.kerns[mid].key
            if v == key:
                return self.kerns[mid].adjust
            if v < key:
                lo = mid + 1
            else:
                hi = mid - 1
        return 0

    def advance_after(self, prev: Int, cp: Int, flags: Int) -> Float32:
        """`GlyphMetrics`: the advance with tabular digits and the kerning after `prev`, at the atlas em."""
        var a = self.digit_advance if ((flags & TEXT_TABULAR) != 0 and cp >= 0x30 and cp <= 0x39) else self.advance(cp)
        if (flags & TEXT_KERN) != 0 and prev >= 0:
            a += self.kern(prev, cp)
        return a

    def baseline(self, size: Float32) -> Float32:
        """From the top of a run drawn by `append_text` to its first baseline, in pixels at em height `size`."""
        return self.ascent * size / self.em

    def ink_bounds(self, text: String, size: Float32, max_width: Float32 = 0, flags: Int = 0) -> Rect:
        """The box of the glyphs' ink (the outline, not the advance box) relative to the run's top-left, as `append_text`
        places them; Rect(0, 0, 0, 0) for text with no ink. Pixel-rounded at the atlas em (the cell minus the spread)."""
        var k = size / self.em
        var lines = self.wrap(text, size, max_width if max_width > 0 else Float32(1e30), flags)
        var cps = decode_utf8(text)
        var ci = 0
        var lh = self.line_height(size)
        var x0 = Float32(1e30)
        var y0 = Float32(1e30)
        var x1 = Float32(-1e30)
        var y1 = Float32(-1e30)
        for li in range(len(lines)):
            var pen = Float32(0)
            var prev = -1
            var base = self.ascent * k + Float32(li) * lh
            while ci < len(cps) and cps[ci].start < lines[li].start:
                ci += 1
            while ci < len(cps) and cps[ci].start < lines[li].end:
                var cp = cps[ci].value
                ci += 1
                if cp < 0x20 and cp != 9:
                    continue
                var g = self.glyphs[self.glyph_for(cp)]
                var a = self.advance_after(prev, cp, flags) if flags != 0 else g.advance
                var lead = _lead(self, prev, cp, g, flags)
                if g.w > 0:
                    var gx0 = pen + (lead + Float32(g.xoff) + self.spread) * k
                    var gy0 = base + (Float32(g.yoff) + self.spread) * k
                    var gx1 = gx0 + (Float32(g.w) - 2 * self.spread) * k
                    var gy1 = gy0 + (Float32(g.h) - 2 * self.spread) * k
                    x0 = gx0 if gx0 < x0 else x0
                    y0 = gy0 if gy0 < y0 else y0
                    x1 = gx1 if gx1 > x1 else x1
                    y1 = gy1 if gy1 > y1 else y1
                pen += a * k
                prev = cp
        if x1 < x0:
            return Rect(0, 0, 0, 0)
        return Rect(x0, y0, x1 - x0, y1 - y0)

    def index_of(self, cp: Int) -> Int:
        """The index of `cp` in `glyphs`, -1 if the atlas does not hold it."""
        var lo = 0
        var hi = len(self.glyphs) - 1
        while lo <= hi:
            var mid = (lo + hi) // 2
            var v = self.glyphs[mid].cp
            if v == cp:
                return mid
            if v < cp:
                lo = mid + 1
            else:
                hi = mid - 1
        return -1

    def has(self, cp: Int) -> Bool:
        return cp > 0 and self.index_of(cp) >= 0

    def glyph_for(self, cp: Int) -> Int:
        """The glyph that draws `cp`: its own, a space for a tab, else the box (index 0)."""
        var c = 0x20 if cp == 9 else cp
        var i = self.index_of(c)
        return i if (i >= 0 and c > 0) else 0

    def advance(self, cp: Int) -> Float32:
        """The advance at the atlas em (`GlyphMetrics`)."""
        return self.glyphs[self.glyph_for(cp)].advance

    def line_height(self, size: Float32) -> Float32:
        return (self.ascent + self.descent + self.line_gap) * size / self.em

    def measure(self, text: String, size: Float32, flags: Int = 0) -> Float32:
        """The width of `text` on one line at em height `size` pixels (newlines count as zero); `flags` from
        `TextStyle.flags()`."""
        var cps = decode_utf8(text)
        var w = Float32(0)
        var prev = -1
        for i in range(len(cps)):
            if cps[i].value != 10:
                w += self.advance(cps[i].value) if flags == 0 else self.advance_after(prev, cps[i].value, flags)
                prev = cps[i].value
            else:
                prev = -1
        return w * size / self.em

    def wrap(self, text: String, size: Float32, max_width: Float32, flags: Int = 0) -> List[Line]:
        """`break_lines` at `size` pixels: byte ranges, with widths in pixels."""
        var k = size / self.em
        var lines = break_lines(text, self, max_width / k, flags)
        var out = List[Line]()
        for i in range(len(lines)):
            out.append(Line(lines[i].start, lines[i].end, lines[i].width * k))
        return out^

    def text_height(self, text: String, size: Float32, max_width: Float32, flags: Int = 0) -> Float32:
        """The height of `text` wrapped to `max_width` (<= 0: not wrapped): lines times the line height."""
        var n = len(self.wrap(text, size, max_width if max_width > 0 else Float32(1e30), flags))
        return Float32(n) * self.line_height(size)

    def missing_in(self, text: String) -> List[Int]:
        """The distinct code points of `text` the atlas does not hold (whitespace and control characters excepted)."""
        var out = List[Int]()
        var cps = decode_utf8(text)
        for i in range(len(cps)):
            var cp = cps[i].value
            if cp < 0x20 or cp == 0x7F or self.has(cp):
                continue
            var seen = False
            for j in range(len(out)):
                if out[j] == cp:
                    seen = True
                    break
            if not seen:
                out.append(cp)
        return out^


struct SdfFont(GlyphMetrics, Movable):
    var data: List[UInt8]  # the whole file; the atlas starts at atlas_off
    var atlas_off: Int
    var atlas_w: Int
    var atlas_h: Int
    var m: FontMetrics
    var missing: Int  # code points drawn as the box since the last `reset_missing`
    var first_missing: Int  # the first of them, -1 = none

    def __init__(out self, var data: List[UInt8]) raises:
        if len(data) < _HEADER or data[0] != 76 or data[1] != 70 or data[2] != 78 or data[3] != 84:  # "LFNT"
            raise Error("sdf_font: not an .lfont file")
        var version = _u32(data, 4)
        if version != 1 and version != 2:
            raise Error("sdf_font: unsupported version " + String(version))
        self.atlas_w = _u32(data, 8)
        self.atlas_h = _u32(data, 12)
        var n = _u32(data, 16)
        var kern_at = _HEADER + _RECORD * n
        var kern_n = 0
        if version == 2:
            if len(data) < kern_at + 4:
                raise Error("sdf_font: file size does not match its header")
            kern_n = _u32(data, kern_at)
        var table_end = kern_at + (4 + _KERN_RECORD * kern_n if version == 2 else 0)
        self.atlas_off = (table_end + 15) // 16 * 16
        if n < 1 or len(data) != self.atlas_off + self.atlas_w * self.atlas_h:
            raise Error("sdf_font: file size does not match its header")
        var glyphs = List[Glyph]()
        var prev = -1
        for i in range(n):
            var o = _HEADER + _RECORD * i
            var g = Glyph(_u32(data, o), _u16(data, o + 4), _u16(data, o + 6), _u16(data, o + 8), _u16(data, o + 10),
                          _i16(data, o + 12), _i16(data, o + 14), _f32(data, o + 16))
            if g.cp <= prev:
                raise Error("sdf_font: glyph table is not sorted by code point")
            if g.w > 0 and (g.x + g.w > self.atlas_w or g.y + g.h > self.atlas_h):
                raise Error("sdf_font: a glyph cell is outside the atlas")
            prev = g.cp
            glyphs.append(g)
        if glyphs[0].cp != MISSING_CP:
            raise Error("sdf_font: the file has no box glyph (code point 0)")
        var kerns = List[KernPair]()
        var prev_key = -1
        for i in range(kern_n):
            var o = kern_at + 4 + _KERN_RECORD * i
            var key = (_u32(data, o) << 21) | _u32(data, o + 4)
            if key <= prev_key:
                raise Error("sdf_font: kerning table is not sorted")
            prev_key = key
            kerns.append(KernPair(key, _f32(data, o + 8)))
        var cap = _f32(data, 40) if version == 2 else Float32(0)
        var xh = _f32(data, 44) if version == 2 else Float32(0)
        self.m = FontMetrics(glyphs^, _f32(data, 20), _f32(data, 24), _f32(data, 28), _f32(data, 32), _f32(data, 36), cap, xh, kerns^)
        self.data = data^
        self.missing = 0
        self.first_missing = -1

    def index_of(self, cp: Int) -> Int:
        return self.m.index_of(cp)

    def has(self, cp: Int) -> Bool:
        return self.m.has(cp)

    def glyph_for(self, cp: Int) -> Int:
        return self.m.glyph_for(cp)

    def advance(self, cp: Int) -> Float32:
        return self.m.advance(cp)

    def line_height(self, size: Float32) -> Float32:
        return self.m.line_height(size)

    def advance_after(self, prev: Int, cp: Int, flags: Int) -> Float32:
        return self.m.advance_after(prev, cp, flags)

    def kern(self, left: Int, right: Int) -> Float32:
        return self.m.kern(left, right)

    def measure(self, text: String, size: Float32, flags: Int = 0) -> Float32:
        return self.m.measure(text, size, flags)

    def wrap(self, text: String, size: Float32, max_width: Float32, flags: Int = 0) -> List[Line]:
        return self.m.wrap(text, size, max_width, flags)

    def text_height(self, text: String, size: Float32, max_width: Float32, flags: Int = 0) -> Float32:
        return self.m.text_height(text, size, max_width, flags)

    def ink_bounds(self, text: String, size: Float32, max_width: Float32 = 0, flags: Int = 0) -> Rect:
        return self.m.ink_bounds(text, size, max_width, flags)

    def baseline(self, size: Float32) -> Float32:
        return self.m.baseline(size)

    def missing_in(self, text: String) -> List[Int]:
        return self.m.missing_in(text)

    def reset_missing(mut self):
        self.missing = 0
        self.first_missing = -1

    def texel(self, x: Int, y: Int) -> Float32:
        """The atlas value at integer texel (x, y), 0..255, clamped to the atlas."""
        var cx = 0 if x < 0 else (self.atlas_w - 1 if x >= self.atlas_w else x)
        var cy = 0 if y < 0 else (self.atlas_h - 1 if y >= self.atlas_h else y)
        return Float32(Int(self.data[self.atlas_off + cy * self.atlas_w + cx]))


def _lead(m: FontMetrics, prev: Int, cp: Int, g: Glyph, flags: Int) -> Float32:
    """How far right of the pen a glyph is drawn, at em: the kerning after `prev`, plus half the extra width of a tabular digit."""
    if flags == 0:
        return 0
    var lead = Float32(0)
    if (flags & TEXT_KERN) != 0 and prev >= 0:
        lead += m.kern(prev, cp)
    if (flags & TEXT_TABULAR) != 0 and cp >= 0x30 and cp <= 0x39:
        lead += (m.digit_advance - g.advance) * 0.5
    return lead


def _push(mut v: List[Float32], x: Float32, y: Float32, u: Float32, w: Float32, c: Color, bias: Float32):
    v.append(x)
    v.append(y)
    v.append(u)
    v.append(w)
    v.append(c.r)
    v.append(c.g)
    v.append(c.b)
    v.append(c.a)
    v.append(bias)


def _quad(mut v: List[Float32], x0: Float32, y0: Float32, x1: Float32, y1: Float32, u0: Float32, v0: Float32,
          u1: Float32, v1: Float32, c: Color, clip: Rect, clipped: Bool, bias: Float32):
    var ax = x0
    var ay = y0
    var bx = x1
    var by = y1
    var au = u0
    var av = v0
    var bu = u1
    var bv = v1
    if clipped:
        var cx0 = clip.x if clip.x > ax else ax
        var cy0 = clip.y if clip.y > ay else ay
        var cx1 = clip.right() if clip.right() < bx else bx
        var cy1 = clip.bottom() if clip.bottom() < by else by
        if not (cx1 > cx0 and cy1 > cy0):
            return
        var fu = (u1 - u0) / (x1 - x0)
        var fv = (v1 - v0) / (y1 - y0)
        au = u0 + (cx0 - x0) * fu
        bu = u0 + (cx1 - x0) * fu
        av = v0 + (cy0 - y0) * fv
        bv = v0 + (cy1 - y0) * fv
        ax = cx0
        ay = cy0
        bx = cx1
        by = cy1
    _push(v, ax, ay, au, av, c, bias)
    _push(v, bx, ay, bu, av, c, bias)
    _push(v, ax, by, au, bv, c, bias)
    _push(v, bx, ay, bu, av, c, bias)
    _push(v, bx, by, bu, bv, c, bias)
    _push(v, ax, by, au, bv, c, bias)


def append_text(
    mut verts: List[Float32], mut font: SdfFont, rect: Rect, text: String, c: Color, size: Float32, clip: Rect, clipped: Bool,
    style: TextStyle = TextStyle(),
):
    """Glyph quads for `text` with its top-left at (rect.x, rect.y), em height `size` pixels, wrapped to `rect.w` when
    that is > 0 (a `\\n` always breaks). Each line is `line_height(size)` below the last. A code point the atlas does not
    hold draws as the box and increments `font.missing`. With a `style`: the shadow's quads first (at the offset, with the
    outline's bias when there is an outline), then the outline's, then the text's, so each is drawn over the last."""
    var flags = style.flags()
    if style.has_shadow():
        _glyphs(verts, font, rect, text, style.shadow_color, size, clip, clipped, flags, style.shadow_dx, style.shadow_dy,
                style.outline_px if style.outline_px > 0 else Float32(0), False)
    if style.outline_px > 0:
        _glyphs(verts, font, rect, text, style.outline_color, size, clip, clipped, flags, 0, 0, style.outline_px, False)
    _glyphs(verts, font, rect, text, c, size, clip, clipped, flags, 0, 0, 0, True)


def _glyphs(
    mut verts: List[Float32], mut font: SdfFont, rect: Rect, text: String, c: Color, size: Float32, clip: Rect, clipped: Bool,
    flags: Int, dx: Float32, dy: Float32, bias: Float32, count_missing: Bool,
):
    var k = size / font.m.em
    var lines = font.wrap(text, size, rect.w, flags) if rect.w > 0 else font.wrap(text, size, Float32(1e30), flags)
    var cps = decode_utf8(text)
    var ci = 0
    var lh = font.line_height(size)
    for li in range(len(lines)):
        var pen = rect.x + dx
        var prev = -1
        var base = rect.y + font.m.ascent * k + Float32(li) * lh + dy
        while ci < len(cps) and cps[ci].start < lines[li].start:
            ci += 1
        while ci < len(cps) and cps[ci].start < lines[li].end:
            var cp = cps[ci].value
            ci += 1
            if cp < 0x20 and cp != 9:
                continue
            var gi = font.glyph_for(cp)
            if gi == 0 and count_missing:
                font.missing += 1
                if font.first_missing < 0:
                    font.first_missing = cp
            var g = font.m.glyphs[gi]
            if g.w > 0:
                var x0 = pen + Float32(g.xoff) * k
                if flags != 0:
                    x0 += _lead(font.m, prev, cp, g, flags) * k
                var y0 = base + Float32(g.yoff) * k
                _quad(verts, x0, y0, x0 + Float32(g.w) * k, y0 + Float32(g.h) * k, Float32(g.x), Float32(g.y),
                      Float32(g.x + g.w), Float32(g.y + g.h), c, clip, clipped, bias)
            if flags == 0:
                pen += g.advance * k
            else:
                pen += font.m.advance_after(prev, cp, flags) * k
            prev = cp


def sample(font: SdfFont, u: Float32, v: Float32) -> Float32:
    """The distance at atlas position (u, v) in texels, bilinear: atlas pixels, positive inside (the fragment shader's `sample`)."""
    var fu = u - 0.5
    var fv = v - 0.5
    var ix = _floor(fu)
    var iy = _floor(fv)
    var tx = fu - Float32(ix)
    var ty = fv - Float32(iy)
    var a = font.texel(ix, iy)
    var b = font.texel(ix + 1, iy)
    var c = font.texel(ix, iy + 1)
    var d = font.texel(ix + 1, iy + 1)
    var s = (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
    return (s - 128.0) * font.m.spread / 128.0


def coverage(dist: Float32, texels_per_pixel: Float32, bias: Float32 = 0) -> Float32:
    """Edge coverage 0..1 for a distance in atlas pixels when one screen pixel spans `texels_per_pixel` texels; `bias`
    screen pixels move the edge outwards (an outline)."""
    var t = dist / texels_per_pixel + 0.5 + bias
    return 0.0 if t < 0 else (1.0 if t > 1 else t)


def render_text(
    mut font: SdfFont, text: String, size: Float32, max_width: Float32, width: Int, height: Int, style: TextStyle = TextStyle(),
) -> List[UInt8]:
    """Rasterise `text` at (0, 0) into a width x height coverage image (one byte per pixel, 255 = fully covered) by
    the same sampling and coverage as the fragment shader. Colours are dropped: the outline and the shadow add coverage."""
    var verts = List[Float32]()
    append_text(verts, font, Rect(0, 0, max_width, 0), text, Color.rgb(1, 1, 1), size, Rect(0, 0, 0, 0), False, style)
    var img = List[UInt8](length=width * height, fill=0)
    var f = GLYPH_VERT_FLOATS
    for q in range(len(verts) // (f * GLYPH_QUAD_VERTS)):
        var o = q * f * GLYPH_QUAD_VERTS
        var x0 = verts[o]
        var y0 = verts[o + 1]
        var u0 = verts[o + 2]
        var v0 = verts[o + 3]
        var x1 = verts[o + 4 * f]  # vertex 4 is the bottom-right corner
        var y1 = verts[o + 4 * f + 1]
        var u1 = verts[o + 4 * f + 2]
        var v1 = verts[o + 4 * f + 3]
        var bias = verts[o + 8]
        var tpp = (u1 - u0) / (x1 - x0)
        var py0 = max(0, _floor(y0))
        var py1 = min(height - 1, _floor(y1))
        var px0 = max(0, _floor(x0))
        var px1 = min(width - 1, _floor(x1))
        for py in range(py0, py1 + 1):
            for px in range(px0, px1 + 1):
                var cx = Float32(px) + 0.5
                var cy = Float32(py) + 0.5
                if cx < x0 or cx >= x1 or cy < y0 or cy >= y1:
                    continue
                var u = u0 + (cx - x0) * (u1 - u0) / (x1 - x0)
                var v = v0 + (cy - y0) * (v1 - v0) / (y1 - y0)
                var cov = coverage(sample(font, u, v), tpp, bias)
                var val = Int(cov * 255.0 + 0.5)
                var idx = py * width + px
                if val > Int(img[idx]):
                    img[idx] = UInt8(val)
    return img^


def hash_bytes(b: List[UInt8]) -> UInt64:
    var h = UInt64(0xCBF29CE484222325)
    for i in range(len(b)):
        h = (h ^ UInt64(b[i])) * UInt64(0x100000001B3)
    return h
