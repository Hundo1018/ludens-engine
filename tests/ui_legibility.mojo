"""Text legibility and fit of a DrawList (ui/legibility.mojo, ludens-engine #215) on the committed font: the cap height of
a size, the 9 px floor, ink that leaves the screen, a rect wider than its text, a fill off screen. `pixi run -e wasm test-ui`."""
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.legibility import DECK_H, DECK_MIN_PX, DECK_W, legibility, text_px
from ui.sdf_font import SdfFont


def main() raises:
    var passed = 0
    var failed = 0
    var font: SdfFont
    with open("assets/fonts/NotoSansTC-Regular-24.lfont", "r") as f:
        font = SdfFont(f.read_bytes())
    var m = font.m.copy()
    var at24 = text_px(m, 24)
    var size9 = DECK_MIN_PX * m.em / m.cap_height  # the font size whose capitals are 9 px
    print("  cap height at 24 px:", at24, "px; 9 px capitals need a", size9, "px font")
    var white = Color(1, 1, 1, 1)
    var ok = abs(at24 - 17.592) < 0.01
    passed += 1 if ok else 0
    failed += 0 if ok else 1
    print("  [" + ("PASS" if ok else "FAIL") + "] cap height of the 24 px font is 17.592 px (the .lfont v2 header)")

    var dl = DrawList()
    dl.text(Rect(20, 20, 600, 40), "Jumps: 3", white, 16)
    dl.fill(Rect(10, 10, 300, 60), white)
    var r = legibility(dl, m, DECK_W, DECK_H)
    ok = r.ok() and r.texts == 1 and abs(r.smallest_px - text_px(m, 16)) < 1e-4
    passed += 1 if ok else 0
    failed += 0 if ok else 1
    print("  [" + ("PASS" if ok else "FAIL") + "] a 16 px text (" + String(r.smallest_px) + " px capitals) inside the screen: no problem, the rect being wider than the text does not count")

    var small = DrawList()
    small.text(Rect(20, 20, 200, 20), "tiny", white, 11)
    r = legibility(small, m, DECK_W, DECK_H)
    ok = len(r.problems) == 1 and r.problems[0].startswith("text \"tiny\" is 8.1 px tall")
    passed += 1 if ok else 0
    failed += 0 if ok else 1
    print("  [" + ("PASS" if ok else "FAIL") + "] an 11 px text has 8.1 px capitals, under 9: " + (r.problems[0] if len(r.problems) > 0 else "none"))
    var edge = DrawList()
    edge.text(Rect(1240, 20, 400, 40), "Paused", white, 24)
    edge.fill(Rect(1200, -5, 120, 40), white)
    r = legibility(edge, m, DECK_W, DECK_H)
    ok = len(r.problems) == 2 and r.problems[0].startswith("text \"Paused\" ink 12") and r.problems[1].startswith("fill 1200..1320")
    passed += 1 if ok else 0
    failed += 0 if ok else 1
    for p in r.problems:
        print("    " + p)
    print("  [" + ("PASS" if ok else "FAIL") + "] text ink past the right edge and a fill above the top are both reported")
    var exact = DrawList()
    exact.text(Rect(0, 0, 400, 40), "ABC", white, Float32(size9))
    r = legibility(exact, m, DECK_W, DECK_H)
    ok = r.ok() and abs(r.smallest_px - 9) < 1e-3
    passed += 1 if ok else 0
    failed += 0 if ok else 1
    print("  [" + ("PASS" if ok else "FAIL") + "] capitals of exactly 9 px pass")
    print("ui_legibility:", passed, "passed,", failed, "failed")
    if failed > 0:
        raise Error("ui_legibility failed")
