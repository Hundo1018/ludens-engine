"""The draw list: what the widgets produce and a renderer consumes (ludens-engine #17).

A flat list of commands (fill a rectangle, stroke one, draw a text run, draw an image or a nine-slice panel from the
host's image atlas (#210, ui/image.mojo), a line at any angle, push / pop a clip, start a layer). It holds no GPU object
and no font, so the widgets can be tested without a device and the same list can be drawn by wgpu, by a software
rasterizer or compared as a hash. `DrawList.hash()` is over every field of every command in order: two frames that
draw the same thing hash the same, and any change (a colour, a position, a character) changes it."""
from ui.geom import Insets, Rect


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


enum NineFill(Equatable, ImplicitlyCopyable, Writable):
    """How the edges and centre of a nine-slice panel fill their space."""

    case stretch
    case tile


union DrawCmd(Copyable, Movable):
    """One drawing command with what its kind needs. Rectangles are screen pixels; an image's colour is its tint."""

    case fill(Rect, Color)
    case stroke(Rect, Color, Float32)  # width, inside the rectangle
    case text(Rect, Color, Float32, String, TextStyle)  # font size
    case clip_push(Rect)
    case clip_pop()
    case image(Rect, Color, Int, Rect)  # id in the host's ImageAtlas; the part shown, as fractions (0, 0, 1, 1 = all)
    case nine(Rect, Color, Int, Insets, NineFill)  # image id, the corner sizes in source pixels
    case layer()  # what follows is drawn over everything before it, text included
    case line(Rect, Color, Float32, Int)  # first point and the vector to the second, width, the cross-section's image id

    def is_text(self) -> Bool:
        match self:
            case .text(_, _, _, _, _):
                return True
            case _:
                return False

    def is_fill(self) -> Bool:
        match self:
            case .fill(_, _):
                return True
            case _:
                return False

    def is_stroke(self) -> Bool:
        match self:
            case .stroke(_, _, _):
                return True
            case _:
                return False

    def rect(self) -> Rect:
        """Where it draws; the zero rectangle for `clip_pop` and `layer`."""
        match self:
            case .fill(r, _):
                return r
            case .stroke(r, _, _):
                return r
            case .text(r, _, _, _, _):
                return r
            case .clip_push(r):
                return r
            case .clip_pop():
                return Rect(0, 0, 0, 0)
            case .image(r, _, _, _):
                return r
            case .nine(r, _, _, _, _):
                return r
            case .layer():
                return Rect(0, 0, 0, 0)
            case .line(r, _, _, _):
                return r

    def color(self) -> Color:
        """Its colour or tint; transparent black for the clip and layer commands."""
        match self:
            case .fill(_, c):
                return c
            case .stroke(_, c, _):
                return c
            case .text(_, c, _, _, _):
                return c
            case .image(_, c, _, _):
                return c
            case .nine(_, c, _, _, _):
                return c
            case .line(_, c, _, _):
                return c
            case .layer():
                return Color(0, 0, 0, 0)
            case .clip_push(_):
                return Color(0, 0, 0, 0)
            case .clip_pop():
                return Color(0, 0, 0, 0)

    def text_of(self) -> String:
        """What a text command writes; empty for the others."""
        match self:
            case .text(_, _, _, s, _):
                return s.copy()
            case _:
                return String()

    def size(self) -> Float32:
        """The font size of a text or the width of a stroke or line; 0 for the others."""
        match self:
            case .text(_, _, v, _, _):
                return v
            case .stroke(_, _, v):
                return v
            case .line(_, _, v, _):
                return v
            case _:
                return 0


def _mix(h: UInt64, v: UInt64) -> UInt64:
    return (h ^ v) * UInt64(0x100000001B3)


def _mix_rect(h: UInt64, r: Rect) -> UInt64:
    return _mix(_mix(_mix(_mix(h, UInt64(r.x.to_bits())), UInt64(r.y.to_bits())), UInt64(r.w.to_bits())), UInt64(r.h.to_bits()))


def _mix_color(h: UInt64, c: Color) -> UInt64:
    return _mix(_mix(_mix(_mix(h, UInt64(c.r.to_bits())), UInt64(c.g.to_bits())), UInt64(c.b.to_bits())), UInt64(c.a.to_bits()))


def _mix_insets(h: UInt64, i: Insets) -> UInt64:
    return _mix(_mix(_mix(_mix(h, UInt64(i.left.to_bits())), UInt64(i.top.to_bits())), UInt64(i.right.to_bits())), UInt64(i.bottom.to_bits()))


def _mix_head(h: UInt64, kind: UInt64, r: Rect, c: Color, value: Float32) -> UInt64:
    """The fields every kind hashes: kind, rectangle, colour, stroke width, length of the text."""
    return _mix(_mix(_mix_color(_mix_rect(_mix(h, kind), r), c), UInt64(value.to_bits())), 0)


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
        self.cmds.append(DrawCmd.fill(self._at(r), c))

    def stroke(mut self, r: Rect, c: Color, width: Float32):
        self.cmds.append(DrawCmd.stroke(self._at(r), c, width))

    def text(mut self, r: Rect, s: String, c: Color, size: Float32):
        self.cmds.append(DrawCmd.text(self._at(r), c, size, s, TextStyle()))

    def text_styled(mut self, r: Rect, s: String, c: Color, size: Float32, style: TextStyle):
        """`text` with kerning, same-width digits, an outline or a shadow (`TextStyle`)."""
        self.cmds.append(DrawCmd.text(self._at(r), c, size, s, style))

    def image(mut self, r: Rect, image_id: Int, tint: Color = Color(1, 1, 1, 1), src: Rect = Rect(0, 0, 1, 1)):
        """Image `image_id` of the host's ImageAtlas stretched over `r`; `src` picks a part of it (fractions)."""
        self.cmds.append(DrawCmd.image(self._at(r), tint, image_id, src))

    def nine_slice(mut self, r: Rect, image_id: Int, insets: Insets, tint: Color = Color(1, 1, 1, 1), mode: NineFill = NineFill.stretch):
        """A panel from image `image_id`: corners of `insets` source pixels kept at their size, edges and centre
        stretched or repeated."""
        self.cmds.append(DrawCmd.nine(self._at(r), tint, image_id, insets, mode))

    def round_fill(mut self, r: Rect, radius: Float32, c: Color, disc: Optional[Int]):
        """`r` filled with corners of `radius` pixels. `disc` is the id of an image of a white disc that touches its
        frame's four edges: each corner is a quarter of it, and the straight parts are its centre, so the whole shape is
        images (one draw range) and its edge is as smooth as the disc's. Without a disc or a radius: `fill`."""
        var q = min(radius, min(r.w, r.h) / 2)
        guard case .some(id) = disc else:
            self.fill(r, c)
            return
        if not (q > 0):
            self.fill(r, c)
            return
        var mid = Rect(0.5, 0.5, 0, 0)  # the disc's centre: solid white
        var ys = [r.y, r.y + r.h - q]
        var xs = [r.x, r.x + r.w - q]
        for j in range(2):
            for i in range(2):
                self.image(Rect(xs[i], ys[j], q, q), id, c, Rect(0.5 * Float32(i), 0.5 * Float32(j), 0.5, 0.5))
            if r.w > 2 * q:
                self.image(Rect(r.x + q, ys[j], r.w - 2 * q, q), id, c, mid)
        if r.h > 2 * q:
            self.image(Rect(r.x, r.y + q, r.w, r.h - 2 * q), id, c, mid)

    def line(mut self, x0: Float32, y0: Float32, x1: Float32, y1: Float32, width: Float32, c: Color, image_id: Int):
        """A straight line `width` pixels thick between two points, at any angle. Image `image_id` is its cross-section: four
        texels from top to bottom, clear, solid, solid, clear, so the edges are smooth. The command's rectangle holds the
        first point and the vector to the second."""
        self.cmds.append(DrawCmd.line(self._at(Rect(x0, y0, x1 - x0, y1 - y0)), c, width, image_id))

    def layer(mut self):
        """Everything appended from now on is drawn over everything before it. Within a layer text is drawn last (over
        every rectangle and image), so a menu over a panel with text needs a layer of its own."""
        self.cmds.append(DrawCmd.layer())

    def push_clip(mut self, r: Rect):
        self.cmds.append(DrawCmd.clip_push(self._at(r)))

    def pop_clip(mut self):
        self.cmds.append(DrawCmd.clip_pop())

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
        """Every field of every command in order. The kinds count as the numbers 0..8 and a kind without a text hashes an
        empty one, so a list keeps the hash it had when a command was one struct with every field."""
        var h = UInt64(0xCBF29CE484222325)
        for i in range(len(self.cmds)):
            match self.cmds[i]:
                case .fill(r, c):
                    h = _mix_head(h, 0, r, c, 0)
                case .stroke(r, c, width):
                    h = _mix_head(h, 1, r, c, width)
                case .text(r, c, size, s, st):
                    h = _mix(_mix_color(_mix_rect(_mix(h, 2), r), c), UInt64(size.to_bits()))
                    var bytes = s.as_bytes()
                    for k in range(len(bytes)):
                        h = _mix(h, UInt64(bytes[k]))
                    h = _mix(h, UInt64(len(bytes)))
                    if not st.is_plain():  # a plain run hashes as it did before TextStyle existed
                        h = _mix(h, UInt64(st.flags()))
                        h = _mix(h, UInt64(st.outline_px.to_bits()))
                        h = _mix_color(h, st.outline_color)
                        h = _mix(h, UInt64(st.shadow_dx.to_bits()))
                        h = _mix(h, UInt64(st.shadow_dy.to_bits()))
                        h = _mix_color(h, st.shadow_color)
                case .clip_push(r):
                    h = _mix_head(h, 3, r, Color(0, 0, 0, 0), 0)
                case .clip_pop():
                    h = _mix_head(h, 4, Rect(0, 0, 0, 0), Color(0, 0, 0, 0), 0)
                case .image(r, c, id, src):
                    h = _mix(_mix_head(h, 5, r, c, 0), UInt64(id))
                    h = _mix(_mix_insets(_mix_rect(h, src), Insets(0, 0, 0, 0)), 0)
                case .nine(r, c, id, insets, mode):
                    h = _mix(_mix_head(h, 6, r, c, 0), UInt64(id))
                    h = _mix(_mix_insets(_mix_rect(h, Rect(0, 0, 1, 1)), insets), UInt64(1) if mode == NineFill.tile else UInt64(0))
                case .layer():
                    h = _mix_head(h, 7, Rect(0, 0, 0, 0), Color(0, 0, 0, 0), 0)
                case .line(r, c, width, id):
                    h = _mix(_mix_head(h, 8, r, c, width), UInt64(id))
                    h = _mix(_mix_insets(_mix_rect(h, Rect(0, 0, 1, 1)), Insets(0, 0, 0, 0)), 0)
        return h
