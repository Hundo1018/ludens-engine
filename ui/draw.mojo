"""The draw list: what the widgets produce and a renderer consumes (ludens-engine #17).

A flat list of commands (fill a rectangle, stroke one, draw a text run, draw an image or a nine-slice panel from the
host's image atlas (#210, ui/image.mojo), a line at any angle, push / pop a clip, start a layer). It holds no GPU object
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
comptime CMD_LAYER = 7  # what follows is drawn over everything before it, text included
comptime CMD_LINE = 8  # a straight line at any angle, textured with an image of its cross-section


@fieldwise_init
struct Color(Copyable, ImplicitlyCopyable, Movable):
    var r: Float32
    var g: Float32
    var b: Float32
    var a: Float32

    @staticmethod
    def rgb(r: Float32, g: Float32, b: Float32) -> Self:
        return Self(r, g, b, 1)


struct TextStyle(Copyable, ImplicitlyCopyable, Movable, Defaultable):
    """How a text run is set and drawn beyond colour and size (#198). The default is plain text: no kerning, proportional
    digits, no outline, no shadow, so a run drawn with it is what `DrawList.text` drew before the style existed.

    - `kerning`: the font's pair adjustments (`FontMetrics.kern`) between neighbours on a line.
    - `tabular_digits`: 0-9 all take the widest digit's advance, each digit centred in it, so a changing number keeps its width.
    - `outline_px`: a band of `outline_color` this many screen pixels outside the glyph edge (an SDF threshold moved
      outwards; at most the atlas spread, 4 px at 24 px text). 0 = none.
    - `shadow_dx`, `shadow_dy`: the text drawn again in `shadow_color` at this offset in pixels, under the text and its
      outline. Both 0 = none."""

    var kerning: Bool
    var tabular_digits: Bool
    var outline_px: Float32
    var outline_color: Color
    var shadow_dx: Float32
    var shadow_dy: Float32
    var shadow_color: Color

    def __init__(out self):
        self.kerning = False
        self.tabular_digits = False
        self.outline_px = 0
        self.outline_color = Color(0, 0, 0, 1)
        self.shadow_dx = 0
        self.shadow_dy = 0
        self.shadow_color = Color(0, 0, 0, 0.6)

    def flags(self) -> Int:
        """`ui.text.TEXT_KERN` (1) and `TEXT_TABULAR` (2) for the layout functions."""
        return (1 if self.kerning else 0) | (2 if self.tabular_digits else 0)

    def has_shadow(self) -> Bool:
        return self.shadow_dx != 0 or self.shadow_dy != 0

    def is_plain(self) -> Bool:
        return not self.kerning and not self.tabular_digits and self.outline_px <= 0 and not self.has_shadow()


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
    var style: TextStyle  # text only

    def __init__(
        out self, kind: Int, rect: Rect, color: Color, value: Float32, var text: String, image: Int = -1,
        src: Rect = Rect(0, 0, 1, 1), insets: Insets = Insets(0, 0, 0, 0), mode: Int = 0,
        style: TextStyle = TextStyle(),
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
        self.style = style


def _mix(h: UInt64, v: UInt64) -> UInt64:
    return (h ^ v) * UInt64(0x100000001B3)


struct DrawList(Movable):
    var cmds: List[DrawCmd]
    var dy: Float32  # added to the y of every rectangle appended from now on (`Ui`'s keyboard shift); 0 by default

    def __init__(out self):
        self.cmds = List[DrawCmd]()
        self.dy = 0

    def _at(self, r: Rect) -> Rect:
        if self.dy == 0:  # unchanged, also -0.0: a list without a shift hashes as before
            return r
        return Rect(r.x, r.y + self.dy, r.w, r.h)

    def fill(mut self, r: Rect, c: Color):
        self.cmds.append(DrawCmd(CMD_FILL, self._at(r), c, 0, String()))

    def stroke(mut self, r: Rect, c: Color, width: Float32):
        self.cmds.append(DrawCmd(CMD_STROKE, self._at(r), c, width, String()))

    def text(mut self, r: Rect, s: String, c: Color, size: Float32):
        self.cmds.append(DrawCmd(CMD_TEXT, self._at(r), c, size, s))

    def text_styled(mut self, r: Rect, s: String, c: Color, size: Float32, style: TextStyle):
        """`text` with kerning, same-width digits, an outline or a shadow (`TextStyle`)."""
        self.cmds.append(DrawCmd(CMD_TEXT, self._at(r), c, size, s, style=style))

    def image(mut self, r: Rect, image_id: Int, tint: Color = Color(1, 1, 1, 1), src: Rect = Rect(0, 0, 1, 1)):
        """Image `image_id` of the host's ImageAtlas stretched over `r`; `src` picks a part of it (fractions)."""
        self.cmds.append(DrawCmd(CMD_IMAGE, self._at(r), tint, 0, String(), image_id, src))

    def nine_slice(mut self, r: Rect, image_id: Int, insets: Insets, tint: Color = Color(1, 1, 1, 1), mode: Int = 0):
        """A panel from image `image_id`: corners of `insets` source pixels kept at their size, edges and centre
        stretched (mode 0) or repeated (mode 1, NINE_TILE)."""
        self.cmds.append(DrawCmd(CMD_NINE, self._at(r), tint, 0, String(), image_id, Rect(0, 0, 1, 1), insets, mode))

    def round_fill(mut self, r: Rect, radius: Float32, c: Color, disc: Int):
        """`r` filled with corners of `radius` pixels. `disc` is the id of an image of a white disc that touches its
        frame's four edges: each corner is a quarter of it, and the straight parts are its centre, so the whole shape is
        images (one draw range) and its edge is as smooth as the disc's. Without a disc (`disc` < 0) or a radius: `fill`."""
        var q = min(radius, min(r.w, r.h) / 2)
        if disc < 0 or not (q > 0):
            self.fill(r, c)
            return
        var mid = Rect(0.5, 0.5, 0, 0)  # the disc's centre: solid white
        var ys = [r.y, r.y + r.h - q]
        var xs = [r.x, r.x + r.w - q]
        for j in range(2):
            for i in range(2):
                self.image(Rect(xs[i], ys[j], q, q), disc, c, Rect(0.5 * Float32(i), 0.5 * Float32(j), 0.5, 0.5))
            if r.w > 2 * q:
                self.image(Rect(r.x + q, ys[j], r.w - 2 * q, q), disc, c, mid)
        if r.h > 2 * q:
            self.image(Rect(r.x, r.y + q, r.w, r.h - 2 * q), disc, c, mid)

    def line(mut self, x0: Float32, y0: Float32, x1: Float32, y1: Float32, width: Float32, c: Color, image_id: Int):
        """A straight line `width` pixels thick between two points, at any angle. Image `image_id` is its cross-section: four
        texels from top to bottom, clear, solid, solid, clear, so the edges are smooth. The command's rectangle holds the
        first point and the vector to the second."""
        self.cmds.append(DrawCmd(CMD_LINE, self._at(Rect(x0, y0, x1 - x0, y1 - y0)), c, width, String(), image_id))

    def layer(mut self):
        """Everything appended from now on is drawn over everything before it. Within a layer text is drawn last (over
        every rectangle and image), so a menu over a panel with text needs a layer of its own."""
        self.cmds.append(DrawCmd(CMD_LAYER, Rect(0, 0, 0, 0), Color(0, 0, 0, 0), 0, String()))

    def push_clip(mut self, r: Rect):
        self.cmds.append(DrawCmd(CMD_CLIP_PUSH, self._at(r), Color(0, 0, 0, 0), 0, String()))

    def pop_clip(mut self):
        self.cmds.append(DrawCmd(CMD_CLIP_POP, Rect(0, 0, 0, 0), Color(0, 0, 0, 0), 0, String()))

    def count(self) -> Int:
        return len(self.cmds)

    def extend(mut self, other: DrawList):
        """Append every command of `other`, in order."""
        for i in range(len(other.cmds)):
            self.cmds.append(other.cmds[i].copy())

    def take_from(mut self, mut other: DrawList, start: Int):
        """Move `other`'s commands from `start` on to the end of this list."""
        for i in range(start, len(other.cmds)):
            self.cmds.append(other.cmds[i].copy())
        while len(other.cmds) > start:
            _ = other.cmds.pop()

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
            if not c.style.is_plain():  # a plain run hashes as it did before TextStyle existed
                ref st = c.style
                h = _mix(h, UInt64(st.flags()))
                h = _mix(h, UInt64(st.outline_px.to_bits()))
                h = _mix(h, UInt64(st.outline_color.r.to_bits()))
                h = _mix(h, UInt64(st.outline_color.g.to_bits()))
                h = _mix(h, UInt64(st.outline_color.b.to_bits()))
                h = _mix(h, UInt64(st.outline_color.a.to_bits()))
                h = _mix(h, UInt64(st.shadow_dx.to_bits()))
                h = _mix(h, UInt64(st.shadow_dy.to_bits()))
                h = _mix(h, UInt64(st.shadow_color.r.to_bits()))
                h = _mix(h, UInt64(st.shadow_color.g.to_bits()))
                h = _mix(h, UInt64(st.shadow_color.b.to_bits()))
                h = _mix(h, UInt64(st.shadow_color.a.to_bits()))
            if c.kind == CMD_IMAGE or c.kind == CMD_NINE or c.kind == CMD_LINE:  # only the new kinds: older lists keep their hashes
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
