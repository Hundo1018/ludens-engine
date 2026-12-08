# The transition state of game/transition.mojo (ludens-engine #212), CPU only: progress over time, the cross-fade's step whose
# product leaves the old frame exactly 1 - p, the CPU model per kind, and the reduced-motion rule.
from harness.runner import Suite
from game.access_filters import Rgb
from game.transition import (
    TRANSITION_CIRCLE, TRANSITION_CROSS, TRANSITION_FADE_IN, TRANSITION_FADE_OUT, TRANSITION_NONE, TRANSITION_WIPE,
    Transition, circle_covered, for_access, step_alpha, transition_pixel, wipe_covered,
)


def main() raises:
    var s = Suite("game_transition")
    var tr = Transition()
    s.check(not tr.active() and tr.uniforms()[0] == 0, "no transition: kind 0")
    tr.begin(TRANSITION_FADE_OUT, 400, Rgb(0.1, 0.2, 0.3, 1))
    var ps = List[Float32]()
    for _ in range(30):
        tr.step(1000.0 / 60.0)
        ps.append(tr.progress())
    s.check(abs(ps[11] - 0.5) < 1e-5 and ps[29] == 1 and tr.done(), "400 ms: 0.5 after 12 frames, 1 after 24, then done")
    s.check(tr.active(), "a finished fade-out stays on its colour (still active) until end()")
    tr.end()
    s.check(not tr.active(), "end(): no transition")
    var bad = False
    try:
        tr.begin(9, 100)
    except:
        bad = True
    s.check(bad, "an unknown kind is refused")

    # the cross-fade: the product of (1 - a) is 1 - p at every frame
    var cf = Transition()
    cf.begin(TRANSITION_CROSS, 300)
    var keep = Float32(1)
    var worst = Float32(0)
    for _ in range(20):
        cf.step(1000.0 / 60.0)
        var u = cf.uniforms()
        keep *= 1 - u[2]
        worst = max(worst, abs(keep - (1 - u[1])))
    print("  cross-fade: largest |old share - (1 - p)| over 20 frames", worst)
    s.check(worst < 1e-5, "cross-fade: the old frame's share is 1 - p every frame (within 1e-5)")
    s.check(step_alpha(1, 1) == 1 and step_alpha(0.5, 0.75) == 0.5, "step_alpha: (p - last) / (1 - last)")

    # the CPU model
    var a = Rgb(0.2, 0.4, 0.6, 1)
    var b = Rgb(0.8, 0.0, 1.0, 1)
    var col = Rgb(0, 0, 0, 1)
    var u = SIMD[DType.float32, 8](Float32(TRANSITION_FADE_OUT), 0.25, 1, 0, 0, 0, 0, 0)
    var o = transition_pixel(u, 5, 5, 10, 10, a, b)
    s.check(abs(o[0] - 0.15) < 1e-6 and abs(o[2] - 0.45) < 1e-6, "fade out 0.25 to black: 0.75 of the frame")
    u[0] = Float32(TRANSITION_FADE_IN)
    o = transition_pixel(u, 5, 5, 10, 10, a, b)
    s.check(abs(o[1] - 0.1) < 1e-6, "fade in 0.25 from black: 0.25 of the frame")
    s.check(wipe_covered(0, 0.5, 0.25, 0.5) and not wipe_covered(0, 0.5, 0.75, 0.5), "wipe left to right at 0.5: the left half is new")
    s.check(wipe_covered(1.5707964, 0.5, 0.5, 0.25) and not wipe_covered(1.5707964, 0.5, 0.5, 0.75), "wipe top to bottom: the top half")
    s.check(circle_covered(0.5, 160, 90, 320, 180) and not circle_covered(0.5, 5, 5, 320, 180), "circle 0.5: the centre, not the corner")
    var none = SIMD[DType.float32, 8](0.0)
    s.check(transition_pixel(none, 1, 1, 10, 10, a, b) == a, "kind 0: the frame unchanged")
    _ = col

    # reduced motion
    var w = Transition()
    w.begin(TRANSITION_WIPE, 200)
    w.step(50)
    var rm = w.uniforms(True)
    s.check(Int(rm[0]) == TRANSITION_CROSS and abs(rm[2] - 0.25) < 1e-6, "reduce motion: a wipe is sent as a cross-fade of the same progress")
    var c2 = Transition()
    c2.begin(TRANSITION_CIRCLE, 200)
    c2.step(100)
    var raw = c2.uniforms(False)
    var host = for_access(raw, True)
    s.check(Int(host[0]) == TRANSITION_CROSS and host[2] == 0, "the host's check: a circle that reached it with reduce motion on holds the old frame")
    s.check(for_access(raw, False) == raw, "reduce motion off: unchanged")
    _ = TRANSITION_NONE
    s.finish()
