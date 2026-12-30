"""Pictures brighter than white: the Radiance `.hdr` (RGBE) reader (#313).

Every pixel is four bytes, three mantissas and one exponent they share: channel = mantissa * 2^(exponent - 136), 0 where
the exponent is 0. The scanlines come in three forms, all read here: plain, the old run lengths (a pixel 1 1 1 n repeats
the one before n times, a second one in a row counts n * 256) and the new ones (2 2 and the width, then each of the four
bytes of the line apart). `EXPOSURE=` lines in the header multiply up and are divided out, so the result is the scene's
own light; a picture stored bottom-up or right-to-left is turned to row 0 at the top, column 0 at the left."""
from std.math import isfinite

comptime MAX_HDR_SIDE = 16384
comptime MAX_HDR_PIXELS = 8192 * 4096  # an 8K panorama: 400 MB as floats


struct HdrImage(Copyable, Movable):
    var width: Int
    var height: Int
    var rgb: List[Float32]  # linear, 3 a pixel, row 0 at the top

    def __init__(out self, width: Int, height: Int, var rgb: List[Float32]):
        self.width = width
        self.height = height
        self.rgb = rgb^


def _line(b: List[UInt8], mut pos: Int) raises -> String:
    var from_ = pos
    while pos < len(b) and b[pos] != UInt8(10):
        pos += 1
        if pos - from_ > 4096:
            raise Error("hdr: a header line of more than 4096 bytes")
    if pos >= len(b):
        raise Error("hdr: the header does not end")
    var out = String(from_utf8_lossy=Span(b)[from_:pos])
    pos += 1
    return String(out.strip())


def _side(word: String) raises -> Int:
    var n: Int
    try:
        n = Int(word)
    except:
        raise Error("hdr: `" + word + "` is not a size")
    if n < 1 or n > MAX_HDR_SIDE:
        raise Error("hdr: a side of " + word + " pixels (1 .. " + String(MAX_HDR_SIDE) + ")")
    return n


def _scanline(b: List[UInt8], mut pos: Int, width: Int, mut line: List[UInt8]) raises:
    """The next `width` pixels as r g b e bytes."""
    if width >= 8 and width < 32768 and pos + 4 <= len(b) and b[pos] == UInt8(2) and b[pos + 1] == UInt8(2) and b[pos + 2] < UInt8(128):
        if (Int(b[pos + 2]) << 8 | Int(b[pos + 3])) != width:
            raise Error("hdr: a scanline of another width")
        pos += 4
        for c in range(4):
            var x = 0
            while x < width:
                if pos >= len(b):
                    raise Error("hdr: the picture ends early")
                var n = Int(b[pos])
                pos += 1
                var run = n > 128
                if run:
                    n -= 128
                if n == 0 or x + n > width:
                    raise Error("hdr: a run past the end of its line")
                if pos + (1 if run else n) > len(b):
                    raise Error("hdr: the picture ends early")
                for k in range(n):
                    line[(x + k) * 4 + c] = b[pos if run else pos + k]
                pos += 1 if run else n
                x += n
        return
    var x = 0
    var shift = 0
    while x < width:
        if pos + 4 > len(b):
            raise Error("hdr: the picture ends early")
        if b[pos] == UInt8(1) and b[pos + 1] == UInt8(1) and b[pos + 2] == UInt8(1):
            var n = Int(b[pos + 3]) << shift
            if x == 0 or shift > 16 or x + n > width:
                raise Error("hdr: a run past the end of its line")
            for k in range(n):
                for c in range(4):
                    line[(x + k) * 4 + c] = line[(x - 1) * 4 + c]
            x += n
            shift += 8
        else:
            for c in range(4):
                line[x * 4 + c] = b[pos + c]
            x += 1
            shift = 0
        pos += 4


def read_hdr(b: List[UInt8]) raises -> HdrImage:
    if len(b) < 11 or b[0] != UInt8(35) or b[1] != UInt8(63):
        raise Error("hdr: bad magic (want #?RADIANCE)")
    var pos = 0
    _ = _line(b, pos)
    var exposure = 1.0
    while True:
        var l = _line(b, pos)
        if l.byte_length() == 0:
            break
        if l.startswith("FORMAT=") and l != "FORMAT=32-bit_rle_rgbe":
            raise Error("hdr: " + l + " is not read (only 32-bit_rle_rgbe)")
        if l.startswith("EXPOSURE="):
            var e: Float64
            try:
                e = Float64(String(l[byte=9:].strip()))
            except:
                raise Error("hdr: " + l + " is not a number")
            exposure *= e
            if not (exposure > 0.0) or not isfinite(exposure):
                raise Error("hdr: an exposure is above 0")
    var words = List[String]()
    for w in _line(b, pos).split():
        words.append(String(w))
    if len(words) != 4 or not (words[0] == "-Y" or words[0] == "+Y") or not (words[2] == "+X" or words[2] == "-X"):
        raise Error("hdr: the size line is `-Y <height> +X <width>` (a picture stored by columns is not read)")
    var h = _side(words[1])
    var w = _side(words[3])
    if w * h > MAX_HDR_PIXELS:
        raise Error("hdr: " + String(w) + " x " + String(h) + " is more than 8192 x 4096")
    if len(b) - pos < h * (8 if w > 1 else 4):  # the shortest line there is: refused before the memory is taken
        raise Error("hdr: the picture ends early")
    var scale = List[Float32](length=256, fill=0.0)
    for e in range(1, 256):
        scale[e] = Float32((2.0 ** Float64(e - 136)) / exposure)
    var rgb = List[Float32](length=w * h * 3, fill=0.0)
    var line = List[UInt8](length=w * 4, fill=0)
    for y in range(h):
        _scanline(b, pos, w, line)
        var row = y if words[0] == "-Y" else h - 1 - y
        for x in range(w):
            var at = (row * w + (x if words[2] == "+X" else w - 1 - x)) * 3
            var k = scale[Int(line[x * 4 + 3])]
            for c in range(3):
                var v = Float32(Int(line[x * 4 + c])) * k
                rgb[at + c] = v if isfinite(v) else Float32(3.4e38)
    return HdrImage(w, h, rgb^)
