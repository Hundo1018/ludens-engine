"""Touch gestures (ludens-engine #17): a scripted finger sequence in, the recognized gestures out. Standard library only.

Build and run: `pixi run -e wasm test-ui`."""
from ui.gesture import (
    DOUBLE_TAP, DRAG, DRAG_END, DRAG_START, GestureConfig, GestureEvent, GestureRecognizer, LONG_PRESS, PINCH, PINCH_END, PINCH_START,
    TAP, Touch,
)


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def one(x: Float32, y: Float32) -> List[Touch]:
    var t = List[Touch]()
    t.append(Touch(x, y))
    return t^


def two(x0: Float32, y0: Float32, x1: Float32, y1: Float32) -> List[Touch]:
    var t = one(x0, y0)
    t.append(Touch(x1, y1))
    return t^


def kinds(ev: List[GestureEvent]) -> String:
    var s = String()
    for e in ev:
        s += String(e.kind) + " "
    return s


def main() raises:
    var c = Check()

    # tap: down, up 100 ms later
    var g = GestureRecognizer()
    c.ok(len(g.feed(one(50, 50), 0)) == 0, "finger down: nothing yet")
    c.ok(len(g.feed(one(52, 51), 50)) == 0, "small movement inside the slop: nothing")
    var ev = g.feed(List[Touch](), 100)
    c.ok(len(ev) == 1 and ev[0].kind == TAP and ev[0].x == 52, "lift-off after 100 ms: one tap at the last position")

    # too slow for a tap, and not a long press when lifted before LONG_MS
    g = GestureRecognizer()
    _ = g.feed(one(10, 10), 0)
    _ = g.feed(one(10, 10), 400)
    c.ok(len(g.feed(List[Touch](), 450)) == 0, "lifted after 450 ms inside the slop: neither tap nor long press")

    # long press once, and the lift is not a tap
    g = GestureRecognizer()
    _ = g.feed(one(10, 10), 0)
    ev = g.feed(one(10, 10), 500)
    c.ok(len(ev) == 1 and ev[0].kind == LONG_PRESS, "held 500 ms: long press")
    c.ok(len(g.feed(one(10, 10), 700)) == 0, "the long press is reported once")
    c.ok(len(g.feed(List[Touch](), 800)) == 0, "lifting after a long press is not a tap")

    # drag
    g = GestureRecognizer()
    _ = g.feed(one(100, 100), 0)
    ev = g.feed(one(130, 100), 16)
    c.ok(kinds(ev) == "2 3 " and ev[1].dx == 30, "leaving the slop: DRAG_START, then DRAG with dx = 30 from the start")
    ev = g.feed(one(135, 108), 32)
    c.ok(len(ev) == 1 and ev[0].kind == DRAG and ev[0].dx == 5 and ev[0].dy == 8, "next frame: DRAG with the movement since the last frame")
    c.ok(len(g.feed(one(135, 108), 48)) == 0, "no movement: no event")
    ev = g.feed(List[Touch](), 64)
    c.ok(len(ev) == 1 and ev[0].kind == DRAG_END, "lift-off ends the drag (no tap)")

    # pinch: spread from 100 apart to 150 apart
    g = GestureRecognizer()
    ev = g.feed(two(100, 100, 200, 100), 0)
    c.ok(len(ev) == 1 and ev[0].kind == PINCH_START and ev[0].x == 150, "second finger: PINCH_START at the midpoint")
    ev = g.feed(two(75, 100, 225, 100), 16)
    c.ok(len(ev) == 1 and ev[0].kind == PINCH and ev[0].scale == 1.5 and ev[0].dx == 0, "spread to 150: scale 1.5, midpoint did not move")
    ev = g.feed(two(85, 110, 235, 110), 32)
    c.ok(len(ev) == 1 and ev[0].scale == 1.5 and ev[0].dx == 10 and ev[0].dy == 10, "two-finger pan: midpoint movement reported")
    ev = g.feed(one(85, 110), 48)
    c.ok(len(ev) == 1 and ev[0].kind == PINCH_END, "one finger lifts: PINCH_END")
    c.ok(len(g.feed(one(200, 200), 64)) == 0, "the remaining finger moving does not start a drag")
    c.ok(len(g.feed(List[Touch](), 80)) == 0, "...and lifting it is not a tap")
    c.ok(len(g.feed(one(5, 5), 100)) == 0 and kinds(g.feed(List[Touch](), 150)) == "0 ", "a new touch after that works: a tap")

    # a drag that becomes a pinch
    g = GestureRecognizer()
    _ = g.feed(one(0, 0), 0)
    _ = g.feed(one(40, 0), 16)
    ev = g.feed(two(40, 0, 140, 0), 32)
    c.ok(kinds(ev) == "4 5 ", "a second finger during a drag: DRAG_END, then PINCH_START")

    # cancel (#203): the platform takes the touch away; no tap, a drag ends
    g = GestureRecognizer()
    _ = g.feed(one(50, 50), 0)
    c.ok(len(g.cancel(60)) == 0 and len(g.feed(List[Touch](), 80)) == 0, "down, then cancel: no tap, nothing after")
    _ = g.feed(one(0, 0), 100)
    _ = g.feed(one(40, 0), 116)
    c.ok(kinds(g.cancel(130)) == "4 ", "a drag cancelled: DRAG_END")

    # the default config is the old constants: a 260 ms press is not a tap; a looser config makes it one
    g = GestureRecognizer()
    _ = g.feed(one(0, 0), 0)
    c.ok(len(g.feed(List[Touch](), 260)) == 0, "default 250 ms: a 260 ms press is no tap")
    g = GestureRecognizer(GestureConfig(300, 500, 10, 0))
    _ = g.feed(one(0, 0), 0)
    c.ok(kinds(g.feed(List[Touch](), 260)) == "0 ", "tap_ms 300: a 260 ms press is a tap")
    var dp = GestureConfig.from_dp(250, 500, 8, 0, 2.5)
    c.ok(dp.slop == 20, "from_dp: 8 dp at density 2.5 is a 20 px slop (" + String(dp.slop) + ")")
    g = GestureRecognizer(dp)
    _ = g.feed(one(0, 0), 0)
    _ = g.feed(one(15, 0), 16)
    c.ok(kinds(g.feed(List[Touch](), 100)) == "0 ", "15 px of movement is still a tap inside a 20 px slop")

    # double tap on (300 ms): two taps in the window are one DOUBLE_TAP and no TAP; apart, two TAPs once each window passes
    var dt = GestureConfig(250, 500, 10, 300)
    g = GestureRecognizer(dt)
    var all = String()
    _ = g.feed(one(10, 10), 0)
    all += kinds(g.feed(List[Touch](), 80))
    all += kinds(g.feed(List[Touch](), 200))
    _ = g.feed(one(14, 12), 250)
    all += kinds(g.feed(List[Touch](), 330))
    all += kinds(g.feed(List[Touch](), 800))
    c.ok(all == "8 ", "double tap: one DOUBLE_TAP, no TAP (" + all + ")")
    g = GestureRecognizer(dt)
    all = String()
    _ = g.feed(one(10, 10), 0)
    all += kinds(g.feed(List[Touch](), 80))
    all += kinds(g.feed(List[Touch](), 300))
    c.ok(all == "", "the first tap waits for its window (" + all + ")")
    all += kinds(g.feed(List[Touch](), 400))
    c.ok(all == "0 ", "the window (300 ms after lift-off at 80) passed at 400: one TAP (" + all + ")")
    _ = g.feed(one(10, 10), 500)
    all += kinds(g.feed(List[Touch](), 560))
    all += kinds(g.feed(List[Touch](), 900))
    c.ok(all == "0 0 ", "a second tap 420 ms after the first lift-off is another TAP (" + all + ")")
    g = GestureRecognizer(dt)
    all = String()
    _ = g.feed(one(10, 10), 0)
    all += kinds(g.feed(List[Touch](), 80))
    all += kinds(g.feed(one(200, 10), 150))  # the first tap is sent when the far touch goes down
    all += kinds(g.feed(List[Touch](), 200))
    all += kinds(g.feed(List[Touch](), 600))
    c.ok(all == "0 0 ", "a second tap far away is two TAPs, not a double (" + all + ")")

    print("ui_gesture:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_gesture: " + String(c.failed) + " checks failed")
