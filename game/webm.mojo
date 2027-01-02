"""The video track of a WebM file, read from front to back as its bytes arrive (ludens-engine #142).

WebM is Matroska with a few codecs: nested elements, each an id, a size and a body. `WebmReader.feed` takes the next bytes of the
file, in pieces of any size, and leaves the compressed pictures they complete in `packets`; what belongs to no complete element yet
is kept. `finish` says that the file is over. Only what playing needs is read: the codec, the picture size, the colour matrix, the
length and the blocks of the first video track. Everything else (sound, subtitles, indexes, attachments) is skipped without being
held, so a packet costs the memory of its own bytes.

Taken: VP8 and VP9 with 8 bits and 4:2:0 colour, the formats every target decodes. Whether a picture stands alone (`key`) is read
from the picture itself, because files mark it in two different ways. A file that breaks the format raises with what is wrong; what
was read before stays in `packets`.

Standard library only."""
from std.math import isfinite
from std.memory import bitcast

comptime MAX_PACKET = 16 * 1024 * 1024  # a compressed picture, or a track's description, larger than this is refused
comptime MAX_SIDE = 4096  # pixels

comptime EBML = 0x1A45DFA3
comptime SEGMENT = 0x18538067
comptime INFO = 0x1549A966
comptime TIMESTAMP_SCALE = 0x2AD7B1
comptime DURATION = 0x4489
comptime TRACKS = 0x1654AE6B
comptime TRACK = 0xAE
comptime TRACK_NUMBER = 0xD7
comptime TRACK_TYPE = 0x83
comptime CODEC_ID = 0x86
comptime ENCODINGS = 0x6D80
comptime VIDEO = 0xE0
comptime PIXEL_WIDTH = 0xB0
comptime PIXEL_HEIGHT = 0xBA
comptime COLOUR = 0x55B0
comptime MATRIX = 0x55B1
comptime RANGE = 0x55B9
comptime CLUSTER = 0x1F43B675
comptime CLUSTER_TIME = 0xE7
comptime SIMPLE_BLOCK = 0xA3
comptime BLOCK_GROUP = 0xA0
comptime BLOCK = 0xA1


enum VideoCodec(Equatable, ImplicitlyCopyable, Writable):
    case vp8
    case vp9

    def code(self) -> Int:
        """The number the hosts know it by (`os_video_open`)."""
        return 8 if self == .vp8 else 9


@fieldwise_init
struct VideoPacket(Copyable, Movable):
    """One compressed picture."""

    var time_us: Int  # when it is shown, from the start of the file
    var key: Bool  # it can be decoded without the pictures before it
    var bytes: List[UInt8]


@fieldwise_init
struct _Head(Copyable, ImplicitlyCopyable, Movable):
    var id: Int
    var size: Int  # -1: not known, which the format allows for a segment and a cluster
    var length: Int  # bytes of the id and the size themselves


def _vint(data: Span[UInt8, _], at: Int, keep_marker: Bool) raises -> Tuple[Int, Int]:
    """A number whose first byte says how long it is: (value, length); length 0: its end is not here yet."""
    if at >= len(data):
        return (0, 0)
    var first = Int(data[at])
    var n = 1
    while n <= 8 and not first & (0x80 >> (n - 1)):
        n += 1
    if n > 8 or (keep_marker and n > 4):
        raise Error("WebM: no element starts where one should")
    if at + n > len(data):
        return (0, 0)
    var v = first if keep_marker else first & (0xFF >> n)
    var ones = v == (0xFF >> n)
    for i in range(1, n):
        v = (v << 8) | Int(data[at + i])
        ones = ones and data[at + i] == 0xFF
    return (-1 if ones and not keep_marker else v, n)


def _head(data: Span[UInt8, _], at: Int) raises -> Optional[_Head]:
    """The element at `at`; None: its id and size are not whole yet."""
    var id = _vint(data, at, True)
    if id[1] == 0:
        return None
    var size = _vint(data, at + id[1], False)
    if size[1] == 0:
        return None
    return _Head(id[0], size[0], id[1] + size[1])


def _uint(data: Span[UInt8, _]) raises -> Int:
    if len(data) > 8:
        raise Error("WebM: a number of " + String(len(data)) + " bytes")
    var v = UInt64(0)
    for b in data:
        v = (v << 8) | UInt64(b)
    if v > UInt64(Int.MAX):
        raise Error("WebM: a number out of range")
    return Int(v)


def _float(data: Span[UInt8, _]) raises -> Float64:
    if len(data) == 0:
        return 0
    if len(data) != 4 and len(data) != 8:
        raise Error("WebM: a fraction of " + String(len(data)) + " bytes")
    var v = UInt64(0)
    for b in data:
        v = (v << 8) | UInt64(b)
    return Float64(bitcast[DType.float32](UInt32(v))) if len(data) == 4 else bitcast[DType.float64](v)


def is_key(codec: VideoCodec, data: Span[UInt8, _]) raises -> Bool:
    """Whether a compressed picture stands alone. Raises for a VP9 profile other than 0 (more than 8 bits, or not 4:2:0)."""
    if len(data) == 0:
        raise Error("WebM: an empty picture")
    var b = Int(data[0])
    if codec == .vp8:
        return b & 1 == 0
    if b >> 6 != 2:
        raise Error("WebM: not a VP9 picture")
    if b & 0x30:
        raise Error("only 8-bit 4:2:0 VP9 can be played (profile 0): encode it with -pix_fmt yuv420p")
    return b & 0x0C == 0  # neither a repeated picture nor one built on others


struct WebmReader(Movable):
    var codec: VideoCodec
    var width: Int
    var height: Int
    var bt709: Bool  # the colour matrix: BT.709, else BT.601
    var full_range: Bool  # 0 .. 255, else 16 .. 235
    var length_us: Int  # from the file's header until `finish`, then at least to the end of the last picture
    var ready: Bool  # the track is known: the fields above hold
    var done: Bool
    var packets: List[VideoPacket]  # complete ones; the caller takes them
    var _buf: List[UInt8]
    var _at: Int  # the first byte of `_buf` not read yet
    var _skip: Int  # bytes still to come that are not wanted
    var _begun: Bool
    var _scale: Int  # nanoseconds of one tick
    var _duration: Float64  # ticks
    var _track: Int
    var _cluster: Int  # the time of the open cluster, in ticks; -1: none yet
    var _last_us: Int
    var _gap_us: Int  # between the last two pictures

    def __init__(out self):
        self.codec = .vp9
        self.width = 0
        self.height = 0
        self.bt709 = True
        self.full_range = False
        self.length_us = 0
        self.ready = False
        self.done = False
        self.packets = List[VideoPacket]()
        self._buf = List[UInt8]()
        self._at = 0
        self._skip = 0
        self._begun = False
        self._scale = 1_000_000
        self._duration = 0
        self._track = -1
        self._cluster = -1
        self._last_us = -1
        self._gap_us = 0

    def held_bytes(self) -> Int:
        """Bytes kept for elements that are not whole yet."""
        return len(self._buf) - self._at

    def feed(mut self, data: Span[UInt8, _]) raises:
        """The next bytes of the file."""
        if self.done:
            raise Error("WebM: bytes after the end")
        var drop = min(self._skip, len(data))
        self._skip -= drop
        if self._at > 0:
            var rest = List[UInt8](capacity=self.held_bytes() + len(data) - drop)
            rest.extend(Span(self._buf)[self._at:])
            self._buf = rest^
            self._at = 0
        self._buf.extend(data[drop:])
        while self._element():
            pass

    def finish(mut self) raises:
        """The file has no more bytes. Raises when it stops inside an element, or had no video."""
        self.done = True
        if self._last_us >= 0:
            self.length_us = max(self.length_us, self._last_us + max(self._gap_us, 1))
        if self._skip > 0 or self.held_bytes() > 0:
            raise Error("WebM: the file ends too early")
        if not self.ready:
            raise Error("WebM: no video in it")
        if self._last_us < 0:
            raise Error("WebM: no picture in it")

    def _element(mut self) raises -> Bool:
        """Read the element at `_at`. False: more bytes are needed."""
        var found = _head(Span(self._buf), self._at)
        if not found:
            return False
        var h = found.value()
        if not self._begun:
            if h.id != EBML:
                raise Error("not a WebM file")
            self._begun = True
        if h.id == SEGMENT or h.id == INFO or h.id == TRACKS or h.id == CLUSTER or h.id == BLOCK_GROUP:
            self._at += h.length  # what is inside follows as if it stood here
            if h.id == CLUSTER:
                self._cluster = -1
            return True
        if h.size < 0:
            raise Error("WebM: an element without a size")
        var block = h.id == SIMPLE_BLOCK or h.id == BLOCK
        var wanted = block or h.id == TRACK or h.id == TIMESTAMP_SCALE or h.id == DURATION or h.id == CLUSTER_TIME
        if block and wanted:  # another track's block is skipped as soon as its number is here
            var number = _vint(Span(self._buf), self._at + h.length, False)
            if number[1] == 0 and h.size > 0:
                return False
            wanted = number[0] == self._track
            if self._track < 0:
                raise Error("WebM: a picture before the tracks")
        if not wanted:
            var here = min(h.size, self.held_bytes() - h.length)
            self._at += h.length + here
            self._skip = h.size - here
            return self._skip == 0
        if h.size > MAX_PACKET:
            raise Error("WebM: an element of " + String(h.size) + " bytes, at most " + String(MAX_PACKET) + " can be read")
        if self.held_bytes() < h.length + h.size:
            return False
        var body = List[UInt8](capacity=h.size)
        body.extend(Span(self._buf)[self._at + h.length : self._at + h.length + h.size])
        self._at += h.length + h.size
        if block:
            self._block(body)
        elif h.id == TRACK:
            self._read_track(body)
        elif h.id == TIMESTAMP_SCALE:
            self._scale = _uint(Span(body))
            if self._scale < 1 or self._scale > 1_000_000_000:
                raise Error("WebM: a tick of " + String(self._scale) + " ns")
        elif h.id == DURATION:
            self._duration = _float(Span(body))
        else:
            self._cluster = _uint(Span(body))
        if self._duration > 0 and isfinite(self._duration) and self._duration < 1e15:  # the scale may come after it
            self.length_us = Int(min(self._duration * Float64(self._scale) / 1000.0, 1e15))
        return True

    def _read_track(mut self, body: List[UInt8]) raises:
        if self.ready:
            return  # the first video track is the one that plays
        var number = -1
        var type = 0
        var codec = String()
        var encoded = False
        var w = 0
        var h = 0
        var matrix = 2  # not said
        var wide = 0
        # the Video and Colour elements are opened in place, so one loop sees everything
        var at = 0
        while at < len(body):
            var found = _head(Span(body), at)
            if not found:
                raise Error("WebM: a broken track")
            var e = found.value()
            at += e.length
            if e.id == VIDEO or e.id == COLOUR:
                continue
            if e.size < 0 or e.size > len(body) - at:
                raise Error("WebM: a broken track")
            var part = Span(body)[at : at + e.size]
            at += e.size
            if e.id == TRACK_NUMBER:
                number = _uint(part)
            elif e.id == TRACK_TYPE:
                type = _uint(part)
            elif e.id == CODEC_ID:
                codec = String(from_utf8_lossy=part)
            elif e.id == ENCODINGS:
                encoded = True
            elif e.id == PIXEL_WIDTH:
                w = _uint(part)
            elif e.id == PIXEL_HEIGHT:
                h = _uint(part)
            elif e.id == MATRIX:
                matrix = _uint(part)
            elif e.id == RANGE:
                wide = _uint(part)
        if type != 1:
            return
        if codec == "V_VP8":
            self.codec = .vp8
        elif codec == "V_VP9":
            self.codec = .vp9
        else:
            raise Error("its pictures are " + codec + ", only V_VP8 and V_VP9 can be played")
        if encoded:
            raise Error("WebM: its pictures are packed a second time, which cannot be read")
        if number < 1 or w < 1 or h < 1 or w > MAX_SIDE or h > MAX_SIDE:
            raise Error("WebM: pictures of " + String(w) + " x " + String(h) + ", at most " + String(MAX_SIDE) + " a side can be played")
        self._track = number
        self.width = w
        self.height = h
        # a file that does not say: high definition is BT.709 and the rest BT.601, as players take it
        self.bt709 = matrix == 1 or (matrix == 2 and h >= 720)
        self.full_range = wide == 2
        self.ready = True

    def _block(mut self, body: List[UInt8]) raises:
        var at = _vint(Span(body), 0, False)[1]
        if at == 0 or len(body) < at + 3:
            raise Error("WebM: a broken picture")
        if self._cluster < 0:
            raise Error("WebM: a picture before its cluster's time")
        var ticks = (Int(body[at]) << 8) | Int(body[at + 1])
        if ticks >= 0x8000:
            ticks -= 0x10000
        if Int(body[at + 2]) & 6:
            raise Error("WebM: several pictures in one block")
        ticks += self._cluster
        if ticks < 0 or ticks > 1_000_000_000_000_000_000 // self._scale:
            raise Error("WebM: a picture at an impossible time")
        var us = ticks * self._scale // 1000
        if us < self._last_us:
            raise Error("WebM: its pictures are out of order")
        var data = List[UInt8](capacity=len(body) - at - 3)
        data.extend(Span(body)[at + 3 :])
        var key = is_key(self.codec, Span(data))
        if self._last_us < 0 and not key:
            raise Error("WebM: its first picture needs one before it")
        if self._last_us >= 0:
            self._gap_us = us - self._last_us
        self._last_us = us
        self.packets.append(VideoPacket(us, key, data^))
