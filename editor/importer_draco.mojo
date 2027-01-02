"""The Draco mesh decoder for glTF's `KHR_draco_mesh_compression` (ludens-engine #312): `draco_decode` turns one
compressed bufferView into triangles and attributes.

Reads bitstream 2.2, the one glTF requires (encoders since Draco 1.2 of 2018 write it): sequential and edgebreaker
connectivity (standard and valence traversal), attributes stored raw, as integers, quantized or as octahedral normals,
and every prediction method a 2.2 encoder uses (difference, parallelogram, constrained multi-parallelogram, texture
coordinates from positions, normals from triangle areas). Point clouds, older bitstreams and the methods only those
have are refused by name.

Written after the C++ decoder of Draco 1.5.7 (Apache License 2.0, Copyright 2016 The Draco Authors), and compared with
that decoder (its WebAssembly build) by scripts/gltf_codec_check.mjs: the same triangles in the same order and the same
bits in every attribute.

Terms: face f has the corners 3f, 3f + 1, 3f + 2. `opp[c]` is the corner across the edge opposite to corner c, -1 at a
border. A vertex is a position in the connectivity; a point is a vertex of the result (a vertex on a seam of some
attribute is several points); an entry is one stored value of an attribute.

The data may come from anyone: every read, every index taken from the data and every count is checked, the face count is
given by the caller (the glTF index accessor), and an error names what was wrong."""
from std.math import sqrt


comptime MAX_ATTRIBUTES = 64

# data types of an attribute (Draco's DataType)
comptime DT_INT8 = 1
comptime DT_UINT8 = 2
comptime DT_INT16 = 3
comptime DT_UINT16 = 4
comptime DT_INT32 = 5
comptime DT_UINT32 = 6
comptime DT_FLOAT32 = 9

comptime ATT_POSITION = 0

# prediction methods
comptime PREDICT_NONE = -2
comptime PREDICT_DELTA = 0
comptime PREDICT_PARALLELOGRAM = 1
comptime PREDICT_MULTI = 4
comptime PREDICT_UV = 5
comptime PREDICT_NORMAL = 6

comptime SYM_C = 0
comptime SYM_S = 1
comptime SYM_L = 3
comptime SYM_R = 5
comptime SYM_E = 7


def _bad(what: String) -> Error:
    return Error("draco: " + what)


def _wrap32(v: Int) -> Int:
    """`v` as a signed 32 bit number, as C's casts and unsigned additions give it."""
    return ((v + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def _tdiv(a: Int, b: Int) -> Int:
    """a / b rounded toward zero, as C divides; b > 0."""
    return a // b if a >= 0 else -((-a) // b)


# ------------------------------------------------------------- the byte stream


struct _Bytes(Movable):
    """The compressed bytes with a read position; a read past the end raises."""
    var b: List[UInt8]
    var at: Int

    def __init__(out self, var b: List[UInt8]):
        self.b = b^
        self.at = 0

    def left(self) -> Int:
        return len(self.b) - self.at

    def skip(mut self, n: Int) raises:
        if n < 0 or n > self.left():
            raise _bad("the data ends too early")
        self.at += n

    def u8(mut self) raises -> Int:
        if self.at >= len(self.b):
            raise _bad("the data ends too early")
        self.at += 1
        return Int(self.b[self.at - 1])

    def i8(mut self) raises -> Int:
        var v = self.u8()
        return v - 256 if v >= 128 else v

    def le(mut self, n: Int) raises -> Int:
        """An unsigned number of `n` bytes."""
        var v = 0
        for i in range(n):
            v |= self.u8() << (8 * i)
        return v

    def i32(mut self) raises -> Int:
        return _wrap32(self.le(4))

    def f32(mut self) raises -> Float32:
        var u = UInt32(self.le(4))
        return Pointer(to=u).unsafe_bitcast[Float32]()[]

    def varint(mut self) raises -> Int:
        """A 32 bit number, 7 bits a byte."""
        var v = 0
        for i in range(5):
            var c = self.u8()
            v |= (c & 127) << (7 * i)
            if c < 128:
                if v > 0xFFFFFFFF:
                    break
                return v
        raise _bad("a number that does not fit 32 bits")


struct _Bits(Movable):
    """Bits `at .. end`, the lowest bit of a byte first."""
    var at: Int
    var end: Int

    def __init__(out self, first_byte: Int, end_byte: Int):
        self.at = first_byte * 8
        self.end = end_byte * 8

    def take(mut self, b: List[UInt8], n: Int) raises -> Int:
        if n > self.end - self.at:
            raise _bad("the data ends too early")
        var v = 0
        var got = 0
        while got < n:
            var off = self.at & 7
            var k = min(8 - off, n - got)
            v |= ((Int(b[self.at >> 3]) >> off) & ((1 << k) - 1)) << got
            got += k
            self.at += k
        return v


def _ans_init(s: _Bytes, size: Int, base: Int, wide: Bool) raises -> Tuple[Int, Int]:
    """(read offset, state) of an rANS stream of `size` bytes from `s.at`; it is read from its end."""
    if size < 1 or size > s.left():
        raise _bad("an entropy coded part runs past the end")
    var end = s.at + size
    var n = (Int(s.b[end - 1]) >> 6) + 1
    if n > size or (n == 4 and not wide):
        raise _bad("an entropy coded part has a bad end")
    var state = 0
    for i in range(n):
        state |= Int(s.b[end - n + i]) << (8 * i)
    state = (state & ((1 << (8 * n - 2)) - 1)) + base
    if state >= base * 256:
        raise _bad("an entropy coded part has a bad end")
    return (end - n, state)


struct _BitStream(Copyable, Movable):
    """Single bits, coded with one probability for the whole stream."""
    var first: Int
    var at: Int
    var state: Int
    var p0: Int

    def __init__(out self):
        self.first = 0
        self.at = 0
        self.state = 4096
        self.p0 = 128

    def __init__(out self, mut s: _Bytes) raises:
        self.p0 = s.u8()
        var size = s.varint()
        var h = _ans_init(s, size, 4096, False)
        self.first = s.at
        self.at = h[0]
        self.state = h[1]
        s.skip(size)

    def next(mut self, b: List[UInt8]) -> Bool:
        var p = (256 - self.p0) & 255
        if self.state < 4096 and self.at > self.first:
            self.at -= 1
            self.state = self.state * 256 + Int(b[self.at])
        var x = self.state
        var rem = x & 255
        var xn = (x >> 8) * p
        if rem < p:
            self.state = xn + rem
            return True
        self.state = x - xn - p
        return False


struct _SymbolStream(Movable):
    """Whole numbers 0 .. n - 1, coded with a table of probabilities that sum to 2^precision."""
    var precision: Int
    var lut: List[UInt32]
    var prob: List[UInt32]
    var cum: List[UInt32]
    var first: Int
    var at: Int
    var state: Int

    def __init__(out self, mut s: _Bytes, symbol_bits: Int) raises:
        self.precision = max(12, min(20, 3 * symbol_bits // 2))
        self.lut = List[UInt32]()
        self.prob = List[UInt32]()
        self.cum = List[UInt32]()
        self.first = 0
        self.at = 0
        self.state = 0
        var n = s.varint()
        if n == 0 or n // 64 > s.left():
            raise _bad("a probability table of " + String(n) + " symbols")
        var i = 0
        while i < n:
            var c = s.u8()
            var token = c & 3
            if token == 3:  # a run of zeros
                var run = (c >> 2) + 1
                if run > n - i:
                    raise _bad("a probability table that is longer than it says")
                for _ in range(run):
                    self.prob.append(0)
                i += run
            else:
                var p = c >> 2
                for k in range(token):
                    p |= s.u8() << (8 * (k + 1) - 2)
                self.prob.append(UInt32(p))
                i += 1
        var total = 1 << self.precision
        self.lut.reserve(total)
        var sum = 0
        for k in range(n):
            self.cum.append(UInt32(sum))
            var p = Int(self.prob[k])
            if p > total - sum:
                raise _bad("probabilities that do not add up")
            for _ in range(p):
                self.lut.append(UInt32(k))
            sum += p
        if sum != total:
            raise _bad("probabilities that do not add up")
        var size = s.varint()
        var h = _ans_init(s, size, total * 4, True)
        self.first = s.at
        self.at = h[0]
        self.state = h[1]
        s.skip(size)

    def next(mut self, b: List[UInt8]) -> Int:
        var base = 4 << self.precision
        while self.state < base and self.at > self.first:
            self.at -= 1
            self.state = self.state * 256 + Int(b[self.at])
        var rem = self.state & ((1 << self.precision) - 1)
        var sym = Int(self.lut[rem])
        self.state = (self.state >> self.precision) * Int(self.prob[sym]) + rem - Int(self.cum[sym])
        return sym


def _symbols(mut s: _Bytes, n: Int, comps: Int) raises -> List[Int32]:
    """`n` unsigned numbers (their 32 bits), `comps` of them sharing one width in the tagged form."""
    var out = List[Int32](capacity=n)
    if n == 0:
        return out^
    var scheme = s.u8()
    if scheme == 0:
        var tags = _SymbolStream(s, 5)
        var bits = _Bits(s.at, len(s.b))
        while len(out) < n:
            var w = tags.next(s.b)
            if w > 32:
                raise _bad("a number of " + String(w) + " bits")
            for _ in range(comps):
                out.append(Int32(_wrap32(bits.take(s.b, w))))
        s.at = (bits.at + 7) >> 3
    elif scheme == 1:
        var width = s.u8()
        if width < 1 or width > 18:
            raise _bad("symbols of " + String(width) + " bits")
        var st = _SymbolStream(s, width)
        for _ in range(n):
            out.append(Int32(st.next(s.b)))
    else:
        raise _bad("unknown symbol coding " + String(scheme))
    return out^


# ------------------------------------------------------------- the connectivity


def _next(c: Int) -> Int:
    if c < 0:
        return c
    return c - 2 if c % 3 == 2 else c + 1


def _prev(c: Int) -> Int:
    if c < 0:
        return c
    return c + 2 if c % 3 == 0 else c - 1


struct _Corners(Movable):
    """Faces as corners: the vertex of each, the corner opposite, and for each vertex its left-most corner."""
    var vert: List[Int32]
    var opp: List[Int32]
    var left: List[Int32]

    def __init__(out self, faces: Int):
        self.vert = List[Int32](length=3 * faces, fill=-1)
        self.opp = List[Int32](length=3 * faces, fill=-1)
        self.left = List[Int32]()

    def v(self, c: Int) -> Int:
        return -1 if c < 0 else Int(self.vert[c])

    def o(self, c: Int) -> Int:
        return -1 if c < 0 else Int(self.opp[c])

    def leftmost(self, v: Int) raises -> Int:
        if v < 0:
            raise _bad("the connectivity names a vertex that is not there")
        return Int(self.left[v])

    def set_leftmost(mut self, v: Int, c: Int) raises:
        if v < 0:
            raise _bad("the connectivity names a vertex that is not there")
        self.left[v] = Int32(c)

    def join(mut self, a: Int, b: Int) raises:
        if a < 0 or b < 0 or a == b or self.opp[a] >= 0 or self.opp[b] >= 0:
            raise _bad("an edge with more than two faces")
        self.opp[a] = Int32(b)
        self.opp[b] = Int32(a)

    def add_vertex(mut self, limit: Int) raises -> Int:
        if len(self.left) >= limit:
            raise _bad("more vertices than the header says")
        self.left.append(-1)
        return len(self.left) - 1

    def swing_left(self, c: Int) -> Int:
        """The next corner of the same vertex, across the edge on its left."""
        return _next(self.o(_next(c)))

    def swing_right(self, c: Int) -> Int:
        return _prev(self.o(_prev(c)))

    def faces(self) -> Int:
        return len(self.vert) // 3


struct _Traversal(Movable):
    """Where the edgebreaker symbols come from: 1 or 3 bits each (standard), or six symbol lists picked by the valence of
    the active vertex (valence)."""
    var valence: Bool
    var bits: _Bits
    var lists: List[List[Int32]]
    var valences: List[Int]
    var context: Int
    var last: Int

    def __init__(out self, valence: Bool):
        self.valence = valence
        self.bits = _Bits(0, 0)
        self.lists = List[List[Int32]]()
        self.valences = List[Int]()
        self.context = -1
        self.last = -1

    def next(mut self, b: List[UInt8]) raises -> Int:
        if not self.valence:
            if self.bits.take(b, 1) == 0:
                return SYM_C
            return 1 | (self.bits.take(b, 2) << 1)
        if self.context < 0:
            self.last = SYM_E
            return SYM_E
        if len(self.lists[self.context]) == 0:
            raise _bad("the connectivity has too few symbols")
        var id = Int(self.lists[self.context].pop())
        if id < 0 or id > 4:
            raise _bad("an unknown connectivity symbol")
        self.last = 0 if id == 0 else 2 * id - 1
        return self.last

    def reached(mut self, t: _Corners, c: Int) raises:
        """Corner `c` is the active one now."""
        if not self.valence:
            return
        var tip = t.v(c)
        var nx = t.v(_next(c))
        var pv = t.v(_prev(c))
        if tip < 0 or nx < 0 or pv < 0:
            raise _bad("the connectivity names a vertex that is not there")
        var s = self.last
        if s != SYM_C and s != SYM_S:
            self.valences[tip] += 2 if s == SYM_E else 1
        self.valences[nx] += 2 if s == SYM_E or s == SYM_L else 1
        self.valences[pv] += 2 if s == SYM_E or s == SYM_R else 1
        self.context = max(2, min(7, self.valences[nx])) - 2


struct _Seam(Movable):
    """What an attribute with its own connectivity has: the corners opposite to a seam edge, then its table."""
    var corners: List[Int32]
    var table: _Corners
    var on_seam: List[Bool]  # per vertex of the main table

    def __init__(out self):
        self.corners = List[Int32]()
        self.table = _Corners(0)
        self.on_seam = List[Bool]()


struct _Order(Copyable, Movable):
    """The entries of an attribute in the order they are stored: a corner each, and the way back from a vertex."""
    var corner: List[Int32]
    var entry: List[Int32]  # per vertex of the table, -1: none

    def __init__(out self, vertices: Int):
        self.corner = List[Int32]()
        self.entry = List[Int32](length=vertices, fill=-1)

    def visit(mut self, v: Int, c: Int):
        self.entry[v] = Int32(len(self.corner))
        self.corner.append(Int32(c))


def _edgebreaker(mut s: _Bytes, want_faces: Int, mut seams: List[_Seam], mut point: List[Int32], mut points: Int) raises -> _Corners:
    """The connectivity: the corner table, the tables of the attributes with seams, and the point of each corner."""
    var kind = s.u8()
    if kind != 0 and kind != 2:
        raise _bad("edgebreaker traversal " + String(kind) + ", which bitstream 2.2 does not have")
    var encoded_vertices = s.varint()
    var faces = s.varint()
    if faces != want_faces:
        raise _bad(String(faces) + " faces where the file says " + String(want_faces))
    var attribute_data = s.u8()
    var symbols = s.varint()
    var splits = s.varint()
    if encoded_vertices > 3 * faces or encoded_vertices * (encoded_vertices - 1) // 2 < 3 * faces // 2:
        raise _bad(String(encoded_vertices) + " vertices cannot make " + String(faces) + " faces")
    if symbols > faces or faces > symbols + symbols // 3 or splits > symbols:
        raise _bad(String(symbols) + " connectivity symbols cannot make " + String(faces) + " faces")
    if attribute_data > MAX_ATTRIBUTES:
        raise _bad("more than " + String(MAX_ATTRIBUTES) + " attributes")
    var limit = encoded_vertices + splits

    # where a split symbol joins a part that was left open, latest last
    var events = s.varint()
    if events > faces:
        raise _bad("more topology splits than faces")
    var ev_source = List[Int]()
    var ev_split = List[Int]()
    var ev_right = List[Bool]()
    var source = 0
    for _ in range(events):
        source += s.varint()
        var back = s.varint()
        if back > source or source >= symbols:
            raise _bad("a topology split outside the symbols")
        ev_source.append(source)
        ev_split.append(source - back)
    if events > 0:
        var eb = _Bits(s.at, len(s.b))
        for _ in range(events):
            ev_right.append(eb.take(s.b, 1) == 1)
        s.at = (eb.at + 7) >> 3

    var tr = _Traversal(kind == 2)
    if kind == 0:
        var size = s.varint()
        tr.bits = _Bits(s.at, s.at)
        s.skip(size)
        tr.bits.end = s.at * 8
    var start_faces = _BitStream(s)
    var seam_bits = List[_BitStream]()
    for _ in range(attribute_data):
        seam_bits.append(_BitStream(s))
    if kind == 2:
        tr.valences = List[Int](length=limit, fill=0)
        for _ in range(6):
            var n = s.varint()
            if n > faces:
                raise _bad("more connectivity symbols than faces")
            tr.lists.append(_symbols(s, n, 1))

    var t = _Corners(faces)
    var hole = List[Bool](length=limit, fill=True)
    var active = List[Int]()
    var rejoin = List[Int32](length=symbols, fill=-1)  # per symbol, the corner a split goes on from
    var unused = List[Int]()
    for sym_id in range(symbols):
        var sym = tr.next(s.b)
        var c = 3 * sym_id
        if sym != SYM_E and len(active) == 0:
            raise _bad("the connectivity goes on from nothing")
        if sym == SYM_C:
            var a = active[len(active) - 1]
            var x = t.v(_next(a))
            var b = _next(t.leftmost(x))
            var a_prev = t.v(_prev(a))
            var b_next = t.v(_next(b))
            if x == a_prev or x == b_next:
                raise _bad("a face with one vertex twice")
            if a == b:
                raise _bad("an edge with more than two faces")
            t.join(a, c + 1)
            t.join(b, c + 2)
            t.vert[c] = Int32(x)
            t.vert[c + 1] = Int32(b_next)
            t.vert[c + 2] = Int32(a_prev)
            t.set_leftmost(a_prev, c + 2)
            hole[x] = False
            active[len(active) - 1] = c
        elif sym == SYM_R or sym == SYM_L:
            var a = active[len(active) - 1]
            var tip = c + 2 if sym == SYM_R else c + 1
            var l = c + 1 if sym == SYM_R else c
            var r = c if sym == SYM_R else c + 2
            t.join(tip, a)
            var fresh = t.add_vertex(limit)
            t.vert[tip] = Int32(fresh)
            t.set_leftmost(fresh, tip)
            var vr = t.v(_prev(a))
            t.vert[r] = Int32(vr)
            t.set_leftmost(vr, r)
            t.vert[l] = Int32(t.v(_next(a)))
            active[len(active) - 1] = c
        elif sym == SYM_S:
            var b = active.pop()
            if rejoin[sym_id] >= 0:
                active.append(Int(rejoin[sym_id]))
            if len(active) == 0:
                raise _bad("the connectivity goes on from nothing")
            var a = active[len(active) - 1]
            if a == b:
                raise _bad("an edge with more than two faces")
            t.join(a, c + 2)
            t.join(b, c + 1)
            var p = t.v(_prev(a))
            t.vert[c] = Int32(p)
            t.vert[c + 1] = Int32(t.v(_next(a)))
            var b_prev = t.v(_prev(b))
            t.vert[c + 2] = Int32(b_prev)
            t.set_leftmost(b_prev, c + 2)
            var cn = _next(b)
            var n = t.v(cn)
            t.set_leftmost(p, t.leftmost(n))
            if tr.valence:
                tr.valences[p] += tr.valences[n]
            var first = cn
            while cn >= 0:
                t.vert[cn] = Int32(p)
                cn = t.swing_left(cn)
                if cn == first:
                    raise _bad("a split inside a closed fan")
            t.set_leftmost(n, -1)
            if attribute_data == 0:
                unused.append(n)
            active[len(active) - 1] = c
        elif sym == SYM_E:
            for k in range(3):
                var fresh = t.add_vertex(limit)
                t.vert[c + k] = Int32(fresh)
                t.set_leftmost(fresh, c + k)
            active.append(c)
        else:
            raise _bad("an unknown connectivity symbol")
        var top = active[len(active) - 1]
        tr.reached(t, top)
        if sym == SYM_L or sym == SYM_R or sym == SYM_E:
            var encoder_id = symbols - sym_id - 1
            while len(ev_source) > 0 and ev_source[len(ev_source) - 1] >= encoder_id:
                if ev_source.pop() > encoder_id:
                    raise _bad("a topology split at a symbol that has none")
                var right = ev_right.pop()
                rejoin[symbols - ev_split.pop() - 1] = Int32(_next(top) if right else _prev(top))

    # what is left open: a border, or one face more that closes three edges
    var made = symbols
    while len(active) > 0:
        var a = active.pop()
        if not start_faces.next(s.b):
            continue
        if made >= faces:
            raise _bad("more faces than the header says")
        var n = t.v(_next(a))
        var b = _next(t.leftmost(n))
        var x = t.v(_next(b))
        var d = _next(t.leftmost(x))
        if a == b or a == d or b == d:
            raise _bad("an edge with more than two faces")
        var p = t.v(_next(d))
        var c = 3 * made
        made += 1
        t.join(c, a)
        t.join(c + 1, b)
        t.join(c + 2, d)
        t.vert[c] = Int32(x)
        t.vert[c + 1] = Int32(p)
        t.vert[c + 2] = Int32(n)
        for k in range(3):
            if t.vert[c + k] < 0:
                raise _bad("the connectivity names a vertex that is not there")
            hole[Int(t.vert[c + k])] = False
    if made != faces:
        raise _bad(String(made) + " faces where the header says " + String(faces))
    for c in range(3 * faces):
        if t.vert[c] < 0:
            raise _bad("a corner without a vertex")

    # vertices that splits merged away: the last ones take their numbers
    var used = len(t.left)
    for gone in unused:
        while used > 0 and t.left[used - 1] < 0:
            used -= 1
        var src = used - 1
        if src < gone:
            continue
        var first = Int(t.left[src])
        var c = first
        var leftward = True
        while c >= 0:
            if t.v(c) != src:
                raise _bad("a vertex with faces that do not meet")
            t.vert[c] = Int32(gone)
            if leftward:
                c = t.swing_left(c)
                if c == first:
                    break
                if c < 0:
                    leftward = False
                    c = t.swing_right(first)
            else:
                c = t.swing_right(c)
        t.left[gone] = t.left[src]
        t.left[src] = -1
        hole[gone] = hole[src]
        hole[src] = False
        used -= 1

    # seams: a bit for each edge with two faces, once, for each attribute
    for _ in range(attribute_data):
        seams.append(_Seam())
    if attribute_data == 0:
        point = t.vert.copy()
        points = used
        return t^
    for f in range(faces):
        for c in [3 * f, 3 * f + 1, 3 * f + 2]:
            var o = t.o(c)
            if o >= 0 and o // 3 < f:
                continue
            for i in range(attribute_data):
                if o < 0 or seam_bits[i].next(s.b):
                    seams[i].corners.append(Int32(c))
    for i in range(attribute_data):
        _split_at_seams(t, seams[i])
    _assign_points(t, hole, seams, point, points)
    return t^


def _split_at_seams(t: _Corners, mut seam: _Seam) raises:
    """The attribute's own table: the same faces, no edge across a seam, a vertex for each part of a fan."""
    var nv = len(t.left)
    seam.on_seam = List[Bool](length=nv, fill=False)
    seam.table = _Corners(0)
    seam.table.opp = t.opp.copy()
    seam.table.vert = List[Int32](length=len(t.vert), fill=-1)
    for c32 in seam.corners:
        var c = Int(c32)
        var o = t.o(c)
        seam.table.opp[c] = -1
        seam.on_seam[t.v(_next(c))] = True
        seam.on_seam[t.v(_prev(c))] = True
        if o >= 0:
            seam.table.opp[o] = -1
            seam.on_seam[t.v(_next(o))] = True
            seam.on_seam[t.v(_prev(o))] = True
    for v in range(nv):
        var c = Int(t.left[v])
        if c < 0:
            continue
        var first = c
        if seam.on_seam[v]:
            var a = seam.table.swing_left(first)
            while a >= 0:
                first = a
                a = seam.table.swing_left(a)
                if a == c:
                    raise _bad("a seam vertex without a seam")
        var id = len(seam.table.left)
        seam.table.left.append(Int32(first))
        seam.table.vert[first] = Int32(id)
        var a = t.swing_right(first)
        while a >= 0 and a != first:
            if seam.table.opp[_next(a)] < 0 and t.opp[_next(a)] >= 0:
                id = len(seam.table.left)
                seam.table.left.append(Int32(a))
            seam.table.vert[a] = Int32(id)
            a = t.swing_right(a)
    for c in range(len(seam.table.vert)):
        if seam.table.vert[c] < 0:
            raise _bad("a vertex with faces that do not meet")


def _assign_points(t: _Corners, hole: List[Bool], seams: List[_Seam], mut point: List[Int32], mut points: Int) raises:
    """A point for each run of corners around a vertex in which no attribute changes."""
    point = List[Int32](length=len(t.vert), fill=-1)
    points = 0
    for v in range(len(t.left)):
        var c = Int(t.left[v])
        if c < 0:
            continue
        var first = c
        if not hole[v]:
            for i in range(len(seams)):
                if not seams[i].on_seam[v]:
                    continue
                var id = seams[i].table.vert[c]
                var a = t.swing_right(c)
                var found = False
                while a != c:
                    if a < 0:
                        raise _bad("an inner vertex on a border")
                    if seams[i].table.vert[a] != id:
                        first = a
                        found = True
                        break
                    a = t.swing_right(a)
                if found:
                    break
        point[first] = Int32(points)
        points += 1
        var prev = first
        c = t.swing_right(first)
        while c >= 0 and c != first:
            var same = True
            for i in range(len(seams)):
                if seams[i].table.vert[c] != seams[i].table.vert[prev]:
                    same = False
                    break
            if same:
                point[c] = point[prev]
            else:
                point[c] = Int32(points)
                points += 1
            prev = c
            c = t.swing_right(c)
    for p in point:
        if p < 0:
            raise _bad("a vertex with faces that do not meet")


def _depth_first(t: _Corners) raises -> _Order:
    """The order of the entries: from face to face, the right neighbour first."""
    var order = _Order(len(t.left))
    var faces = t.faces()
    var seen = List[Bool](length=faces, fill=False)
    var stack = List[Int]()
    for f0 in range(faces):
        if seen[f0]:
            continue
        stack.append(3 * f0)
        for c in [3 * f0 + 1, 3 * f0 + 2]:
            if order.entry[t.v(c)] < 0:
                order.visit(t.v(c), c)
        while len(stack) > 0:
            var c = stack[len(stack) - 1]
            if c < 0 or seen[c // 3]:
                _ = stack.pop()
                continue
            while True:
                seen[c // 3] = True
                var v = t.v(c)
                if order.entry[v] < 0:
                    order.visit(v, c)
                    if t.swing_left(t.leftmost(v)) >= 0:  # not on a border
                        c = t.o(_next(c))
                        if c < 0:
                            raise _bad("an inner vertex on a border")
                        continue
                var right = t.o(_next(c))
                var left = t.o(_prev(c))
                var right_done = right < 0 or seen[right // 3]
                var left_done = left < 0 or seen[left // 3]
                if right_done and left_done:
                    _ = stack.pop()
                    break
                if right_done:
                    c = left
                elif left_done:
                    c = right
                else:
                    stack[len(stack) - 1] = left
                    stack.append(right)
                    break
    return order^


def _by_degree(t: _Corners) raises -> _Order:
    """The order of the entries: first the vertices that two finished faces predict, then one, then none."""
    var order = _Order(len(t.left))
    var faces = t.faces()
    var seen = List[Bool](length=faces, fill=False)
    var degree = List[Int32](length=len(t.left), fill=0)
    var stacks: List[List[Int]] = [List[Int](), List[Int](), List[Int]()]
    for f0 in range(faces):
        stacks[0].append(3 * f0)
        var best = 0
        for c in [3 * f0 + 1, 3 * f0 + 2, 3 * f0]:
            if order.entry[t.v(c)] < 0:
                order.visit(t.v(c), c)
        while True:
            while best < 3 and len(stacks[best]) == 0:
                best += 1
            if best == 3:
                break
            var c = stacks[best].pop()
            if seen[c // 3]:
                continue
            while True:
                seen[c // 3] = True
                if order.entry[t.v(c)] < 0:
                    order.visit(t.v(c), c)
                var right = t.o(_next(c))
                var left = t.o(_prev(c))
                var right_done = right < 0 or seen[right // 3]
                var left_done = left < 0 or seen[left // 3]
                var go = -1
                for side in [left, right]:
                    if left_done if side == left else right_done:
                        continue
                    var priority = 0
                    var v = t.v(side)
                    if order.entry[v] < 0:
                        degree[v] += 1
                        priority = 1 if degree[v] > 1 else 2
                    if priority <= best and (side == right or right_done):
                        go = side
                        break
                    stacks[priority].append(side)
                    best = min(best, priority)
                if go < 0:
                    break
                c = go
    return order^


# ------------------------------------------------------------- the attributes


struct _Octa(Copyable, Movable):
    """Unit vectors as two numbers on an unfolded octahedron, 0 .. 2^bits - 2 each."""
    var max_quantized: Int
    var max_value: Int
    var center: Int

    def __init__(out self, bits: Int) raises:
        if bits < 2 or bits > 30:
            raise _bad("normals of " + String(bits) + " bits")
        self.max_quantized = (1 << bits) - 1
        self.max_value = self.max_quantized - 1
        self.center = self.max_value // 2

    def invert(self, s: Int, t: Int) -> Tuple[Int, Int]:
        """The point folded over the edge of the inner diamond."""
        var ss = 1
        var st = 1
        if s >= 0 and t >= 0:
            pass
        elif s <= 0 and t <= 0:
            ss = -1
            st = -1
        else:
            ss = 1 if s > 0 else -1
            st = 1 if t > 0 else -1
        var us = 2 * s - ss * self.center
        var ut = 2 * t - st * self.center
        if ss * st >= 0:
            var k = us
            us = -ut
            ut = -k
        else:
            swap(us, ut)
        us = _wrap32(us + ss * self.center)
        ut = _wrap32(ut + st * self.center)
        return (us // 2 if us >= 0 else -((-us) // 2), ut // 2 if ut >= 0 else -((-ut) // 2))

    def mod(self, x: Int) -> Int:
        if x > self.center:
            return x - self.max_quantized
        if x < -self.center:
            return x + self.max_quantized
        return x

    def restore(self, ps: Int, pt: Int, cs: Int, ct: Int) -> Tuple[Int, Int]:
        """The stored point from the predicted one and the correction."""
        var s = ps - self.center
        var t = pt - self.center
        var inside = abs(s) + abs(t) <= self.center
        if not inside:
            (s, t) = self.invert(s, t)
        var turns = 0  # quarter turns that bring the prediction to the lower left
        if not ((s == 0 and t == 0) or (s < 0 and t <= 0)):
            if s == 0:
                turns = 3 if t > 0 else 1
            elif s > 0:
                turns = 2 if t >= 0 else 1
            else:
                turns = 3
        (s, t) = _turn(s, t, turns)
        s = self.mod(_wrap32(s + cs))
        t = self.mod(_wrap32(t + ct))
        (s, t) = _turn(s, t, (4 - turns) % 4)
        if not inside:
            (s, t) = self.invert(s, t)
        return (_wrap32(s + self.center), _wrap32(t + self.center))

    def of_vector(self, v: SIMD[DType.int64, 4], flip: Bool) -> Tuple[Int, Int]:
        """An integer vector of any length as a point."""
        var x = Int(v[0])
        var y = Int(v[1])
        var z = Int(v[2])
        var sum = abs(x) + abs(y) + abs(z)
        if sum == 0:
            x = self.center
        else:
            x = _tdiv(x * self.center, sum)
            y = _tdiv(y * self.center, sum)
            var rest = self.center - abs(x) - abs(y)
            z = rest if z >= 0 else -rest
        if flip:
            x = -x
            y = -y
            z = -z
        var s: Int
        var t: Int
        if x >= 0:
            s = y + self.center
            t = z + self.center
        else:
            s = abs(z) if y < 0 else self.max_value - abs(z)
            t = abs(y) if z < 0 else self.max_value - abs(y)
        var m = self.max_value
        var c = self.center
        if (s == 0 and t == 0) or (s == 0 and t == m) or (s == m and t == 0):
            s = m
            t = m
        elif (s == 0 and t > c) or (s == m and t < c):
            t = 2 * c - t
        elif (t == m and s < c) or (t == 0 and s > c):
            s = 2 * c - s
        return (s, t)


def _turn(s: Int, t: Int, quarters: Int) -> Tuple[Int, Int]:
    if quarters == 1:
        return (t, -s)
    if quarters == 2:
        return (-s, -t)
    if quarters == 3:
        return (-t, s)
    return (s, t)


struct _Restore(Movable):
    """What turns a prediction and a correction into the stored value: wrapped into a range, or on the octahedron."""
    var octa: Bool
    var lo: Int
    var hi: Int
    var span: Int
    var oct: _Octa

    def __init__(out self, mut s: _Bytes, octa: Bool) raises:
        self.octa = octa
        self.lo = 0
        self.hi = 0
        self.span = 0
        if octa:
            var top = s.i32()
            _ = s.i32()  # the centre, which follows from it
            if top < 3 or top % 2 == 0:
                raise _bad("normals with the range " + String(top))
            var bits = 0
            while (1 << bits) <= top:
                bits += 1
            self.oct = _Octa(bits)
            return
        self.oct = _Octa(2)
        self.lo = s.i32()
        self.hi = s.i32()
        self.span = 1 + self.hi - self.lo
        if self.span < 1 or self.span > 0x7FFFFFFF:
            raise _bad("values with the range " + String(self.lo) + " .. " + String(self.hi))

    def set(self, mut vals: List[Int32], at: Int, pred: List[Int]):
        """vals[at ..] holds the correction and gets the value."""
        if self.octa:
            var r = self.oct.restore(pred[0], pred[1], Int(vals[at]), Int(vals[at + 1]))
            vals[at] = Int32(r[0])
            vals[at + 1] = Int32(r[1])
            return
        for k in range(len(pred)):
            var v = _wrap32(max(self.lo, min(self.hi, pred[k])) + Int(vals[at + k]))
            if v > self.hi:
                v -= self.span
            elif v < self.lo:
                v += self.span
            vals[at + k] = Int32(_wrap32(v))


struct DracoAttribute(Movable):
    """One attribute of the result. `value(entry_of[p])` is what point p has."""
    var id: Int  # the number the glTF extension names it by
    var kind: Int  # Draco's attribute type; 0 is the position
    var dtype: Int
    var comps: Int
    var normalized: Bool
    var ints: List[Int32]  # `comps` per entry; the bits of the value for the unsigned types
    var floats: List[Float32]  # instead of `ints` for DT_FLOAT32
    var entry_of: List[Int32]  # per point
    var coding: Int
    var group: Int
    var done: Bool  # `ints` holds the portable values

    def __init__(out self, mut s: _Bytes, group: Int) raises:
        self.kind = s.u8()
        self.dtype = s.u8()
        self.comps = s.u8()
        self.normalized = s.u8() > 0
        self.id = s.varint()
        self.ints = List[Int32]()
        self.floats = List[Float32]()
        self.entry_of = List[Int32]()
        self.coding = 0
        self.group = group
        self.done = False
        if self.kind > 4:
            raise _bad("unknown attribute type " + String(self.kind))
        if self.comps < 1 or self.comps > 16:
            raise _bad("an attribute with " + String(self.comps) + " components")
        if not (self.dtype >= DT_INT8 and self.dtype <= DT_UINT32) and self.dtype != DT_FLOAT32:
            raise _bad("attribute data type " + String(self.dtype) + ", which glTF does not have")

    def size(self) -> Int:
        """Bytes of one component."""
        if self.dtype <= DT_UINT8:
            return 1
        return 2 if self.dtype <= DT_UINT16 else 4


struct DracoMesh(Movable):
    var index: List[Int32]  # three points per face
    var points: Int
    var attributes: List[DracoAttribute]

    def __init__(out self):
        self.index = List[Int32]()
        self.points = 0
        self.attributes = List[DracoAttribute]()

    def find(self, id: Int) -> Int:
        for i in range(len(self.attributes)):
            if self.attributes[i].id == id:
                return i
        return -1


def _parallelogram(t: _Corners, entry: List[Int32], vals: List[Int32], comps: Int, p: Int, c: Int, mut pred: List[Int]) -> Bool:
    """The fourth corner of the parallelogram on the face across from corner `c`, when its three entries come before p."""
    var o = t.o(c)
    if o < 0:
        return False
    var tip = Int(entry[t.v(o)])
    var nx = Int(entry[t.v(_next(o))])
    var pv = Int(entry[t.v(_prev(o))])
    if tip >= p or nx >= p or pv >= p:
        return False
    for k in range(comps):
        pred[k] = _wrap32(Int(vals[nx * comps + k]) + Int(vals[pv * comps + k]) - Int(vals[tip * comps + k]))
    return True


def _int_sqrt(n: UInt64) -> UInt64:
    """floor(sqrt(n)), by the steps the encoder takes."""
    if n == 0:
        return 0
    var act = n
    var r = UInt64(1)
    while act >= 2:
        r *= 2
        act //= 4
    while True:
        r = (r + n // r) // 2
        if r * r <= n:
            return r


def _predict_uv(vals: List[Int32], pos: List[SIMD[DType.int64, 4]], p: Int, nx: Int, pv: Int, mut flips: List[Bool], mut pred: List[Int]) raises:
    """Texture coordinates of entry p from the other two corners of its face (entries nx, pv) and the three positions."""
    if nx < p and pv < p:
        var n0 = Int(vals[2 * nx])
        var n1 = Int(vals[2 * nx + 1])
        var p0 = Int(vals[2 * pv])
        var p1 = Int(vals[2 * pv + 1])
        if n0 == p0 and n1 == p1:
            pred[0] = p0
            pred[1] = p1
            return
        var pn = pos[pv] - pos[nx]
        var pn2 = Int((pn * pn).reduce_add())
        if pn2 != 0:
            var limit = 0x7FFFFFFFFFFFFFFF
            var cn = pos[p] - pos[nx]
            var dot = Int((pn * cn).reduce_add())
            var d0 = p0 - n0
            var d1 = p1 - n1
            var widest = Int(max(abs(pn[0]), max(abs(pn[1]), abs(pn[2]))))
            if pn2 < 0 or max(abs(n0), abs(n1)) > limit // pn2 or abs(dot) > limit // max(abs(d0), abs(d1)) or abs(dot) > limit // widest:
                raise _bad("positions too large to predict texture coordinates")
            var foot = SIMD[DType.int64, 4](0)
            for k in range(3):
                foot[k] = Int64(Int(pos[nx][k]) + _tdiv(dot * Int(pn[k]), pn2))
            var cx = pos[p] - foot
            var cx2 = UInt64((cx * cx).reduce_add())
            var height = Int(_int_sqrt(cx2 * UInt64(pn2)))
            if len(flips) == 0:
                raise _bad("too few texture coordinate orientations")
            var side = 1 if flips.pop() else -1
            pred[0] = _wrap32(_tdiv(n0 * pn2 + dot * d0 + side * d1 * height, pn2))
            pred[1] = _wrap32(_tdiv(n1 * pn2 + dot * d1 - side * d0 * height, pn2))
            return
    if nx < p:
        pred[0] = Int(vals[2 * nx])
        pred[1] = Int(vals[2 * nx + 1])
    elif p > 0:
        pred[0] = Int(vals[2 * p - 2])
        pred[1] = Int(vals[2 * p - 1])
    else:
        pred[0] = 0
        pred[1] = 0


def _area_normal(t: _Corners, entry: List[Int32], pos: List[SIMD[DType.int64, 4]], corner: Int) -> SIMD[DType.int64, 4]:
    """The sum of the face normals around a corner's vertex, each as long as its area."""
    var centre = pos[Int(entry[t.v(corner)])]
    var sum = SIMD[DType.int64, 4](0)
    var c = corner
    var leftward = True
    while c >= 0:
        var a = pos[Int(entry[t.v(_next(c))])] - centre
        var b = pos[Int(entry[t.v(_prev(c))])] - centre
        sum += SIMD[DType.int64, 4](a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0], 0)
        if leftward:
            c = t.swing_left(c)
            if c == corner:
                break
            if c < 0:
                leftward = False
                c = t.swing_right(corner)
        else:
            c = t.swing_right(c)
    var size = Int(abs(sum[0]) + abs(sum[1]) + abs(sum[2]))
    if size > 1 << 29:
        var q = size >> 29
        for k in range(3):
            sum[k] = Int64(_tdiv(Int(sum[k]), q))
    return sum


def _read_values(mut s: _Bytes, mut m: DracoMesh, a: Int, t: _Corners, order: _Order, entries: Int, point_of: List[Int32], is_mesh: Bool) raises:
    """The portable (integer) values of attribute `a`, or the raw ones of a generic attribute."""
    var coding = m.attributes[a].coding
    var comps = m.attributes[a].comps
    if coding == 0:
        var size = m.attributes[a].size()
        if entries * comps > s.left() // size:
            raise _bad("the data ends too early")
        for _ in range(entries * comps):
            if m.attributes[a].dtype == DT_FLOAT32:
                m.attributes[a].floats.append(s.f32())
            else:
                m.attributes[a].ints.append(Int32(_wrap32(s.le(size))))
        return
    var octa = coding == 3
    if octa:
        comps = 2
    var method = s.i8()
    if method == PREDICT_NONE:
        if octa:
            raise _bad("normals without a prediction")
    elif method != PREDICT_DELTA and method != PREDICT_PARALLELOGRAM and method != PREDICT_MULTI and method != PREDICT_UV and method != PREDICT_NORMAL:
        raise _bad("prediction method " + String(method) + ", which bitstream 2.2 does not have")
    else:
        var transform = s.i8()
        if transform != (3 if octa else 1):
            raise _bad("prediction transform " + String(transform) + ", which bitstream 2.2 does not have here")
        if octa != (method == PREDICT_NORMAL) and not (octa and method == PREDICT_DELTA):
            raise _bad("prediction method " + String(method) + " on this kind of attribute")
    var n = entries * comps
    var vals: List[Int32]
    if s.u8() > 0:
        vals = _symbols(s, n, comps)
    else:
        var size = s.u8()
        if size < 1 or size > 4 or n > s.left() // size:
            raise _bad("the data ends too early")
        vals = List[Int32](capacity=n)
        for _ in range(n):
            vals.append(Int32(_wrap32(s.le(size))))
    if not octa:
        for i in range(n):
            var u = vals[i].cast[DType.uint32]()
            vals[i] = (u >> 1).cast[DType.int32]() ^ -(u & 1).cast[DType.int32]()
    if method == PREDICT_NONE:
        m.attributes[a].ints = vals^
        m.attributes[a].done = True
        return
    if not is_mesh:
        method = PREDICT_DELTA

    # what the method itself stores
    var creases = List[List[Bool]]()
    var flips = List[Bool]()
    var pos = List[SIMD[DType.int64, 4]]()
    if method == PREDICT_MULTI:
        for _ in range(4):
            var count = s.varint()
            if count > len(t.vert):
                raise _bad("more crease edges than corners")
            var row = List[Bool]()
            if count > 0:
                var bits = _BitStream(s)
                for _ in range(count):
                    row.append(bits.next(s.b))
            creases.append(row^)
    elif method == PREDICT_UV:
        if comps != 2:
            raise _bad("texture coordinates with " + String(comps) + " components")
        var count = s.i32()
        if count < 0 or count > len(t.vert):
            raise _bad("more texture coordinate orientations than corners")
        var bits = _BitStream(s)
        var last = True
        for _ in range(count):
            if not bits.next(s.b):
                last = not last
            flips.append(last)
    var restore = _Restore(s, octa)
    var flip_bits = _BitStream(s) if method == PREDICT_NORMAL else _BitStream()
    if method == PREDICT_UV or method == PREDICT_NORMAL:
        var pa = -1
        for i in range(len(m.attributes)):
            if m.attributes[i].kind == ATT_POSITION:
                pa = i
                break
        if pa < 0 or not m.attributes[pa].done or m.attributes[pa].comps != 3:
            raise _bad("an attribute predicted from positions that are not there")
        ref src = m.attributes[pa]
        for e in range(entries):
            var o = 3 * Int(src.entry_of[Int(point_of[e])])
            pos.append(SIMD[DType.int64, 4](Int64(src.ints[o]), Int64(src.ints[o + 1]), Int64(src.ints[o + 2]), 0))

    var pred = List[Int](length=comps, fill=0)
    var extra = List[Int](length=comps, fill=0)
    var used = List[Int](length=4, fill=0)
    for p in range(entries):
        var have = False
        if method == PREDICT_PARALLELOGRAM:
            have = p > 0 and _parallelogram(t, order.entry, vals, comps, p, Int(order.corner[p]), pred)
        elif method == PREDICT_MULTI and p > 0:
            var first = Int(order.corner[p])
            var c = first
            var leftward = True
            var found = List[Int]()  # up to four predictions, one after the other
            while c >= 0 and len(found) < 4 * comps:
                if _parallelogram(t, order.entry, vals, comps, p, c, extra):
                    for k in range(comps):
                        found.append(extra[k])
                c = t.swing_left(c) if leftward else t.swing_right(c)
                if c == first:
                    break
                if c < 0 and leftward:
                    leftward = False
                    c = t.swing_right(first)
            var count = len(found) // comps
            var kept = 0
            for k in range(comps):
                pred[k] = 0
            for i in range(count):
                var at = used[count - 1]
                used[count - 1] += 1
                if at >= len(creases[count - 1]):
                    raise _bad("too few crease edges")
                if not creases[count - 1][at]:
                    kept += 1
                    for k in range(comps):
                        pred[k] = _wrap32(pred[k] + found[i * comps + k])
            if kept > 0:
                have = True
                for k in range(comps):
                    pred[k] = _tdiv(pred[k], kept)
        elif method == PREDICT_UV:
            var c = Int(order.corner[p])
            _predict_uv(vals, pos, p, Int(order.entry[t.v(_next(c))]), Int(order.entry[t.v(_prev(c))]), flips, pred)
            have = True
        elif method == PREDICT_NORMAL:
            var v = _area_normal(t, order.entry, pos, Int(order.corner[p]))
            var r = restore.oct.of_vector(v, flip_bits.next(s.b))
            pred[0] = r[0]
            pred[1] = r[1]
            have = True
        if not have:
            for k in range(comps):
                pred[k] = Int(vals[(p - 1) * comps + k]) if p > 0 else 0
        restore.set(vals, p * comps, pred)
    m.attributes[a].ints = vals^
    m.attributes[a].done = True


def _finish(mut a: DracoAttribute, lo: List[Float32], delta: Float32, octa_bits: Int) raises:
    """The portable values of an attribute as the type it says it has."""
    if a.coding == 2:
        for i in range(len(a.ints)):
            a.floats.append(Float32(a.ints[i]) * delta + lo[i % a.comps])
    elif a.coding == 3:
        var scale = Float32(2) / Float32(_Octa(octa_bits).max_value)
        for i in range(0, len(a.ints), 2):
            var y = Float32(a.ints[i]) * scale - 1
            var z = Float32(a.ints[i + 1]) * scale - 1
            var x = 1 - abs(y) - abs(z)
            var out = max(-x, Float32(0))
            y += out if y < 0 else -out
            z += out if z < 0 else -out
            var n2 = x * x + y * y + z * z
            var d = Float32(0) if n2 < 1e-6 else 1 / sqrt(n2)
            a.floats.append(x * d)
            a.floats.append(y * d)
            a.floats.append(z * d)
    elif a.coding == 1:
        if a.dtype == DT_FLOAT32:
            raise _bad("a float attribute stored as whole numbers")
        var bits = 8 * a.size()
        if bits < 32:
            var mask = (1 << bits) - 1
            var signed = a.dtype == DT_INT8 or a.dtype == DT_INT16
            for i in range(len(a.ints)):
                var v = Int(a.ints[i]) & mask
                a.ints[i] = Int32(v - mask - 1 if signed and v > mask >> 1 else v)


def _entries(t: _Corners, by_degree: Bool, index: List[Int32], mut entry_of: List[Int32], mut point_of: List[Int32]) raises -> _Order:
    """The order of the entries of an attribute on table `t`, with the way from a point to its entry and back."""
    var order = _by_degree(t) if by_degree else _depth_first(t)
    for c in order.corner:
        point_of.append(index[Int(c)])
    for c in range(len(t.vert)):
        entry_of[Int(index[c])] = order.entry[Int(t.vert[c])]
    return order^


def draco_decode(var data: List[UInt8], faces: Int, points: Int) raises -> DracoMesh:
    """Decode one mesh of `faces` triangles and `points` vertices, the counts of the glTF accessors."""
    var s = _Bytes(data^)
    for c in "DRACO".as_bytes():
        if s.u8() != Int(c):
            raise _bad("not a Draco stream")
    var major = s.u8()
    var minor = s.u8()
    if major != 2 or minor != 2:
        raise _bad("bitstream " + String(major) + "." + String(minor) + ", only 2.2 is read (the version glTF requires)")
    if s.u8() != 1:
        raise _bad("a point cloud, not a mesh")
    var method = s.u8()
    if method > 1:
        raise _bad("unknown mesh encoding " + String(method))
    if s.le(2) & 0x8000 != 0:
        _skip_metadata(s)
    var m = DracoMesh()
    var t = _Corners(0)
    var seams = List[_Seam]()
    if method == 1:
        t = _edgebreaker(s, faces, seams, m.index, m.points)
    else:
        _sequential(s, faces, m)
    if m.points != points:
        raise _bad(String(m.points) + " vertices where the file says " + String(points))

    # which values belong together, and the connectivity they follow
    var groups = s.u8()
    if groups > MAX_ATTRIBUTES:
        raise _bad("more than " + String(MAX_ATTRIBUTES) + " attributes")
    var data_of = List[Int]()  # per group the seam table it follows, -1: the faces' own
    var by_degree = List[Bool]()
    var taken = List[Bool](length=len(seams) + 1, fill=False)
    for _ in range(groups):
        if method == 0:
            data_of.append(-1)
            by_degree.append(False)
            continue
        var id = s.i8()
        var per_corner = s.u8() != 0
        var traversal = s.u8()
        if id >= len(seams) or traversal > 1 or (per_corner and (id < 0 or traversal != 0)):
            raise _bad("an attribute that follows a connectivity that is not there")
        var slot = id + 1 if id >= 0 else 0
        if taken[slot]:
            raise _bad("two attribute groups with one connectivity")
        taken[slot] = True
        data_of.append(id if per_corner else -1)
        by_degree.append(traversal == 1)
    for g in range(groups):
        var n = s.varint()
        if n == 0 or n + len(m.attributes) > MAX_ATTRIBUTES:
            raise _bad(String(n) + " attributes in a group")
        var first = len(m.attributes)
        for _ in range(n):
            m.attributes.append(DracoAttribute(s, g))
        for i in range(first, first + n):
            var coding = s.u8()
            ref a = m.attributes[i]
            a.coding = coding
            if coding > 3 or (coding >= 2 and a.dtype != DT_FLOAT32) or (coding == 3 and a.comps != 3):
                raise _bad("an attribute stored in an unknown way")

    for g in range(groups):
        var mine = List[Int]()
        for i in range(len(m.attributes)):
            if m.attributes[i].group == g:
                mine.append(i)
        var order = _Order(0)
        var entry_of = List[Int32](length=m.points, fill=-1)
        var point_of = List[Int32]()
        if method == 0:
            for p in range(m.points):
                entry_of[p] = Int32(p)
                point_of.append(Int32(p))
        else:
            if data_of[g] < 0:
                order = _entries(t, by_degree[g], m.index, entry_of, point_of)
            else:
                order = _entries(seams[data_of[g]].table, by_degree[g], m.index, entry_of, point_of)
        for e in entry_of:
            if e < 0 and method == 1:
                raise _bad("a vertex without a value")
        for i in mine:
            m.attributes[i].entry_of = entry_of.copy()
        for i in mine:
            if data_of[g] < 0:
                _read_values(s, m, i, t, order, len(point_of), point_of, method == 1)
            else:
                _read_values(s, m, i, seams[data_of[g]].table, order, len(point_of), point_of, True)
        for i in mine:
            var lo = List[Float32]()
            var delta = Float32(0)
            var bits = 0
            if m.attributes[i].coding == 2:
                for _ in range(m.attributes[i].comps):
                    lo.append(s.f32())
                var span = s.f32()
                bits = s.u8()
                if bits < 1 or bits > 30:
                    raise _bad("values of " + String(bits) + " bits")
                delta = span / Float32((1 << bits) - 1)
            elif m.attributes[i].coding == 3:
                bits = s.u8()
            # a later group may predict from these whole numbers, so they stay
            _finish(m.attributes[i], lo, delta, bits)
    return m^


def _sequential(mut s: _Bytes, want_faces: Int, mut m: DracoMesh) raises:
    """Faces as a list of indices."""
    var faces = s.varint()
    var points = s.varint()
    if faces != want_faces:
        raise _bad(String(faces) + " faces where the file says " + String(want_faces))
    var coded = s.u8() == 0
    m.points = points
    if coded:
        m.index = _symbols(s, 3 * faces, 1)
        var last = 0
        for i in range(3 * faces):
            var u = Int(m.index[i]) & 0xFFFFFFFF
            last += -(u >> 1) if u & 1 == 1 else u >> 1
            if last < 0 or last > 0x7FFFFFFF:
                raise _bad("a face with a vertex that is not there")
            m.index[i] = Int32(last)
    else:
        if 3 * faces > s.left():
            raise _bad("the data ends too early")
        for _ in range(3 * faces):
            var v: Int
            if points < 1 << 8:
                v = s.u8()
            elif points < 1 << 16:
                v = s.le(2)
            elif points < 1 << 21:
                v = s.varint()
            else:
                v = s.le(4)
            m.index.append(Int32(_wrap32(v)))
    for v in m.index:
        if v < 0 or Int(v) >= points:
            raise _bad("a face with a vertex that is not there")


def _skip_metadata(mut s: _Bytes) raises:
    """Names and values an encoder attached; none of them is geometry."""
    var tables = s.varint()
    if tables > s.left():
        raise _bad("more metadata than bytes")
    for _ in range(tables + 1):
        # the last table is the mesh's own; the others begin with the attribute they belong to
        if tables > 0:
            _ = s.varint()
        tables -= 1
        var open = 1  # tables still to read, a nested one begins with its name
        var nested = False
        while open > 0:
            open -= 1
            if nested:
                s.skip(s.u8())
            nested = True
            for _ in range(s.varint()):  # each entry takes at least two bytes, so this ends with them
                s.skip(s.u8())
                s.skip(s.varint())
            open += s.varint()
            if open > s.left():
                raise _bad("more metadata than bytes")
