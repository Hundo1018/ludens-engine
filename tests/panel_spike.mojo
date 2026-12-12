"""The #7 panel measurement's `GameMode` (editor/panel_spike.mojo): each scene changes what it says, and a static frame
leaves the HUD key alone so the host keeps the last HUD."""
from editor.panel_spike import PanelSpikeMode
from game.game_input import GameInput


def step(mut m: PanelSpikeMode, button: String = "") raises:
    var g = GameInput()
    g.pointer.width = 1280
    g.pointer.height = 720
    if button != "":
        g.set_button(button, True, True)
    m.step_input(g, 1.0 / 60.0)


def main() raises:
    var passed = 0
    var failed = 0

    var m = PanelSpikeMode.create()
    _ = m.reset(0, "static")
    for _ in range(5):
        step(m)
    var k0 = m.hud_key(1280, 720)
    var n = m.hud(1280, 720, 16).count()
    for _ in range(30):
        step(m)
    var ok = m.hud_key(1280, 720) == k0 and n > 100
    print("  [" + ("PASS" if ok else "FAIL") + "] static: 30 frames keep the HUD key; the HUD has", n, "draw commands")
    passed += 1 if ok else 0
    failed += 0 if ok else 1

    _ = m.reset(0, "scroll")
    for _ in range(30):
        step(m)
    ok = m.scroll.pos == Float32(29 * 7)
    print("  [" + ("PASS" if ok else "FAIL") + "] scroll: 7 px a frame (", m.scroll.pos, ")")
    passed += 1 if ok else 0
    failed += 0 if ok else 1

    _ = m.reset(0, "typing")
    var before = m.texts[1]
    for _ in range(13):
        step(m)
    ok = m.texts[1].byte_length() == before.byte_length() + 10
    print("  [" + ("PASS" if ok else "FAIL") + "] typing: 10 letters into the first string field (" + m.texts[1] + ")")
    passed += 1 if ok else 0
    failed += 0 if ok else 1

    _ = m.reset(0, "menu")
    for _ in range(41):
        step(m)
    ok = m.menu_sel == 2 and m.score == 410
    print("  [" + ("PASS" if ok else "FAIL") + "] menu: down every 20 frames (item", m.menu_sel, ") and the score moves (", m.score, ")")
    passed += 1 if ok else 0
    failed += 0 if ok else 1

    _ = m.reset(0, "static")
    step(m)
    step(m, "menu_down")
    step(m, "menu_down")
    step(m, "menu_ok")
    ok = m.menu_sel == 2 and m.chosen == 2
    print("  [" + ("PASS" if ok else "FAIL") + "] the menu's keys: down, down, OK chooses item 2 (", m.chosen, ")")
    passed += 1 if ok else 0
    failed += 0 if ok else 1

    print("panel_spike:", passed, "passed,", failed, "failed")
    if failed > 0:
        raise Error("panel_spike failed")
