"""The draw list: what the widgets produce and a renderer consumes (ludens-engine #17).

A flat list of commands (fill a rectangle, stroke one, draw a text run, push / pop a clip). It holds no GPU object
and no font, so the widgets can be tested without a device and the same list can be drawn by wgpu, by a software
rasterizer or compared as a hash. `DrawList.hash()` is over every field of every command in order: two frames that
draw the same thing hash the same, and any change (a colour, a position, a character) changes it."""
from ui.geom import Rect

comptime CMD_FILL = 0
comptime CMD_STROKE = 1
comptime CMD_TEXT = 2
comptime CMD_CLIP_PUSH = 3
comptime CMD_CLIP_POP = 4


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


@fieldwise_init
struct DrawCmd(Copyable, Movable):
    var kind: Int
    var rect: Rect
    var color: Color
    var value: Float32  # stroke width, or font size for text
    var text: String
    var style: TextStyle  # text only


def _mix(h: UInt64, v: UInt64) -> UInt64:
    return (h ^ v) * UInt64(0x100000001B3)


struct DrawList(Movable):
    var cmds: List[DrawCmd]

    def __init__(out self):
        self.cmds = List[DrawCmd]()

    def fill(mut self, r: Rect, c: Color):
        self.cmds.append(DrawCmd(CMD_FILL, r, c, 0, String(), TextStyle()))

    def stroke(mut self, r: Rect, c: Color, width: Float32):
        self.cmds.append(DrawCmd(CMD_STROKE, r, c, width, String(), TextStyle()))

    def text(mut self, r: Rect, s: String, c: Color, size: Float32):
        self.cmds.append(DrawCmd(CMD_TEXT, r, c, size, s, TextStyle()))

    def text_styled(mut self, r: Rect, s: String, c: Color, size: Float32, style: TextStyle):
        """`text` with kerning, same-width digits, an outline or a shadow (`TextStyle`)."""
        self.cmds.append(DrawCmd(CMD_TEXT, r, c, size, s, style))

    def push_clip(mut self, r: Rect):
        self.cmds.append(DrawCmd(CMD_CLIP_PUSH, r, Color(0, 0, 0, 0), 0, String(), TextStyle()))

    def pop_clip(mut self):
        self.cmds.append(DrawCmd(CMD_CLIP_POP, Rect(0, 0, 0, 0), Color(0, 0, 0, 0), 0, String(), TextStyle()))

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
        return h
