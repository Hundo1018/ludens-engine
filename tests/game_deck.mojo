# The Steam Deck screen check on the demo game (ludens-engine #215, ui/legibility.mojo): its HUD at 1280x800 (the Deck's
# screen) and 1280x720, at text scale 100 / 150 / 200 % and both locales, paused so every panel shows: every text's capitals
# are at least 9 px, ink and panels stay on screen. Prints the smallest text found. The F2 tuning panel (`overlay`) is a
# developer tool drawn in the 5 x 7 dot font, not SDF text, and is not checked.
from harness.runner import Suite
from game.demo_mode import DemoMode
from ui.geom import Insets
from ui.legibility import DECK_GOOD_PX, DECK_MIN_PX, legibility
from ui.scale import UiEnv
from ui.sdf_font import SdfFont


def main() raises:
    var s = Suite("game_deck")
    var font: SdfFont
    with open("assets/fonts/NotoSansTC-Regular-24.lfont", "r") as f:
        font = SdfFont(f.read_bytes())
    var smallest = Float32(1000)
    var sizes_w = [Float32(1280), Float32(1280)]
    var sizes_h = [Float32(800), Float32(720)]
    for si in range(2):
        for scale in [Float32(1.0), Float32(1.5), Float32(2.0)]:
            for loc in range(2):
                var g = DemoMode()
                g.set_font_metrics(font.m)
                g.paused = True
                g.set_ui_env(UiEnv(scale, Insets.none(), loc, False))
                var w = sizes_w[si]
                var h = sizes_h[si]
                var hud = legibility(g.hud(w, h, 1.0), font.m, w, h)
                var label = String(Int(w)) + "x" + String(Int(h)) + " text " + String(Int(scale * 100)) + "% locale " + String(loc)
                for p in hud.problems:
                    print("    HUD " + label + ": " + p)
                s.check(hud.ok() and hud.texts == 3, label + ": HUD (" + String(hud.texts) + " texts) legible and on screen, smallest capitals " + String(hud.smallest_px) + " px")
                if hud.texts > 0:
                    smallest = min(smallest, hud.smallest_px)
    print("  smallest capitals at 1280x800 / 1280x720:", smallest, "px (floor", DECK_MIN_PX, ", recommended", DECK_GOOD_PX, ")")
    s.check(smallest >= DECK_MIN_PX, "every text of the demo is at least the 9 px floor")
    s.finish()
