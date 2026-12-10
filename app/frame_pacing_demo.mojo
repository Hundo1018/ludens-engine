"""The demo game through the engine's loop (game/loop.mojo, ludens-engine #126) at a display rate, for
`scripts/frame_pacing.py`: the ball rolls to the right in the "bare" scene (D held, 60 Hz step) and each display frame
draws it through `FrameLoop.items` / `FrameLoop.camera`, as `App` does.

`demo_pace` returns, over the second second (the first is start-up): frames in which the drawn ball does not move, the
worst drawn step against the ball's mean step over that second for the ball and for the camera, and the median CPU time of a
display frame (advance: the frame's ticks; items + camera: interpolation and scene extraction)."""
from game.demo_mode import DemoMode
from game.intent import Intent
from game.loop import FrameLoop
from std.time import perf_counter_ns


def _median(mut v: List[UInt64]) -> UInt64:
    if len(v) == 0:
        return 0
    for i in range(1, len(v)):  # insertion sort: a few hundred values
        var x = v[i]
        var j = i - 1
        while j >= 0 and v[j] > x:
            v[j + 1] = v[j]
            j -= 1
        v[j + 1] = x
    return v[len(v) // 2]


def demo_pace(display_hz: Int, interpolate: Bool) raises -> Tuple[Int, Float64, Float64, UInt64, UInt64]:
    """(still frames, worst ball step error, worst camera step error, median frame ns with ticks, median frame ns)."""
    var m = DemoMode()
    _ = m.reset(0, "bare")
    var lp = FrameLoop()
    lp.interpolate = interpolate
    var frames = 2 * display_hz
    var xs = List[Float64]()
    var cams = List[Float64]()
    var ns_tick = List[UInt64]()
    var ns_all = List[UInt64]()
    for f in range(frames):
        var t0 = perf_counter_ns()
        var n = lp.advance(m, Intent(0, 1, 0, 0, False, False, False), 1.0 / Float64(display_hz))
        var items = lp.items(m)
        var cam = lp.camera(m)
        var dt = UInt64(perf_counter_ns() - t0)
        xs.append(Float64(items[len(items) - 1].pos[0]))  # the ball is the last item
        cams.append(Float64(cam.position[0]))
        if f >= display_hz:
            ns_all.append(dt)
            if n > 0:
                ns_tick.append(dt)
    # the ideal step is the ball's own mean step over the window: rolling contact makes its speed about 1 % under the
    # velocity the game sets, which is physics, not pacing
    var ideal = (xs[frames - 1] - xs[display_hz - 1]) / Float64(frames - display_hz)
    var still = 0
    var err = Float64(0)
    var cerr = Float64(0)
    for i in range(display_hz, frames):
        var d = xs[i] - xs[i - 1]
        if d < ideal * 0.01:
            still += 1
        err = max(err, abs(d - ideal) / ideal)
        cerr = max(cerr, abs((cams[i] - cams[i - 1]) - ideal) / ideal)
    return (still, err, cerr, _median(ns_tick), _median(ns_all))
