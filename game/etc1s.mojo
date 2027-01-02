"""ETC1S, the small payload of a Basis Universal `.ktx2` (ludens-engine #312): the codebooks a file shares between its levels,
and the two numbers each 4x4 block is, a colour and a pattern from them.

A block is an ETC1 block whose halves are alike: one 5-bit base colour, one of eight step tables, and for each pixel one of
four brightness steps. `Etc1sBook` reads the codebooks, `slice` the blocks of one level; `game/ktx2.mojo` converts them."""

comptime MAX_SYMBOLS = 1 << 14
comptime LENGTH_ORDER: List[Int] = [17, 18, 19, 20, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15, 16]
comptime REPEAT_LAST = 256  # the prediction symbol that repeats the one before
comptime FAST = 10  # code lengths found with one look-up


def _bad(what: String) -> Error:
    return Error("etc1s: " + what)


struct _Reader(Movable):
    """Bits from the lowest of each byte up. Bits past the end read as 0, as in the reference decoder."""
    var at: Int  # in bits
    var end: Int

    def __init__(out self, start: Int, size: Int):
        self.at = 8 * start
        self.end = 8 * (start + size)

    def peek(self, d: List[UInt8], n: Int) -> Int:
        """The next `n` (at most 25) bits."""
        var v = 0
        var first = self.at >> 3
        for k in range(((self.at & 7) + n + 7) >> 3):
            if 8 * (first + k) < self.end:
                v |= Int(d[first + k]) << (8 * k)
        return (v >> (self.at & 7)) & ((1 << n) - 1)

    def read(mut self, d: List[UInt8], n: Int) -> Int:
        var v = self.peek(d, n)
        self.at += n
        return v

    def number(mut self, d: List[UInt8], bits: Int) raises -> Int:
        """A number in groups of `bits` bits, each followed by a bit that says whether another group follows."""
        var v = 0
        var shift = 0
        while True:
            var s = self.read(d, bits + 1)
            v |= (s & ((1 << bits) - 1)) << shift
            shift += bits
            if s >> bits == 0:
                return v
            if shift >= 32:
                raise _bad("a run length that does not end")


struct _Codes(Copyable, Movable):
    """A canonical Huffman code, codes of up to 16 bits."""
    var fast: List[Int]  # by the next FAST bits: symbol * 32 + length, or 0
    var first: List[Int]  # per length: the first code, and where its symbols start in `sorted`
    var start: List[Int]
    var count: List[Int]
    var sorted: List[Int]

    def __init__(out self, sizes: List[Int]) raises:
        self.fast = List[Int](length=1 << FAST, fill=0)
        self.first = List[Int](length=18, fill=0)
        self.start = List[Int](length=18, fill=0)
        self.count = List[Int](length=18, fill=0)
        self.sorted = List[Int]()
        for s in sizes:
            self.count[s] += 1
        self.count[0] = 0
        var used = 0
        for n in range(1, 17):
            self.first[n + 1] = (self.first[n] + self.count[n]) << 1
            self.start[n + 1] = self.start[n] + self.count[n]
            used += self.count[n]
        if used != 1 and self.first[17] != 1 << 17:
            raise _bad("a code table that is not a prefix code")
        self.sorted = List[Int](length=used, fill=0)
        var next = self.start.copy()
        for symbol in range(len(sizes)):
            var n = sizes[symbol]
            if n == 0:
                continue
            self.sorted[next[n]] = symbol
            var code = self.first[n] + next[n] - self.start[n]
            next[n] += 1
            if n > FAST:
                continue
            var back = 0
            for k in range(n):
                back |= ((code >> k) & 1) << (n - 1 - k)
            while back < 1 << FAST:
                self.fast[back] = symbol * 32 + n
                back += 1 << n

    def read(self, d: List[UInt8], mut r: _Reader) raises -> Int:
        if len(self.sorted) == 0:
            raise _bad("a code table that is needed is empty")
        var bits = r.peek(d, 16)
        var hit = self.fast[bits & ((1 << FAST) - 1)]
        if hit > 0:
            r.at += hit & 31
            return hit >> 5
        var code = 0
        for n in range(1, 17):
            code = (code << 1) | ((bits >> (n - 1)) & 1)
            if code - self.first[n] < self.count[n] and code >= self.first[n]:
                r.at += n
                return self.sorted[self.start[n] + code - self.first[n]]
        raise _bad("a code that is not in its table")


def _codes(d: List[UInt8], mut r: _Reader) raises -> _Codes:
    """A code table: its code lengths are themselves coded, with runs."""
    var total = r.read(d, 14)
    if total == 0:
        # an empty table is allowed where nothing is read from it
        var none = _Codes([1])
        none.sorted = List[Int]()
        return none^
    var kinds = r.read(d, 5)
    if kinds < 1 or kinds > 21:
        raise _bad("a code table with " + String(kinds) + " kinds of length")
    var order = materialize[LENGTH_ORDER]()
    var sizes = List[Int](length=21, fill=0)
    for i in range(kinds):
        sizes[order[i]] = r.read(d, 3)
    var lengths = _Codes(sizes)
    var out = List[Int](length=total, fill=0)
    var at = 0
    while at < total:
        var c = lengths.read(d, r)
        if c <= 16:
            out[at] = c
            at += 1
        elif c <= 18:
            at += r.read(d, 3) + 3 if c == 17 else r.read(d, 7) + 11
        else:
            var run = r.read(d, 2) + 3 if c == 19 else r.read(d, 7) + 7
            if at == 0 or out[at - 1] == 0 or at + run > total:
                raise _bad("a code table with a run that does not fit")
            for _ in range(run):
                out[at] = out[at - 1]
                at += 1
    if at != total:
        raise _bad("a code table with a run that does not fit")
    return _Codes(out)


struct Etc1sBook(Copyable, Movable):
    var colours: List[Int]  # per entry: red, green, blue (5 bits each), step table
    var patterns: List[UInt32]  # two bits to a pixel, row by row: 0 the darkest step, 3 the brightest
    var predictions: _Codes
    var deltas: _Codes
    var choices: _Codes
    var runs: _Codes
    var recent: Int  # how many patterns a level remembers

    def __init__(out self, d: List[UInt8], colours: Int, patterns: Int, at: Int, colour_size: Int, pattern_size: Int, table_size: Int) raises:
        """The codebooks at `at`: the colours, the patterns, then the code tables of the levels. The caller has checked that
        they lie inside the file."""
        if colours < 1 or patterns < 1:
            raise _bad("an empty codebook")
        self.colours = List[Int](capacity=4 * colours)
        self.patterns = List[UInt32](capacity=patterns)
        var r = _Reader(at + colour_size + pattern_size, table_size)
        self.predictions = _codes(d, r)
        self.deltas = _codes(d, r)
        self.choices = _codes(d, r)
        self.runs = _codes(d, r)
        self.recent = r.read(d, 13)
        if self.recent == 0:
            raise _bad("a file that remembers no pattern")
        r = _Reader(at, colour_size)
        var low = _codes(d, r)
        var middle = _codes(d, r)
        var high = _codes(d, r)
        var steps = _codes(d, r)
        var grey = r.read(d, 1) == 1
        var last: List[Int] = [16, 16, 16, 0]
        for _ in range(colours):
            last[3] = (last[3] + steps.read(d, r)) & 7
            for c in range(1 if grey else 3):
                var v = last[c]
                v += low.read(d, r) if v <= 9 else (middle.read(d, r) if v <= 21 else high.read(d, r))
                last[c] = v & 31
            if grey:
                last[1] = last[0]
                last[2] = last[0]
            self.colours.extend(last.copy())
        r = _Reader(at + colour_size, pattern_size)
        if r.read(d, 2) != 0:
            raise _bad("a file made with a codebook that is not in it")
        var raw = r.read(d, 1) == 1
        if raw:
            for _ in range(patterns):
                self.patterns.append(UInt32(r.read(d, 16)) | (UInt32(r.read(d, 16)) << 16))
            return
        var changes = _codes(d, r)
        var bits = UInt32(r.read(d, 16)) | (UInt32(r.read(d, 16)) << 16)
        self.patterns.append(bits)
        for _ in range(1, patterns):
            for k in range(4):
                bits ^= UInt32(changes.read(d, r) & 255) << UInt32(8 * k)
            self.patterns.append(bits)

    def slice(self, d: List[UInt8], at: Int, size: Int, wide: Int, high: Int) raises -> List[Int]:
        """The blocks of one level, `wide` by `high` of them: colour entry * 65536 + pattern entry."""
        var colours = len(self.colours) // 4
        var patterns = len(self.patterns)
        var out = List[Int](length=wide * high, fill=0)
        var r = _Reader(at, size)
        var recent = List[Int](length=self.recent, fill=0)
        var rover = self.recent // 2
        var above = List[Int](length=wide + 1, fill=0)  # the predictions of the lower rows of the 2 x 2 groups
        var bits = 0
        var symbol = 0
        var repeat = 0
        var run = 0
        var colour = 0
        for y in range(high):
            for x in range(wide):
                var o = y * wide + x
                if x & 1 == 0:
                    if y & 1:
                        bits = above[x]
                    else:
                        if repeat > 0:
                            repeat -= 1
                        else:
                            var s = self.predictions.read(d, r)
                            if s == REPEAT_LAST:
                                repeat = r.number(d, 4) + 2
                            else:
                                symbol = s
                        bits = symbol
                        above[x] = bits >> 4
                var guess = bits & 3
                bits >>= 2
                if (guess == 0 and x == 0) or (guess == 1 and y == 0) or (guess == 2 and (x == 0 or y == 0)):
                    raise _bad("a block that repeats one outside the picture")
                if guess == 1:
                    colour = out[o - wide] >> 16
                elif guess == 2:
                    colour = out[o - wide - 1] >> 16
                elif guess == 3:
                    colour += self.deltas.read(d, r)
                    if colour >= colours:
                        colour -= colours
                var choice = patterns
                if run > 0:
                    run -= 1
                else:
                    choice = self.choices.read(d, r)
                    if choice == patterns + self.recent:
                        run = self.runs.read(d, r)
                        run = (r.number(d, 7) if run == 63 else run) + 2
                        if run >= wide * high:
                            raise _bad("a run longer than the picture")
                        choice = patterns
                var pattern = choice
                if choice >= patterns:
                    var i = choice - patterns
                    if i >= self.recent:
                        raise _bad("a pattern that does not exist")
                    pattern = recent[i]
                    if i > 0:
                        recent[i] = recent[i // 2]
                        recent[i // 2] = pattern
                else:
                    recent[rover] = pattern
                    rover += 1
                    if rover == self.recent:
                        rover = self.recent // 2
                if colour >= colours or pattern >= patterns:
                    raise _bad("a colour that does not exist")
                out[o] = (colour << 16) | pattern
        return out^
