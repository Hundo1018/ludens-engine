"""Touch gestures (ludens-engine #17): a scripted finger sequence in, the recognized gestures out. Standard library only.

Build and run: `pixi run -e wasm test-ui`."""
from ui.gesture import (
    GestureKind, GestureConfig, GestureEvent, GestureRecognizer, MAX_FINGERS, TouchPhase, Touch, TouchEvent,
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
        s += String(e.kind.code()) + " "
    return s


def main() raises:
    var c = Check()

    # tap: down, up 100 ms later
    var g = GestureRecognizer()
    c.ok(len(g.feed(one(50, 50), 0)) == 0, "finger down: nothing yet")
    c.ok(len(g.feed(one(52, 51), 50)) == 0, "small movement inside the slop: nothing")
    var ev = g.feed(List[Touch](), 100)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.tap and ev[0].x == 52, "lift-off after 100 ms: one tap at the last position")

    # too slow for a tap, and not a long press when lifted before LONG_MS
    g = GestureRecognizer()
    _ = g.feed(one(10, 10), 0)
    _ = g.feed(one(10, 10), 400)
    c.ok(len(g.feed(List[Touch](), 450)) == 0, "lifted after 450 ms inside the slop: neither tap nor long press")

    # long press once, and the lift is not a tap
    g = GestureRecognizer()
    _ = g.feed(one(10, 10), 0)
    ev = g.feed(one(10, 10), 500)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.long_press, "held 500 ms: long press")
    c.ok(len(g.feed(one(10, 10), 700)) == 0, "the long press is reported once")
    c.ok(len(g.feed(List[Touch](), 800)) == 0, "lifting after a long press is not a tap")

    # drag
    g = GestureRecognizer()
    _ = g.feed(one(100, 100), 0)
    ev = g.feed(one(130, 100), 16)
    c.ok(kinds(ev) == "2 3 " and ev[1].dx == 30, "leaving the slop: DRAG_START, then DRAG with dx = 30 from the start")
    ev = g.feed(one(135, 108), 32)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.drag and ev[0].dx == 5 and ev[0].dy == 8, "next frame: DRAG with the movement since the last frame")
    c.ok(len(g.feed(one(135, 108), 48)) == 0, "no movement: no event")
    ev = g.feed(List[Touch](), 64)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.drag_end, "lift-off ends the drag (no tap)")

    # pinch: spread from 100 apart to 150 apart
    g = GestureRecognizer()
    ev = g.feed(two(100, 100, 200, 100), 0)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.pinch_start and ev[0].x == 150, "second finger: PINCH_START at the midpoint")
    ev = g.feed(two(75, 100, 225, 100), 16)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.pinch and ev[0].scale == 1.5 and ev[0].dx == 0, "spread to 150: scale 1.5, midpoint did not move")
    ev = g.feed(two(85, 110, 235, 110), 32)
    c.ok(len(ev) == 1 and ev[0].scale == 1.5 and ev[0].dx == 10 and ev[0].dy == 10, "two-finger pan: midpoint movement reported")
    ev = g.feed(one(85, 110), 48)
    c.ok(len(ev) == 1 and ev[0].kind == GestureKind.pinch_end, "one finger lifts: PINCH_END")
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

    # double tap on (300 ms): two taps in the window are one GestureKind.double_tap and no GestureKind.tap; apart, two TAPs once each window passes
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

    # ---- per finger (`touch`): ids, events inside one frame, cancel, limits
    g = GestureRecognizer()
    all = String()
    all += kinds(g.touch(TouchEvent(7, TouchPhase.down, 30, 30, 1000)))
    var up_same = g.touch(TouchEvent(7, TouchPhase.up, 31, 30, 1000))  # down and up at the same time (one frame)
    all += kinds(up_same)
    c.ok(all == "0 " and up_same[0].x == 31, "down and up in the same ms: one TAP where it lifted (" + all + ")")
    all = String()
    all += kinds(g.touch(TouchEvent(7, TouchPhase.down, 30, 30, 1100)))  # the id is reused after its lift
    all += kinds(g.touch(TouchEvent(7, TouchPhase.up, 30, 30, 1150)))
    c.ok(all == "0 " and g.fingers() == 0, "a reused id is a new finger: another TAP (" + all + ")")

    g = GestureRecognizer()
    all = String()
    all += kinds(g.touch(TouchEvent(1, TouchPhase.down, 100, 100, 0)))
    all += kinds(g.touch(TouchEvent(2, TouchPhase.down, 200, 100, 0)))
    all += kinds(g.touch(TouchEvent(1, TouchPhase.move, 50, 100, 16)))
    all += kinds(g.touch(TouchEvent(2, TouchPhase.move, 250, 100, 16)))
    all += kinds(g.touch(TouchEvent(2, TouchPhase.up, 250, 100, 32)))
    all += kinds(g.touch(TouchEvent(1, TouchPhase.up, 50, 100, 33)))
    c.ok(all == "5 6 6 7 ", "two ids: PINCH_START, two PINCH, PINCH_END, the last finger makes nothing (" + all + ")")

    g = GestureRecognizer()
    _ = g.touch(TouchEvent(1, TouchPhase.down, 100, 100, 0))
    var ev2 = g.touch(TouchEvent(2, TouchPhase.down, 200, 100, 0))
    ev2 = g.touch(TouchEvent(1, TouchPhase.move, 50, 100, 16))
    c.ok(len(ev2) == 1 and ev2[0].kind == GestureKind.pinch and ev2[0].scale == 1.5 and ev2[0].dx == -25, "pinch scale 150/100 and the midpoint moved -25")

    g = GestureRecognizer()
    all = String()
    _ = g.touch(TouchEvent(4, TouchPhase.down, 10, 10, 0))
    all += kinds(g.touch(TouchEvent(4, TouchPhase.move, 40, 10, 16)))
    all += kinds(g.touch(TouchEvent(4, TouchPhase.cancel, 40, 10, 32)))
    c.ok(all == "2 3 4 " and g.fingers() == 0, "a cancelled drag ends with DRAG_END (" + all + ")")
    g = GestureRecognizer()
    all = String()
    _ = g.touch(TouchEvent(4, TouchPhase.down, 10, 10, 0))
    all += kinds(g.touch(TouchEvent(4, TouchPhase.cancel, 10, 10, 50)))
    c.ok(all == "", "a cancelled touch is not a tap (" + all + ")")
    g = GestureRecognizer()
    all = String()
    _ = g.touch(TouchEvent(1, TouchPhase.down, 100, 100, 0))
    _ = g.touch(TouchEvent(2, TouchPhase.down, 200, 100, 0))
    all += kinds(g.touch(TouchEvent(1, TouchPhase.cancel, 100, 100, 20)))
    all += kinds(g.touch(TouchEvent(2, TouchPhase.move, 260, 100, 40)))
    all += kinds(g.touch(TouchEvent(3, TouchPhase.down, 300, 100, 50)))  # a new finger while a cancelled one is still down
    all += kinds(g.touch(TouchEvent(3, TouchPhase.up, 300, 100, 60)))
    all += kinds(g.touch(TouchEvent(2, TouchPhase.up, 260, 100, 80)))
    c.ok(all == "7 ", "one finger of a pinch cancelled: PINCH_END, then nothing until all are up (" + all + ")")
    all = String()
    all += kinds(g.touch(TouchEvent(2, TouchPhase.down, 50, 50, 100)))
    all += kinds(g.touch(TouchEvent(2, TouchPhase.up, 50, 50, 150)))
    c.ok(all == "0 ", "after all are up, a tap works again (" + all + ")")

    g = GestureRecognizer()
    for i in range(MAX_FINGERS + 2):
        _ = g.touch(TouchEvent(i, TouchPhase.down, Float32(20 * i), 10, 0))
    c.ok(g.fingers() == MAX_FINGERS and g.refused == 2, "12 fingers down: 10 kept, 2 refused (" + String(g.refused) + ")")
    _ = g.touch(TouchEvent(11, TouchPhase.move, 5, 5, 10))  # the refused finger moves and lifts: refused again
    _ = g.touch(TouchEvent(11, TouchPhase.up, 5, 5, 20))
    _ = g.touch(TouchEvent(3, TouchPhase.down, 5, 5, 20))  # a down for an id that is down
    c.ok(TouchPhase.from_code(9) is None and TouchPhase.from_code(-1) is None and TouchPhase.from_code(3) == TouchPhase.cancel, "a phase number no host sends is refused where it comes in")
    c.ok(g.refused == 5 and g.fingers() == MAX_FINGERS, "unknown id moves and lifts, a second down: refused (" + String(g.refused) + ")")
    all = String()
    for i in range(MAX_FINGERS):
        all += kinds(g.touch(TouchEvent(i, TouchPhase.up, Float32(20 * i), 10, 30)))
    c.ok(g.fingers() == 0 and all.startswith("6 ") and all.endswith("7 "), "ten lifts: the pinch follows the first two left, then ends (" + all + ")")

    # long press reported by tick with no event; a lift after it is not a tap
    g = GestureRecognizer()
    all = String()
    _ = g.touch(TouchEvent(1, TouchPhase.down, 10, 10, 0))
    all += kinds(g.tick(400))
    all += kinds(g.tick(520))
    all += kinds(g.touch(TouchEvent(1, TouchPhase.up, 10, 10, 700)))
    c.ok(all == "1 ", "tick: LONG_PRESS at 520 ms, the lift makes nothing (" + all + ")")

    # the same events batched differently (two per call or one per call) give the same gestures
    var a = GestureRecognizer()
    var b = GestureRecognizer()
    var ka = String()
    var kb = String()
    var evs = List[TouchEvent]()
    evs.append(TouchEvent(1, TouchPhase.down, 100, 100, 0))
    for k in range(1, 30):
        evs.append(TouchEvent(1, TouchPhase.move, Float32(100 + 3 * k), Float32(100 + k), 4 * k))
        if k == 10:
            evs.append(TouchEvent(2, TouchPhase.down, 300, 120, 4 * k))
        if k > 10:
            evs.append(TouchEvent(2, TouchPhase.move, Float32(300 + 2 * k), 120, 4 * k))
    evs.append(TouchEvent(1, TouchPhase.up, 190, 130, 130))
    evs.append(TouchEvent(2, TouchPhase.up, 360, 120, 130))
    for i in range(len(evs)):
        ka += kinds(a.touch(evs[i]))
        if i % 3 == 2:
            ka += kinds(a.tick(evs[i].t_ms))
    for e in evs:
        kb += kinds(b.touch(e))
    c.ok(ka == kb and ka.startswith("2 3 3"), "ticks between events change nothing (" + String(ka.byte_length()) + " bytes)")

    print("ui_gesture:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_gesture: " + String(c.failed) + " checks failed")
