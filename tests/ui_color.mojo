"""OKLab helpers and the heat map (ui/color.mojo, ludens-engine #205): published reference values, sRGB round trips,
mixing, LCh, and the spacing and gamut of the heat map. `pixi run -e wasm test-ui`."""
from ui.color import (
    HEAT_SAMPLES, Lab, heat_map, heat_map_table, in_srgb_gamut, mix_oklab, oklab_distance, oklab_to_oklch,
    oklab_to_srgb, oklch_to_oklab, srgb_to_oklab, xyz_to_oklab,
)
from ui.draw import Color
from std.math import sqrt


struct T:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def check(mut self, ok: Bool, label: String):
        print("  [" + ("PASS" if ok else "FAIL") + "] " + label)
        if ok:
            self.passed += 1
        else:
            self.failed += 1


def err(p: Lab, l: Float64, a: Float64, b: Float64) -> Float64:
    return max(abs(p.l - l), max(abs(p.a - a), abs(p.b - b)))


def main() raises:
    var t = T()
    # sRGB primaries and white: the OKLab values CSS Color 4 lists (5 decimals).
    var e = 0.0
    e = max(e, err(srgb_to_oklab(Color(1, 0, 0, 1)), 0.62796, 0.22486, 0.12585))
    e = max(e, err(srgb_to_oklab(Color(0, 1, 0, 1)), 0.86644, -0.23389, 0.17950))
    e = max(e, err(srgb_to_oklab(Color(0, 0, 1, 1)), 0.45201, -0.03246, -0.31153))
    e = max(e, err(srgb_to_oklab(Color(1, 1, 1, 1)), 1.0, 0.0, 0.0))
    t.check(e <= 1e-4, "sRGB red, green, blue, white against the published OKLab values: max error " + String(e))
    # Ottosson's table, XYZ to OKLab (published with 3 decimals, so within half a unit of the last place).
    var ex = 0.0
    ex = max(ex, err(xyz_to_oklab(0.950, 1.000, 1.089), 1.000, 0.000, 0.000))
    ex = max(ex, err(xyz_to_oklab(1.0, 0.0, 0.0), 0.450, 1.236, -0.019))
    ex = max(ex, err(xyz_to_oklab(0.0, 1.0, 0.0), 0.922, -0.671, 0.263))
    ex = max(ex, err(xyz_to_oklab(0.0, 0.0, 1.0), 0.153, -1.415, -0.449))
    t.check(ex <= 5e-4, "Ottosson's XYZ table (3 decimals): max error " + String(ex))

    # Round trip over a 17^3 grid of sRGB colours.
    var worst = 0.0
    for r in range(17):
        for g in range(17):
            for b in range(17):
                var c = Color(Float32(r) / 16, Float32(g) / 16, Float32(b) / 16, 1)
                var back = oklab_to_srgb(srgb_to_oklab(c))
                worst = max(worst, Float64(max(abs(back.r - c.r), max(abs(back.g - c.g), abs(back.b - c.b)))))
    t.check(worst <= 1.0 / 255.0, "sRGB -> OKLab -> sRGB over 4,913 colours: max error " + String(worst) + " (limit 1/255)")

    var lab = srgb_to_oklab(Color(0.2, 0.6, 0.9, 1))
    var again = oklch_to_oklab(oklab_to_oklch(lab))
    t.check(err(again, lab.l, lab.a, lab.b) < 1e-12, "OKLab -> OKLCh -> OKLab")

    var m0 = mix_oklab(Color(1, 0, 0, 1), Color(0, 0, 1, 0), 0)
    var m1 = mix_oklab(Color(1, 0, 0, 1), Color(0, 0, 1, 0), 1)
    var mid = mix_oklab(Color(0, 0, 0, 1), Color(1, 1, 1, 1), 0.5)
    t.check(abs(m0.r - 1) < 1e-6 and abs(m1.b - 1) < 1e-6 and abs(m1.a) < 1e-6, "mix at 0 and 1 gives the ends, alpha too")
    var mid_l = srgb_to_oklab(mid).l
    t.check(abs(mid_l - 0.5) < 1e-3, "black and white mixed at 0.5 have OKLab lightness 0.5 (got " + String(mid_l) + "; sRGB 0.5 grey has 0.598)")

    var table = heat_map_table(HEAT_SAMPLES)
    var d = List[Float64]()
    var all_in = True
    var rising = True
    for i in range(len(table)):
        if not in_srgb_gamut(table[i]):
            all_in = False
        if i > 0:
            d.append(oklab_distance(table[i - 1], table[i]))
            if table[i].l <= table[i - 1].l:
                rising = False
    var mean = 0.0
    for x in d:
        mean += x
    mean /= Float64(len(d))
    var var_ = 0.0
    for x in d:
        var_ += (x - mean) * (x - mean)
    var cv = sqrt(var_ / Float64(len(d))) / mean
    t.check(cv < 0.05, "heat map: 256 samples, coefficient of variation of neighbour distances " + String(cv * 100) + " % (limit 5 %)")
    t.check(all_in and rising, "every sample is inside sRGB and lightness rises")
    var lo = heat_map(0)
    var hi = heat_map(1)
    t.check(srgb_to_oklab(lo).l < 0.32 and srgb_to_oklab(hi).l > 0.93, "heat_map(0) is dark, heat_map(1) is light")
    print("ui_color:", t.passed, "passed,", t.failed, "failed")
    if t.failed > 0:
        raise Error("ui_color failed")
