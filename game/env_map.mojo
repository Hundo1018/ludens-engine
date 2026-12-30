"""An environment photo as the renderer uses it (#313): a cube map whose first level is the picture (the sky, and what a mirror
shows) and whose smaller levels are the picture blurred for rougher and rougher surfaces. The last level is the ambient light: the
exact cosine integral, because nine harmonics of a small sun also light the side turned away from it.

`env_map(read_hdr(bytes), size)` makes it, `EnvMap.bytes()` / `parse_lenv` are the `.lenv` file `ludens import` writes from
a `.hdr`. Level m of n holds roughness m / (n - 1), so the shader's level is roughness * (n - 1) (app/wgsl.mojo env_reflect).

How it is made: each texel of level 0 averages the picture over its own square; a level below integrates the GGX lobe
around the texel's direction with the view along the normal (the split sum of Karis, Unreal Engine 4, 2013), each sample
read from a box-filtered copy as large as the part of the sphere it stands for, so that a sun a few texels across does not
come out as dots. Texels are RGB9E5: three 9-bit mantissas and one exponent, 4 bytes, up to 65408."""
from std.math import cos, floor, isfinite, log2, pi, sin, sqrt, atan2, acos
from app.lights import Environment, sh_basis
from game.hdr_image import HdrImage

comptime Vec3 = SIMD[DType.float32, 4]
comptime LENV_VERSION = 1
comptime MIN_ENV_SIZE = 64
comptime MAX_ENV_SIZE = 1024
comptime ENV_LAST = 16  # the last level's faces are 16 x 16: with 4 x 4 the corners of the texels show on a matte ball
comptime RGB9E5_MAX: Float32 = 65408.0
comptime GGX_SAMPLES = 256  # of level 1; twice as many each level down, where texels are a quarter as many and lobes wider


struct EnvMap(Copyable, Movable):
    var size: Int  # texels across a face of level 0, a power of two
    var levels: List[List[UInt8]]  # each six faces (+x -x +y -y +z -z), rows from the top, RGB9E5 little-endian
    var env: Environment

    def __init__(out self, size: Int, var levels: List[List[UInt8]], var env: Environment):
        self.size = size
        self.levels = levels^
        self.env = env^

    def bytes(self) -> List[UInt8]:
        """LENV v1: magic, version, size, levels, 27 harmonics and the 9 reflection colours as f32, then the levels."""
        var out: List[UInt8] = [76, 69, 78, 86]
        _put(out, UInt32(LENV_VERSION))
        _put(out, UInt32(self.size))
        _put(out, UInt32(len(self.levels)))
        for v in self.env.sh:
            _putf(out, v)
        for c in [self.env.top, self.env.horizon, self.env.ground]:
            for k in range(3):
                _putf(out, Float32(c[k]))
        for l in self.levels:
            out.extend(l.copy())
        return out^


def env_levels(size: Int) -> Int:
    var n = 1
    var s = size
    while s > ENV_LAST:
        s //= 2
        n += 1
    return n


def _put(mut out: List[UInt8], v: UInt32):
    for k in range(4):
        out.append(UInt8((v >> UInt32(8 * k)) & 255))


def _putf(mut out: List[UInt8], v: Float32):
    var x = v
    _put(out, Pointer(to=x).unsafe_bitcast[UInt32]()[])


def _get(b: List[UInt8], at: Int) -> UInt32:
    return UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24


def _getf(b: List[UInt8], at: Int) raises -> Float32:
    var u = _get(b, at)
    var f = Pointer(to=u).unsafe_bitcast[Float32]()[]
    if not isfinite(f):
        raise Error("lenv: a number that is not finite")
    return f


def _good_size(size: Int) -> Bool:
    return size >= MIN_ENV_SIZE and size <= MAX_ENV_SIZE and size & (size - 1) == 0


def parse_lenv(b: List[UInt8]) raises -> EnvMap:
    if len(b) < 160 or b[0] != UInt8(76) or b[1] != UInt8(69) or b[2] != UInt8(78) or b[3] != UInt8(86):
        raise Error("lenv: bad magic (want LENV)")
    if _get(b, 4) != UInt32(LENV_VERSION):
        raise Error("lenv: version " + String(_get(b, 4)) + ", this reader knows " + String(LENV_VERSION))
    var size = Int(_get(b, 8))
    if not _good_size(size) or Int(_get(b, 12)) != env_levels(size):
        raise Error("lenv: " + String(size) + " texels a face with " + String(_get(b, 12)) + " levels")
    var sh = List[Float32]()
    for k in range(27):
        sh.append(_getf(b, 16 + 4 * k))
    var c = List[Float32]()
    for k in range(9):
        c.append(_getf(b, 124 + 4 * k))
    var pos = 160
    var levels = List[List[UInt8]]()
    for m in range(env_levels(size)):
        var n = 24 * (size >> m) * (size >> m)
        if pos + n > len(b):
            raise Error("lenv: a level runs past the end")
        levels.append(List[UInt8](Span(b)[pos : pos + n]))
        pos += n
    if pos != len(b):
        raise Error("lenv: " + String(len(b) - pos) + " bytes too many")
    return EnvMap(size, levels^, Environment(sh^, Vec3(c[0], c[1], c[2], 0), Vec3(c[3], c[4], c[5], 0), Vec3(c[6], c[7], c[8], 0)))


def rgb9e5(c: Vec3) -> UInt32:
    """The shared-exponent texel nearest to c (EXT_texture_shared_exponent's rule); below 0 and NaN are 0."""
    var r = List[Float32]()
    var top = Float32(0)
    for k in range(3):
        var v = c[k]
        v = min(v, RGB9E5_MAX) if v > 0.0 else Float32(0)
        r.append(v)
        top = max(top, v)
    var e = -16
    if top > 0.0:
        e = max(-16, Int(floor(log2(Float64(top)))))
        while Float64(top) >= 2.0 ** Float64(e + 1):
            e += 1
        while e > -16 and Float64(top) < 2.0 ** Float64(e):
            e -= 1
    e += 16
    var d = 2.0 ** Float64(e - 24)
    if Int(floor(Float64(top) / d + 0.5)) == 512:
        d *= 2.0
        e += 1
    var out = UInt32(e) << 27
    for k in range(3):
        out |= UInt32(Int(floor(Float64(r[k]) / d + 0.5))) << UInt32(9 * k)
    return out


def rgb9e5_value(u: UInt32) -> Vec3:
    var d = Float32(2.0 ** Float64(Int(u >> 27) - 24))
    return Vec3(Float32(Int(u & 511)) * d, Float32(Int((u >> 9) & 511)) * d, Float32(Int((u >> 18) & 511)) * d, 0)


def cube_dir(face: Int, u: Float32, v: Float32) -> Vec3:
    """The direction (not unit) at u, v in -1 .. 1 of a face, v up: the faces of app/env_probe.mojo face_axes."""
    if face == 0:
        return Vec3(1, v, -u, 0)
    if face == 1:
        return Vec3(-1, v, u, 0)
    if face == 2:
        return Vec3(u, 1, -v, 0)
    if face == 3:
        return Vec3(u, -1, v, 0)
    if face == 4:
        return Vec3(u, v, 1, 0)
    return Vec3(-u, v, -1, 0)


struct _Pyramid(Movable):
    """The cube in floats with box-filtered levels down to 1 x 1, for reading at any width."""

    var size: Int
    var levels: List[List[Vec3]]

    def __init__(out self, size: Int, var base: List[Vec3]):
        self.size = size
        self.levels = List[List[Vec3]]()
        self.levels.append(base^)
        var s = size
        while s > 1:
            s //= 2
            var next = List[Vec3](capacity=6 * s * s)
            ref up = self.levels[len(self.levels) - 1]
            for f in range(6):
                var o = f * 4 * s * s
                for y in range(s):
                    for x in range(s):
                        var a = o + 2 * y * 2 * s + 2 * x
                        next.append((up[a] + up[a + 1] + up[a + 2 * s] + up[a + 2 * s + 1]) * 0.25)
            self.levels.append(next^)

    def read(self, d: Vec3, level: Float32) -> Vec3:
        var l = min(max(level, Float32(0)), Float32(len(self.levels) - 1))
        var k = Int(l)
        var a = self._texel(d, k)
        if k + 1 >= len(self.levels):
            return a
        return a + (self._texel(d, k + 1) - a) * (l - Float32(k))

    def _texel(self, d: Vec3, k: Int) -> Vec3:
        """Bilinear inside the face; at an edge the outer half texel repeats."""
        var ax = abs(d[0])
        var ay = abs(d[1])
        var az = abs(d[2])
        var f: Int
        var u: Float32
        var v: Float32
        if ax >= ay and ax >= az:
            f = 0 if d[0] > 0 else 1
            u = (-d[2] if d[0] > 0 else d[2]) / ax
            v = d[1] / ax
        elif ay >= az:
            f = 2 if d[1] > 0 else 3
            u = d[0] / ay
            v = (-d[2] if d[1] > 0 else d[2]) / ay
        else:
            f = 4 if d[2] > 0 else 5
            u = (d[0] if d[2] > 0 else -d[0]) / az
            v = d[1] / az
        var s = self.size >> k
        var x = min(max((u * 0.5 + 0.5) * Float32(s) - 0.5, Float32(0)), Float32(s - 1))
        var y = min(max((0.5 - v * 0.5) * Float32(s) - 0.5, Float32(0)), Float32(s - 1))
        var x0 = Int(x)
        var y0 = Int(y)
        var x1 = min(x0 + 1, s - 1)
        var y1 = min(y0 + 1, s - 1)
        var fx = x - Float32(x0)
        var fy = y - Float32(y0)
        var o = f * s * s
        ref t = self.levels[k]
        var top = t[o + y0 * s + x0] * (1 - fx) + t[o + y0 * s + x1] * fx
        var low = t[o + y1 * s + x0] * (1 - fx) + t[o + y1 * s + x1] * fx
        return top * (1 - fy) + low * fy


def _picture(im: HdrImage, d: Vec3, spin: Float64) -> Vec3:
    """The panorama along d, bilinear; its middle column is -z (what the default camera looks at) turned by `spin`."""
    var l = sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])
    var u = (atan2(Float64(d[0]), Float64(-d[2])) + spin) / (2.0 * pi) + 0.5
    u -= floor(u)
    var v = acos(min(max(Float64(d[1] / l), -1.0), 1.0)) / pi
    var x = u * Float64(im.width) - 0.5
    var y = min(max(v * Float64(im.height) - 0.5, 0.0), Float64(im.height - 1))
    var xf = floor(x)
    var x0 = (Int(xf) + im.width) % im.width
    var x1 = (x0 + 1) % im.width
    var y0 = Int(y)
    var y1 = min(y0 + 1, im.height - 1)
    var fx = Float32(x - xf)
    var fy = Float32(y - Float64(y0))
    var a = _at(im, x0, y0) * (1 - fx) + _at(im, x1, y0) * fx
    var b = _at(im, x0, y1) * (1 - fx) + _at(im, x1, y1) * fx
    return a * (1 - fy) + b * fy


def _at(im: HdrImage, x: Int, y: Int) -> Vec3:
    var o = (y * im.width + x) * 3
    return Vec3(im.rgb[o], im.rgb[o + 1], im.rgb[o + 2], 0)


def cube_harmonics(base: List[Vec3], size: Int) -> Environment:
    """The ambient light of six float faces, and the mean colours of the top face, the sides and the bottom face."""
    var sh = List[Float64](length=27, fill=0.0)
    var mean = List[Float64](length=18, fill=0.0)
    var total = 0.0
    for f in range(6):
        for y in range(size):
            var v = 1.0 - 2.0 * (Float64(y) + 0.5) / Float64(size)
            for x in range(size):
                var u = 2.0 * (Float64(x) + 0.5) / Float64(size) - 1.0
                var l2 = 1.0 + u * u + v * v
                var l = sqrt(l2)
                var dw = 4.0 / Float64(size * size) / (l2 * l)
                total += dw
                var d = cube_dir(f, Float32(u), Float32(v))
                var b = sh_basis(Float64(d[0]) / l, Float64(d[1]) / l, Float64(d[2]) / l)
                ref t = base[(f * size + y) * size + x]
                for c in range(3):
                    mean[3 * f + c] += Float64(t[c]) / Float64(size * size)
                    for k in range(9):
                        sh[3 * k + c] += Float64(t[c]) * b[k] * dw
    var out = List[Float32]()
    for v in sh:
        out.append(Float32(v * 4.0 * pi / total))
    var side = Vec3(0)
    for c in range(3):
        side[c] = Float32((mean[c] + mean[3 + c] + mean[12 + c] + mean[15 + c]) * 0.25)
    return Environment(
        out^, Vec3(Float32(mean[6]), Float32(mean[7]), Float32(mean[8]), 0), side,
        Vec3(Float32(mean[9]), Float32(mean[10]), Float32(mean[11]), 0),
    )


def _unit(d: Vec3) -> Vec3:
    return d / sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])


def _cross(a: Vec3, b: Vec3) -> Vec3:
    return Vec3(a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0], 0)


def _pack(texels: List[Vec3]) -> List[UInt8]:
    var out = List[UInt8](capacity=4 * len(texels))
    for t in texels:
        _put(out, rgb9e5(t))
    return out^


def env_map(im: HdrImage, size: Int = 256, turn_degrees: Float64 = 0.0, limit: Float32 = RGB9E5_MAX) raises -> EnvMap:
    """The cube of a panorama: `turn_degrees` turns it about the vertical, `limit` cuts brighter texels (a sun that a
    `DirLight` stands for, else it is lit twice)."""
    if not _good_size(size):
        raise Error("environment: a face is a power of two from " + String(MIN_ENV_SIZE) + " to " + String(MAX_ENV_SIZE) + " texels")
    if im.width != 2 * im.height:
        raise Error("environment: " + String(im.width) + " x " + String(im.height) + " is not a panorama of the whole sphere (twice as wide as high)")
    if not isfinite(turn_degrees) or not (limit > 0.0):
        raise Error("environment: the turn is a number and the limit above 0")
    var spin = turn_degrees * pi / 180.0
    var taps = min(max((im.width + 4 * size - 1) // (4 * size), 1), 8)  # a panorama's equator has as many pixels as four faces
    var base = List[Vec3](capacity=6 * size * size)
    var cut = min(limit, RGB9E5_MAX)
    for f in range(6):
        for y in range(size):
            for x in range(size):
                var sum = Vec3(0)
                for ty in range(taps):
                    var v = 1 - 2 * (Float32(y) + (Float32(ty) + 0.5) / Float32(taps)) / Float32(size)
                    for tx in range(taps):
                        var u = 2 * (Float32(x) + (Float32(tx) + 0.5) / Float32(taps)) / Float32(size) - 1
                        sum += min(_picture(im, cube_dir(f, u, v), spin), Vec3(cut))
                base.append(sum / Float32(taps * taps))
    var env = cube_harmonics(base, size)
    var levels = List[List[UInt8]]()
    levels.append(_pack(base))
    var pyr = _Pyramid(size, base^)
    var n = env_levels(size)
    for m in range(1, n):
        levels.append(_pack(_cosine(pyr, size >> m) if m == n - 1 else _blurred(pyr, size >> m, Float64(m) / Float64(n - 1), GGX_SAMPLES << (m - 1))))
    return EnvMap(size, levels^, env^)


def _cosine(pyr: _Pyramid, s: Int) -> List[Vec3]:
    """Roughness 1, where the lobe is the cosine: also the light on a matte surface facing the texel, over pi. Summed over every texel
    of the 32 x 32 faces, not sampled, because a small sun would otherwise shine past the edge of its half."""
    var k = 0
    while pyr.size >> k > 32:
        k += 1
    var m = pyr.size >> k
    ref src = pyr.levels[k]
    var dirs = List[Vec3](capacity=6 * m * m)  # and the texel's share of the sphere
    for f in range(6):
        for y in range(m):
            for x in range(m):
                var d = cube_dir(f, 2 * (Float32(x) + 0.5) / Float32(m) - 1, 1 - 2 * (Float32(y) + 0.5) / Float32(m))
                var l2 = d[0] * d[0] + d[1] * d[1] + d[2] * d[2]
                var u = d / sqrt(l2)
                u[3] = 1 / (l2 * sqrt(l2))
                dirs.append(u)
    var out = List[Vec3](capacity=6 * s * s)
    for f in range(6):
        for y in range(s):
            for x in range(s):
                var n = _unit(cube_dir(f, 2 * (Float32(x) + 0.5) / Float32(s) - 1, 1 - 2 * (Float32(y) + 0.5) / Float32(s)))
                var sum = Vec3(0)
                var w = Float32(0)
                for i in range(len(dirs)):
                    ref d = dirs[i]
                    var c = (n[0] * d[0] + n[1] * d[1] + n[2] * d[2]) * d[3]
                    if c > 0:
                        sum += src[i] * c
                        w += c
                out.append(sum / w)
    return out^


def _blurred(pyr: _Pyramid, s: Int, rough: Float64, samples: Int) -> List[Vec3]:
    var a = rough * rough
    var a2 = a * a
    var texel = 4.0 * pi / Float64(6 * pyr.size * pyr.size)
    var lobe = List[Vec3]()  # the samples around +z: x, y, z and the level to read; their weight is z
    for i in range(samples):
        var bits = UInt32(i)
        var inv = 0.0
        var half = 0.5
        while bits > 0:
            if bits & 1 == 1:
                inv += half
            half *= 0.5
            bits >>= 1
        var e = (Float64(i) + 0.5) / Float64(samples)
        var ct2 = (1.0 - e) / (1.0 + (a2 - 1.0) * e)
        var ct = sqrt(ct2)
        var st = sqrt(max(1.0 - ct2, 0.0))
        var lz = 2.0 * ct2 - 1.0
        if lz <= 0.0:
            continue
        var ph = 2.0 * pi * inv
        var dd = ct2 * (a2 - 1.0) + 1.0
        var pdf = a2 / (pi * dd * dd) / 4.0  # n.h / (4 v.h), and v = n
        var level = max(0.5 * log2(1.0 / (Float64(samples) * pdf) / texel) + 1.0, 0.0)
        lobe.append(Vec3(Float32(2.0 * ct * st * cos(ph)), Float32(2.0 * ct * st * sin(ph)), Float32(lz), Float32(level)))
    var out = List[Vec3](capacity=6 * s * s)
    for f in range(6):
        for y in range(s):
            for x in range(s):
                var n = _unit(cube_dir(f, 2 * (Float32(x) + 0.5) / Float32(s) - 1, 1 - 2 * (Float32(y) + 0.5) / Float32(s)))
                var t = _unit(_cross(Vec3(0, 1, 0, 0) if abs(n[1]) < 0.99 else Vec3(1, 0, 0, 0), n))
                var b = _cross(n, t)
                var sum = Vec3(0)
                var w = Float32(0)
                for l in lobe:
                    sum += pyr.read(t * l[0] + b * l[1] + n * l[2], l[3]) * l[2]
                    w += l[2]
                out.append(sum / w)
    return out^
