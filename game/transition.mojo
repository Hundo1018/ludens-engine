"""Full-screen transitions (ludens-engine #212): fade out to a colour, fade in from it, cross-fade, a straight wipe and a
circle wipe. This module keeps the progress and is the CPU model of the post stage in app/transition_post.mojo, which
tests/transition_native.mojo compares with it pixel by pixel.

    var tr = Transition()
    tr.begin(TransitionKind.fade_out, 400)           # 400 ms to black
    ... every frame: tr.step(dt_ms)
    if tr.done(): load the next level, then tr.begin(TransitionKind.fade_in, 400)
    # GameMode.transition() returns tr.uniforms(); the host applies it when its pipeline has TransitionPost

Kinds and what a pixel becomes at progress p (0 .. 1, linear in time; ease it with `eased` or core tweens if wanted):

| kind | pixel |
|---|---|
| `TransitionKind.none` | the frame unchanged |
| `TransitionKind.fade_out` | mix(frame, colour, p) |
| `TransitionKind.fade_in` | mix(colour, frame, p) |
| `TransitionKind.cross` | mix(prev, frame, a): `prev` is the stage's own output a frame ago, `a = (p - p_last) / (1 - p_last)`, so a still new scene shows exactly mix(old frame, new frame, p) |
| `TransitionKind.wipe` | the new frame where `dot(uv - 0.5, dir)` normalised to 0 .. 1 is below p, else `prev` (the old frame, never overwritten) |
| `TransitionKind.circle` | the new frame within p times the half-diagonal (in pixels) of the centre, else `prev` |

Reduced motion (`Access.reduce_motion`): `Transition.uniforms(reduce_motion)` sends a wipe or circle as a cross-fade of the
same progress, so only fades are shown. The host also passes every frame's uniforms through `for_access`, so a game that
forgets still shows no moving edge (the old frame is held, then the new one cut in).
"""
from std.math import cos, sin, sqrt
from game.access_filters import Rgb


enum TransitionKind(Equatable, ImplicitlyCopyable, Writable):
    """The stage's effect; `code()` is what its shader reads."""

    case none
    case fade_out
    case fade_in
    case cross
    case wipe
    case circle

    def code(self) -> Int:
        match self:
            case .none:
                return 0
            case .fade_out:
                return 1
            case .fade_in:
                return 2
            case .cross:
                return 3
            case .wipe:
                return 4
            case .circle:
                return 5

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .none
            case 1:
                return .fade_out
            case 2:
                return .fade_in
            case 3:
                return .cross
            case 4:
                return .wipe
            case 5:
                return .circle
            case _:
                raise Error(String("transition ", code))



struct Transition(Copyable, Movable):
    var kind: TransitionKind
    var duration_ms: Float32
    var elapsed_ms: Float32
    var color: Rgb
    var angle: Float32  # the wipe's direction, radians: 0 = left to right, pi / 2 = top to bottom
    var last_p: Float32  # the progress the stage drew last frame (for the cross-fade's step)
    var shown_p: Float32

    def __init__(out self):
        self.kind = .none
        self.duration_ms = 0
        self.elapsed_ms = 0
        self.color = Rgb(0, 0, 0, 1)
        self.angle = 0
        self.last_p = 0
        self.shown_p = 0

    def begin(mut self, kind: TransitionKind, duration_ms: Float32, color: Rgb = Rgb(0, 0, 0, 1), angle: Float32 = 0) raises:
        """Start `kind` lasting `duration_ms` (0 = at once)."""
        if duration_ms < 0:
            raise Error("Transition.begin: duration must be >= 0")
        self.kind = kind
        self.duration_ms = duration_ms
        self.elapsed_ms = 0
        self.color = color
        self.angle = angle
        self.last_p = 0
        self.shown_p = 0

    def step(mut self, dt_ms: Float32):
        if self.kind == .none:
            return
        self.elapsed_ms += dt_ms

    def progress(self) -> Float32:
        if self.kind == .none:
            return 0
        if self.duration_ms <= 0:
            return 1
        var p = self.elapsed_ms / self.duration_ms
        return Float32(0) if p < 0 else (Float32(1) if p > 1 else p)

    def done(self) -> Bool:
        return self.kind != .none and self.progress() >= 1

    def active(self) -> Bool:
        return self.kind != .none and not (self.done() and self.kind != .fade_out)

    def end(mut self):
        """Back to no transition (after a fade-in or a cross-fade has finished). A finished fade-out stays on its colour until this."""
        self.kind = .none

    def uniforms(mut self, reduce_motion: Bool = False) -> SIMD[DType.float32, 8]:
        """What the stage reads, for this frame: kind, progress, the cross-fade's step, unused, colour rgb, angle. Call once a
        frame: it advances the cross-fade's step. With `reduce_motion` a wipe or a circle is sent as a cross-fade."""
        var p = self.progress()
        var a = Float32(1)
        var k = self.kind
        if reduce_motion and (k == .wipe or k == .circle):
            k = .cross
        if k == .cross:
            a = step_alpha(self.last_p, p)
            self.last_p = p
        self.shown_p = p
        return SIMD[DType.float32, 8](Float32(k.code()), p, a, 0, self.color[0], self.color[1], self.color[2], self.angle)


def step_alpha(last_p: Float32, p: Float32) -> Float32:
    """The blend weight this frame so the old frame's share is 1 - p: (p - last_p) / (1 - last_p)."""
    if last_p >= 1:
        return 1
    var a = (p - last_p) / (1 - last_p)
    return Float32(0) if a < 0 else (Float32(1) if a > 1 else a)


def eased(p: Float32) -> Float32:
    """Smoothstep, for a game that wants the fade to start and end slowly."""
    return p * p * (3 - 2 * p)


def for_access(u: SIMD[DType.float32, 8], reduce_motion: Bool) -> SIMD[DType.float32, 8]:
    """The host's check: with reduced motion a wipe or a circle that reached it (a game that did not pass `reduce_motion` to
    `Transition.uniforms`) holds the old frame and cuts to the new one at the end: no moving edge either way."""
    if not reduce_motion:
        return u
    var k = Int(u[0] + 0.5)
    if k != TransitionKind.wipe.code() and k != TransitionKind.circle.code():
        return u
    var out = u
    out[0] = Float32(TransitionKind.cross.code())
    out[2] = Float32(1) if u[1] >= 1 else Float32(0)
    return out


def _mix(a: Rgb, b: Rgb, t: Float32) -> Rgb:
    return a + (b - a) * t


def wipe_covered(angle: Float32, p: Float32, u: Float32, v: Float32) -> Bool:
    """Whether uv (0 .. 1, y down) is on the new side of a straight wipe at progress p."""
    var dx = cos(angle)
    var dy = sin(angle)
    var span = (dx if dx > 0 else -dx) + (dy if dy > 0 else -dy)
    var s = ((u - 0.5) * dx + (v - 0.5) * dy) / span + 0.5
    return s < p


def circle_covered(p: Float32, px: Float32, py: Float32, w: Float32, h: Float32) -> Bool:
    """Whether pixel centre (px, py) is inside the circle wipe at progress p."""
    var dx = px - w * 0.5
    var dy = py - h * 0.5
    var r = p * 0.5 * sqrt(w * w + h * h)
    return dx * dx + dy * dy < r * r


def transition_pixel(u: SIMD[DType.float32, 8], px: Float32, py: Float32, w: Float32, h: Float32, frame: Rgb, prev: Rgb) -> Rgb:
    """The stage's output for one pixel centre (px, py) of a w x h frame: the CPU model of TransitionStyle's WGSL."""
    var p = u[1]
    var col = Rgb(u[4], u[5], u[6], 1)
    var k = Int(u[0] + 0.5)
    if k == TransitionKind.fade_out.code():
        return _mix(frame, col, p)
    if k == TransitionKind.fade_in.code():
        return _mix(col, frame, p)
    if k == TransitionKind.cross.code():
        return _mix(prev, frame, u[2])
    if k == TransitionKind.wipe.code():
        return frame if wipe_covered(u[7], p, px / w, py / h) else prev
    if k == TransitionKind.circle.code():
        return frame if circle_covered(p, px, py, w, h) else prev
    return frame
