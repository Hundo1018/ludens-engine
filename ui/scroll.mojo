"""Scroll state with inertia, snap points, overscroll and anchoring (ludens-engine #201). No widget: a list, a scroll area or a
map pan keeps a `ScrollState` (one axis) or `ScrollState2` (two) and feeds it pointer drags, wheel steps and frame time.

    var s = ScrollState()
    s.set_extent(content_h, view_h)       # pos runs from 0 to content_h - view_h
    s.friction = 0.995                    # inertia: the velocity kept per millisecond (0 = none, the default)
    s.overscroll = 80                     # a drag may pull 80 px past an edge (0 = clamp, the default)
    s.drag(-dy, now_ms) ... s.release(now_ms)
    s.wheel(notches * 40)
    s.step(dt_ms)                         # every frame
    draw_content(y = top - s.pos)

- `release` estimates the velocity from the drag samples of the last 100 ms (a least-squares slope, so one late
  sample does not decide it). With `friction` 0 there is no inertia: the content stops where it was let go.
- Inertia: `vel(t) = vel0 * friction^t`, integrated exactly over each step, so the result does not depend on the frame
  length. It stops below 0.005 px / ms. At an edge with no overscroll it stops there; with overscroll it runs at most
  `overscroll` px past the edge.
- Past an edge (a drag with `overscroll`, or inertia that runs over), the position returns to the edge as a critically
  damped spring (`return_ms` is its time constant): it reaches the edge without passing it, so no oscillation.
- `snap`: when the content comes to rest (or is released with no inertia) it moves to the nearest snap point on the same
  critically damped curve. With inertia, the nearest snap point to where it would have stopped is chosen.
- `anchor(key, offset)`: call it each frame with the content offset of an item that must not move on screen (the
  first visible row, keyed with `Ui.push_id`'s key). When the same key's offset changes (rows inserted above it),
  `pos` moves by the same amount.

Plain `Float32` arithmetic with `exp` and `log` from the standard library. Standard library only.
"""
from std.math import exp, log

comptime _SAMPLE_MS = Float32(100)
comptime _REST_VEL = Float32(0.005)  # px / ms


struct ScrollState(Copyable, Movable):
    var pos: Float32
    var vel: Float32  # px / ms
    var lo: Float32
    var hi: Float32
    var friction: Float32  # the fraction of the velocity kept per millisecond; 0 = no inertia
    var snap: List[Float32]  # empty = no snapping
    var overscroll: Float32  # how far a drag may go past an edge, px; 0 = clamp
    var return_ms: Float32  # the time constant of the return to an edge or a snap point
    var dragging: Bool
    var sample_t: List[Float32]
    var sample_p: List[Float32]
    var target: Float32  # a snap point or an edge the position is settling to
    var settling: Bool
    var settle_v: Float32
    var anchor_key: UInt64
    var anchor_offset: Float32
    var anchored: Bool

    def __init__(out self):
        self.pos = 0
        self.vel = 0
        self.lo = 0
        self.hi = 0
        self.friction = 0
        self.snap = List[Float32]()
        self.overscroll = 0
        self.return_ms = 80
        self.dragging = False
        self.sample_t = List[Float32]()
        self.sample_p = List[Float32]()
        self.target = 0
        self.settling = False
        self.settle_v = 0
        self.anchor_key = 0
        self.anchor_offset = 0
        self.anchored = False

    def set_extent(mut self, content: Float32, view: Float32):
        """`pos` runs from 0 to `content - view` (0 when the content fits)."""
        self.lo = 0
        self.hi = content - view if content > view else Float32(0)
        if not self.dragging and (self.pos < self.lo or self.pos > self.hi):
            self._settle_to(self._clamp(self.pos))

    def _clamp(self, p: Float32) -> Float32:
        return self.lo if p < self.lo else (self.hi if p > self.hi else p)

    def moving(self) -> Bool:
        return self.dragging or self.settling or self.vel != 0

    def drag(mut self, delta: Float32, t_ms: Float32):
        """Move the content by `delta` px (positive = towards the end) at time `t_ms`. Past an edge the move is resisted
        and stops at `overscroll`."""
        if not self.dragging:
            self.dragging = True
            self.sample_t = List[Float32]()
            self.sample_p = List[Float32]()
        self.vel = 0
        self.settling = False
        var p = self.pos + delta
        if p < self.lo or p > self.hi:
            var edge = self.lo if p < self.lo else self.hi
            if self.overscroll <= 0:
                p = edge
            else:
                # resisted: the further out, the less a move counts (approaches overscroll, never passes it)
                var out = p - edge
                var a = out if out > 0 else -out
                var r = self.overscroll * a / (a + self.overscroll)
                p = edge + (r if out > 0 else -r)
        self.pos = p
        self.sample_t.append(t_ms)
        self.sample_p.append(p)
        while len(self.sample_t) > 0 and self.sample_t[0] < t_ms - _SAMPLE_MS:
            _ = self.sample_t.pop(0)
            _ = self.sample_p.pop(0)

    def release(mut self, t_ms: Float32):
        """The pointer let go at `t_ms`: start the inertia (with `friction`), or settle to an edge or a snap point."""
        self.dragging = False
        var n = 0
        var st = Float32(0)
        var sp = Float32(0)
        for i in range(len(self.sample_t)):
            if self.sample_t[i] >= t_ms - _SAMPLE_MS:
                n += 1
                st += self.sample_t[i]
                sp += self.sample_p[i]
        var v = Float32(0)
        if n >= 2:
            var mt = st / Float32(n)
            var mp = sp / Float32(n)
            var num = Float32(0)
            var den = Float32(0)
            for i in range(len(self.sample_t)):
                if self.sample_t[i] >= t_ms - _SAMPLE_MS:
                    var dt = self.sample_t[i] - mt
                    num += dt * (self.sample_p[i] - mp)
                    den += dt * dt
            if den > 0:
                v = num / den
        self.sample_t = List[Float32]()
        self.sample_p = List[Float32]()
        if self.pos < self.lo or self.pos > self.hi:
            self.vel = 0
            self._settle_to(self._clamp(self.pos))
            return
        if self.friction > 0 and (v > _REST_VEL or v < -_REST_VEL):
            self.vel = v
            if len(self.snap) > 0:
                self.target = self._nearest_snap(self._clamp(self.pos + self.rest_distance()))
            return
        self.vel = 0
        if len(self.snap) > 0:
            self._settle_to(self._nearest_snap(self.pos))

    def rest_distance(self) -> Float32:
        """How far the inertia would carry the content from here: vel / -ln(friction)."""
        if self.friction <= 0 or self.friction >= 1:
            return 0
        return self.vel / -log(self.friction)

    def wheel(mut self, delta: Float32):
        """A wheel step of `delta` px: no inertia; with snap points it goes to the next one in that direction."""
        self.vel = 0
        if len(self.snap) > 0:
            var from_ = self.target if self.settling else self.pos
            var pick = from_
            var best = Float32(1e30)
            for i in range(len(self.snap)):
                var d = self.snap[i] - from_
                if (delta > 0 and d > 0.5) or (delta < 0 and d < -0.5):
                    var a = d if d > 0 else -d
                    if a < best:
                        best = a
                        pick = self.snap[i]
            self._settle_to(self._clamp(pick))
            return
        self.pos = self._clamp(self.pos + delta)
        self.settling = False

    def step(mut self, dt_ms: Float32):
        """Advance the inertia and the settling by `dt_ms`."""
        if self.dragging or dt_ms <= 0:
            return
        if self.vel != 0:
            var f = self.friction
            var k = -log(f)  # f^t = exp(-k t)
            var e = exp(-k * dt_ms)
            var p = self.pos + self.vel * (1 - e) / k
            var v = self.vel * e
            if (p < self.lo or p > self.hi) and self.overscroll <= 0:
                self.pos = self._clamp(p)
                self.vel = 0
                if len(self.snap) > 0:
                    self._settle_to(self._nearest_snap(self.pos))
                return
            self.pos = p
            self.vel = v
            var out = p < self.lo or p > self.hi
            if out and (p < self.lo - self.overscroll or p > self.hi + self.overscroll):
                self.pos = self.lo - self.overscroll if p < self.lo else self.hi + self.overscroll
                self.vel = 0  # the overscroll is used up
            if v < _REST_VEL and v > -_REST_VEL:
                self.vel = 0
            if self.vel == 0:
                if out:
                    self._settle_to(self._clamp(self.pos))
                elif len(self.snap) > 0:
                    self._settle_to(self._nearest_snap(self.pos))
            return
        if self.settling:
            # critically damped, starting at rest: x(t) = x0 (1 + t / T) exp(-t / T); never crosses the target
            var x = self.pos - self.target
            var w = 1 / self.return_ms
            var t = dt_ms * w
            var xn = (x + self.settle_v * dt_ms + x * t) * exp(-t)
            var vn = (self.settle_v - (self.settle_v + x * w) * t) * exp(-t)
            if (x > 0 and xn < 0) or (x < 0 and xn > 0) or (xn < 0.01 and xn > -0.01 and vn < 0.001 and vn > -0.001):
                self.pos = self.target
                self.settling = False
                self.settle_v = 0
                return
            self.pos = self.target + xn
            self.settle_v = vn

    def _settle_to(mut self, target: Float32):
        self.target = target
        self.settling = self.pos != target
        self.settle_v = 0

    def _nearest_snap(self, p: Float32) -> Float32:
        var pick = p
        var best = Float32(1e30)
        for i in range(len(self.snap)):
            var d = self.snap[i] - p
            var a = d if d > 0 else -d
            if a < best:
                best = a
                pick = self.snap[i]
        return self._clamp(pick)

    def anchor(mut self, key: UInt64, offset: Float32):
        """Keep the item `key` where it is on screen: when its content offset changes from the last call with the same key,
        `pos` moves by the same amount (and so does a settling target)."""
        if self.anchored and key == self.anchor_key and offset != self.anchor_offset:
            var d = offset - self.anchor_offset
            self.pos += d
            if self.settling:
                self.target += d
        self.anchor_key = key
        self.anchor_offset = offset
        self.anchored = True


struct ScrollState2(Copyable, Movable):
    """Two axes for a map or a large page: the same rules per axis."""
    var x: ScrollState
    var y: ScrollState

    def __init__(out self):
        self.x = ScrollState()
        self.y = ScrollState()

    def set_extent(mut self, content_w: Float32, content_h: Float32, view_w: Float32, view_h: Float32):
        self.x.set_extent(content_w, view_w)
        self.y.set_extent(content_h, view_h)

    def drag(mut self, dx: Float32, dy: Float32, t_ms: Float32):
        self.x.drag(dx, t_ms)
        self.y.drag(dy, t_ms)

    def release(mut self, t_ms: Float32):
        self.x.release(t_ms)
        self.y.release(t_ms)

    def step(mut self, dt_ms: Float32):
        self.x.step(dt_ms)
        self.y.step(dt_ms)
