"""What a load screen shows for a save slot without reading the save (issue #214): when it was written (the host's wall
clock), how long the run has been played, a summary the game writes (chapter, place), and a thumbnail.

The store (platform/save_store.mojo) keeps them beside the slot's two save files, in files of their own, so the save's
bytes and checksum do not depend on them:

    <key>.m0, <key>.m1   metadata, written to the same file number as the save it describes (the free one), so a write cut
                         off leaves the other copy whole, as with the save files
    <key>.t0, <key>.t1   the thumbnail, only when the save had one; read on its own (`SaveStore.begin_load_thumbnail`), so
                         listing ten slots reads ten pairs of small files and no pixels

Metadata file (little-endian), META_HEADER = 48 bytes, then the summary:

    magic u32 "LSMD" | format u16 | generation u64 | saved_at_ms u64 | play_ms u64 | thumb_w u16 | thumb_h u16 |
    thumb_hash u64 | summary_length u16 | ... summary (UTF-8) ... | checksum u64 (FNV-1a 64 of everything before it)

Thumbnail file: magic u32 "LSTH" | width u16 | height u16 | RGBA rows (width * 4 bytes each, no padding) |
checksum u64. `thumb_hash` in the metadata is that checksum, so a thumbnail from another write is seen as stale.

`generation` is the generation of the save the metadata was written with. A plain `SaveStore.save` writes no metadata, so a
slot saved that way after a `save_with_meta` lists the older metadata: compare `generation` with the load's if it matters.
Standard library only."""

# the same FNV-1a 64 and little-endian helpers as platform/save_store.mojo (which imports this module, so they are not
# imported from there)
comptime FNV_BASIS = UInt64(0xCBF29CE484222325)


def fnv1a64(data: List[UInt8], start: Int, end: Int, seed: UInt64) -> UInt64:
    var h = seed
    for i in range(start, end):
        h = (h ^ UInt64(data[i])) * UInt64(0x100000001B3)
    return h


def put_uint(mut out: List[UInt8], v: UInt64, bytes: Int):
    for k in range(bytes):
        out.append(UInt8((v >> UInt64(8 * k)) & 0xFF))


def get_uint(data: List[UInt8], pos: Int, bytes: Int) -> UInt64:
    var v = UInt64(0)
    for k in range(bytes):
        v |= UInt64(data[pos + k]) << UInt64(8 * k)
    return v

comptime META_MAGIC = 0x444D534C  # "LSMD"
comptime THUMB_MAGIC = 0x4854534C  # "LSTH"
comptime META_FORMAT: Int = 1
comptime META_HEADER: Int = 48
comptime MAX_SUMMARY: Int = 1024  # bytes of summary kept; a longer one is cut at a character boundary
comptime THUMB_W: Int = 320  # the host's default thumbnail size (16:9)
comptime THUMB_H: Int = 180


struct SlotMeta(Copyable, Movable):
    """One slot's metadata. `present` is False for a slot written without metadata (an older build's save, or `save`)."""

    var present: Bool
    var generation: Int
    var saved_at_ms: Int  # Unix time in ms from the host's clock; 0 = the host gave none
    var play_ms: Int  # total play time of the run
    var summary: String
    var thumb_w: Int  # 0 = no thumbnail
    var thumb_h: Int
    var thumb_hash: UInt64

    def __init__(out self):
        self.present = False
        self.generation = 0
        self.saved_at_ms = 0
        self.play_ms = 0
        self.summary = String()
        self.thumb_w = 0
        self.thumb_h = 0
        self.thumb_hash = 0

    def __init__(out self, saved_at_ms: Int, play_ms: Int, summary: String):
        self = Self()
        self.present = True
        self.saved_at_ms = saved_at_ms
        self.play_ms = play_ms
        self.summary = summary


def _cut_utf8(s: String, max_bytes: Int) -> List[UInt8]:
    var b = s.as_bytes()
    var n = min(len(b), max_bytes)
    # step back over continuation bytes (10xxxxxx) so no character is split
    while n > 0 and n < len(b) and (Int(b[n]) & 0xC0) == 0x80:
        n -= 1
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(b[i])
    return out^


def encode_meta(m: SlotMeta) -> List[UInt8]:
    var summary = _cut_utf8(m.summary, MAX_SUMMARY)
    var out = List[UInt8](capacity=META_HEADER + len(summary) + 8)
    put_uint(out, UInt64(META_MAGIC), 4)
    put_uint(out, UInt64(META_FORMAT), 2)
    put_uint(out, UInt64(m.generation), 8)
    put_uint(out, UInt64(max(m.saved_at_ms, 0)), 8)
    put_uint(out, UInt64(max(m.play_ms, 0)), 8)
    put_uint(out, UInt64(m.thumb_w), 2)
    put_uint(out, UInt64(m.thumb_h), 2)
    put_uint(out, m.thumb_hash, 8)
    put_uint(out, UInt64(len(summary)), 2)
    # 44 bytes so far; 4 reserved bytes make the header 48
    put_uint(out, 0, 4)
    out.extend(summary^)
    put_uint(out, fnv1a64(out, 0, len(out), FNV_BASIS), 8)
    return out^


def decode_meta(data: List[UInt8]) -> SlotMeta:
    """A valid file gives `present` True; a damaged, foreign or newer-format file gives an empty SlotMeta (the slot lists
    as having no metadata, the save itself is not affected)."""
    var m = SlotMeta()
    if len(data) < META_HEADER + 8 or get_uint(data, 0, 4) != UInt64(META_MAGIC):
        return m^
    var n = Int(get_uint(data, 42, 2))
    if len(data) != META_HEADER + n + 8:
        return m^
    if fnv1a64(data, 0, len(data) - 8, FNV_BASIS) != get_uint(data, len(data) - 8, 8):
        return m^
    if Int(get_uint(data, 4, 2)) > META_FORMAT:
        return m^
    m.present = True
    m.generation = Int(get_uint(data, 6, 8))
    m.saved_at_ms = Int(get_uint(data, 14, 8))
    m.play_ms = Int(get_uint(data, 22, 8))
    m.thumb_w = Int(get_uint(data, 30, 2))
    m.thumb_h = Int(get_uint(data, 32, 2))
    m.thumb_hash = get_uint(data, 34, 8)
    var s = List[UInt8](capacity=n)
    for i in range(n):
        s.append(data[META_HEADER + i])
    m.summary = String(unsafe_from_utf8=s)
    return m^


def encode_thumb(rgba: List[UInt8], width: Int, height: Int) raises -> List[UInt8]:
    if width < 1 or height < 1 or width > 0xFFFF or height > 0xFFFF or len(rgba) != width * height * 4:
        raise Error(String("thumbnail must be width * height * 4 RGBA bytes"))
    var out = List[UInt8](capacity=8 + len(rgba) + 8)
    put_uint(out, UInt64(THUMB_MAGIC), 4)
    put_uint(out, UInt64(width), 2)
    put_uint(out, UInt64(height), 2)
    out.extend(rgba.copy())
    put_uint(out, fnv1a64(out, 0, len(out), FNV_BASIS), 8)
    return out^


def thumb_hash(file: List[UInt8]) -> UInt64:
    """The checksum stored at the end of a thumbnail file (what SlotMeta.thumb_hash names); 0 if it is too short."""
    if len(file) < 16:
        return 0
    return get_uint(file, len(file) - 8, 8)


def decode_thumb(data: List[UInt8], want_hash: UInt64) -> List[UInt8]:
    """The RGBA rows of a valid thumbnail file whose checksum is `want_hash`; empty for anything else."""
    if len(data) < 16 or get_uint(data, 0, 4) != UInt64(THUMB_MAGIC):
        return List[UInt8]()
    var w = Int(get_uint(data, 4, 2))
    var h = Int(get_uint(data, 6, 2))
    if len(data) != 8 + w * h * 4 + 8:
        return List[UInt8]()
    var sum = fnv1a64(data, 0, len(data) - 8, FNV_BASIS)
    if sum != get_uint(data, len(data) - 8, 8) or sum != want_hash:
        return List[UInt8]()
    var out = List[UInt8](capacity=w * h * 4)
    for i in range(8, len(data) - 8):
        out.append(data[i])
    return out^


def make_thumbnail(ptr: UInt64, width: Int, height: Int, pitch: Int, bgra: Bool, tw: Int, th: Int) -> List[UInt8]:
    """Shrink a frame (`height` rows `pitch` bytes apart at `ptr`, 4 bytes a pixel, as a GPU readback gives them) to
    `tw` x `th` RGBA by averaging each target pixel's source box. The frame is cropped to the target's aspect ratio around
    its centre first, so a 4:3 window gives a 16:9 thumbnail without stretching. `bgra` swaps the first and third byte
    (a BGRA8 surface). Alpha is written as 255."""
    var out = List[UInt8](length=tw * th * 4, fill=0)
    if width < 1 or height < 1 or tw < 1 or th < 1 or ptr == 0:
        return out^
    var p = Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(ptr))
    # crop: the largest box with tw:th inside width:height
    var cw = width
    var ch = height
    if width * th > height * tw:
        cw = height * tw // th
    else:
        ch = width * th // tw
    var x0 = (width - cw) // 2
    var y0 = (height - ch) // 2
    var r_off = 2 if bgra else 0
    var b_off = 0 if bgra else 2
    for ty in range(th):
        var sy0 = y0 + ty * ch // th
        var sy1 = max(y0 + (ty + 1) * ch // th, sy0 + 1)
        for tx in range(tw):
            var sx0 = x0 + tx * cw // tw
            var sx1 = max(x0 + (tx + 1) * cw // tw, sx0 + 1)
            var r = 0
            var g = 0
            var b = 0
            for sy in range(sy0, sy1):
                var row = sy * pitch
                for sx in range(sx0, sx1):
                    var o = row + sx * 4
                    r += Int(p.unsafe_offset(o + r_off)[])
                    g += Int(p.unsafe_offset(o + 1)[])
                    b += Int(p.unsafe_offset(o + b_off)[])
            var n = (sy1 - sy0) * (sx1 - sx0)
            var d = (ty * tw + tx) * 4
            out[d] = UInt8((r + n // 2) // n)
            out[d + 1] = UInt8((g + n // 2) // n)
            out[d + 2] = UInt8((b + n // 2) // n)
            out[d + 3] = 255
    return out^
