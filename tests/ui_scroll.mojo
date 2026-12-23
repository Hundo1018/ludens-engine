"""ScrollState and the scroll area (ludens-engine #201). Standard library only.

Synthetic drags at 60 frames a second: without friction the content stops where it is let go; with friction the speed falls
monotonically to 0 and the distance does not depend on the frame length; with snap points it rests on one; past an edge it
returns to the edge without passing it; an anchored row stays put when 5 rows are inserted above it. The scroll area widget:
a drag scrolls and does not click the button it started on, a tap still clicks, the wheel scrolls, the same input gives the
same draw list hash twice.

Build and run: `pixi run -e wasm test-ui`."""
from ui.geom import Rect
from ui.immediate import EditKey, Theme, Ui
from ui.scroll import ScrollState, ScrollState2

comptime FRAME = Float32(1000.0 / 60.0)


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


def fling(mut s: ScrollState, px_per_frame: Float32, frames: Int, mut t: Float32):
    """Drag `frames` frames at `px_per_frame`, then let go."""
    for _ in range(frames):
        t += FRAME
        s.drag(px_per_frame, t)
    s.release(t)


def run_until_rest(mut s: ScrollState, dt: Float32, max_frames: Int = 2000) -> Int:
    var n = 0
    while s.moving() and n < max_frames:
        s.step(dt)
        n += 1
    return n


struct Area:
    var s: ScrollState
    var clicks: List[Int]

    def __init__(out self):
        self.s = ScrollState()
        self.clicks = List[Int]()


def area_frame(mut ui: Ui, mut a: Area, mx: Float32, my: Float32, down: Bool, wheel: Float32 = 0):
    """A 200 x 100 scroll area over 20 buttons of 30 px (600 px of content)."""
    ui.begin_frame_input(mx, my, down, None, List[Int](), wheel)
    var top = ui.begin_scroll(Rect(0, 0, 200, 100), a.s, 600)
    for i in range(20):
        ui.push_id(UInt64(i))
        if ui.button(Rect(0, top + Float32(i) * 30, 200, 28), "row " + String(i)):
            a.clicks.append(i)
        ui.pop_id()
    ui.end_scroll()


def main() raises:
    var c = Check()

    # ---- no friction: stops where let go
    var s = ScrollState()
    s.set_extent(1000, 200)
    var t = Float32(0)
    fling(s, 10, 6, t)
    c.ok(s.pos == 60 and not s.moving(), "friction 0: 6 drags of 10 px, let go: rests at 60, no inertia")

    # ---- inertia: monotone to 0, frame-length independent
    var a = ScrollState()
    a.set_extent(10000, 200)
    a.friction = 0.997
    t = 0
    fling(a, 10, 6, t)
    var v0 = a.vel
    var mono = True
    var last = a.vel
    var steps = 0
    while a.moving() and steps < 5000:
        a.step(FRAME)
        if a.vel > last or a.vel < 0:
            mono = False
        last = a.vel
        steps += 1
    print("  release velocity", v0, "px/ms ; came to rest after", steps, "frames at", a.pos, "; predicted", 60 + v0 / 0.0030045)
    c.ok(v0 > 0.59 and v0 < 0.61, "the velocity from the last 100 ms of samples: 10 px per 16.7 ms = 0.6 px/ms")
    c.ok(mono and a.vel == 0, "the speed falls monotonically to 0")
    var b = ScrollState()
    b.set_extent(10000, 200)
    b.friction = 0.997
    t = 0
    fling(b, 10, 6, t)
    _ = run_until_rest(b, FRAME / 4)
    print("  rest at 60 fps", a.pos, ", at 240 fps", b.pos)
    c.ok(abs(a.pos - b.pos) < 2.0, "the distance does not depend on the frame length (60 against 240 steps a second, within 2 px)")

    # ---- snap points
    var sn = ScrollState()
    sn.set_extent(1000, 100)
    sn.friction = 0.997
    for k in range(10):
        sn.snap.append(Float32(k) * 100)
    t = 0
    fling(sn, 10, 6, t)
    _ = run_until_rest(sn, FRAME)
    var on_snap = False
    for k in range(10):
        if sn.pos == Float32(k) * 100:
            on_snap = True
    print("  snap: rests at", sn.pos)
    c.ok(on_snap and not sn.moving(), "with snap points it rests on one")
    var ns = ScrollState()
    ns.set_extent(1000, 100)
    for k in range(10):
        ns.snap.append(Float32(k) * 100)
    t = 0
    fling(ns, 10, 4, t)  # 40 px, no friction
    _ = run_until_rest(ns, FRAME)
    c.ok(ns.pos == 0, "no friction: let go at 40, settles to the nearest snap point 0")
    ns.wheel(1)
    _ = run_until_rest(ns, FRAME)
    c.ok(ns.pos == 100, "a wheel step goes to the next snap point (100)")

    # ---- overscroll and the return to the edge
    var o = ScrollState()
    o.set_extent(500, 200)
    o.overscroll = 80
    t = 0
    fling(o, -20, 10, t)  # 200 px up past the top
    var peak = o.pos
    var crossed = False
    var prev = o.pos
    var back_monotone = True
    var n = 0
    while o.moving() and n < 2000:
        o.step(FRAME)
        if o.pos > 0:
            crossed = True
        if o.pos < prev:
            back_monotone = False
        prev = o.pos
        n += 1
    print("  overscroll: pulled to", peak, "(limit -80), back at", o.pos, "after", n, "frames")
    c.ok(peak < 0 and peak > -80, "a drag past the top is resisted and stays within the 80 px overscroll")
    c.ok(o.pos == 0 and not crossed and back_monotone, "it returns to the edge without passing it (no oscillation)")
    var cl = ScrollState()
    cl.set_extent(500, 200)
    t = 0
    fling(cl, -20, 10, t)
    c.ok(cl.pos == 0, "overscroll 0: clamped at the edge")
    var runover = ScrollState()
    runover.set_extent(500, 200)
    runover.friction = 0.998
    runover.overscroll = 60
    t = 0
    fling(runover, 20, 10, t)  # towards the end at 1.2 px/ms
    var maxp = Float32(0)
    var m = 0
    while runover.moving() and m < 3000:
        runover.step(FRAME)
        maxp = max(maxp, runover.pos)
        m += 1
    print("  inertia past the end: furthest", maxp, ", rest", runover.pos)
    c.ok(maxp > 300 and maxp <= 360 + 1e-3 and runover.pos == 300, "inertia runs into the overscroll (at most 60 px) and comes back to 300")

    # ---- anchoring: 5 rows of 30 px inserted above the anchored row
    var an = ScrollState()
    an.set_extent(3000, 200)
    an.pos = 400
    an.anchor(UInt64(17), 17 * 30)  # row 17 at content offset 510: on screen at 510 - 400 = 110
    var before = Float32(17 * 30) - an.pos
    an.set_extent(3150, 200)
    an.anchor(UInt64(17), 22 * 30)  # now row 22
    var after = Float32(22 * 30) - an.pos
    c.ok(before == after and an.pos == 550, "5 rows inserted above: the anchored row stays at y 110 on screen (pos 400 -> 550)")

    # ---- two axes
    var map = ScrollState2()
    map.set_extent(4000, 3000, 800, 600)
    t = 0
    for _ in range(5):
        t += FRAME
        map.drag(12, -4, t)
    map.release(t)
    c.ok(map.x.pos == 60 and map.y.pos == 0, "2D: x moves 60, y clamped at its top edge")

    # ---- the scroll area widget
    var ui = Ui(Theme.dark())
    var ar = Area()
    area_frame(ui, ar, 50, 45, False)
    area_frame(ui, ar, 50, 45, True)  # press on row 1
    area_frame(ui, ar, 50, 45, False)
    c.ok(len(ar.clicks) == 1 and ar.clicks[0] == 1 and ar.s.pos == 0, "a tap still clicks row 1")
    area_frame(ui, ar, 50, 80, True)  # press on row 2
    for k in range(6):
        area_frame(ui, ar, 50, 80 - Float32(k + 1) * 10, True)  # drag 60 px up
    area_frame(ui, ar, 50, 20, False)
    print("  drag 60 px: pos", ar.s.pos, ", clicks", len(ar.clicks))
    c.ok(ar.s.pos == 60 and len(ar.clicks) == 1, "a drag scrolls the content 60 px and clicks nothing")
    area_frame(ui, ar, 50, 50, False, 1)
    c.ok(ar.s.pos == 100, "a wheel notch scrolls 40 px")
    area_frame(ui, ar, 50, 150, False)
    var hot_outside = ui.hot
    c.ok(hot_outside == -1, "a row scrolled below the area's bottom takes no pointer")
    # the area goes away under the finger that drags it (its page was closed): another one, with another id, scrolls after that
    area_frame(ui, ar, 50, 80, True)
    area_frame(ui, ar, 50, 40, True)
    for held in [True, False, False]:
        ui.begin_frame(50, 40, held, None)
        ui.end_frame()
    var other = Area()
    for y in [80, 80, 40]:
        ui.begin_frame(50, Float32(y), True, None)
        _ = ui.button(Rect(300, 0, 20, 20), "first")
        _ = ui.begin_scroll(Rect(0, 0, 200, 100), other.s, 600)
        ui.end_scroll()
        ui.end_frame()
    c.ok(other.s.pos == 40, "an area that went away while it was dragged: the next one still scrolls (" + String(other.s.pos) + ")")
    # determinism
    var u1 = Ui(Theme.dark())
    var u2 = Ui(Theme.dark())
    var a1 = Area()
    var a2 = Area()
    a1.s.friction = 0.995
    a2.s.friction = 0.995
    for k in range(40):
        var y = Float32(90) - Float32(min(k, 8)) * 9
        var d = k < 9
        area_frame(u1, a1, 50, y, d)
        area_frame(u2, a2, 50, y, d)
    c.ok(u1.list.hash() == u2.list.hash() and a1.s.pos == a2.s.pos, "the same input twice: the same draw list hash and position")
    print("  fling in the area: pos", a1.s.pos, "after 40 frames, draw list hash", u1.list.hash())

    print("ui_scroll:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_scroll failed")
