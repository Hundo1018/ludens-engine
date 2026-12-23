"""A sprite atlas (#191): one RGBA8 page, the pixel rectangle and pivot of every frame, and named animations.

The file is `.latlas` v1 (or v2 with a normal map page), written by `scripts/assets/pack_atlas.py` (the same inputs give the same bytes). Nothing here
reads a file: callers pass the bytes, so the same code runs natively and in the wasm64 module.

Format (little-endian, no padding except before the page):

    magic b"LATL", u32 version (1, or 2 with a normal map), u32 page width, u32 page height, u32 frame count, u32 animation count
    each frame:      u32 name length, name (UTF-8), i32 x, y, w, h (pixels in the page, y down),
                     i32 pivot x, pivot y (pixels from the frame's top-left), u32 duration in ms
    each animation:  u32 name length, name, u32 mode (AnimMode.loop, AnimMode.once, AnimMode.ping_pong), u32 n, n x u32 frame index
    the page:        starts on a 16-byte boundary, width * height * 4 bytes of RGBA8, rows top to bottom
    v2 only:         the normal map page, width * height * 4 bytes right after the page: r, g, b = the surface normal
                     * 0.5 + 0.5 (x right, y up, z out of the page, as image-space normal maps are drawn), a unused;
                     frames packed without a normal map hold (128, 128, 255)

Frame names: an image packed alone is named after its file stem; a cell of a sprite sheet is `<stem>/<index>`, row by
row. A frame's duration is the time it shows in a flipbook (`game/flipbook.mojo`)."""


enum AnimMode(Equatable, ImplicitlyCopyable, Writable):
    """How a flipbook runs through its frames; `code()` is the number in a .latlas file."""

    case loop  # 0 1 2 0 1 2 ...
    case once  # 0 1 2 2 2 ...
    case ping_pong  # 0 1 2 1 0 1 2 ...

    def code(self) -> Int:
        match self:
            case .loop:
                return 0
            case .once:
                return 1
            case .ping_pong:
                return 2

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .loop
            case 1:
                return .once
            case 2:
                return .ping_pong
            case _:
                raise Error(String("animation mode ", code))


comptime LATLAS_VERSION = 1
comptime LATLAS_VERSION_NORMALS = 2


@fieldwise_init
struct AtlasFrame(Copyable, ImplicitlyCopyable, Movable):
    """One frame: its rectangle in the page and its pivot, in pixels (y down), and how long it shows."""

    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var pivot_x: Int  # from the frame's left edge
    var pivot_y: Int  # from the frame's top edge
    var duration_ms: Int


struct AtlasAnim(Copyable, Movable):
    var name: String
    var mode: AnimMode
    var frames: List[Int]

    def __init__(out self, var name: String, mode: AnimMode, var frames: List[Int]):
        self.name = name^
        self.mode = mode
        self.frames = frames^


struct SpriteAtlas(Copyable, Movable):
    var width: Int
    var height: Int
    var names: List[String]
    var frames: List[AtlasFrame]
    var anims: List[AtlasAnim]
    var pixels: List[UInt8]  # RGBA8, width * height * 4
    var linear: Bool  # smooth art: the HUD samples it filtered (`GameMode.hud_images`); False, the default, keeps pixel art sharp
    var normals: List[UInt8]  # the normal map page, width * height * 4, or empty: no normal map

    def __init__(out self, width: Int, height: Int):
        self.width = width
        self.height = height
        self.names = List[String]()
        self.frames = List[AtlasFrame]()
        self.anims = List[AtlasAnim]()
        self.pixels = List[UInt8](length=width * height * 4, fill=0)
        self.normals = List[UInt8]()
        self.linear = False

    def has_normals(self) -> Bool:
        return len(self.normals) == len(self.pixels) and len(self.normals) > 0

    def add_frame(mut self, var name: String, f: AtlasFrame) -> Int:
        """Appends a frame (for atlases built in code, as the tests do); returns its index."""
        self.names.append(name^)
        self.frames.append(f)
        return len(self.frames) - 1

    def frame_index(self, name: String) raises -> Int:
        for i in range(len(self.names)):
            if self.names[i] == name:
                return i
        raise Error("atlas: no frame named '" + name + "'")

    def anim_index(self, name: String) raises -> Int:
        for i in range(len(self.anims)):
            if self.anims[i].name == name:
                return i
        raise Error("atlas: no animation named '" + name + "'")

    def uv(self, frame: Int) -> Tuple[Float32, Float32, Float32, Float32]:
        """(u0, v0, u1, v1) of a frame, v down, at the texel edges (the packer leaves a border of repeated edge texels
        around every frame, so linear filtering at the edge does not read a neighbour)."""
        var f = self.frames[frame]
        var iw = 1.0 / Float32(self.width)
        var ih = 1.0 / Float32(self.height)
        return (Float32(f.x) * iw, Float32(f.y) * ih, Float32(f.x + f.w) * iw, Float32(f.y + f.h) * ih)


def _u32(b: List[UInt8], off: Int) raises -> Int:
    if off + 4 > len(b):
        raise Error("latlas: read past the end")
    return Int(UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24))


def _i32(b: List[UInt8], off: Int) raises -> Int:
    var u = _u32(b, off)
    return u - 4294967296 if u >= 2147483648 else u


def _name(b: List[UInt8], mut pos: Int) raises -> String:
    var n = _u32(b, pos)
    pos += 4
    if pos + n > len(b):
        raise Error("latlas: a name runs past the end")
    var s = String()
    for i in range(n):
        s += chr(Int(b[pos + i]))  # names are ASCII in practice; the packer rejects others
    pos += n
    return s^


def parse_latlas(b: List[UInt8]) raises -> SpriteAtlas:
    """The atlas in a `.latlas` v1 or v2 file. Raises on a bad magic, version, a frame outside the page or a truncated
    file."""
    if len(b) < 24 or b[0] != UInt8(76) or b[1] != UInt8(65) or b[2] != UInt8(84) or b[3] != UInt8(76):
        raise Error("latlas: bad magic (want LATL)")
    var ver = _u32(b, 4)
    if ver != LATLAS_VERSION and ver != LATLAS_VERSION_NORMALS:
        raise Error("latlas: version " + String(ver) + ", this reader knows 1 and 2")
    var w = _u32(b, 8)
    var h = _u32(b, 12)
    var nf = _u32(b, 16)
    var na = _u32(b, 20)
    var atlas = SpriteAtlas(0, 0)
    atlas.width = w
    atlas.height = h
    var pos = 24
    for _ in range(nf):
        var name = _name(b, pos)
        var f = AtlasFrame(_i32(b, pos), _i32(b, pos + 4), _i32(b, pos + 8), _i32(b, pos + 12), _i32(b, pos + 16), _i32(b, pos + 20), _u32(b, pos + 24))
        pos += 28
        if f.x < 0 or f.y < 0 or f.w <= 0 or f.h <= 0 or f.x + f.w > w or f.y + f.h > h:
            raise Error("latlas: frame '" + name + "' lies outside the page")
        _ = atlas.add_frame(name^, f)
    for _ in range(na):
        var name = _name(b, pos)
        var mode = _u32(b, pos)
        var n = _u32(b, pos + 4)
        pos += 8
        var fr = List[Int]()
        for i in range(n):
            var k = _u32(b, pos + 4 * i)
            if k >= nf:
                raise Error("latlas: animation '" + name + "' names frame " + String(k) + " of " + String(nf))
            fr.append(k)
        pos += 4 * n
        if mode > AnimMode.ping_pong.code() or n == 0:
            raise Error("latlas: animation '" + name + "' has mode " + String(mode) + " and " + String(n) + " frames")
        atlas.anims.append(AtlasAnim(name^, AnimMode.from_code(mode), fr^))
    pos = (pos + 15) & ~15
    var nbytes = w * h * 4
    var pages = 2 if ver == LATLAS_VERSION_NORMALS else 1
    if pos + pages * nbytes != len(b):
        raise Error("latlas: the pages have " + String(len(b) - pos) + " bytes, want " + String(pages * nbytes))
    atlas.pixels = List[UInt8](length=nbytes, fill=0)
    for i in range(nbytes):
        atlas.pixels[i] = b[pos + i]
    if pages == 2:
        atlas.normals = List[UInt8](length=nbytes, fill=0)
        for i in range(nbytes):
            atlas.normals[i] = b[pos + nbytes + i]
    return atlas^
