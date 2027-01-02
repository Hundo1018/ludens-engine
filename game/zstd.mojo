"""A Zstandard decompressor (RFC 8878) for the supercompressed levels of a `.ktx2` texture (ludens-engine #312):
`zstd_decode(data, start, size, want)` gives the `want` bytes one frame holds.

Reads every block type (raw, run, compressed), Huffman literals in one or four streams, and sequences with predefined,
run, described or repeated tables. Dictionaries and skippable frames are refused; the optional content checksum is not
checked. The size comes from the caller, so a damaged frame ends in an error and never in a large allocation."""

comptime MAGIC = 0xFD2FB528
comptime MAX_BLOCK = 1 << 17
comptime LL_BASE: List[Int] = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096, 8192,
    16384, 32768, 65536,
]
comptime LL_BITS: List[Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
comptime ML_BASE: List[Int] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 37, 39, 41,
    43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099, 8195, 16387, 32771, 65539,
]
comptime ML_BITS: List[Int] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10,
    11, 12, 13, 14, 15, 16,
]
comptime LL_DEFAULT: List[Int] = [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1]
comptime ML_DEFAULT: List[Int] = [
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1,
    -1, -1, -1, -1, -1, -1,
]
comptime OF_DEFAULT: List[Int] = [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]


def _bad(what: String) -> Error:
    return Error("zstd: " + what)


def _top_bit(v: Int) -> Int:
    """The place of the highest set bit of a positive number."""
    var n = 0
    while (v >> (n + 1)) > 0:
        n += 1
    return n


struct _Back(Copyable, Movable):
    """Bits read from the end of a byte range towards its start, as Huffman and FSE streams are. `left` may go below 0
    for bits past the start, which read as 0; the caller checks it."""
    var start: Int
    var left: Int

    def __init__(out self, d: List[UInt8], start: Int, end: Int) raises:
        if end <= start or d[end - 1] == 0:
            raise _bad("a bit stream without its end mark")
        self.start = start
        self.left = 8 * (end - start - 1) + _top_bit(Int(d[end - 1]))

    def peek(self, d: List[UInt8], n: Int) -> Int:
        """The next `n` (at most 32) bits."""
        if n == 0:
            return 0
        var lo = self.left - n
        var short = -lo if lo < 0 else 0
        if short >= n:
            return 0
        lo += short
        var first = self.start + (lo >> 3)
        var v = 0
        for k in range(((lo & 7) + n - short + 7) >> 3):
            v |= Int(d[first + k]) << (8 * k)
        return ((v >> (lo & 7)) & ((1 << (n - short)) - 1)) << short

    def read(mut self, d: List[UInt8], n: Int) -> Int:
        var v = self.peek(d, n)
        self.left -= n
        return v


struct _Table(Copyable, Movable):
    """An FSE decoding table: per state the symbol, the bits to read and what to add to them."""
    var log: Int
    var sym: List[UInt8]
    var bits: List[UInt8]
    var base: List[UInt16]

    def __init__(out self):
        self.log = -1
        self.sym = List[UInt8]()
        self.bits = List[UInt8]()
        self.base = List[UInt16]()

    @staticmethod
    def run(symbol: Int) -> _Table:
        var t = _Table()
        t.log = 0
        t.sym.append(UInt8(symbol))
        t.bits.append(0)
        t.base.append(0)
        return t^

    @staticmethod
    def of(counts: List[Int], log: Int) -> _Table:
        """`counts` sum to 1 << log, a -1 counting as 1."""
        var size = 1 << log
        var t = _Table()
        t.log = log
        t.sym = List[UInt8](length=size, fill=0)
        t.bits = List[UInt8](length=size, fill=0)
        t.base = List[UInt16](length=size, fill=0)
        var next = List[Int](length=len(counts), fill=0)
        var high = size - 1
        for s in range(len(counts)):
            next[s] = counts[s]
            if counts[s] == -1:
                t.sym[high] = UInt8(s)
                high -= 1
                next[s] = 1
        var at = 0
        var step = (size >> 1) + (size >> 3) + 3
        for s in range(len(counts)):
            for _ in range(counts[s]):
                t.sym[at] = UInt8(s)
                at = (at + step) & (size - 1)
                while at > high:
                    at = (at + step) & (size - 1)
        for i in range(size):
            var s = Int(t.sym[i])
            var n = next[s]
            next[s] += 1
            var b = log - _top_bit(n)
            t.bits[i] = UInt8(b)
            t.base[i] = UInt16((n << b) - size)
        return t^


def _look(d: List[UInt8], end: Int, bit: Int, n: Int) -> Int:
    """The `n` (at most 16) bits from bit `bit` of `d` on, 0 past `end`."""
    var v = 0
    for k in range(3):
        if (bit >> 3) + k < end:
            v |= Int(d[(bit >> 3) + k]) << (8 * k)
    return (v >> (bit & 7)) & ((1 << n) - 1)


def _described(d: List[UInt8], mut pos: Int, end: Int, max_log: Int, symbols: Int) raises -> _Table:
    """The FSE table whose counts are written at `pos`, which moves past them."""
    var bit = 8 * pos

    var log = _look(d, end, bit, 4) + 5
    bit += 4
    if log > max_log:
        raise _bad("a table of 2^" + String(log) + " states, at most 2^" + String(max_log))
    var left = (1 << log) + 1
    var step = 1 << log
    var nbits = log + 1
    var counts = List[Int]()
    while left > 1:
        if len(counts) >= symbols:
            raise _bad("a table with too many symbols")
        var spare = 2 * step - 1 - left
        var v = _look(d, end, bit, nbits)
        var c = v & (step - 1)
        if c < spare:
            bit += nbits - 1
        else:
            c = v
            if c >= step:
                c -= spare
            bit += nbits
        c -= 1
        left -= abs(c)
        counts.append(c)
        while left < step:
            nbits -= 1
            step >>= 1
        if c == 0:
            var more = 3
            while more == 3:
                more = _look(d, end, bit, 2)
                bit += 2
                for _ in range(more):
                    counts.append(0)
                if len(counts) > symbols:
                    raise _bad("a table with too many symbols")
    pos = (bit + 7) >> 3
    if left != 1 or pos > end:
        raise _bad("a damaged table")
    return _Table.of(counts, log)


struct _Huffman(Copyable, Movable):
    var log: Int  # 0 before the first table
    var sym: List[UInt8]
    var bits: List[UInt8]

    def __init__(out self):
        self.log = 0
        self.sym = List[UInt8]()
        self.bits = List[UInt8]()

    def read(mut self, d: List[UInt8], mut pos: Int, end: Int) raises:
        """The table written at `pos`, which moves past it."""
        if pos >= end:
            raise _bad("a block ends before its Huffman table")
        var head = Int(d[pos])
        pos += 1
        var w = List[Int]()
        if head >= 128:
            var n = head - 127
            if pos + (n + 1) // 2 > end:
                raise _bad("a block ends inside its Huffman table")
            for i in range(n):
                var b = Int(d[pos + i // 2])
                w.append(b >> 4 if i % 2 == 0 else b & 15)
            pos += (n + 1) // 2
        else:
            var stop = pos + head
            if stop > end:
                raise _bad("a block ends inside its Huffman table")
            var t = _described(d, pos, stop, 6, 13)
            var r = _Back(d, pos, stop)
            var a = r.read(d, t.log)
            var b = r.read(d, t.log)
            if r.left < 0:
                raise _bad("a damaged Huffman table")
            while True:
                if len(w) > 253:
                    raise _bad("a Huffman table with too many symbols")
                w.append(Int(t.sym[a]))
                a = Int(t.base[a]) + r.read(d, Int(t.bits[a]))
                if r.left < 0:
                    w.append(Int(t.sym[b]))
                    break
                var k = a
                a = b
                b = k
            pos = stop
        var sum = 0
        for x in w:
            if x > 11:
                raise _bad("a Huffman code longer than 11 bits")
            if x > 0:
                sum += 1 << (x - 1)
        if sum == 0:
            raise _bad("an empty Huffman table")
        var log = _top_bit(sum) + 1
        var rest = (1 << log) - sum
        if log > 11 or rest & (rest - 1) != 0:
            raise _bad("a Huffman table that does not add up")
        w.append(_top_bit(rest) + 1)
        self.log = log
        self.sym = List[UInt8](length=1 << log, fill=0)
        self.bits = List[UInt8](length=1 << log, fill=0)
        var at = 0
        for k in range(1, log + 1):
            for s in range(len(w)):
                if w[s] == k:
                    for _ in range(1 << (k - 1)):
                        self.sym[at] = UInt8(s)
                        self.bits[at] = UInt8(log + 1 - k)
                        at += 1

    def decode(self, d: List[UInt8], start: Int, end: Int, n: Int, mut out: List[UInt8]) raises:
        var r = _Back(d, start, end)
        for _ in range(n):
            var i = r.peek(d, self.log)
            out.append(self.sym[i])
            r.left -= Int(self.bits[i])
        if r.left != 0:
            raise _bad("a Huffman stream of the wrong length")


struct _Frame(Movable):
    """What lasts from block to block."""
    var huffman: _Huffman
    var tables: List[_Table]  # literal lengths, offsets, match lengths
    var recent: List[Int]  # the three last offsets

    def __init__(out self):
        self.huffman = _Huffman()
        self.tables = [_Table(), _Table(), _Table()]
        self.recent = [1, 4, 8]

    def literals(mut self, d: List[UInt8], mut pos: Int, end: Int) raises -> List[UInt8]:
        if pos >= end:
            raise _bad("an empty block")
        var kind = Int(d[pos]) & 3
        var form = (Int(d[pos]) >> 2) & 3
        var head = ([1, 2, 1, 3] if kind < 2 else [3, 3, 4, 5])[form]
        if pos + head > end:
            raise _bad("a block ends inside its header")
        var v = 0
        for k in range(head):
            v |= Int(d[pos + k]) << (8 * k)
        pos += head
        var out = List[UInt8]()
        if kind < 2:
            var n = v >> (3 if form % 2 == 0 else 4)
            if n > MAX_BLOCK or (pos + (n if kind == 0 else 1)) > end:
                raise _bad("literals run past their block")
            for i in range(n):
                out.append(d[pos + i] if kind == 0 else d[pos])
            pos += n if kind == 0 else 1
            return out^
        var width = [10, 10, 14, 18][form]
        var n = (v >> 4) & ((1 << width) - 1)
        var size = v >> (4 + width)
        var stop = pos + size
        if n > MAX_BLOCK or stop > end:
            raise _bad("literals run past their block")
        if kind == 2:
            self.huffman.read(d, pos, stop)
        elif self.huffman.log == 0:
            raise _bad("a block repeats a Huffman table that was never given")
        if form == 0:
            self.huffman.decode(d, pos, stop, n, out)
        else:
            if pos + 6 > stop:
                raise _bad("literals run past their block")
            var part = (n + 3) // 4
            if 3 * part > n:
                raise _bad("four streams for too few literals")
            var at = pos + 6
            for k in range(4):
                var to = stop if k == 3 else at + Int(d[pos + 2 * k]) + (Int(d[pos + 2 * k + 1]) << 8)
                if to > stop:
                    raise _bad("literals run past their block")
                self.huffman.decode(d, at, to, n - 3 * part if k == 3 else part, out)
                at = to
        pos = stop
        return out^

    def block(mut self, d: List[UInt8], start: Int, end: Int, want: Int, mut out: List[UInt8]) raises:
        var pos = start
        var lit = self.literals(d, pos, end)
        if pos >= end:
            raise _bad("a block without its sequence count")
        var n = Int(d[pos])
        var head = 1 if n < 128 else 2 if n < 255 else 3
        if pos + head > end:
            raise _bad("a block ends inside its sequence count")
        if n == 255:
            n = Int(d[pos + 1]) + (Int(d[pos + 2]) << 8) + 0x7F00
        elif n >= 128:
            n = ((n - 128) << 8) + Int(d[pos + 1])
        pos += head
        var used = 0
        if n > 0:
            if pos >= end:
                raise _bad("a block ends before its tables")
            var modes = Int(d[pos])
            pos += 1
            if modes & 3 != 0:
                raise _bad("a reserved bit is set")
            for k in range(3):
                self.table(k, (modes >> (6 - 2 * k)) & 3, d, pos, end)
            var r = _Back(d, pos, end)
            ref lt = self.tables[0]
            ref ot = self.tables[1]
            ref mt = self.tables[2]
            var ls = r.read(d, lt.log)
            var os = r.read(d, ot.log)
            var ms = r.read(d, mt.log)
            var ll_base = materialize[LL_BASE]()
            var ll_bits = materialize[LL_BITS]()
            var ml_base = materialize[ML_BASE]()
            var ml_bits = materialize[ML_BITS]()
            for i in range(n):
                var oc = Int(ot.sym[os])
                var mc = Int(mt.sym[ms])
                var lc = Int(lt.sym[ls])
                var offset = (1 << oc) + r.read(d, oc)
                var match_len = ml_base[mc] + r.read(d, ml_bits[mc])
                var lit_len = ll_base[lc] + r.read(d, ll_bits[lc])
                if i + 1 < n:
                    ls = Int(lt.base[ls]) + r.read(d, Int(lt.bits[ls]))
                    ms = Int(mt.base[ms]) + r.read(d, Int(mt.bits[ms]))
                    os = Int(ot.base[os]) + r.read(d, Int(ot.bits[os]))
                if r.left < 0:
                    raise _bad("the sequences end too early")
                if offset > 3:
                    offset -= 3
                    self.recent[2] = self.recent[1]
                    self.recent[1] = self.recent[0]
                    self.recent[0] = offset
                else:
                    var k = offset - 1 + (1 if lit_len == 0 else 0)
                    offset = self.recent[k] if k < 3 else self.recent[0] - 1
                    if k > 0:
                        if k > 1:
                            self.recent[2] = self.recent[1]
                        self.recent[1] = self.recent[0]
                        self.recent[0] = offset
                if used + lit_len > len(lit) or len(out) + lit_len + match_len > want:
                    raise _bad("the sequences give more bytes than the frame holds")
                for k in range(lit_len):
                    out.append(lit[used + k])
                used += lit_len
                if offset < 1 or offset > len(out):
                    raise _bad("a match before the start")
                for _ in range(match_len):
                    out.append(out[len(out) - offset])
            if r.left != 0:
                raise _bad("the sequences do not use up their bits")
        elif pos != end:
            raise _bad("bytes after a block without sequences")
        if len(out) + len(lit) - used > want:
            raise _bad("more bytes than the frame holds")
        for k in range(used, len(lit)):
            out.append(lit[k])

    def table(mut self, k: Int, mode: Int, d: List[UInt8], mut pos: Int, end: Int) raises:
        """Set table `k` for the coming block."""
        var symbols = [36, 32, 53][k]
        if mode == 0:
            if k == 0:
                self.tables[k] = _Table.of(materialize[LL_DEFAULT](), 6)
            elif k == 1:
                self.tables[k] = _Table.of(materialize[OF_DEFAULT](), 5)
            else:
                self.tables[k] = _Table.of(materialize[ML_DEFAULT](), 6)
        elif mode == 1:
            if pos >= end or Int(d[pos]) >= symbols:
                raise _bad("a damaged table")
            self.tables[k] = _Table.run(Int(d[pos]))
            pos += 1
        elif mode == 2:
            self.tables[k] = _described(d, pos, end, [9, 8, 9][k], symbols)
        elif self.tables[k].log < 0:
            raise _bad("a block repeats a table that was never given")


def zstd_decode(d: List[UInt8], start: Int, size: Int, want: Int) raises -> List[UInt8]:
    """The `want` bytes of the frame in d[start : start + size]."""
    var end = start + size
    if start < 0 or size < 6 or end > len(d):
        raise _bad(String(size) + " bytes are no frame")
    var magic = 0
    for k in range(4):
        magic |= Int(d[start + k]) << (8 * k)
    if magic != MAGIC:
        raise _bad("not a frame")
    var f = Int(d[start + 4])
    if f & 8 != 0 or f & 3 != 0:
        raise _bad("a frame with a dictionary or a reserved bit")
    var single = (f >> 5) & 1
    var pos = start + 5 + (1 - single)
    var width = [single, 2, 4, 8][f >> 6]
    if pos + width > end:
        raise _bad("the frame ends inside its header")
    if width > 0:
        var told = 256 if width == 2 else 0
        for k in range(min(width, 7)):
            told += Int(d[pos + k]) << (8 * k)
        if told != want:
            raise _bad("a frame of " + String(told) + " bytes where " + String(want) + " are wanted")
    pos += width
    var out = List[UInt8]()
    var state = _Frame()
    while True:
        if pos + 3 > end:
            raise _bad("the frame ends before its last block")
        var h = Int(d[pos]) | (Int(d[pos + 1]) << 8) | (Int(d[pos + 2]) << 16)
        pos += 3
        var kind = (h >> 1) & 3
        var n = h >> 3
        var stored = 1 if kind == 1 else n
        if kind == 3 or n > MAX_BLOCK or pos + stored > end:
            raise _bad("a damaged block header")
        if kind == 2:
            state.block(d, pos, pos + n, want, out)
        else:
            if len(out) + n > want:
                raise _bad("more bytes than the frame holds")
            for k in range(n):
                out.append(d[pos + k] if kind == 0 else d[pos])
        pos += stored
        if h & 1 == 1:
            break
    if len(out) != want:
        raise _bad(String(len(out)) + " bytes where " + String(want) + " are wanted")
    return out^
