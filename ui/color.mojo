"""OKLab colour helpers and a perceptual colour map (ludens-engine #205). Functions only: no existing colour changes.

OKLab (Björn Ottosson, 2020, https://bottosson.github.io/posts/oklab/) is a colour space where equal distances look like
equal differences, so a blend or a ramp made in it has no muddy middle and no uneven steps the way one made in sRGB
does. `Lab` is (L, a, b): L lightness 0 .. 1, a green-red, b blue-yellow. `LCh` is the same in polar form: chroma
C = |(a, b)| and hue h in radians.

- `srgb_to_oklab(c)` / `oklab_to_srgb(lab, alpha)`: `Color` is gamma-encoded sRGB 0 .. 1 (what `ui/draw.mojo` draws).
  The way back clamps to 0 .. 1; `in_srgb_gamut(lab)` says whether it had to.
- `xyz_to_oklab(x, y, z)`: from CIE XYZ (D65), the form the reference values are published in.
- `oklab_to_oklch` / `oklch_to_oklab`.
- `mix_oklab(a, b, t)`: blend two colours in OKLab (alpha blended linearly).
- `heat_map(t)`: a colour map for debug heat maps, dark violet through blue, green and yellow to near white, lightness
  rising with `t` (0 .. 1), sampled from `HEAT_SAMPLES` points spaced evenly by OKLab distance; `heat_map_table(n)` gives
  n samples.

Arithmetic in Float64; standard library only."""
from std.math import atan2, cbrt, cos, sin, sqrt
from ui.draw import Color

comptime HEAT_SAMPLES = 256


@fieldwise_init
struct Lab(Copyable, ImplicitlyCopyable, Movable):
    var l: Float64
    var a: Float64
    var b: Float64


@fieldwise_init
struct LCh(Copyable, ImplicitlyCopyable, Movable):
    var l: Float64
    var c: Float64
    var h: Float64  # radians


def srgb_to_linear(c: Float64) -> Float64:
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def linear_to_srgb(c: Float64) -> Float64:
    return c * 12.92 if c <= 0.0031308 else 1.055 * c ** (1.0 / 2.4) - 0.055


def _lms_to_lab(l: Float64, m: Float64, s: Float64) -> Lab:
    var l_ = cbrt(l)
    var m_ = cbrt(m)
    var s_ = cbrt(s)
    return Lab(
        0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
        1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
        0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
    )


def linear_srgb_to_oklab(r: Float64, g: Float64, b: Float64) -> Lab:
    return _lms_to_lab(
        0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b,
        0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b,
        0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b,
    )


def oklab_to_linear_srgb(lab: Lab) -> Tuple[Float64, Float64, Float64]:
    var l_ = lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b
    var m_ = lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b
    var s_ = lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b
    var l = l_ * l_ * l_
    var m = m_ * m_ * m_
    var s = s_ * s_ * s_
    return (
        4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
    )


def xyz_to_oklab(x: Float64, y: Float64, z: Float64) -> Lab:
    """CIE XYZ (D65 white, Y = 1 for white) to OKLab."""
    return _lms_to_lab(
        0.8189330101 * x + 0.3618667424 * y - 0.1288597137 * z,
        0.0329845436 * x + 0.9293118715 * y + 0.0361456387 * z,
        0.0482003018 * x + 0.2643662691 * y + 0.6338517070 * z,
    )


def srgb_to_oklab(c: Color) -> Lab:
    return linear_srgb_to_oklab(
        srgb_to_linear(Float64(c.r)), srgb_to_linear(Float64(c.g)), srgb_to_linear(Float64(c.b))
    )


def _clamp01(v: Float64) -> Float64:
    return 0.0 if v < 0.0 else (1.0 if v > 1.0 else v)


def in_srgb_gamut(lab: Lab, eps: Float64 = 1e-7) -> Bool:
    var rgb = oklab_to_linear_srgb(lab)
    return (
        rgb[0] >= -eps and rgb[0] <= 1 + eps and rgb[1] >= -eps and rgb[1] <= 1 + eps and rgb[2] >= -eps
        and rgb[2] <= 1 + eps
    )


def oklab_to_srgb(lab: Lab, alpha: Float32 = 1.0) -> Color:
    """Back to gamma-encoded sRGB; each channel clamped to 0 .. 1."""
    var rgb = oklab_to_linear_srgb(lab)
    return Color(
        Float32(_clamp01(linear_to_srgb(_clamp01(rgb[0])))),
        Float32(_clamp01(linear_to_srgb(_clamp01(rgb[1])))),
        Float32(_clamp01(linear_to_srgb(_clamp01(rgb[2])))),
        alpha,
    )


def oklab_to_oklch(lab: Lab) -> LCh:
    return LCh(lab.l, sqrt(lab.a * lab.a + lab.b * lab.b), atan2(lab.b, lab.a))


def oklch_to_oklab(lch: LCh) -> Lab:
    return Lab(lch.l, lch.c * cos(lch.h), lch.c * sin(lch.h))


def oklab_distance(p: Lab, q: Lab) -> Float64:
    var dl = p.l - q.l
    var da = p.a - q.a
    var db = p.b - q.b
    return sqrt(dl * dl + da * da + db * db)


def mix_oklab(a: Color, b: Color, t: Float32) -> Color:
    """`a` at t = 0, `b` at t = 1, blended in OKLab; alpha blended linearly."""
    var p = srgb_to_oklab(a)
    var q = srgb_to_oklab(b)
    var u = Float64(t)
    return oklab_to_srgb(
        Lab(p.l + (q.l - p.l) * u, p.a + (q.a - p.a) * u, p.b + (q.b - p.b) * u), a.a + (b.a - a.a) * t
    )


def _heat_path(u: Float64) -> Lab:
    """The map's path before even spacing: lightness 0.30 .. 0.95, hue from violet (300 degrees) round through blue and
    green to yellow (100 degrees), chroma 0.11 falling to 0.05 at the light end, so every point is inside sRGB."""
    var pi = 3.141592653589793
    var l = 0.30 + 0.65 * u
    var c = 0.11 - 0.06 * u * u
    var h = (300.0 - 200.0 * u) * pi / 180.0
    return oklch_to_oklab(LCh(l, c, h))


def heat_map_table(n: Int) -> List[Lab]:
    """`n` points (n >= 2) of the map, the same OKLab distance apart."""
    comptime FINE = 4096
    var pts = List[Lab]()
    var cum = List[Float64]()
    var total = 0.0
    for i in range(FINE + 1):
        var p = _heat_path(Float64(i) / Float64(FINE))
        if i > 0:
            total += oklab_distance(pts[i - 1], p)
        pts.append(p)
        cum.append(total)
    var out = List[Lab]()
    var j = 0
    for k in range(n):
        var want = total * Float64(k) / Float64(max(1, n - 1))
        while j < FINE - 1 and cum[j + 1] < want:
            j += 1
        var seg = cum[j + 1] - cum[j]
        var f = 0.0 if seg <= 0 else (want - cum[j]) / seg
        f = _clamp01(f)
        var p = pts[j]
        var q = pts[j + 1]
        out.append(Lab(p.l + (q.l - p.l) * f, p.a + (q.a - p.a) * f, p.b + (q.b - p.b) * f))
    return out^


def heat_map(t: Float32) -> Color:
    """The map's colour at `t` (clamped to 0 .. 1), from `HEAT_SAMPLES` evenly spaced samples, nearest sample. Builds the
    table on each call: keep the result of `heat_map_table` for many lookups."""
    var table = heat_map_table(HEAT_SAMPLES)
    var u = Float64(t)
    u = _clamp01(u)
    var i = Int(u * Float64(HEAT_SAMPLES - 1) + 0.5)
    return oklab_to_srgb(table[i])
