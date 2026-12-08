"""Flipbook animation for sprites (#191): which atlas frame shows after a number of fixed ticks.

Time is a tick count at a fixed rate, never wall time, so a replay shows the same frames. The frame is found with
integer arithmetic only: elapsed time in units of 1 / (1000 * tick_hz) s is `ticks * 1000`, and a frame of d ms lasts
`d * tick_hz` of those units. Native and wasm64 therefore agree exactly, and there is no drift over long runs.

    var fb = Flipbook(atlas.anims[atlas.anim_index("hero_walk")].copy(), atlas, 60)
    fb.tick()                    # once per fixed step
    sprite.frame = fb.frame()    # the atlas frame index to draw
"""
from game.sprite_atlas import ANIM_LOOP, ANIM_ONCE, ANIM_PING_PONG, AtlasAnim, SpriteAtlas


struct Flipbook(Copyable, Movable):
    var frames: List[Int]  # atlas frame indices, in order
    var ends: List[Int]  # cumulative end time of each frame, in 1 / (1000 * tick_hz) s
    var mode: Int
    var tick_hz: Int
    var ticks: Int
    var speed_num: Int  # playback speed as a fraction speed_num / speed_den (1 / 1 = as authored)
    var speed_den: Int

    def __init__(out self, anim: AtlasAnim, atlas: SpriteAtlas, tick_hz: Int):
        self.frames = anim.frames.copy()
        self.ends = List[Int]()
        var t = 0
        for i in range(len(anim.frames)):
            t += max(atlas.frames[anim.frames[i]].duration_ms, 1) * tick_hz
            self.ends.append(t)
        self.mode = anim.mode
        self.tick_hz = tick_hz
        self.ticks = 0
        self.speed_num = 1
        self.speed_den = 1

    def restart(mut self):
        self.ticks = 0

    def set_speed(mut self, num: Int, den: Int):
        """Plays at num / den of the authored rate (2 / 1 twice as fast). Keeps the elapsed tick count."""
        self.speed_num = max(num, 0)
        self.speed_den = max(den, 1)

    def tick(mut self, n: Int = 1):
        self.ticks += n

    def cycle(self) -> Int:
        """Length of one pass through the frames, in 1 / (1000 * tick_hz) s."""
        return self.ends[len(self.ends) - 1]

    def done(self) -> Bool:
        """An ANIM_ONCE flipbook that has reached its last frame's end; the others never finish."""
        return self.mode == ANIM_ONCE and self._t() >= self.cycle()

    def _t(self) -> Int:
        return self.ticks * 1000 * self.speed_num // self.speed_den

    def _at(self, t: Int) -> Int:
        """Position in `frames` at time t within one pass (0 <= t < cycle). Binary search over `ends`."""
        var lo = 0
        var hi = len(self.ends) - 1
        while lo < hi:
            var mid = (lo + hi) // 2
            if t < self.ends[mid]:
                hi = mid
            else:
                lo = mid + 1
        return lo

    def position(self) -> Int:
        """Index into `frames` of the frame showing now."""
        var n = len(self.frames)
        var c = self.cycle()
        var t = self._t()
        if self.mode == ANIM_ONCE:
            return n - 1 if t >= c else self._at(t)
        if self.mode == ANIM_PING_PONG and n > 1:
            # forward through all frames, then back through the inner ones: 0 1 2 1 | 0 1 2 1 ...
            var back = c - self.ends[0] - (c - self.ends[n - 2])  # the inner frames' time, 1 .. n-2
            var period = c + back
            var p = t % period
            if p < c:
                return self._at(p)
            var q = p - c  # time into the backward run, which shows frames n-2 down to 1
            var k = n - 2
            var used = 0
            while k >= 1:
                var d = self.ends[k] - self.ends[k - 1]
                if q < used + d:
                    return k
                used += d
                k -= 1
            return 1
        return self._at(t % c)

    def frame(self) -> Int:
        """The atlas frame index showing now."""
        return self.frames[self.position()]
