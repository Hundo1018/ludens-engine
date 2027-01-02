"""The meshopt buffer decoder for glTF's `EXT_meshopt_compression` / `KHR_meshopt_compression` (ludens-engine #312), which
gltfpack writes: one call gives the bytes of one compressed bufferView.

`meshopt_decode(src, start, size, count, stride, mode, filter)` handles the three modes of the extension:

    ATTRIBUTES   the vertex codec, versions 0 and 1 (first byte 0xa0 / 0xa1): `count` records of `stride` bytes, as byte
                 deltas in groups of 16, in blocks of at most 256 records
    TRIANGLES    the index codec (0xe1): 2 or 4 byte indices, three per triangle, through an edge and a vertex queue
    INDICES      the index sequence codec (0xd1): any index list, as zigzag deltas against two running values

and the four filters, applied to the decoded records in place: OCTAHEDRAL (unit vectors), QUATERNION (the three smaller
components), EXPONENTIAL (floats as a shared exponent and a 24 bit mantissa) and COLOR (YCoCg with a scale in alpha).

Written after meshoptimizer's `meshopt_decoder_reference.js` (MIT, Copyright (C) 2016-2026 Arseny Kapoulkine), and
compared with that decoder byte for byte by scripts/gltf_codec_check.mjs. Every read is checked against the end of the
compressed bytes, and the output grows block by block, so a damaged or invented count ends in an error and not in a
large allocation."""
from std.math import floor, sqrt


comptime MAX_DECODED_BYTES = 1 << 31  # of one bufferView


def _dezig(v: Int) -> Int:
    return (v >> 1) ^ -(v & 1)


def _round(x: Float64) -> Int:
    """To the nearest whole number, halves up, as the reference decoder's Math.round."""
    return Int(floor(x + 0.5))


def _i16(b: List[UInt8], o: Int) -> Int:
    var v = Int(b[o]) | (Int(b[o + 1]) << 8)
    return v - 65536 if v >= 32768 else v


def _put16(mut b: List[UInt8], o: Int, v: Int):
    b[o] = UInt8(v & 255)
    b[o + 1] = UInt8((v >> 8) & 255)


struct _Reader(Movable):
    """Bytes `at .. end` of the compressed stream; a read past `end` raises."""
    var at: Int
    var end: Int

    def __init__(out self, at: Int, end: Int):
        self.at = at
        self.end = end

    def byte(mut self, src: List[UInt8]) raises -> Int:
        if self.at >= self.end:
            raise Error("meshopt: the compressed data ends too early")
        self.at += 1
        return Int(src[self.at - 1])

    def leb(mut self, src: List[UInt8]) raises -> Int:
        """A 32 bit number in groups of 7 bits."""
        var n = 0
        for i in range(5):
            var b = self.byte(src)
            n |= (b & 127) << (7 * i)
            if b < 128:
                return n & 0xFFFFFFFF
        raise Error("meshopt: a number longer than 5 bytes")


def _vertices(src: List[UInt8], start: Int, size: Int, count: Int, stride: Int) raises -> List[UInt8]:
    if stride <= 0 or stride > 256 or stride % 4 != 0:
        raise Error("meshopt: byteStride " + String(stride) + " is not a multiple of 4 up to 256")
    var head = Int(src[start])
    if head != 0xA0 and head != 0xA1:
        raise Error("meshopt: a vertex stream starts with 0xa0 or 0xa1, not " + String(head))
    var v1 = head == 0xA1
    var block = min((8192 // stride) & ~15, 256)
    var tail = stride + stride // 4 if v1 else stride
    var padded = max(tail, 24 if v1 else 32)
    if size < 1 + padded:
        raise Error("meshopt: " + String(size) + " bytes are too few for a vertex stream")
    var last = start + size - tail
    var stop = start + size - padded  # the blocks end here
    var prev = List[UInt8](capacity=stride)
    for i in range(stride):
        prev.append(src[last + i])
    var modes = List[Int](capacity=stride // 4)
    for i in range(stride // 4):
        var m = Int(src[last + stride + i]) if v1 else 0
        if m & 3 == 3:
            raise Error("meshopt: unknown vertex channel mode")
        modes.append(m)
    # bits per delta of a group, by the two header bits: version 0 and version 1 with control 0 and 1
    var widths: List[Int] = [0, 2, 4, 8, 0, 1, 2, 4, 1, 2, 4, 8]
    var deltas = List[UInt8](length=block * stride, fill=0)
    var out = List[UInt8]()
    var at = start + 1
    var done = 0
    while done < count:
        var n = min(count - done, block)
        var groups = (n + 15) >> 4
        var header = (groups + 3) >> 2
        var control = at
        if v1:
            at += stride // 4
        if at > stop:
            raise Error("meshopt: the vertex stream ends too early")
        for k in range(stride):
            var base = k * block
            var mode = (Int(src[control + (k >> 2)]) >> ((k & 3) << 1)) & 3 if v1 else 0
            if v1 and mode == 2:
                for i in range(n):
                    deltas[base + i] = 0
                continue
            if v1 and mode == 3:
                if n > stop - at:
                    raise Error("meshopt: the vertex stream ends too early")
                for i in range(n):
                    deltas[base + i] = src[at + i]
                at += n
                continue
            var bits_at = at
            at += header
            if at > stop:
                raise Error("meshopt: the vertex stream ends too early")
            var row = 4 * (mode + 1) if v1 else 0
            for g in range(groups):
                var w = widths[row + ((Int(src[bits_at + (g >> 2)]) >> ((g & 3) << 1)) & 3)]
                var o = base + 16 * g
                # a group takes at most 24 bytes, and the tail after `stop` has at least 24
                if at > stop:
                    raise Error("meshopt: the vertex stream ends too early")
                if w == 0:
                    for i in range(16):
                        deltas[o + i] = 0
                elif w == 8:
                    for i in range(16):
                        deltas[o + i] = src[at + i]
                    at += 16
                else:
                    var packed = at
                    at += 2 * w
                    var escape = (1 << w) - 1
                    var per = 8 // w
                    for i in range(16):
                        var slot = i % per
                        var shift = slot if w == 1 else 8 - w * (slot + 1)
                        var d = (Int(src[packed + i // per]) >> shift) & escape
                        if d == escape:
                            d = Int(src[at])
                            at += 1
                        deltas[o + i] = UInt8(d)
                if at > stop:
                    raise Error("meshopt: the vertex stream ends too early")
        for i in range(n):
            for q in range(0, stride, 4):
                var m = modes[q >> 2]
                if m & 3 == 0:
                    for k in range(q, q + 4):
                        var d = deltas[k * block + i]
                        prev[k] = prev[k] + ((d >> 1) ^ (0 - (d & 1)))
                elif m & 3 == 1:
                    for k in range(q, q + 4, 2):
                        var d = Int(deltas[k * block + i]) | (Int(deltas[(k + 1) * block + i]) << 8)
                        _put16(prev, k, Int(prev[k]) + (Int(prev[k + 1]) << 8) + _dezig(d))
                else:
                    var d = 0
                    for b in range(4):
                        d |= Int(deltas[(q + b) * block + i]) << (8 * b)
                    var rot = m >> 4
                    d = ((d >> rot) | (d << (32 - rot))) & 0xFFFFFFFF
                    for b in range(4):
                        prev[q + b] = prev[q + b] ^ UInt8((d >> (8 * b)) & 255)
            for k in range(stride):
                out.append(prev[k])
        done += n
    if at != stop:
        raise Error("meshopt: " + String(stop - at) + " bytes are left over after the last vertex")
    return out^


struct _Queue(Movable):
    """The last 16 values pushed."""
    var v: List[Int]
    var n: Int

    def __init__(out self):
        self.v = List[Int](length=16, fill=0)
        self.n = 0

    def push(mut self, x: Int):
        self.v[self.n & 15] = x
        self.n += 1

    def back(self, k: Int) -> Int:
        """The value pushed `k` pushes before the last one."""
        return self.v[(self.n - 1 - k) & 15]


def _put_index(mut out: List[UInt8], v: Int, stride: Int):
    for b in range(stride):
        out.append(UInt8((v >> (8 * b)) & 255))


def _triangles(src: List[UInt8], start: Int, size: Int, count: Int, stride: Int) raises -> List[UInt8]:
    if stride != 2 and stride != 4:
        raise Error("meshopt: index size " + String(stride) + ", only 2 and 4 exist")
    if Int(src[start]) != 0xE1:
        raise Error("meshopt: an index stream starts with 0xe1, not " + String(Int(src[start])))
    if count % 3 != 0:
        raise Error("meshopt: " + String(count) + " triangle indices, not a multiple of 3")
    var tris = count // 3
    if size < 17 or tris > size - 17:
        raise Error("meshopt: " + String(size) + " bytes are too few for " + String(tris) + " triangles")
    var aux = start + size - 16
    var r = _Reader(start + 1 + tris, aux)
    var edge_a = _Queue()
    var edge_b = _Queue()
    var verts = _Queue()
    var fresh = 0
    var last = 0
    var out = List[UInt8](capacity=count * stride)
    for t in range(tris):
        var code = Int(src[start + 1 + t])
        var hi = code >> 4
        var lo = code & 15
        var a: Int
        var b: Int
        var c: Int
        if hi < 15:
            a = edge_a.back(hi)
            b = edge_b.back(hi)
            if lo == 0:
                c = fresh
                fresh += 1
            elif lo < 13:
                c = verts.back(lo)
            else:
                if lo == 13:
                    last -= 1
                elif lo == 14:
                    last += 1
                else:
                    last += _dezig(r.leb(src))
                c = last
            if lo == 0 or lo >= 13:
                verts.push(c)
        else:
            var e: Int
            if lo < 14:
                e = Int(src[aux + lo])
                a = fresh
                fresh += 1
            else:
                e = r.byte(src)
                if e == 0:
                    fresh = 0
                if lo == 14:
                    a = fresh
                    fresh += 1
                else:
                    last += _dezig(r.leb(src))
                    a = last
            # 15 is a number of its own only behind a code of 14 or 15; the shared table never holds it
            var z = e >> 4
            var w = e & 15
            if z == 0:
                b = fresh
                fresh += 1
            elif z == 15 and lo >= 14:
                last += _dezig(r.leb(src))
                b = last
            else:
                b = verts.back(z - 1)
            if w == 0:
                c = fresh
                fresh += 1
            elif w == 15 and lo >= 14:
                last += _dezig(r.leb(src))
                c = last
            else:
                c = verts.back(w - 1)
            verts.push(a)
            if z == 0 or (z == 15 and lo >= 14):
                verts.push(b)
            if w == 0 or (w == 15 and lo >= 14):
                verts.push(c)
            edge_a.push(b)
            edge_b.push(a)
        edge_a.push(c)
        edge_b.push(b)
        edge_a.push(a)
        edge_b.push(c)
        _put_index(out, a, stride)
        _put_index(out, b, stride)
        _put_index(out, c, stride)
    if r.at != aux:
        raise Error("meshopt: " + String(aux - r.at) + " bytes are left over after the last triangle")
    return out^


def _sequence(src: List[UInt8], start: Int, size: Int, count: Int, stride: Int) raises -> List[UInt8]:
    if stride != 2 and stride != 4:
        raise Error("meshopt: index size " + String(stride) + ", only 2 and 4 exist")
    if Int(src[start]) != 0xD1:
        raise Error("meshopt: an index sequence starts with 0xd1, not " + String(Int(src[start])))
    if size < 5 or count > size - 5:  # a byte each, and 4 bytes of zeros behind them
        raise Error("meshopt: " + String(size) + " bytes are too few for " + String(count) + " indices")
    var r = _Reader(start + 1, start + size - 4)
    var base0 = 0
    var base1 = 0
    var out = List[UInt8](capacity=count * stride)
    for _ in range(count):
        var v = r.leb(src)
        var d = _dezig(v >> 1)
        if v & 1 == 0:
            base0 += d
            _put_index(out, base0, stride)
        else:
            base1 += d
            _put_index(out, base1, stride)
    if r.at != r.end:
        raise Error("meshopt: " + String(r.end - r.at) + " bytes are left over after the last index")
    return out^


def _filter(mut b: List[UInt8], count: Int, stride: Int, filter: String) raises:
    if filter == "EXPONENTIAL":
        for o in range(0, count * stride, 4):
            var exp = Int(b[o + 3])
            exp = exp - 256 if exp >= 128 else exp
            var m = Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16)
            m = m - (1 << 24) if m >= 1 << 23 else m
            # 2^exp as its bits; outside -126 .. 127 the sign and exponent wrap, as they do in the reference
            var bits = UInt32(((exp + 127) << 23) & 0xFFFFFFFF)
            var f = Pointer(to=bits).unsafe_bitcast[Float32]()[] * Float32(m)
            var u = Int(Pointer(to=f).unsafe_bitcast[UInt32]()[])
            for k in range(4):
                b[o + k] = UInt8((u >> (8 * k)) & 255)
        return
    var wide = stride == 8
    if not wide and (stride != 4 or filter == "QUATERNION"):
        raise Error("meshopt: the " + filter + " filter does not work on records of " + String(stride) + " bytes")

    def get(b: List[UInt8], o: Int, k: Int, wide: Bool) -> Int:
        if wide:
            return _i16(b, o + 2 * k)
        var v = Int(b[o + k])
        return v - 256 if v >= 128 else v

    def put(mut b: List[UInt8], o: Int, k: Int, wide: Bool, v: Int):
        if wide:
            _put16(b, o + 2 * k, v)
        else:
            b[o + k] = UInt8(v & 255)

    for i in range(count):
        var o = i * stride
        if filter == "OCTAHEDRAL":
            var one = Float64(get(b, o, 2, wide))
            if one == 0:
                raise Error("meshopt: an octahedral record has no scale")
            var x = Float64(get(b, o, 0, wide)) / one
            var y = Float64(get(b, o, 1, wide)) / one
            var z = 1.0 - abs(x) - abs(y)
            var t = max(-z, 0.0)
            x -= t if x >= 0 else -t
            y -= t if y >= 0 else -t
            var h = (32767.0 if wide else 127.0) / sqrt(x * x + y * y + z * z)
            put(b, o, 0, wide, _round(x * h))
            put(b, o, 1, wide, _round(y * h))
            put(b, o, 2, wide, _round(z * h))
        elif filter == "QUATERNION":
            var w_in = get(b, o, 3, True)
            var largest = w_in & 3
            var s = 0.7071067811865476 / Float64(w_in | 3)
            var x = Float64(get(b, o, 0, True)) * s
            var y = Float64(get(b, o, 1, True)) * s
            var z = Float64(get(b, o, 2, True)) * s
            var w = sqrt(max(0.0, 1.0 - x * x - y * y - z * z))
            put(b, o, (largest + 1) & 3, True, _round(x * 32767))
            put(b, o, (largest + 2) & 3, True, _round(y * 32767))
            put(b, o, (largest + 3) & 3, True, _round(z * 32767))
            put(b, o, largest, True, _round(w * 32767))
        elif filter == "COLOR":
            var mask = 65535 if wide else 255
            var y = get(b, o, 0, wide) & mask
            var co = get(b, o, 1, wide)
            var cg = get(b, o, 2, wide)
            var alpha = get(b, o, 3, wide) & mask
            if alpha == 0:
                raise Error("meshopt: a colour record has no scale")
            var scale = 1
            while scale <= alpha:
                scale *= 2
            scale -= 1  # all ones up to the highest bit of alpha
            var a = alpha & (scale >> 1)
            a = (a << 1) | (a & 1)
            var ss = Float64(mask) / Float64(scale)
            put(b, o, 0, wide, _round(Float64(y + co - cg) * ss))
            put(b, o, 1, wide, _round(Float64(y + cg) * ss))
            put(b, o, 2, wide, _round(Float64(y - co - cg) * ss))
            put(b, o, 3, wide, _round(Float64(a) * ss))
        else:
            raise Error("meshopt: unknown filter `" + filter + "`")


def meshopt_decode(src: List[UInt8], start: Int, size: Int, count: Int, stride: Int, mode: String, filter: String) raises -> List[UInt8]:
    """The `count * stride` bytes that `src[start : start + size]` holds compressed. `mode` and `filter` are the words of
    the glTF extension; an empty filter or `NONE` is none."""
    if start < 0 or size < 1 or start > len(src) or size > len(src) - start:
        raise Error("meshopt: the compressed bytes lie outside their buffer")
    if count < 0 or stride < 1 or count > MAX_DECODED_BYTES // stride:
        raise Error("meshopt: " + String(count) + " records of " + String(stride) + " bytes are more than " + String(MAX_DECODED_BYTES) + " bytes")
    var filtered = filter.byte_length() > 0 and filter != "NONE"
    if mode == "ATTRIBUTES":
        var out = _vertices(src, start, size, count, stride)
        if filtered:
            _filter(out, count, stride, filter)
        return out^
    if filtered:
        raise Error("meshopt: a filter on " + mode)
    if mode == "TRIANGLES":
        return _triangles(src, start, size, count, stride)
    if mode == "INDICES":
        return _sequence(src, start, size, count, stride)
    raise Error("meshopt: unknown mode `" + mode + "`")
