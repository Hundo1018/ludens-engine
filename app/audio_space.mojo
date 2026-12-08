"""Occlusion and reverb zones for the mixer (ludens-engine #137, phases 2 and 3; docs/spatial-audio.md).

Occlusion. A game measures how many surfaces lie between the listener and a positioned voice, with ludens-core's
`ray_cast_all` (one entry per convex collider it enters) or any query of its own, turns the count into an amount with
`occlusion_amount` and hands it to `Mixer.set_occlusion(voice, amount)`. Amount a in [0, 1] sets the voice's gain to
1 - OCC_DUCK * a and a one-pole low-pass whose corner moves from 20 kHz (a = 0) to OCC_CORNER_HZ (a = 1) in even
steps on a log scale (`occlusion_corner`). The amount
the voice hears glides to the new value over OCC_GLIDE_MS, so a door slamming shut does not click.

Reverb. One Schroeder-Moorer reverb (Freeverb's layout: eight damped comb filters in parallel, four allpasses in series,
the right channel's delays 23 samples longer) fed by the Sfx, Ambience and Voice buses. Its room size, damping and wet
level come from reverb zones: axis-aligned boxes with a fade margin. `zone_params(zones, x, y, z)` blends the zones the
listener is in by how far inside each it is; outside every zone the wet level is 0 and the reverb is not run at all,
so a game without zones mixes exactly as before.

Everything is + - * / and comparisons on Float32, like the rest of the mixer, so native and wasm64 give the same bytes."""

from audio_math import exp2_f64

comptime OCC_DUCK: Float32 = 0.6  # gain at full occlusion: 0.4, about -8 dB
comptime OCC_CORNER_HZ: Float32 = 700.0  # low-pass corner at full occlusion
comptime OCC_OPEN_HZ: Float32 = 20000.0
comptime OCC_GLIDE_MS: Float32 = 30.0
comptime _LOG2_CORNER_RATIO: Float64 = -4.836501267717121  # log2(700 / 20000)
comptime OCC_PER_SURFACE: Float32 = 0.5  # each surface between source and ear takes half of what is left

def _combs() -> List[Int]:
    return [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]  # Freeverb's tuning at 44.1 kHz


def _allpasses() -> List[Int]:
    return [556, 441, 341, 225]


comptime _SPREAD = 23
comptime _FIXED_GAIN: Float32 = 0.015


def occlusion_amount(surfaces: Int, per_surface: Float32 = OCC_PER_SURFACE) -> Float32:
    """1 - (1 - per_surface) ** surfaces: 0 for a clear line, 0.5 behind one wall, 0.75 behind two."""
    var left = Float32(1.0)
    for _ in range(max(surfaces, 0)):
        left = left * (Float32(1.0) - per_surface)
    return Float32(1.0) - left


def occlusion_corner(a: Float32) -> Float32:
    """The low-pass corner for amount a: OCC_OPEN_HZ * (OCC_CORNER_HZ / OCC_OPEN_HZ) ** a, even steps on a log scale
    (20 kHz, 3.7 kHz at a = 0.5, 700 Hz at 1), from `exp2_f64` (no libm call)."""
    return OCC_OPEN_HZ * Float32(exp2_f64(Float64(a) * _LOG2_CORNER_RATIO))


def lowpass_coefficient(corner_hz: Float32, rate: Int) -> Float32:
    """One-pole low-pass coefficient k (y += k (x - y)) for a corner frequency: w / (1 + w), w = 2 pi fc / rate.
    Close to 1 - exp(-w) for small w, rational so that every platform computes the same bits."""
    var w = Float32(6.283185307179586) * corner_hz / Float32(rate)
    return w / (Float32(1.0) + w)


struct Occlusion(Copyable, Movable):
    """The per-voice state: the target amount, the amount now (gliding) and the filter's memory for each channel."""

    var target: Float32
    var now: Float32
    var zl: Float32
    var zr: Float32
    var at: Float32  # the amount k and g were computed for
    var k: Float32
    var g: Float32

    def __init__(out self):
        self.target = 0.0
        self.now = 0.0
        self.zl = 0.0
        self.zr = 0.0
        self.at = -1.0
        self.k = 1.0
        self.g = 1.0

    def active(self) -> Bool:
        return self.target > 0.0 or self.now > 0.0

    def process(mut self, mut left: List[Float32], mut right: List[Float32], frames: Int, rate: Int):
        """Apply gain and low-pass in place. The amount glides linearly toward the target, per sample."""
        var glide = Float32(1000.0) / (OCC_GLIDE_MS * Float32(rate))
        for i in range(frames):
            if self.now < self.target:
                self.now = min(self.now + glide, self.target)
            elif self.now > self.target:
                self.now = max(self.now - glide, self.target)
            if self.now != self.at:  # only while gliding: a held amount reuses its coefficients
                self.at = self.now
                self.k = lowpass_coefficient(occlusion_corner(self.now), rate)
                self.g = Float32(1.0) - OCC_DUCK * self.now
            self.zl += self.k * (left[i] - self.zl)
            self.zr += self.k * (right[i] - self.zr)
            left[i] = self.zl * self.g
            right[i] = self.zr * self.g


@fieldwise_init
struct ReverbZone(Copyable, Movable):
    """A box (min and max corners, metres) with reverb settings, fading in over `fade` metres inside its faces."""

    var x0: Float32
    var y0: Float32
    var z0: Float32
    var x1: Float32
    var y1: Float32
    var z1: Float32
    var fade: Float32
    var room: Float32  # 0 .. 1: comb feedback 0.7 .. 0.98 (decay length)
    var damp: Float32  # 0 .. 1: how fast high frequencies die in the tail
    var wet: Float32  # 0 .. 1: reverb level in the mix

    def weight(self, x: Float32, y: Float32, z: Float32) -> Float32:
        """0 outside, 1 at least `fade` inside every face, linear between."""
        var d = min(min(x - self.x0, self.x1 - x), min(min(y - self.y0, self.y1 - y), min(z - self.z0, self.z1 - z)))
        if d <= 0.0:
            return 0.0
        if self.fade <= 0.0 or d >= self.fade:
            return 1.0
        return d / self.fade


@fieldwise_init
struct ReverbParams(Copyable, ImplicitlyCopyable, Movable):
    var room: Float32
    var damp: Float32
    var wet: Float32


def zone_params(zones: List[ReverbZone], x: Float32, y: Float32, z: Float32) -> ReverbParams:
    """The listener's reverb: room and damping averaged over the zones it is in, weighted by `weight`; the wet level is
    the weighted average times min(1, total weight), so it fades to 0 at the outer faces."""
    var total = Float32(0.0)
    var room = Float32(0.0)
    var damp = Float32(0.0)
    var wet = Float32(0.0)
    for zn in zones:
        var w = zn.weight(x, y, z)
        if w > 0.0:
            total += w
            room += zn.room * w
            damp += zn.damp * w
            wet += zn.wet * w
    if total <= 0.0:
        return ReverbParams(0.5, 0.5, 0.0)
    var fade = min(total, Float32(1.0))
    return ReverbParams(room / total, damp / total, wet / total * fade)


struct _Comb(Copyable, Movable):
    var buf: List[Float32]
    var at: Int
    var store: Float32

    def __init__(out self, n: Int):
        self.buf = List[Float32](length=n, fill=0.0)
        self.at = 0
        self.store = 0.0

    def run(mut self, x: Float32, feedback: Float32, damp: Float32) -> Float32:
        var y = self.buf[self.at]
        self.store = y * (Float32(1.0) - damp) + self.store * damp
        self.buf[self.at] = x + self.store * feedback
        self.at += 1
        if self.at == len(self.buf):
            self.at = 0
        return y


struct _Allpass(Copyable, Movable):
    var buf: List[Float32]
    var at: Int

    def __init__(out self, n: Int):
        self.buf = List[Float32](length=n, fill=0.0)
        self.at = 0

    def run(mut self, x: Float32) -> Float32:
        var b = self.buf[self.at]
        self.buf[self.at] = x + b * 0.5
        self.at += 1
        if self.at == len(self.buf):
            self.at = 0
        return b - x


struct Reverb(Movable):
    """Mono in, stereo out. Parameters glide per sample toward their targets (`set`) over about 50 ms."""

    var cl: List[_Comb]
    var cr: List[_Comb]
    var al: List[_Allpass]
    var ar: List[_Allpass]
    var room: Float32
    var damp: Float32
    var wet: Float32
    var target: ReverbParams
    var glide: Float32
    var idle: Int  # samples since the wet level and the tail went silent; the reverb is skipped while idle

    def __init__(out self, rate: Int):
        self.cl = List[_Comb]()
        self.cr = List[_Comb]()
        self.al = List[_Allpass]()
        self.ar = List[_Allpass]()
        var scale = Float32(rate) / Float32(44100.0)
        for n in _combs():
            self.cl.append(_Comb(Int(Float32(n) * scale + 0.5)))
            self.cr.append(_Comb(Int(Float32(n + _SPREAD) * scale + 0.5)))
        for n in _allpasses():
            self.al.append(_Allpass(Int(Float32(n) * scale + 0.5)))
            self.ar.append(_Allpass(Int(Float32(n + _SPREAD) * scale + 0.5)))
        self.room = 0.5
        self.damp = 0.5
        self.wet = 0.0
        self.target = ReverbParams(0.5, 0.5, 0.0)
        self.glide = Float32(1.0) / (Float32(0.05) * Float32(rate))
        self.idle = 1 << 30

    def __init__(out self, *, deinit move: Self):
        self.cl = move.cl^
        self.cr = move.cr^
        self.al = move.al^
        self.ar = move.ar^
        self.room = move.room
        self.damp = move.damp
        self.wet = move.wet
        self.target = move.target
        self.glide = move.glide
        self.idle = move.idle

    def set(mut self, p: ReverbParams):
        self.target = p

    def quiet(self) -> Bool:
        """No wet level now or ahead, and the tail has had 4 s to die: nothing to compute."""
        return self.wet <= 0.0 and self.target.wet <= 0.0 and self.idle > 4 * 48000

    def _toward(self, now: Float32, want: Float32) -> Float32:
        if now < want:
            return min(now + self.glide, want)
        return max(now - self.glide, want)

    def process(mut self, send: List[Float32], mut out: List[Float32], frames: Int):
        """Add the reverb of `send` (interleaved stereo, summed to mono) into `out` (interleaved stereo)."""
        if self.quiet():
            return
        for i in range(frames):
            self.room = self._toward(self.room, self.target.room)
            self.damp = self._toward(self.damp, self.target.damp)
            self.wet = self._toward(self.wet, self.target.wet)
            var x = (send[2 * i] + send[2 * i + 1]) * _FIXED_GAIN
            var fb = Float32(0.7) + Float32(0.28) * self.room
            var d = self.damp * Float32(0.4)
            var l = Float32(0.0)
            var r = Float32(0.0)
            for c in range(len(self.cl)):
                l += self.cl[c].run(x, fb, d)
                r += self.cr[c].run(x, fb, d)
            for a in range(len(self.al)):
                l = self.al[a].run(l)
                r = self.ar[a].run(r)
            out[2 * i] += l * self.wet
            out[2 * i + 1] += r * self.wet
            if self.wet <= 0.0 and l < 1e-7 and l > -1e-7 and r < 1e-7 and r > -1e-7:
                self.idle += 1
            else:
                self.idle = 0
