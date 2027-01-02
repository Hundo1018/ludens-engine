"""`.ktx2` textures (Khronos KTX 2.0) for the formats GPUs sample compressed (ludens-engine #312).

`parse_ktx2(bytes)` checks the file and unpacks its levels; `Ktx2.levels_as(format)` gives them in the format a texture was
created with. A Basis Universal file (UASTC or ETC1S, what `basisu` and `toktx` write) converts to ASTC, BC7, ETC2 or RGBA8, so
one file serves every device; a file that already holds BC7, ETC2 or ASTC blocks is given as it is, to that format only.

One 2D picture with its mip levels: no cube maps, arrays, volumes or video. Key and value data is not read."""
from game.etc1s import Etc1sBook
from game.uastc import SOLID, Uastc, UastcBlock
from game.zstd import zstd_decode

comptime MAX_SIDE = 16384
comptime MAX_LEVELS = 15


enum TextureFormat(Equatable, ImplicitlyCopyable, Movable):
    """What the texels of a texture are stored as. The three compressed ones hold 4 x 4 pixels in 16 bytes."""
    case rgba8
    case astc
    case bc7
    case etc2

    def word(self) -> String:
        match self:
            case .rgba8:
                return "RGBA8"
            case .astc:
                return "ASTC 4x4"
            case .bc7:
                return "BC7"
            case .etc2:
                return "ETC2 RGBA"

    def level_bytes(self, width: Int, height: Int) -> Int:
        """The bytes of a level of `width` x `height` pixels: compressed blocks reach past the edge of a small level."""
        if self == TextureFormat.rgba8:
            return width * height * 4
        return blocks(width) * blocks(height) * 16


enum _Payload(Equatable, ImplicitlyCopyable, Movable):
    case uastc
    case etc1s
    case ready


def blocks(side: Int) -> Int:
    return (side + 3) // 4


def _bad(what: String) -> Error:
    return Error("ktx2: " + what)


def _int(d: List[UInt8], at: Int, n: Int) raises -> Int:
    """An unsigned number of `n` bytes, lowest first; one of 8 bytes that is no possible size is refused."""
    if at < 0 or at + n > len(d):
        raise _bad("the file is cut short")
    var v = 0
    for k in range(min(n, 7)):
        v |= Int(d[at + k]) << (8 * k)
    if n == 8 and d[at + 7] != 0:
        raise _bad("a size that is not one")
    return v


def is_ktx2(d: List[UInt8]) -> Bool:
    var magic: List[UInt8] = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
    if len(d) < 12:
        return False
    for k in range(12):
        if d[k] != magic[k]:
            return False
    return True


struct Ktx2(Copyable, Movable):
    var width: Int
    var height: Int
    var has_alpha: Bool  # as the file says
    var format: TextureFormat  # of a file that is not Basis Universal; `rgba8` otherwise
    var _payload: _Payload
    var _levels: List[List[UInt8]]  # blocks, unpacked; empty for ETC1S
    var _colour: List[List[Int]]  # ETC1S: what Etc1sBook.slice gives, per level
    var _alpha: List[List[Int]]
    var _book: Optional[Etc1sBook]

    def __init__(out self, width: Int, height: Int, has_alpha: Bool, format: TextureFormat, payload: _Payload):
        self.width = width
        self.height = height
        self.has_alpha = has_alpha
        self.format = format
        self._payload = payload
        self._levels = List[List[UInt8]]()
        self._colour = List[List[Int]]()
        self._alpha = List[List[Int]]()
        self._book = None

    def level_count(self) -> Int:
        return len(self._colour) if self._payload == _Payload.etc1s else len(self._levels)

    def converts(self) -> Bool:
        """Whether every `TextureFormat` can be made from this file (it is Basis Universal)."""
        return self._payload != _Payload.ready

    def gives(self, format: TextureFormat) -> Bool:
        """Whether `levels_as(format)` has an answer."""
        return self.converts() or self.format == format

    def levels_as(self, format: TextureFormat) raises -> List[List[UInt8]]:
        """Every level, largest first, row by row."""
        if self._payload == _Payload.ready and format != self.format:
            raise _bad("the file holds " + self.format.word() + " blocks and the texture is " + format.word() + "; only a Basis Universal file converts")
        var out = List[List[UInt8]]()
        if self._payload == _Payload.ready:
            for l in self._levels:
                out.append(l.copy())
            return out^
        var tables = Uastc()
        if self._payload == _Payload.etc1s:
            for level in range(len(self._colour)):
                out.append(_etc1s_level(tables, self._book.value(), self._colour[level], self._alpha[level], max(self.width >> level, 1), max(self.height >> level, 1), format))
            return out^
        for level in range(len(self._levels)):
            out.append(_uastc_level(tables, self._levels[level], max(self.width >> level, 1), max(self.height >> level, 1), format))
        return out^


def flat_blocks(rgba: List[UInt8], side: Int, format: TextureFormat) raises -> List[UInt8]:
    """A square RGBA8 level in `format`, each 4 x 4 block in its mean colour: what the two pictures a renderer makes itself (white,
    and a checker whose cells are 8 pixels) need, not a way to compress a texture."""
    if format == TextureFormat.rgba8:
        return rgba.copy()
    var out = List[UInt8](length=format.level_bytes(side, side), fill=0)
    var tables = Uastc()
    for y in range(blocks(side)):
        for x in range(blocks(side)):
            var b = UastcBlock()
            b.mode = SOLID
            var wide = min(4, side - 4 * x)
            var high = min(4, side - 4 * y)
            for c in range(4):
                var sum = 0
                for i in range(high):
                    for j in range(wide):
                        sum += Int(rgba[4 * ((4 * y + i) * side + 4 * x + j) + c])
                b.solid[c] = (2 * sum + wide * high) // (2 * wide * high)
            var at = 16 * (y * blocks(side) + x)
            if format == TextureFormat.astc:
                tables.to_astc(b, out, at)
            elif format == TextureFormat.bc7:
                tables.to_bc7(b, out, at)
            else:
                # a UASTC file brings its ETC1 colour along; here it is looked for: a base of five bits and the step nearest to what is left
                b.diff = 1
                var best = 1 << 30
                for step in range(4):
                    var base = Array[Int, 4](fill=step)
                    var off = 0
                    for c in range(3):
                        var near = 1 << 30
                        for v in range(32):
                            var far = (min(max(((v << 3) | (v >> 2)) + tables.etc1[step], 0), 255) - b.solid[c]) ** 2
                            if far < near:
                                near = far
                                base[c + 1] = v
                        off += near
                    if off < best:
                        best = off
                        b.etc_solid = base.copy()
                tables.to_etc2(b, tables.pixels(b), out, at)
    return out^


def _put_pixels(mut out: List[UInt8], px: Array[Int, 64], x: Int, y: Int, width: Int, height: Int):
    """Block (x, y) of an RGBA8 picture, without the pixels past its edge."""
    for i in range(min(4, height - 4 * y)):
        for j in range(min(4, width - 4 * x)):
            var o = 4 * ((4 * y + i) * width + 4 * x + j)
            for c in range(4):
                out[o + c] = UInt8(px[4 * (4 * i + j) + c])


def _uastc_level(tables: Uastc, d: List[UInt8], width: Int, height: Int, format: TextureFormat) raises -> List[UInt8]:
    var out = List[UInt8](length=format.level_bytes(width, height), fill=0)
    var wide = blocks(width)
    for i in range(len(d) // 16):
        var b = tables.unpack(d, 16 * i)
        match format:
            case .astc:
                tables.to_astc(b, out, 16 * i)
            case .bc7:
                tables.to_bc7(b, out, 16 * i)
            case .etc2:
                tables.to_etc2(b, tables.pixels(b), out, 16 * i)
            case .rgba8:
                _put_pixels(out, tables.pixels(b), i % wide, i // wide, width, height)
    return out^


struct _Line:
    """Two ends and an index per step that stand for the colours of a block."""
    var ends: Array[Int, 8]  # four channels of the low end, then of the high one
    var index: Array[Int, 4]
    var off: Int  # summed squared error over the 16 pixels

    def __init__(out self):
        self.ends = Array[Int, 8](fill=255)
        self.index = Array[Int, 4](fill=0)
        self.off = 1 << 40


def _fit_line(tables: Uastc, c: Array[Int, 16], count: Array[Int, 4], first: Int, last: Int, bits: Int, mut best: _Line):
    """The best line found for channels `first` up to `last` of the four steps in `c`, `count` pixels each, with `bits` bits per
    index: every pair of steps is tried as its ends, then the ends that fit the chosen indices best (least squares)."""
    var tried = Array[Int, 8](fill=255)
    for pair in range(7):
        # pairs 0 to 5, then the refined ends of the best of them
        if pair < 6:
            var lo = [0, 0, 0, 1, 1, 2][pair]
            var hi = [3, 2, 1, 3, 2, 3][pair]
            for k in range(first, last):
                tried[k] = c[4 * lo + k]
                tried[4 + k] = c[4 * hi + k]
        else:
            # minimize the sum of n (lo (1 - w) + hi w - c)^2, with w in 64ths
            var aa = 0
            var ab = 0
            var bb = 0
            for s in range(4):
                var w = tables.weight[32 * bits + best.index[s]]
                aa += count[s] * (64 - w) * (64 - w)
                ab += count[s] * (64 - w) * w
                bb += count[s] * w * w
            var det = aa * bb - ab * ab
            if det == 0:
                return
            for k in range(first, last):
                var ca = 0
                var cb = 0
                for s in range(4):
                    var w = tables.weight[32 * bits + best.index[s]]
                    ca += count[s] * (64 - w) * c[4 * s + k] * 64
                    cb += count[s] * w * c[4 * s + k] * 64
                tried[k] = min(max((2 * (ca * bb - cb * ab) + det) // (2 * det), 0), 255)
                tried[4 + k] = min(max((2 * (cb * aa - ca * ab) + det) // (2 * det), 0), 255)
        var length = 0
        for k in range(first, last):
            length += (tried[4 + k] - tried[k]) ** 2
        var index = Array[Int, 4](fill=0)
        var off = 0
        for s in range(4):
            if count[s] == 0:
                continue
            if length > 0:
                var along = 0
                for k in range(first, last):
                    along += (c[4 * s + k] - tried[k]) * (tried[4 + k] - tried[k])
                var w = min(max((2 * 64 * along + length) // (2 * length), 0), 64)
                var near = 64
                for k in range(1 << bits):
                    var far = abs(tables.weight[32 * bits + k] - w)
                    if far < near:
                        near = far
                        index[s] = k
            var w = tables.weight[32 * bits + index[s]]
            for k in range(first, last):
                off += count[s] * ((tried[k] * (64 - w) + tried[4 + k] * w + 32) // 64 - c[4 * s + k]) ** 2
        if off < best.off:
            best.off = off
            best.index = index.copy()
            for k in range(first, last):
                best.ends[k] = tried[k]
                best.ends[4 + k] = tried[4 + k]
        if best.off == 0:
            return


def _close_levels(tables: Uastc, rng: Int) -> List[Int]:
    """For 0 to 255, the value of an ASTC range that stands for the nearest level."""
    var out = List[Int](length=256, fill=0)
    for v in range(256):
        var best = 1 << 20
        for k in range(tables.range_radix[rng] << tables.range_bits[rng]):
            var off = abs(tables.level[256 * rng + k] - v)
            if off < best:
                best = off
                out[v] = k
    return out^


def _etc1s_level(
    tables: Uastc, book: Etc1sBook, colour: List[Int], alpha: List[Int], width: Int, height: Int, format: TextureFormat,
) raises -> List[UInt8]:
    """A level of ETC1S blocks. ETC2 and RGBA8 keep the colours exactly. The colours of a block lie on a line, so ASTC and BC7
    store its two ends and an index per pixel."""
    var out = List[UInt8](length=format.level_bytes(width, height), fill=0)
    var wide = blocks(width)
    var eac = List[Int](length=4096, fill=-1)  # per alpha colour and set of steps: what `fit_alpha` gave
    var close_rgb = _close_levels(tables, 19)
    var close_rgba = _close_levels(tables, 13)
    for i in range(len(colour)):
        # the four steps of the block: red, green, blue, alpha
        var c = Array[Int, 16](fill=255)
        var entry = 4 * (colour[i] >> 16)
        var steps = 4 * book.colours[entry + 3]
        for k in range(3):
            var v = book.colours[entry + k]
            for s in range(4):
                c[4 * s + k] = min(max((v << 3 | v >> 2) + tables.etc1[steps + s], 0), 255)
        var pattern = book.patterns[colour[i] & 0xFFFF]
        var clear = UInt32(0)  # the alpha pattern
        var clear_entry = 0
        if len(alpha) > 0:
            clear = book.patterns[alpha[i] & 0xFFFF]
            clear_entry = 4 * (alpha[i] >> 16)
            var v = book.colours[clear_entry + 1]
            for s in range(4):
                c[4 * s + 3] = min(max((v << 3 | v >> 2) + tables.etc1[4 * book.colours[clear_entry + 3] + s], 0), 255)
        if format == TextureFormat.rgba8:
            var px = Array[Int, 64](fill=0)
            for p in range(16):
                var s = Int(pattern >> UInt32(2 * p)) & 3
                for k in range(3):
                    px[4 * p + k] = c[4 * s + k]
                px[4 * p + 3] = c[4 * (Int(clear >> UInt32(2 * p)) & 3) + 3]
            _put_pixels(out, px, i % wide, i // wide, width, height)
            continue
        var at = 16 * i
        if format == TextureFormat.etc2:
            if len(alpha) == 0:
                tables.flat_alpha(255, out, at)
            else:
                var used = 0
                for p in range(16):
                    used |= 1 << (Int(clear >> UInt32(2 * p)) & 3)
                var key = (book.colours[clear_entry + 1] * 8 + book.colours[clear_entry + 3]) * 16 + used
                if eac[key] < 0:
                    eac[key] = tables.fit_alpha([c[3], c[7], c[11], c[15]], used)
                tables.put_alpha(eac[key], clear, out, at)
            _etc1(book, entry, pattern, out, at + 8)
            continue
        var count = Array[Int, 4](fill=0)  # pixels per step
        var count_alpha = Array[Int, 4](fill=0)
        for p in range(16):
            count[Int(pattern >> UInt32(2 * p)) & 3] += 1
            count_alpha[Int(clear >> UInt32(2 * p)) & 3] += 1
        var least = 255
        var most = 0
        for s in range(4):
            if count_alpha[s] > 0:
                least = min(least, c[4 * s + 3])
                most = max(most, c[4 * s + 3])
        var b = UastcBlock()
        var step = Int(pattern) & 3
        if least == most and count[step] == 16:
            b.mode = SOLID
            for k in range(3):
                b.solid[k] = c[4 * step + k]
            b.solid[3] = least
            if format == TextureFormat.astc:
                tables.to_astc(b, out, at)
            else:
                tables.to_bc7(b, out, at)
            continue
        var line = _Line()
        if least == 255:
            _fit_line(tables, c, count, 0, 3, 4, line)
            for p in range(16):
                b.weights[p] = line.index[Int(pattern >> UInt32(2 * p)) & 3]
            if format == TextureFormat.astc:
                b.mode = 0
                for k in range(3):
                    b.ends[2 * k] = close_rgb[line.ends[k]]
                    b.ends[2 * k + 1] = close_rgb[line.ends[4 + k]]
                tables.to_astc(b, out, at)
            else:
                tables.bc7_line(line.ends, 3, b.weights, out, at)
            continue
        # Alpha has its own pattern, so it gets its own indices: two bits for the colour, two for alpha.
        _fit_line(tables, c, count, 0, 3, 2, line)
        for p in range(16):
            b.weights[2 * p] = line.index[Int(pattern >> UInt32(2 * p)) & 3]
        line.off = 1 << 40
        _fit_line(tables, c, count_alpha, 3, 4, 2, line)
        for p in range(16):
            b.weights[2 * p + 1] = line.index[Int(clear >> UInt32(2 * p)) & 3]
        if format == TextureFormat.astc:
            b.mode = 11
            b.plane_channel = 3
            for k in range(4):
                b.ends[2 * k] = close_rgba[line.ends[k]]
                b.ends[2 * k + 1] = close_rgba[line.ends[4 + k]]
            tables.to_astc(b, out, at)
        else:
            tables.bc7_two_planes(line.ends, 3, b.weights, 1, out, at)
    return out^


def _etc1(book: Etc1sBook, entry: Int, pattern: UInt32, mut out: List[UInt8], at: Int):
    """The ETC1 block an ETC1S block is: both halves have the same colour and steps."""
    for k in range(3):
        out[at + k] = UInt8(book.colours[entry + k] << 3)
    var steps = book.colours[entry + 3]
    out[at + 3] = UInt8((steps << 5) | (steps << 2) | 2)
    var low = 0
    var high = 0
    for p in range(16):
        var s = Int(pattern >> UInt32(2 * p)) & 3
        var place = 4 * (p & 3) + (p >> 2)  # column by column
        high |= (1 if s < 2 else 0) << place
        low |= (1 if s == 0 or s == 3 else 0) << place
    out[at + 4] = UInt8(high >> 8)
    out[at + 5] = UInt8(high & 255)
    out[at + 6] = UInt8(low >> 8)
    out[at + 7] = UInt8(low & 255)


def parse_ktx2(d: List[UInt8]) raises -> Ktx2:
    """Check the whole file and unpack its blocks."""
    if not is_ktx2(d):
        raise _bad("not a .ktx2 file")
    var kind = _int(d, 12, 4)  # a VkFormat, 0 for Basis Universal
    var width = _int(d, 20, 4)
    var height = _int(d, 24, 4)
    var count = _int(d, 40, 4)
    var packing = _int(d, 44, 4)
    if width < 1 or height < 1 or width > MAX_SIDE or height > MAX_SIDE:
        raise _bad(String(width) + " x " + String(height) + " is not a picture (1 to " + String(MAX_SIDE) + " a side)")
    if _int(d, 28, 4) != 0 or _int(d, 32, 4) > 1 or _int(d, 36, 4) != 1:
        raise _bad("only one 2D picture is read: no volumes, arrays or cube maps")
    var most = 1
    while max(width, height) >> most > 0:
        most += 1
    if count < 1 or count > most:
        raise _bad(String(count) + " levels for " + String(width) + " x " + String(height) + " (1 to " + String(most) + ")")
    # The data format descriptor: its first block says what the samples are.
    var about = _int(d, 48, 4)
    if _int(d, 52, 4) < 44:
        raise _bad("no data format descriptor")
    var model = _int(d, about + 12, 4) & 255
    var samples = (_int(d, about + 8, 4) >> 16) // 16 - 1
    var channel = (_int(d, about + 28, 4) >> 24) & 15
    var out: Ktx2
    if kind == 0 and model == 166:
        out = Ktx2(width, height, channel == 3 or channel == 5, TextureFormat.rgba8, _Payload.uastc)
    elif kind == 0 and model == 163:
        out = Ktx2(width, height, samples > 1, TextureFormat.rgba8, _Payload.etc1s)
    elif kind == 145 or kind == 146:
        out = Ktx2(width, height, True, TextureFormat.bc7, _Payload.ready)
    elif kind == 151 or kind == 152:
        out = Ktx2(width, height, True, TextureFormat.etc2, _Payload.ready)
    elif kind == 157 or kind == 158:
        out = Ktx2(width, height, True, TextureFormat.astc, _Payload.ready)
    else:
        raise _bad("VkFormat " + String(kind) + " with colour model " + String(model) + " is not read (Basis Universal ETC1S or UASTC, BC7, ETC2 RGBA, ASTC 4x4)")
    if (packing == 1) != (out._payload == _Payload.etc1s) or packing > 2:
        raise _bad("supercompression " + String(packing) + " is not read here (none, Zstandard, or BasisLZ for ETC1S)")
    if out._payload == _Payload.etc1s:
        _read_etc1s(d, count, out)
        return out^
    for level in range(count):
        var at = _int(d, 80 + 24 * level, 8)
        var size = _int(d, 88 + 24 * level, 8)
        var want = blocks(max(width >> level, 1)) * blocks(max(height >> level, 1)) * 16
        if at > len(d) or size > len(d) - at:
            raise _bad("level " + String(level) + " runs past the end")
        if _int(d, 96 + 24 * level, 8) != want or (packing == 0 and size != want):
            raise _bad("level " + String(level) + " has the wrong size")
        if packing == 2:
            out._levels.append(zstd_decode(d, at, size, want))
            continue
        var raw = List[UInt8](length=want, fill=0)
        for k in range(want):
            raw[k] = d[at + k]
        out._levels.append(raw^)
    if out._payload == _Payload.uastc:
        # a block that cannot be read is found here, not when the texture is shown
        var tables = Uastc()
        for l in out._levels:
            for i in range(len(l) // 16):
                tables.check(l, 16 * i)
    return out^


def _read_etc1s(d: List[UInt8], count: Int, mut out: Ktx2) raises:
    var at = _int(d, 64, 8)
    var size = _int(d, 72, 8)
    var colours = _int(d, at, 2)
    var patterns = _int(d, at + 2, 2)
    var colour_size = _int(d, at + 4, 4)
    var pattern_size = _int(d, at + 8, 4)
    var table_size = _int(d, at + 12, 4)
    var books = at + 20 + 20 * count
    if at > len(d) or size > len(d) - at or 20 + 20 * count + colour_size + pattern_size + table_size + _int(d, at + 16, 4) > size:
        raise _bad("the codebooks run past the end")
    var book = Etc1sBook(d, colours, patterns, books, colour_size, pattern_size, table_size)
    for level in range(count):
        var start = _int(d, 80 + 24 * level, 8)
        var room = _int(d, 88 + 24 * level, 8)
        if start > len(d) or room > len(d) - start:
            raise _bad("level " + String(level) + " runs past the end")
        var info = at + 20 + 20 * level
        if _int(d, info, 4) & 2:
            raise _bad("a video is not read")
        var wide = blocks(max(out.width >> level, 1))
        var high = blocks(max(out.height >> level, 1))
        var both = Array[Int, 4](fill=0)  # where the colour blocks are and their size, then the alpha blocks
        for k in range(4):
            both[k] = _int(d, info + 4 + 4 * k, 4)
        if both[0] + both[1] > room or both[2] + both[3] > room or both[1] == 0 or (both[3] == 0) == out.has_alpha:
            raise _bad("the blocks of level " + String(level) + " are not in the file")
        out._colour.append(book.slice(d, start + both[0], both[1], wide, high))
        out._alpha.append(book.slice(d, start + both[2], both[3], wide, high) if out.has_alpha else List[Int]())
    out._book = book^
