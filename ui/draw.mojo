"""The draw list: what the widgets produce and a renderer consumes (ludens-engine #17).

A flat list of commands (fill a rectangle, stroke one, draw a text run, draw an image or a nine-slice panel from the
host's image atlas (#210, ui/image.mojo), push / pop a clip). It holds no GPU object
and no font, so the widgets can be tested without a device and the same list can be drawn by wgpu, by a software
rasterizer or compared as a hash. `DrawList.hash()` is over every field of every command in order: two frames that
draw the same thing hash the same, and any change (a colour, a position, a character) changes it."""
from ui.geom import Insets, Rect

comptime CMD_FILL = 0
comptime CMD_STROKE = 1
comptime CMD_TEXT = 2
comptime CMD_CLIP_PUSH = 3
comptime CMD_CLIP_POP = 4
comptime CMD_IMAGE = 5  # an image of the host's ImageAtlas (ui/image.mojo), or part of one
comptime CMD_NINE = 6  # a nine-slice panel from an image


@fieldwise_init
struct Color(Copyable, ImplicitlyCopyable, Movable):
    var r: Float32
    var g: Float32
    var b: Float32
    var a: Float32

    @staticmethod
    def rgb(r: Float32, g: Float32, b: Float32) -> Self:
        return Self(r, g, b, 1)


struct DrawCmd(Copyable, Movable):
    var kind: Int
    var rect: Rect
    var color: Color  # the tint, for images
    var value: Float32  # stroke width, or font size for text
    var text: String
    var image: Int  # CMD_IMAGE / CMD_NINE: the image id
    var src: Rect  # CMD_IMAGE: the part of the image shown, as fractions (0, 0, 1, 1 = all of it)
    var insets: Insets  # CMD_NINE: the corner sizes, source pixels
    var mode: Int  # CMD_NINE: NINE_STRETCH or NINE_TILE (ui/image.mojo)

    def __init__(
        out self, kind: Int, rect: Rect, color: Color, value: Float32, var text: String, image: Int = -1,
        src: Rect = Rect(0, 0, 1, 1), insets: Insets = Insets(0, 0, 0, 0), mode: Int = 0,
    ):
        self.kind = kind
        self.rect = rect
        self.color = color
        self.value = value
        self.text = text^
        self.image = image
        self.src = src
        self.insets = insets
        self.mode = mode


def _mix(h: UInt64, v: UInt64) -> UInt64:
    return (h ^ v) * UInt64(0x100000001B3)


struct DrawList(Movable):
    var cmds: List[DrawCmd]

    def __init__(out self):
        self.cmds = List[DrawCmd]()

    def fill(mut self, r: Rect, c: Color):
        self.cmds.append(DrawCmd(CMD_FILL, r, c, 0, String()))

    def stroke(mut self, r: Rect, c: Color, width: Float32):
        self.cmds.append(DrawCmd(CMD_STROKE, r, c, width, String()))

    def text(mut self, r: Rect, s: String, c: Color, size: Float32):
        self.cmds.append(DrawCmd(CMD_TEXT, r, c, size, s))

    def image(mut self, r: Rect, image_id: Int, tint: Color = Color(1, 1, 1, 1), src: Rect = Rect(0, 0, 1, 1)):
        """Image `image_id` of the host's ImageAtlas stretched over `r`; `src` picks a part of it (fractions)."""
        self.cmds.append(DrawCmd(CMD_IMAGE, r, tint, 0, String(), image_id, src))

    def nine_slice(mut self, r: Rect, image_id: Int, insets: Insets, tint: Color = Color(1, 1, 1, 1), mode: Int = 0):
        """A panel from image `image_id`: corners of `insets` source pixels kept at their size, edges and centre
        stretched (mode 0) or repeated (mode 1, NINE_TILE)."""
        self.cmds.append(DrawCmd(CMD_NINE, r, tint, 0, String(), image_id, Rect(0, 0, 1, 1), insets, mode))

    def push_clip(mut self, r: Rect):
        self.cmds.append(DrawCmd(CMD_CLIP_PUSH, r, Color(0, 0, 0, 0), 0, String()))

    def pop_clip(mut self):
        self.cmds.append(DrawCmd(CMD_CLIP_POP, Rect(0, 0, 0, 0), Color(0, 0, 0, 0), 0, String()))

    def count(self) -> Int:
        return len(self.cmds)

    def hash(self) -> UInt64:
        var h = UInt64(0xCBF29CE484222325)
        for i in range(len(self.cmds)):
            ref c = self.cmds[i]
            h = _mix(h, UInt64(c.kind))
            h = _mix(h, UInt64(c.rect.x.to_bits()))
            h = _mix(h, UInt64(c.rect.y.to_bits()))
            h = _mix(h, UInt64(c.rect.w.to_bits()))
            h = _mix(h, UInt64(c.rect.h.to_bits()))
            h = _mix(h, UInt64(c.color.r.to_bits()))
            h = _mix(h, UInt64(c.color.g.to_bits()))
            h = _mix(h, UInt64(c.color.b.to_bits()))
            h = _mix(h, UInt64(c.color.a.to_bits()))
            h = _mix(h, UInt64(c.value.to_bits()))
            var bytes = c.text.as_bytes()
            for k in range(len(bytes)):
                h = _mix(h, UInt64(bytes[k]))
            h = _mix(h, UInt64(len(bytes)))
            if c.kind == CMD_IMAGE or c.kind == CMD_NINE:  # only the new kinds: older lists keep their hashes
                h = _mix(h, UInt64(c.image))
                h = _mix(h, UInt64(c.src.x.to_bits()))
                h = _mix(h, UInt64(c.src.y.to_bits()))
                h = _mix(h, UInt64(c.src.w.to_bits()))
                h = _mix(h, UInt64(c.src.h.to_bits()))
                h = _mix(h, UInt64(c.insets.left.to_bits()))
                h = _mix(h, UInt64(c.insets.top.to_bits()))
                h = _mix(h, UInt64(c.insets.right.to_bits()))
                h = _mix(h, UInt64(c.insets.bottom.to_bits()))
                h = _mix(h, UInt64(c.mode))
        return h
