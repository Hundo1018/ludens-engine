"""UASTC LDR 4x4 texture blocks, the high-quality payload of a Basis Universal `.ktx2` (ludens-engine #312).

`Uastc()` holds the tables; `unpack(d, at)` reads the 16 bytes at `at`, then `pixels`, `to_astc`, `to_bc7` and `to_etc2`
give the block as RGBA8 or in the format a GPU samples. ASTC keeps every pixel: a UASTC block is an ASTC block written
another way. BC7 and ETC2 are approximations; each block is the one Basis Universal's transcoder writes."""
from game.uastc_tables import (
    ANCHOR_THREE_1, ANCHOR_THREE_2, ANCHOR_TWO, QUINTS, SEVEN_BC7, SEVEN_BC7_PATTERN, SEVEN_MERGE, SEVEN_PATTERN, SEVEN_SEED,
    SUBSET_ORDER, THREE_BC7, THREE_ORDER, THREE_PATTERN, THREE_SEED, TRITS, TWO_BC7, TWO_PATTERN, TWO_SEED, TWO_SWAP,
)

comptime SOLID = 8  # the mode of a block of one colour
comptime MODES = 19
# One column per mode, 0 to 18.
comptime CODE: List[Int] = [1, 0x35, 0x1D, 3, 0x13, 0xB, 0x1B, 7, 0x17, 0xF, 2, 0, 6, 0x1F, 0xD, 5, 0x15, 0x25, 9]
comptime CODE_BITS: List[Int] = [4, 6, 5, 5, 5, 5, 5, 5, 5, 5, 3, 2, 3, 5, 5, 7, 6, 6, 4]
comptime WEIGHT_BITS: List[Int] = [4, 2, 3, 2, 2, 3, 2, 2, 0, 2, 4, 2, 3, 1, 2, 4, 2, 2, 5]
comptime ENDPOINT_RANGE: List[Int] = [19, 20, 8, 7, 12, 20, 18, 12, 0, 8, 13, 13, 19, 20, 20, 20, 20, 20, 11]
comptime SUBSETS: List[Int] = [1, 1, 2, 3, 2, 1, 1, 2, 0, 2, 1, 1, 1, 1, 1, 1, 2, 1, 1]
comptime PLANES: List[Int] = [1, 1, 1, 1, 1, 1, 2, 1, 0, 1, 1, 2, 1, 2, 1, 1, 1, 2, 1]
comptime CHANNELS: List[Int] = [3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 2, 2, 2, 3]
comptime HAS_BIAS: List[Int] = [1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 0, 0, 1, 1, 1, 1, 1, 1]
comptime ASTC_MODE: List[Int] = [
    0x242, 0x42, 0x53, 0x42, 0x42, 0x53, 0x442, 0x42, 0, 0x42, 0x242, 0x442, 0x53, 0x441, 0x42, 0x242, 0x42, 0x442, 0x253,
]
# ASTC ranges 0 to 20: bits, and the radix of the digit stored beside them (1: none, 3: trits, 5: quints).
comptime RANGE_BITS: List[Int] = [1, 0, 2, 0, 1, 3, 1, 2, 4, 2, 3, 5, 3, 4, 6, 4, 5, 7, 5, 6, 8]
comptime RANGE_RADIX: List[Int] = [1, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1]
comptime UNQUANT_C: List[Int] = [0, 0, 0, 0, 204, 0, 113, 93, 0, 54, 44, 0, 26, 22, 0, 13, 11, 0, 6, 5, 0]
# The bits of B in the ASTC formula, high to low: the place of a bit of the value, or 9 for a 0.
comptime UNQUANT_B: List[Int] = [
    999999999, 999999999, 999999999, 999999999, 999999999, 999999999, 999999999, 199919119, 999999999, 199991199, 219992121,
    999999999, 219999212, 321999321, 999999999, 321999932, 432199943, 999999999, 432199994, 543219995, 999999999,
]
# One column per BC7 mode, 0 to 7.
comptime BC7_SUBSETS: List[Int] = [3, 2, 3, 2, 1, 1, 1, 2]
comptime BC7_PARTITION_BITS: List[Int] = [4, 6, 6, 6, 0, 0, 0, 6]
comptime BC7_INDEX_BITS: List[Int] = [3, 3, 2, 2, 2, 2, 4, 2]
comptime BC7_COLOUR_BITS: List[Int] = [4, 6, 5, 7, 5, 7, 7, 5]
comptime BC7_ALPHA_BITS: List[Int] = [0, 0, 0, 0, 6, 8, 7, 5]
comptime BC7_PBITS: List[Int] = [2, 1, 0, 2, 0, 0, 2, 2]  # per subset; mode 1 shares one
comptime ETC1_STEPS: List[Int] = [
    -8, -2, 2, 8, -17, -5, 5, 17, -29, -9, 9, 29, -42, -13, 13, 42, -60, -18, 18, 60, -80, -24, 24, 80, -106, -33, 33, 106, -183,
    -47, 47, 183,
]
comptime EAC_STEPS: List[Int] = [
    -3, -6, -9, -15, 2, 5, 8, 14, -3, -7, -10, -13, 2, 6, 9, 12, -2, -5, -8, -13, 1, 4, 7, 12, -2, -4, -6, -13, 1, 3, 5, 12,
    -3, -6, -8, -12, 2, 5, 7, 11, -3, -7, -9, -11, 2, 6, 8, 10, -4, -7, -8, -11, 3, 6, 7, 10, -3, -5, -8, -11, 2, 4, 7, 10,
    -2, -6, -8, -10, 1, 5, 7, 9, -2, -5, -8, -10, 1, 4, 7, 9, -2, -4, -8, -10, 1, 3, 7, 9, -2, -5, -7, -10, 1, 4, 6, 9,
    -3, -4, -7, -10, 2, 3, 6, 9, -1, -2, -3, -10, 0, 1, 2, 9, -4, -6, -8, -9, 3, 5, 7, 8, -3, -5, -7, -9, 2, 4, 6, 8,
]


def _digits(s: StaticString) -> List[Int]:
    """The hexadecimal digits of a pattern string."""
    var out = List[Int](capacity=s.byte_length())
    for c in s.as_bytes():
        out.append(Int(c) - 48 if Int(c) < 58 else Int(c) - 87)
    return out^


def _repeated(v: Int, bits: Int, want: Int) -> Int:
    """`v` with its bits repeated down to `want` bits."""
    var out = 0
    var left = want
    while left > 0:
        var n = min(left, bits)
        out |= (v >> (bits - n)) << (left - n)
        left -= n
    return out


def _unquant(v: Int, bits: Int, radix: Int, c: Int, b_places: Int) -> Int:
    """An endpoint value of an ASTC range as 0 to 255 (ASTC specification, endpoint unquantization)."""
    if radix == 1:
        return _repeated(v, bits, 8)
    var a = 511 if v & 1 and bits > 0 else 0
    var b = 0
    var places = b_places
    for k in range(9):
        if places % 10 != 9:
            b |= ((v >> (places % 10)) & 1) << k
        places //= 10
    var t = ((v >> bits) * c + b) ^ a
    return (a & 0x80) | (t >> 2)


struct _Bits:
    """128 bits, each written once."""
    var lo: UInt64
    var hi: UInt64
    var at: Int

    def __init__(out self):
        self.lo = 0
        self.hi = 0
        self.at = 0

    def put(mut self, v: Int, n: Int):
        """The low `n` (at most 32) bits of `v`, after what `put` wrote before."""
        self.set(self.at, v, n)
        self.at += n

    def set(mut self, at: Int, v: Int, n: Int):
        var u = UInt64(v & ((1 << n) - 1))
        if at >= 64:
            self.hi |= u << UInt64(at - 64)
        else:
            self.lo |= u << UInt64(at)
            if at + n > 64:
                self.hi |= u >> UInt64(64 - at)

    def store(self, mut out: List[UInt8], at: Int):
        for k in range(8):
            out[at + k] = UInt8((self.lo >> UInt64(8 * k)) & 255)
            out[at + 8 + k] = UInt8((self.hi >> UInt64(8 * k)) & 255)


struct UastcBlock(Copyable, Movable):
    """One block as it is stored: endpoints still quantized, weights still indices."""
    var mode: Int
    var pattern: Int
    var plane_channel: Int  # the channel the second set of weights drives, -1 when there is one set
    var ends: Array[Int, 24]  # per subset and channel: low, high
    var weights: Array[Int, 32]
    var solid: Array[Int, 4]
    var flip: Int  # from here on, the hints for ETC
    var diff: Int
    var steps0: Int
    var steps1: Int
    var bias: Int
    var alpha_hint: Int
    var etc_solid: Array[Int, 4]  # the selector, then r, g, b

    def __init__(out self):
        self.mode = 0
        self.pattern = 0
        self.plane_channel = -1
        self.ends = Array[Int, 24](fill=0)
        self.weights = Array[Int, 32](fill=0)
        self.solid = Array[Int, 4](fill=0)
        self.flip = 0
        self.diff = 0
        self.steps0 = 0
        self.steps1 = 0
        self.bias = 0
        self.alpha_hint = 0
        self.etc_solid = Array[Int, 4](fill=0)


struct _Bc7:
    """What a BC7 block holds before it is written."""
    var mode: Int
    var partition: Int
    var rotation: Int
    var low: Array[Int, 12]  # four channels to a subset
    var high: Array[Int, 12]
    var pbits: Array[Int, 6]  # two to a subset
    var index: Array[Int, 16]
    var alpha_index: Array[Int, 16]
    var subset: Array[Int, 16]

    def __init__(out self, mode: Int):
        self.mode = mode
        self.partition = 0
        self.rotation = 0
        self.low = Array[Int, 12](fill=0)
        self.high = Array[Int, 12](fill=0)
        self.pbits = Array[Int, 6](fill=0)
        self.index = Array[Int, 16](fill=0)
        self.alpha_index = Array[Int, 16](fill=0)
        self.subset = Array[Int, 16](fill=0)


struct _Near(Copyable, Movable):
    """For each value 0 to 255, the pair of 7-bit endpoints whose blend comes closest to it, the first one on a tie."""
    var low: List[Int]
    var high: List[Int]
    var off: List[Int]  # how far the blend is from the value

    def __init__(out self, weight: Int, bottom: Int):
        """`weight` of 64 towards the high endpoint; `bottom` is the lowest bit of both, or -1 for the top bit repeated."""
        self.low = List[Int](length=256, fill=0)
        self.high = List[Int](length=256, fill=0)
        self.off = List[Int](length=256, fill=0)
        var first = List[Int](length=256, fill=-1)  # the first pair that blends to exactly this value
        for pair in range(1 << 14):
            var lo = pair >> 7
            var hi = pair & 127
            var l = lo * 2 + (bottom if bottom >= 0 else lo >> 6)
            var h = hi * 2 + (bottom if bottom >= 0 else hi >> 6)
            var got = (l * (64 - weight) + h * weight + 32) >> 6
            if first[got] < 0:
                first[got] = pair
        for v in range(256):
            var away = 0
            var pair = -1
            while pair < 0:
                if v >= away:
                    pair = first[v - away]
                if v + away < 256 and first[v + away] >= 0 and (pair < 0 or first[v + away] < pair):
                    pair = first[v + away]
                away += 1
            self.low[v] = pair >> 7
            self.high[v] = pair & 127
            self.off[v] = away - 1


def _clamped(v: Int) -> Int:
    return min(max(v, 0), 255)


struct Uastc(Movable):
    """The tables, and the conversions of a block. Make one per texture: building it takes about 32,000 small steps."""
    var mode_of: List[Int]  # by the low 7 bits of a block, -1 for none
    var code_bits: List[Int]
    var weight_bits: List[Int]
    var end_range: List[Int]
    var subsets: List[Int]
    var planes: List[Int]
    var channels: List[Int]
    var has_bias: List[Int]
    var astc_mode: List[Int]
    var range_bits: List[Int]
    var range_radix: List[Int]
    var level: List[Int]  # [range * 256 + value]: 0 to 255
    var weight: List[Int]  # [bits * 32 + index]: 0 to 64
    var two: List[Int]  # patterns, 16 to a row
    var three: List[Int]
    var seven: List[Int]
    var seven_bc7: List[Int]
    var two_bc7: List[Int]
    var two_seed: List[Int]
    var two_swap: List[Int]
    var three_bc7: List[Int]
    var three_seed: List[Int]
    var three_order: List[Int]
    var order: List[Int]
    var seven_partition: List[Int]
    var seven_seed: List[Int]
    var seven_merge: List[Int]
    var anchor_two: List[Int]
    var anchor_three_1: List[Int]
    var anchor_three_2: List[Int]
    var trits: List[Int]
    var quints: List[Int]
    var near5: _Near
    var near6: List[_Near]
    var bc7_subsets: List[Int]
    var bc7_partition_bits: List[Int]
    var bc7_index_bits: List[Int]
    var bc7_colour_bits: List[Int]
    var bc7_alpha_bits: List[Int]
    var bc7_pbits: List[Int]
    var etc1: List[Int]
    var eac: List[Int]

    def __init__(out self):
        self.mode_of = List[Int](length=128, fill=-1)
        self.code_bits = materialize[CODE_BITS]()
        self.weight_bits = materialize[WEIGHT_BITS]()
        self.end_range = materialize[ENDPOINT_RANGE]()
        self.subsets = materialize[SUBSETS]()
        self.planes = materialize[PLANES]()
        self.channels = materialize[CHANNELS]()
        self.has_bias = materialize[HAS_BIAS]()
        self.astc_mode = materialize[ASTC_MODE]()
        self.range_bits = materialize[RANGE_BITS]()
        self.range_radix = materialize[RANGE_RADIX]()
        self.level = List[Int](length=21 * 256, fill=0)
        self.weight = List[Int](length=6 * 32, fill=0)
        self.two = _digits(TWO_PATTERN)
        self.three = _digits(THREE_PATTERN)
        self.seven = _digits(SEVEN_PATTERN)
        self.seven_bc7 = _digits(SEVEN_BC7_PATTERN)
        self.two_bc7 = materialize[TWO_BC7]()
        self.two_seed = materialize[TWO_SEED]()
        self.two_swap = materialize[TWO_SWAP]()
        self.three_bc7 = materialize[THREE_BC7]()
        self.three_seed = materialize[THREE_SEED]()
        self.three_order = materialize[THREE_ORDER]()
        self.order = materialize[SUBSET_ORDER]()
        self.seven_partition = materialize[SEVEN_BC7]()
        self.seven_seed = materialize[SEVEN_SEED]()
        self.seven_merge = materialize[SEVEN_MERGE]()
        self.anchor_two = _digits(ANCHOR_TWO)
        self.anchor_three_1 = _digits(ANCHOR_THREE_1)
        self.anchor_three_2 = _digits(ANCHOR_THREE_2)
        self.trits = materialize[TRITS]()
        self.quints = materialize[QUINTS]()
        self.near5 = _Near(21, -1)
        self.near6 = [_Near(21, 0), _Near(21, 1)]
        self.bc7_subsets = materialize[BC7_SUBSETS]()
        self.bc7_partition_bits = materialize[BC7_PARTITION_BITS]()
        self.bc7_index_bits = materialize[BC7_INDEX_BITS]()
        self.bc7_colour_bits = materialize[BC7_COLOUR_BITS]()
        self.bc7_alpha_bits = materialize[BC7_ALPHA_BITS]()
        self.bc7_pbits = materialize[BC7_PBITS]()
        self.etc1 = materialize[ETC1_STEPS]()
        self.eac = materialize[EAC_STEPS]()
        var codes = materialize[CODE]()
        for mode in range(MODES):
            for rest in range(128 >> self.code_bits[mode]):
                self.mode_of[codes[mode] | (rest << self.code_bits[mode])] = mode
        var mul = materialize[UNQUANT_C]()
        var places = materialize[UNQUANT_B]()
        for r in range(21):
            for v in range(self.range_radix[r] << self.range_bits[r]):
                self.level[256 * r + v] = _unquant(v, self.range_bits[r], self.range_radix[r], mul[r], places[r])
        for bits in range(1, 6):
            for v in range(1 << bits):
                var w = _repeated(v, bits, 6)
                self.weight[32 * bits + v] = w + 1 if w > 32 else w

    def subset(self, b: UastcBlock, i: Int) -> Int:
        """The subset pixel `i` belongs to."""
        if self.subsets[b.mode] < 2:
            return 0
        if b.mode == 3:
            return self.three[16 * b.pattern + i]
        if b.mode == 7:
            return self.seven[16 * b.pattern + i]
        return self.two[16 * b.pattern + i]

    def end(self, b: UastcBlock, i: Int) -> Int:
        """Stored endpoint value `i` as 0 to 255."""
        return self.level[256 * self.end_range[b.mode] + b.ends[i]]

    def check(self, d: List[UInt8], at: Int) raises:
        """Raise when the 16 bytes at `at` are no block."""
        _ = self.unpack(d, at)

    def unpack(self, d: List[UInt8], at: Int) raises -> UastcBlock:
        """The block in the 16 bytes at `at`."""
        var b = UastcBlock()
        var lo = UInt64(0)
        var hi = UInt64(0)
        for k in range(8):
            lo |= UInt64(d[at + k]) << UInt64(8 * k)
            hi |= UInt64(d[at + 8 + k]) << UInt64(8 * k)
        b.mode = self.mode_of[Int(lo & 127)]
        if b.mode < 0:
            raise Error("uastc: a block of a mode that does not exist")
        var p = self.code_bits[b.mode]
        if b.mode == SOLID:
            for c in range(4):
                b.solid[c] = _take(lo, hi, p, 8)
            b.diff = _take(lo, hi, p, 1)
            b.steps0 = _take(lo, hi, p, 3)
            b.etc_solid[0] = _take(lo, hi, p, 2)
            for c in range(3):
                b.etc_solid[c + 1] = _take(lo, hi, p, 5)
            return b^
        # Two hints for BC1, a format this reader does not write; the modes without the second one are those without a bias.
        p += 1 + self.has_bias[b.mode]
        b.flip = _take(lo, hi, p, 1)
        b.diff = _take(lo, hi, p, 1)
        b.steps0 = _take(lo, hi, p, 3)
        b.steps1 = _take(lo, hi, p, 3)
        b.bias = _take(lo, hi, p, 5 * self.has_bias[b.mode])
        var channels = self.channels[b.mode]
        b.alpha_hint = _take(lo, hi, p, 0 if channels == 3 else 8)
        var subsets = self.subsets[b.mode]
        if subsets > 1:
            b.pattern = _take(lo, hi, p, 4 if subsets == 3 else 5)
            if b.pattern >= (11 if subsets == 3 else (19 if b.mode == 7 else 30)):
                raise Error("uastc: a block with a pattern that does not exist")
        var planes = self.planes[b.mode]
        if planes == 2:
            b.plane_channel = _take(lo, hi, p, 2) if channels > 2 else 3
        # The endpoints: first the trits or quints in groups, then the plain bits of each value.
        var count = 2 * channels * subsets
        var bits = self.range_bits[self.end_range[b.mode]]
        var radix = self.range_radix[self.end_range[b.mode]]
        if radix > 1:
            var group = 5 if radix == 3 else 3
            var first = 0
            while first < count:
                var n = min(group, count - first)
                var size = (8 * n + 4) // 5 if radix == 3 else (7 * n + 2) // 3
                var packed = _take(lo, hi, p, size)
                for k in range(n):
                    b.ends[first + k] = (packed % radix) << bits
                    packed //= radix
                first += n
        for i in range(count):
            b.ends[i] |= _take(lo, hi, p, bits)
        # The weights: the first pixel of each subset has one bit less.
        var seen = 0
        for i in range(16):
            var s = self.subset(b, i)
            var short = 1 if (seen >> s) & 1 == 0 else 0
            seen |= 1 << s
            for plane in range(planes):
                b.weights[i * planes + plane] = _take(lo, hi, p, self.weight_bits[b.mode] - short)
        return b^

    def pixels(self, b: UastcBlock) -> Array[Int, 64]:
        """The 16 pixels, row by row, four channels each."""
        var out = Array[Int, 64](fill=255)
        if b.mode == SOLID:
            for i in range(64):
                out[i] = b.solid[i & 3]
            return out^
        var channels = self.channels[b.mode]
        var planes = self.planes[b.mode]
        var table = 32 * self.weight_bits[b.mode]
        for i in range(16):
            var base = self.subset(b, i) * channels * 2
            for c in range(4):
                if channels == 3 and c == 3:
                    continue
                var from_ = c // 3 if channels == 2 else c
                var l = self.end(b, base + 2 * from_) * 257
                var h = self.end(b, base + 2 * from_ + 1) * 257
                var w = self.weight[table + b.weights[i * planes + (1 if c == b.plane_channel else 0)]]
                out[4 * i + c] = ((l * (64 - w) + h * w + 32) >> 6) >> 8
        return out^

    def to_astc(self, b: UastcBlock, mut out: List[UInt8], at: Int):
        """The ASTC 4x4 block that decodes to the same pixels."""
        var bits = _Bits()
        if b.mode == SOLID:
            bits.put(0xFFFFFDFC, 32)
            bits.put(0xFFFFFFFF, 32)
            for c in range(4):
                bits.put(b.solid[c] * 257, 16)
            bits.store(out, at)
            return
        var channels = self.channels[b.mode]
        var subsets = self.subsets[b.mode]
        var planes = self.planes[b.mode]
        var size = self.weight_bits[b.mode]
        var ends = b.ends.copy()
        # ASTC reads a pair whose low sum is above its high sum as "blue contraction": such a pair is stored swapped.
        var swapped = 0
        if channels > 2:
            for s in range(subsets):
                var o = 2 * channels * s
                if self.end(b, o + 1) + self.end(b, o + 3) + self.end(b, o + 5) < self.end(b, o) + self.end(b, o + 2) + self.end(b, o + 4):
                    swapped |= 1 << s
                    for c in range(channels):
                        var t = ends[o + 2 * c]
                        ends[o + 2 * c] = ends[o + 2 * c + 1]
                        ends[o + 2 * c + 1] = t
        bits.put(self.astc_mode[b.mode], 11)
        bits.put(subsets - 1, 2)
        var kind = 4 * (channels - 1)  # ASTC's endpoint mode: 4 luminance and alpha, 8 RGB, 12 RGBA
        if subsets == 1:
            bits.put(kind, 4)
        else:
            var seed = self.three_seed[b.pattern] if b.mode == 3 else (self.seven_seed[b.pattern] if b.mode == 7 else self.two_seed[b.pattern])
            bits.put(seed, 10)
            bits.put(kind << 2, 6)
        self._put_ends(bits, ends, 2 * channels * subsets, self.end_range[b.mode])
        if planes == 2:
            bits.set(128 - 32 * size - 2, b.plane_channel, 2)
        for i in range(16):
            var invert = (swapped >> self.subset(b, i)) & 1
            for plane in range(planes):
                var w = b.weights[i * planes + plane]
                if invert:
                    w = (1 << size) - 1 - w
                var back = 0  # the weights are stored from the top bit down
                for k in range(size):
                    back |= ((w >> k) & 1) << (size - 1 - k)
                bits.set(128 - size * (i * planes + plane + 1), back, size)
        bits.store(out, at)

    def _put_ends(self, mut out: _Bits, v: Array[Int, 24], count: Int, rng: Int):
        """ASTC's integer sequence encoding."""
        var n = self.range_bits[rng]
        var mask = (1 << n) - 1
        if self.range_radix[rng] == 1:
            for i in range(count):
                out.put(v[i], n)
            return
        var trits = self.range_radix[rng] == 3
        var group = 5 if trits else 3
        for first in range(0, count, group):
            var e = Array[Int, 5](fill=0)
            for k in range(min(group, count - first)):
                e[k] = v[first + k]
            if trits:
                var t = self.trits[(e[0] >> n) + 3 * (e[1] >> n) + 9 * (e[2] >> n) + 27 * (e[3] >> n) + 81 * (e[4] >> n)]
                out.put((e[0] & mask) | ((t & 3) << n) | ((e[1] & mask) << (2 + n)), 2 * n + 2)
                out.put(((t >> 2) & 3) | ((e[2] & mask) << 2) | (((t >> 4) & 1) << (2 + n)) | ((e[3] & mask) << (3 + n))
                    | (((t >> 5) & 3) << (3 + 2 * n)) | ((e[4] & mask) << (5 + 2 * n)) | ((t >> 7) << (5 + 3 * n)), 3 * n + 6)
            else:
                var t = self.quints[(e[0] >> n) + 5 * (e[1] >> n) + 25 * (e[2] >> n)]
                out.put((e[0] & mask) | ((t & 7) << n) | ((e[1] & mask) << (3 + n)) | (((t >> 3) & 3) << (3 + 2 * n))
                    | ((e[2] & mask) << (5 + 2 * n)) | ((t >> 5) << (5 + 3 * n)), 3 * n + 7)

    def _ends(self, b: UastcBlock, first: Int) -> Array[Int, 8]:
        """The endpoints stored from `first` on, 0 to 255: four channels of the low end, then of the high one."""
        var channels = self.channels[b.mode]
        var x = Array[Int, 8](fill=255)
        for side in range(2):
            for c in range(3 if channels == 3 else 4):
                x[4 * side + c] = self.end(b, first + 2 * (c // 3 if channels == 2 else c) + side)
        return x^

    @staticmethod
    def _fit(mut z: _Bc7, x: Array[Int, 8], used: Int, slot: Int, bits: Int, shared: Bool):
        """Put two ends into subset `slot`, as `bits` bits and a lowest bit chosen by the error of the first `used` channels."""
        var top = (2 << bits) - 1
        var best = Array[Int, 2](fill=1 << 30)
        for p in range(2):
            var err = Array[Int, 2](fill=0)
            var got = Array[Int, 8](fill=0)
            for k in range(8):
                # the value of 0 to `top` nearest to x / 255 whose lowest bit is `p`
                var v = min(max((x[k] * top - 255 * p + 255) // 510 * 2 + p, p), top - 1 + p)
                got[k] = v >> 1
                if k & 3 < used:
                    var wide = v << (7 - bits)
                    wide |= wide >> (bits + 1)
                    err[k >> 2] += (wide - x[k]) ** 2
            if shared:
                err[0] += err[1]
                err[1] = err[0]
            for side in range(2):
                if err[side] < best[side]:
                    best[side] = err[side]
                    z.pbits[2 * slot + side] = p
                    for c in range(4):
                        if side == 0:
                            z.low[4 * slot + c] = got[c]
                        else:
                            z.high[4 * slot + c] = got[4 + c]

    def to_bc7(self, b: UastcBlock, mut out: List[UInt8], at: Int):
        """The closest block of one BC7 mode, which depends on the UASTC mode only."""
        if b.mode == SOLID:
            self._solid_bc7(b, out, at)
            return
        var subsets = self.subsets[b.mode]
        var channels = self.channels[b.mode]
        var z: _Bc7
        if self.planes[b.mode] == 2:
            self.bc7_two_planes(self._ends(b, 0), b.plane_channel, b.weights, 3 if self.weight_bits[b.mode] == 1 else 1, out, at)
            return
        if b.mode == 3 or b.mode == 7:
            # three subsets of 5-bit endpoints without a lowest bit
            z = _Bc7(2)
            for slot in range(3):
                var part = 0
                if b.mode == 3:
                    while self.order[3 * self.three_order[b.pattern] + part] != slot:
                        part += 1
                else:
                    var k = self.seven_merge[b.pattern]
                    part = [slot >> 1, min(slot, 1), slot & 1][k >> 1] ^ (k & 1)
                for c in range(3):
                    z.low[4 * slot + c] = (self.end(b, 6 * part + 2 * c) * 31 + 127) // 255
                    z.high[4 * slot + c] = (self.end(b, 6 * part + 2 * c + 1) * 31 + 127) // 255
            z.partition = self.three_bc7[b.pattern] if b.mode == 3 else self.seven_partition[b.pattern]
            for i in range(16):
                z.index[i] = b.weights[i]
                z.subset[i] = self.order[3 * self.three_order[b.pattern] + self.subset(b, i)] if b.mode == 3 else self.seven_bc7[16 * b.pattern + i]
        elif subsets == 2 or b.mode == 1:
            z = _Bc7(1 if b.mode == 2 else (7 if channels != 3 else 3))
            var swap = self.two_swap[b.pattern]
            if b.mode != 1:
                z.partition = self.two_bc7[b.pattern]
            for s in range(2):
                self._fit(z, self._ends(b, 0 if b.mode == 1 else 2 * channels * s), 3 if channels == 3 else 4, s ^ swap, self.bc7_colour_bits[z.mode], z.mode == 1)
            for i in range(16):
                z.index[i] = b.weights[i]
                z.subset[i] = self.two[16 * b.pattern + i] ^ swap
        else:
            var steps = (1 << self.weight_bits[b.mode]) - 1
            var index = Array[Int, 32](fill=0)
            for i in range(16):
                var w = b.weights[i]
                if steps == 31:
                    w = (w >> 1) + (1 if w == 17 else 0) - (1 if w == 14 else 0)
                elif steps == 7:
                    w = 2 * w + (w >> 2)
                elif steps == 3:
                    w = 5 * w
                index[i] = w
            self.bc7_line(self._ends(b, 0), 3 if channels == 3 else 4, index, out, at)
            return
        self._write_bc7(z, out, at)

    def bc7_two_planes(self, ends: Array[Int, 8], own: Int, weights: Array[Int, 32], stretch: Int, mut out: List[UInt8], at: Int):
        """A BC7 block of mode 5: two ends of four channels, and for each pixel an index for three channels and one for
        channel `own` (`weights` holds them in turn, times `stretch` they are 0 to 3)."""
        var z = _Bc7(5)
        z.rotation = (own + 1) & 3  # BC7 gives the second index to alpha, then swaps alpha with that channel
        for c in range(4):
            var to = 3 if c == own else (own if c == 3 else c)
            z.low[to] = ends[c] if to == 3 else (ends[c] * 127 + 127) // 255
            z.high[to] = ends[4 + c] if to == 3 else (ends[4 + c] * 127 + 127) // 255
        for i in range(16):
            z.index[i] = weights[2 * i] * stretch
            z.alpha_index[i] = weights[2 * i + 1] * stretch
        self._write_bc7(z, out, at)

    def bc7_line(self, ends: Array[Int, 8], used: Int, index: Array[Int, 32], mut out: List[UInt8], at: Int):
        """A BC7 block of mode 6: two ends and for each pixel one of 16 blends. `used` is 3 when alpha does not count."""
        var z = _Bc7(6)
        self._fit(z, ends, used, 0, 7, False)
        for i in range(16):
            z.index[i] = index[i]
        self._write_bc7(z, out, at)

    def _solid_bc7(self, b: UastcBlock, mut out: List[UInt8], at: Int):
        var off = Array[Int, 2](fill=0)
        for p in range(2):
            for c in range(4):
                off[p] += self.near6[p].off[b.solid[c]] ** 2
        var exact = off[0] == 0 or off[1] == 0
        var z = _Bc7(6 if exact else 5)
        var p = 1 if off[1] < off[0] else 0
        for c in range(4):
            var v = b.solid[c]
            z.low[c] = self.near6[p].low[v] if exact else (v if c == 3 else self.near5.low[v])
            z.high[c] = self.near6[p].high[v] if exact else (v if c == 3 else self.near5.high[v])
        z.pbits[0] = p
        z.pbits[1] = p
        for i in range(16):
            z.index[i] = 5 if exact else 1
        self._write_bc7(z, out, at)

    def _write_bc7(self, mut z: _Bc7, mut out: List[UInt8], at: Int):
        var m = z.mode
        var subsets = self.bc7_subsets[m]
        var size = self.bc7_index_bits[m]
        var anchors = 1  # bit i: pixel i is the first of its subset, whose index is stored without its top bit
        for s in range(subsets):
            var a = 0
            if s > 0:
                a = self.anchor_two[z.partition] if subsets == 2 else (self.anchor_three_1[z.partition] if s == 1 else self.anchor_three_2[z.partition])
            anchors |= 1 << a
            # That bit must be 0: if it is not, the two ends change places and the indices are mirrored.
            if z.index[a] >> (size - 1):
                for i in range(16):
                    if z.subset[i] == s:
                        z.index[i] = (1 << size) - 1 - z.index[i]
                for c in range(3 if m == 5 else 4):
                    _swap(z.low, z.high, 4 * s + c)
                if self.bc7_pbits[m] == 2:
                    var t = z.pbits[2 * s]
                    z.pbits[2 * s] = z.pbits[2 * s + 1]
                    z.pbits[2 * s + 1] = t
            if m == 5 and z.alpha_index[a] >> (size - 1):
                for i in range(16):
                    z.alpha_index[i] = (1 << size) - 1 - z.alpha_index[i]
                _swap(z.low, z.high, 3)
        var bits = _Bits()
        bits.put(1 << m, m + 1)
        if m == 5:
            bits.put(z.rotation, 2)
        bits.put(z.partition, self.bc7_partition_bits[m])
        for c in range(4 if m > 3 else 3):
            for s in range(subsets):
                var n = self.bc7_alpha_bits[m] if c == 3 else self.bc7_colour_bits[m]
                bits.put(z.low[4 * s + c], n)
                bits.put(z.high[4 * s + c], n)
        for s in range(subsets):
            for side in range(self.bc7_pbits[m]):
                bits.put(z.pbits[2 * s + side], 1)
        for i in range(16):
            bits.put(z.index[i], size - ((anchors >> i) & 1))
        if m == 5:
            for i in range(16):
                bits.put(z.alpha_index[i], size - ((anchors >> i) & 1))
        bits.store(out, at)

    def to_etc2(self, b: UastcBlock, px: Array[Int, 64], mut out: List[UInt8], at: Int):
        """An ETC2 RGBA block: 8 bytes of alpha, then 8 bytes of ETC1 colour. `px` is what `pixels` gave."""
        self._alpha_etc2(b, px, out, at)
        var o = at + 8
        out[o + 3] = UInt8(b.flip | (b.diff << 1) | (b.steps0 << 5) | ((b.steps0 if b.mode == SOLID else b.steps1) << 2))
        if b.mode == SOLID:
            for c in range(3):
                var v = b.etc_solid[c + 1]
                out[o + c] = UInt8((v << 3) & 255 if b.diff else (v | (v << 4)) & 255)
            # the same selector for all 16 pixels: its high bits, then its low bits
            var s = [3, 2, 0, 1][b.etc_solid[0]]
            for k in range(4):
                out[o + 4 + k] = UInt8(255 if (s >> (1 if k < 2 else 0)) & 1 else 0)
            return
        var limit = 31 if b.diff else 15
        var base = Array[Int, 6](fill=0)
        for i in range(16):
            var half = (i >> 3) if b.flip else (i >> 1) & 1
            for c in range(3):
                base[3 * half + c] += px[4 * i + c]
        for k in range(6):
            base[k] = (base[k] * limit + 1020) // 2040
            if self.has_bias[b.mode]:
                base[k] = _biased(base[k], b.bias, limit, k // 3, k % 3)
        for c in range(3):
            if b.diff:
                var step = min(max(base[3 + c] - base[c], -4), 3)
                out[o + c] = UInt8((base[c] << 3) | (step & 7))
                base[3 + c] = base[c] + step
                for half in range(2):
                    base[3 * half + c] = (base[3 * half + c] << 3) | (base[3 * half + c] >> 2)
            else:
                out[o + c] = UInt8((base[c] << 4) | base[3 + c])
                for half in range(2):
                    base[3 * half + c] *= 17
        # Each pixel takes the step whose brightness is closest: compare with the middles between neighbours.
        var middles = Array[Int, 6](fill=0)
        for half in range(2):
            var table = 4 * (b.steps1 if half else b.steps0)
            var y = Array[Int, 4](fill=0)
            for k in range(4):
                var step = self.etc1[table + k]
                y[k] = _clamped(base[3 * half] + step) * 54 + _clamped(base[3 * half + 1] + step) * 183 + _clamped(base[3 * half + 2] + step) * 19
            for k in range(3):
                middles[3 * half + k] = y[k] + y[k + 1]
        var low = 0
        var high = 0
        for i in range(16):
            var half = (i >> 3) if b.flip else (i >> 1) & 1
            var l = px[4 * i] * 108 + px[4 * i + 1] * 366 + px[4 * i + 2] * 38
            var below = 0
            for k in range(3):
                if l < middles[3 * half + k]:
                    below += 1
            var t = [1, 0, 2, 3][below]
            var place = 4 * (i & 3) + (i >> 2)  # column by column
            low |= (t & 1) << place
            high |= (t >> 1) << place
        out[o + 4] = UInt8(high >> 8)
        out[o + 5] = UInt8(high & 255)
        out[o + 6] = UInt8(low >> 8)
        out[o + 7] = UInt8(low & 255)

    def flat_alpha(self, v: Int, mut out: List[UInt8], at: Int):
        """ETC2's 8 bytes of alpha for one value: step table 13 holds a 0 at place 4."""
        out[at] = UInt8(v)
        out[at + 1] = UInt8(13 | (1 << 4))
        for k in range(6):
            out[at + 2 + k] = UInt8([0x92, 0x49, 0x24][k % 3])

    def fit_alpha(self, v: List[Int], used: Int) -> Int:
        """The ETC2 alpha code whose steps come closest to those of four values that bit by bit `used` names: base + table * 2^8
        + multiplier * 2^12, and from bit 16 on the step of each value, three bits each."""
        var least = 255
        var most = 0
        for i in range(4):
            if (used >> i) & 1:
                least = min(least, v[i])
                most = max(most, v[i])
        var best = 1 << 30
        var out = 0
        for table in range(16):
            var lowest = self.eac[8 * table + 3]
            var span = self.eac[8 * table + 7] - lowest
            var middle = (2 * (least * span - (most - least) * lowest) + span) // (2 * span)
            for times in range(1, 16):
                for base in range(max(middle - 2, 0), min(middle + 2, 255) + 1):
                    var err = 0
                    var code = base | (table << 8) | (times << 12)
                    for i in range(4):
                        if (used >> i) & 1 == 0:
                            continue
                        var near = 1 << 20
                        for k in range(8):
                            near = min(near, (abs(_clamped(base + self.eac[8 * table + k] * times) - v[i]) << 3) | k)
                        err += (near >> 3) ** 2
                        code |= (near & 7) << (16 + 3 * i)
                        if err >= best:
                            break
                    if err < best:
                        best = err
                        out = code
                    if best == 0:
                        return out
        return out

    def put_alpha(self, code: Int, pattern: UInt32, mut out: List[UInt8], at: Int):
        """Write what `fit_alpha` gave; `pattern` says which of the four values each pixel has, two bits each, row by row."""
        var sel = UInt64(0)
        for i in range(16):
            var from_ = Int(pattern >> UInt32(2 * (4 * (i & 3) + (i >> 2)))) & 3
            sel |= UInt64((code >> (16 + 3 * from_)) & 7) << UInt64(45 - 3 * i)
        out[at] = UInt8(code & 255)
        out[at + 1] = UInt8((code >> 8) & 255)
        for k in range(6):
            out[at + 2 + k] = UInt8((sel >> UInt64(40 - 8 * k)) & 255)

    def _alpha_etc2(self, b: UastcBlock, px: Array[Int, 64], mut out: List[UInt8], at: Int):
        var least = 255
        var most = 0
        for i in range(16):
            least = min(least, px[4 * i + 3])
            most = max(most, px[4 * i + 3])
        if least == most:
            self.flat_alpha(least, out, at)
            return
        var table = 8 * (b.alpha_hint & 15)
        var times = b.alpha_hint >> 4
        var span = self.eac[table + 7] - self.eac[table + 3]
        var centre = (2 * (least * span - (most - least) * self.eac[table + 3]) + span) // (2 * span)
        var sel = UInt64(0)
        for i in range(16):
            var a = px[4 * ((i & 3) * 4 + (i >> 2)) + 3]
            var best = 1 << 20
            for k in range(8):
                best = min(best, (abs(_clamped(centre + self.eac[table + k] * times) - a) << 3) | k)
            sel |= UInt64(best & 7) << UInt64(45 - 3 * i)
        out[at] = UInt8(centre & 255)
        out[at + 1] = UInt8(b.alpha_hint)
        for k in range(6):
            out[at + 2 + k] = UInt8((sel >> UInt64(40 - 8 * k)) & 255)


def _take(lo: UInt64, hi: UInt64, mut p: Int, n: Int) -> Int:
    """The `n` (at most 8) bits at `p`, which moves past them; bits past the block read as 0."""
    var v = UInt64(0)
    if p < 64:
        v = lo >> UInt64(p)
        if p + n > 64:
            v |= hi << UInt64(64 - p)
    elif p < 128:
        v = hi >> UInt64(p - 64)
    p += n
    return Int(v & ((UInt64(1) << UInt64(n)) - 1))


def _swap(mut a: Array[Int, 12], mut b: Array[Int, 12], i: Int):
    var t = a[i]
    a[i] = b[i]
    b[i] = t


def _biased(v: Int, bias: Int, limit: Int, half: Int, c: Int) -> Int:
    """A base colour moved by the block's ETC1 hint: `bias` names a correction per half and channel."""
    var delta = 0
    if bias == 10:
        delta = -2
    elif bias >= 27:
        delta = [half - 1, 1 - 2 * half, half, -half, 1 - half][bias - 27]
    else:
        # one channel of one half moves by one, or every channel by a digit of the number in base 3
        var moves: List[Int] = [2, 5, 6, 7, 11, 15, 18, 19, 20, 21, 24, 8]
        var found = -1
        for k in range(12):
            if moves[k] == bias:
                found = k
        if found >= 0:
            if found // 6 == half and found % 3 == c:
                delta = 1 if (found // 3) & 1 else -1
        else:
            delta = (bias // [1, 3, 9][c]) % 3 - 1
    if v == 0:
        return 3 if delta == -2 else delta + 1
    if v == limit:
        return v + delta - 1
    if v + delta < 0 or v + delta > limit:
        return v - delta
    return v + delta

