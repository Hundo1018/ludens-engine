# Display settings of game/display.mojo (ludens-engine #215), CPU only: values and caps, the profile rows and what a profile
# from another platform leaves, and the fps cap's frame count, gaps and jitter on several display rates.
from harness.runner import Suite
from game.access import without_access_rows
from game.display import (
    WindowMode, DISPLAY_CAP_ALL, DISPLAY_CAP_FPS, DISPLAY_CAP_FULLSCREEN, DISPLAY_CAP_SCALE, DisplaySettings,
    FrameCap, display_rows,
)
from platform.device import DEV_INVALID, DEV_OK, DEV_UNSUPPORTED


def count(fps: Int, hz: Int, seconds: Int, jitter_ms: Float64, hint: Bool) -> List[Int]:
    """[frames drawn, longest gap in refreshes, shortest gap] over `seconds` of a `hz` display."""
    var cap = FrameCap()
    var period = 1000.0 / Float64(hz)
    var drawn = 0
    var last = -1
    var longest = 0
    var shortest = 1000000
    for i in range(hz * seconds):
        var j = Float64((i * 7919) % 11 - 5) / 5.0 * jitter_ms
        if cap.due(5000.0 + Float64(i) * period + j, fps, period if hint else 0.0):
            drawn += 1
            if last >= 0:
                longest = max(longest, i - last)
                shortest = min(shortest, i - last)
            last = i
    return [drawn, longest, shortest]


def main() raises:
    var s = Suite("game_display")
    var d = DisplaySettings()
    s.check(d.rows() == "", "defaults write no rows")
    s.check(d.set("scale", "100") == DEV_OK and d.set("vsync", "on") == DEV_OK and d.set("fps", "0") == DEV_OK and d.set("window", "windowed") == DEV_OK, "every default is accepted with no caps")
    s.check(d.set("scale", "75") == DEV_UNSUPPORTED and d.set("window", "fullscreen") == DEV_UNSUPPORTED and d.set("fps", "60") == DEV_UNSUPPORTED and d.set("vsync", "off") == DEV_UNSUPPORTED, "with no caps every other value is DEV_UNSUPPORTED")
    s.check(d.scale == 100 and d.window == WindowMode.windowed and d.fps == 0 and d.vsync, "and nothing changed")
    d.caps = DISPLAY_CAP_FULLSCREEN | DISPLAY_CAP_SCALE | DISPLAY_CAP_FPS
    s.check(d.set("scale", "49") == DEV_INVALID and d.set("scale", "101") == DEV_INVALID and d.set("scale", "x") == DEV_INVALID, "scale outside 50 .. 100: DEV_INVALID")
    s.check(d.set("fps", "45") == DEV_INVALID and d.set("window", "tiny") == DEV_INVALID and d.set("gamma", "2") == DEV_INVALID and d.set_line("scale") == DEV_INVALID, "unknown values, keys and lines: DEV_INVALID")
    s.check(d.set_line("scale 50") == DEV_OK and d.set_line("fps 120") == DEV_OK and d.set_line("window fullscreen") == DEV_OK, "web caps: scale, fps, fullscreen apply")
    s.check(d.set_line("window borderless") == DEV_UNSUPPORTED and d.set_line("vsync off") == DEV_UNSUPPORTED, "web caps: borderless and vsync off refused")
    s.check(d.scaled(960) == 480 and d.scaled(541) == 271 and d.scaled(1) == 1, "scaled(): 960 -> 480, 541 -> 271 (rounded), never 0")
    var rows = d.rows()
    s.check(rows == "display window fullscreen\ndisplay scale 50\ndisplay fps 120\n", "rows: " + rows)
    var back = DisplaySettings()
    back.caps = d.caps
    var probs = back.load_rows("ludens-profile 1\njump key:KeyJ\naccess shake 30\n" + rows)
    s.check(len(probs) == 0 and back.rows() == rows, "rows round-trip through load_rows; other rows are ignored")
    var full = DisplaySettings()
    full.caps = DISPLAY_CAP_ALL
    s.check(full.set_line("window borderless") == DEV_OK and full.set_line("vsync off") == DEV_OK and full.window == WindowMode.borderless and not full.vsync, "all caps: borderless and vsync off apply")
    var web = DisplaySettings()
    web.caps = d.caps
    var p2 = web.load_rows(full.rows() + "display fps 30\ndisplay scale 300\n")
    s.check(len(p2) == 3 and web.window == WindowMode.windowed and web.vsync and web.fps == 30 and web.scale == 100, "a desktop profile on the web: borderless, vsync off and a bad scale are reported (3), fps 30 applies")
    s.check(p2[0] == "1: display window borderless: unsupported here", "the message names the row: " + p2[0])
    s.check(display_rows("a\ndisplay fps 30\naccess x 1\n") == "display fps 30\n", "display_rows keeps only display rows")
    s.check(without_access_rows("jump key:KeyJ\naccess shake 30\ndisplay fps 30\n") == "jump key:KeyJ\n", "the bindings never see display rows")
    s.check(d.json() == '{"window":"fullscreen","scale":50,"vsync":true,"fps":120,"caps":21}', "json: " + d.json())

    # the fps cap over 10 s
    var r = count(60, 144, 10, 0.5, True)
    s.check(r[0] == 600 and r[1] == 3 and r[2] == 2, "60 on 144 Hz, +-0.5 ms jitter: " + String(r[0]) + " frames, gaps 2 to 3 refreshes")
    r = count(30, 144, 10, 0.5, True)
    s.check(r[0] == 300 and r[1] == 5 and r[2] == 4, "30 on 144 Hz: " + String(r[0]) + " frames, gaps " + String(r[2]) + " to " + String(r[1]))
    r = count(120, 144, 10, 0.5, True)
    s.check(r[0] == 1200 and r[1] == 2 and r[2] == 1, "120 on 144 Hz: " + String(r[0]) + " frames")
    r = count(60, 60, 10, 0.5, True)
    s.check(r[0] == 600 and r[1] == 1, "60 on 60 Hz: every refresh (" + String(r[0]) + ")")
    r = count(120, 60, 10, 0.5, True)
    s.check(r[0] == 600 and r[1] == 1, "120 on 60 Hz: every refresh, the display is the limit (" + String(r[0]) + ")")
    r = count(60, 144, 10, 0.5, False)
    s.check(r[0] == 600, "60 on 144 Hz with no refresh hint (2 ms slack): " + String(r[0]))
    r = count(0, 144, 10, 0.5, True)
    s.check(r[0] == 1440, "no cap: every refresh (" + String(r[0]) + ")")
    var c = FrameCap()
    _ = c.due(10000.0, 60)
    s.check(not c.due(10005.0, 60) and c.due(10016.7, 60), "a refresh 5 ms after a frame is skipped, one at 16.7 ms draws")
    s.check(c.due(20000.0, 60) and c.due(500.0, 60), "after a 10 s gap or a clock that went back the cap starts again (draws at once)")
    s.finish()
