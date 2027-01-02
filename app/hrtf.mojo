"""Headphone placement of a positioned voice: the filters a measured head puts on a sound from each direction (ludens-engine
#137, phase 4; docs/spatial-audio.md "Headphones").

Plain panning only says left or right: a sound ahead, behind, above and below gives both ears the same. A head does not: the
outer ear, head and shoulders change the loudness of each frequency by direction, and a sound from the side reaches the far
ear up to 0.68 ms later. `HeadSet` holds those measurements (`.lhrtf`, scripts/assets/convert_hrtf.py has the format),
`Ears` applies them to one voice.

    direction (listener's frame) -> the 4 nearest stored filters, blended -> per ear: delay, then a 64-sample filter

The delay is rounded to a whole sample (at most 10.4 us off). A block whose filters differ from the last block's
is computed with both and crossfaded, so a source that jumps or a head that turns does not click. The filter and the delay of a
voice that does not move relative to the head are computed once.

Everything is + - * / and comparisons on Float32 and integers; native and wasm64 agree as the rest of the mixer does."""
from std.math import isfinite, sqrt

comptime MAX_TAPS = 256
comptime MAX_GRID = 65
comptime MAX_DELAY = 63  # samples, 1.3 ms: a head is 0.7 ms wide
comptime _LANES = 16


def _u32(b: List[UInt8], at: Int) -> UInt32:
    return UInt32(b[at]) | (UInt32(b[at + 1]) << 8) | (UInt32(b[at + 2]) << 16) | (UInt32(b[at + 3]) << 24)


def _i16(b: List[UInt8], at: Int) -> Float32:
    var v = Int(b[at]) | (Int(b[at + 1]) << 8)
    return Float32(v - 65536 if v >= 32768 else v)


struct HeadSet(Copyable, Movable):
    """The left ear's filter and delay for grid x grid directions; the right ear's are the mirrored direction's."""

    var rate: Int
    var grid: Int
    var taps: Int
    var coef: List[Float32]  # grid * grid * taps
    var delay: List[Float32]  # samples the left ear hears it after the right (negative: before)

    def __init__(out self, bytes: List[UInt8]) raises:
        """Parse a `.lhrtf` file."""
        if len(bytes) < 24 or bytes[0] != 76 or bytes[1] != 72 or bytes[2] != 82 or bytes[3] != 84:
            raise Error("not an .lhrtf file")
        if _u32(bytes, 4) != 1:
            raise Error(".lhrtf version " + String(_u32(bytes, 4)) + " is not 1")
        self.rate = Int(_u32(bytes, 8))
        self.grid = Int(_u32(bytes, 12))
        self.taps = Int(_u32(bytes, 16))
        if self.grid < 3 or self.grid > MAX_GRID or self.grid % 2 == 0 or self.taps < 1 or self.taps > MAX_TAPS:
            raise Error(".lhrtf: " + String(self.grid) + " x " + String(self.grid) + " directions of " + String(self.taps) + " samples is out of range")
        var n = self.grid * self.grid
        if len(bytes) != 24 + n * 2 * (1 + self.taps):
            raise Error(".lhrtf: " + String(len(bytes)) + " bytes, the header says " + String(24 + n * 2 * (1 + self.taps)))
        var scale = Float32(from_bits=_u32(bytes, 20))
        if not isfinite(scale) or not (scale > 0):
            raise Error(".lhrtf: bad scale")
        self.coef = List[Float32](capacity=n * self.taps)
        self.delay = List[Float32](capacity=n)
        var at = 24
        for _ in range(n):
            var d = _i16(bytes, at) / 256.0
            if d > Float32(MAX_DELAY) or d < -Float32(MAX_DELAY):
                raise Error(".lhrtf: a delay of " + String(d) + " samples")
            self.delay.append(d)
            at += 2
            for _ in range(self.taps):
                self.coef.append(_i16(bytes, at) * scale)
                at += 2

    def left_ear(self, x: Float32, y: Float32, z: Float32, mut out: List[Float32]) -> Float32:
        """The left ear's filter for a source in direction (x, y, z) (not zero; +x right, +y up, -z ahead) into
        `out`; returns its delay behind the right ear in samples. The direction's octahedron is unfolded to a square."""
        var s = abs(x) + abs(y) + abs(z)
        var u = x / s
        var v = z / s
        if y < 0.0:
            var fu = (Float32(1.0) - abs(v)) * (Float32(1.0) if x >= 0.0 else Float32(-1.0))
            v = (Float32(1.0) - abs(u)) * (Float32(1.0) if z >= 0.0 else Float32(-1.0))
            u = fu
        var half = Float32(self.grid - 1) * 0.5
        var a = (u + 1.0) * half
        var b = (v + 1.0) * half
        var i = min(max(Int(a), 0), self.grid - 2)
        var j = min(max(Int(b), 0), self.grid - 2)
        a -= Float32(i)
        b -= Float32(j)
        var k = j * self.grid + i
        var w0 = (Float32(1.0) - a) * (Float32(1.0) - b)
        var w1 = a * (Float32(1.0) - b)
        var w2 = (Float32(1.0) - a) * b
        var w3 = a * b
        var p0 = k * self.taps
        var p1 = p0 + self.taps
        var p2 = (k + self.grid) * self.taps
        var p3 = p2 + self.taps
        out.resize(self.taps, 0.0)
        for t in range(self.taps):
            out[t] = w0 * self.coef[p0 + t] + w1 * self.coef[p1 + t] + w2 * self.coef[p2 + t] + w3 * self.coef[p3 + t]
        return w0 * self.delay[k] + w1 * self.delay[k + 1] + w2 * self.delay[k + self.grid] + w3 * self.delay[k + self.grid + 1]


def _filter(line: List[Float32], first: Int, coef: List[Float32], frames: Int, mut out: List[Float32]):
    """out[i] = sum over t of coef[t] * line[first + i - t], for `frames` samples."""
    out.resize(frames, 0.0)
    var src = line.unsafe_ptr()
    var c = coef.unsafe_ptr()
    var dst = out.unsafe_ptr()
    var taps = len(coef)
    var i = 0
    while i + _LANES <= frames:
        var acc = SIMD[DType.float32, _LANES](0.0)
        for t in range(taps):
            acc += src.unsafe_load[width=_LANES](first + i - t) * c.unsafe_load(t)
        dst.unsafe_store(i, acc)
        i += _LANES
    while i < frames:
        var acc = Float32(0.0)
        for t in range(taps):
            acc += line[first + i - t] * coef[t]
        out[i] = acc
        i += 1


struct Ears(Copyable, Movable):
    """One voice's filters, and the last samples it played, which the filters still need."""

    var started: Bool
    var past: List[Float32]  # the last `taps - 1 + MAX_DELAY` samples
    var x: Float32  # the direction of the current filters
    var y: Float32
    var z: Float32
    var coef_l: List[Float32]
    var coef_r: List[Float32]
    var delay_l: Int
    var delay_r: Int
    var rest: Int  # samples the filters still give after the clip has ended

    def __init__(out self):
        self.started = False
        self.past = List[Float32]()
        self.x = 0.0
        self.y = 0.0
        self.z = -1.0
        self.coef_l = List[Float32]()
        self.coef_r = List[Float32]()
        self.delay_l = 0
        self.delay_r = 0
        self.rest = 0

    def _aim(mut self, head: HeadSet, x: Float32, y: Float32, z: Float32):
        self.x = x
        self.y = y
        self.z = z
        var d = head.left_ear(x, y, z, self.coef_l)
        _ = head.left_ear(-x, y, z, self.coef_r)
        var n = Int(abs(d) + 0.5)
        self.delay_l = n if d > 0.0 else 0
        self.delay_r = 0 if d > 0.0 else n

    def process(mut self, head: HeadSet, mono: List[Float32], x: Float32, y: Float32, z: Float32, mut left: List[Float32], mut right: List[Float32]):
        """`mono` heard from direction (x, y, z) in the listener's frame (+x right, +y up, -z ahead; any length). A source at
        the listener's own position has no direction: it keeps the last one (at first: ahead)."""
        var frames = len(mono)
        var keep = head.taps - 1 + MAX_DELAY
        var fresh = not self.started
        if fresh:
            self.started = True
            self.past = List[Float32](length=keep, fill=0.0)
            self.rest = head.taps - 1 + MAX_DELAY
            self._aim(head, 0.0, 0.0, -1.0)
        var line = List[Float32](capacity=keep + frames)
        line.extend(self.past.copy())
        line.extend(mono.copy())
        for i in range(keep):
            self.past[i] = line[frames + i]
        var size = x * x + y * y + z * z
        var turned = isfinite(size) and size > 1e-6 and (x != self.x or y != self.y or z != self.z)
        if turned and fresh:
            self._aim(head, x, y, z)
            turned = False
        if not turned:
            _filter(line, keep - self.delay_l, self.coef_l, frames, left)
            _filter(line, keep - self.delay_r, self.coef_r, frames, right)
            return
        var old_l = List[Float32]()
        var old_r = List[Float32]()
        _filter(line, keep - self.delay_l, self.coef_l, frames, old_l)
        _filter(line, keep - self.delay_r, self.coef_r, frames, old_r)
        self._aim(head, x, y, z)
        _filter(line, keep - self.delay_l, self.coef_l, frames, left)
        _filter(line, keep - self.delay_r, self.coef_r, frames, right)
        var step = Float32(1.0) / Float32(frames)
        for i in range(frames):
            var w = Float32(i + 1) * step
            left[i] = old_l[i] + (left[i] - old_l[i]) * w
            right[i] = old_r[i] + (right[i] - old_r[i]) * w


struct Facing(Copyable, ImplicitlyCopyable, Movable):
    """The listener's right, up and ahead, unit vectors."""

    var right: SIMD[DType.float32, 4]
    var up: SIMD[DType.float32, 4]
    var ahead: SIMD[DType.float32, 4]

    def __init__(out self):
        self.right = SIMD[DType.float32, 4](1, 0, 0, 0)
        self.up = SIMD[DType.float32, 4](0, 1, 0, 0)
        self.ahead = SIMD[DType.float32, 4](0, 0, -1, 0)

    def look(mut self, fx: Float32, fy: Float32, fz: Float32, ux: Float32, uy: Float32, uz: Float32):
        """Face (fx, fy, fz) with (ux, uy, uz) up. A direction of no length, or one along the up vector, leaves it as it was."""
        var rx = fy * uz - fz * uy
        var ry = fz * ux - fx * uz
        var rz = fx * uy - fy * ux
        var f = sqrt(fx * fx + fy * fy + fz * fz)
        var r = sqrt(rx * rx + ry * ry + rz * rz)
        if not isfinite(f) or not isfinite(r) or not (f > 1e-6) or not (r > 1e-6):
            return
        self.ahead = SIMD[DType.float32, 4](fx / f, fy / f, fz / f, 0)
        self.right = SIMD[DType.float32, 4](rx / r, ry / r, rz / r, 0)
        var a = self.ahead
        var b = self.right
        self.up = SIMD[DType.float32, 4](b[1] * a[2] - b[2] * a[1], b[2] * a[0] - b[0] * a[2], b[0] * a[1] - b[1] * a[0], 0)

    def local(self, dx: Float32, dy: Float32, dz: Float32) -> SIMD[DType.float32, 4]:
        """A world offset from the listener as (right, up, -ahead)."""
        var r = self.right
        var u = self.up
        var a = self.ahead
        return SIMD[DType.float32, 4](
            dx * r[0] + dy * r[1] + dz * r[2], dx * u[0] + dy * u[1] + dz * u[2], -(dx * a[0] + dy * a[1] + dz * a[2]), 0
        )
