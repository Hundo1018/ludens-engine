"""Deterministic helpers for testing ui/ (ludens-engine #17): a seeded generator, random layout trees and a hash of
the rectangles they lay out to. Standard library only. The unit tests and the native / wasm64 parity program
(`app/ui_parity.mojo`) share them, so both look at the same trees."""
from ui.batch import build_batch
from ui.geom import Insets, Rect
from ui.draw import Color, TextStyle
from ui.immediate import Ui
from ui.layout import Align, Axis, Justify, Node, Tree
from ui.sdf_font import GLYPH_VERT_FLOATS, SdfFont, append_text, render_text


def box(direction: Axis = Axis.row, width: Float32 = -1, height: Float32 = -1, grow: Float32 = 0) -> Node:
    var n = Node()
    n.direction = direction
    n.width = width
    n.height = height
    n.grow = grow
    return n^


def fnv(h: UInt64, v: Float32) -> UInt64:
    return (h ^ UInt64(v.to_bits())) * UInt64(0x100000001B3)


comptime STREAM_VALUES = 6
"""Values `ParityStream.emit` appends: the hash of the bits, the count, then the sum, the sum of absolute values, the
minimum and the maximum as Float64 bit patterns."""


struct ParityStream(Copyable, Movable):
    """A stream of presentation values (samples, vertices, pixels) for a native / wasm64 parity probe: the FNV-1a hash of
    their bits and their count, sum, sum of absolute values, minimum and maximum. The probe's script passes the stream
    when the hashes are equal (bit for bit) or when the statistics agree within its tolerance (`scripts/parity_tol.py`):
    presentation output may differ in the last bits between builds; simulation state is compared by hash only."""

    var hash: UInt64
    var count: Int
    var sum: Float64
    var sum_abs: Float64
    var lo: Float64
    var hi: Float64

    def __init__(out self):
        self.hash = UInt64(0xCBF29CE484222325)
        self.count = 0
        self.sum = 0.0
        self.sum_abs = 0.0
        self.lo = 0.0
        self.hi = 0.0

    def _stat(mut self, v: Float64):
        if self.count == 0:
            self.lo = v
            self.hi = v
        else:
            self.lo = min(self.lo, v)
            self.hi = max(self.hi, v)
        self.count += 1
        self.sum += v
        self.sum_abs += abs(v)

    def add(mut self, v: Float32):
        self.hash = (self.hash ^ UInt64(v.to_bits())) * UInt64(0x100000001B3)
        self._stat(Float64(v))

    def add64(mut self, v: Float64):
        self.hash = (self.hash ^ UInt64(v.to_bits())) * UInt64(0x100000001B3)
        self._stat(v)

    def add_all(mut self, v: List[Float32]):
        for i in range(len(v)):
            self.add(v[i])

    def add_bytes(mut self, v: List[UInt8]):
        for i in range(len(v)):
            self.hash = (self.hash ^ UInt64(v[i])) * UInt64(0x100000001B3)
            self._stat(Float64(v[i]))

    def emit(self, mut out: List[UInt64]):
        """Appends STREAM_VALUES values: hash, count, then sum, sum_abs, lo, hi as Float64 bits."""
        out.append(self.hash)
        out.append(UInt64(self.count))
        out.append(UInt64(self.sum.to_bits()))
        out.append(UInt64(self.sum_abs.to_bits()))
        out.append(UInt64(self.lo.to_bits()))
        out.append(UInt64(self.hi.to_bits()))


def hash_tree(t: Tree) -> UInt64:
    var h = UInt64(0xCBF29CE484222325)
    for i in range(len(t.nodes)):
        var r = t.nodes[i].rect
        h = fnv(h, r.x)
        h = fnv(h, r.y)
        h = fnv(h, r.w)
        h = fnv(h, r.h)
    return h


struct Lcg:
    var s: UInt64

    def __init__(out self, seed: UInt64):
        self.s = seed

    def next(mut self) -> UInt64:
        self.s = self.s * 6364136223846793005 + 1442695040888963407
        return self.s >> 33

    def below(mut self, n: Int) -> Int:
        return Int(self.next() % UInt64(n))


def random_tree(mut rng: Lcg, mut t: Tree, parent: Int, depth: Int) raises:
    var count = 1 + rng.below(4)
    for _ in range(count):
        var n = box(Axis.row if rng.below(2) == 0 else Axis.column)
        if rng.below(3) == 0:
            n.width = Float32(20 + rng.below(80))
        if rng.below(3) == 0:
            n.height = Float32(20 + rng.below(60))
        n.grow = Float32(rng.below(3))
        n.gap = Float32(rng.below(4))
        n.padding = Insets.all(Float32(rng.below(4)))
        n.align = [Align.start, Align.center, Align.end, Align.stretch][rng.below(4)]
        n.justify = [Justify.start, Justify.center, Justify.end, Justify.space_between][rng.below(4)]
        n.content_w = Float32(rng.below(40))
        n.content_h = Float32(rng.below(30))
        var id = t.add(n^, parent)
        if depth > 0 and rng.below(2) == 0:
            random_tree(rng, t, id, depth - 1)


def layout_parity_values(seed: UInt64, trees: Int) raises -> List[UInt64]:
    """Lay out `trees` generated trees in a 500 x 400 area: a `ParityStream` of every tree's rectangles (STREAM_VALUES)."""
    var rng = Lcg(seed)
    var rects = ParityStream()
    for _ in range(trees):
        var t = Tree()
        var rt = t.add(box(Axis.row, -1, -1))
        random_tree(rng, t, rt, 2)
        t.layout(rt, Rect(0, 0, 500, 400))
        for i in range(len(t.nodes)):
            var r = t.nodes[i].rect
            for v in [r.x, r.y, r.w, r.h]:
                rects.add(v)
    var out = List[UInt64]()
    rects.emit(out)
    return out^


def scroll_parity_values() -> List[UInt64]:
    """ScrollState (#201) through a fling with friction and snap points, a pull past the top with overscroll, and a 2D pan,
    stepped at 60 frames a second: a `ParityStream` of every frame's position and velocity (STREAM_VALUES; `ui-same`)."""
    from ui.scroll import ScrollState, ScrollState2

    var acc = ParityStream()
    var dt = Float32(1000.0 / 60.0)
    var a = ScrollState()
    a.set_extent(5000, 300)
    a.friction = 0.997
    for k in range(20):
        a.snap.append(Float32(k) * 250)
    var t = Float32(0)
    for _ in range(6):
        t += dt
        a.drag(13.5, t)
    a.release(t)
    for _ in range(240):
        a.step(dt)
        acc.add(a.pos)
        acc.add(a.vel)
    var o = ScrollState()
    o.set_extent(800, 300)
    o.overscroll = 70
    for _ in range(12):
        t += dt
        o.drag(-17.25, t)
    o.release(t)
    for _ in range(120):
        o.step(dt)
        acc.add(o.pos)
    var m = ScrollState2()
    m.set_extent(4000, 3000, 800, 600)
    m.x.friction = 0.996
    m.y.friction = 0.996
    for _ in range(5):
        t += dt
        m.drag(11.0, 7.5, t)
    m.release(t)
    for _ in range(200):
        m.step(dt)
        acc.add(m.x.pos)
        acc.add(m.y.pos)
    var out = List[UInt64]()
    acc.emit(out)
    return out^


def widget_parity_values() raises -> List[UInt64]:
    """Run a scripted pointer / key sequence through a small screen (buttons, checkbox, slider, text field, list box) and
    touch gestures: [the hash of the integer results (clicks, toggles, selection, caret, text length, segment counts,
    gesture kinds), then a `ParityStream` (STREAM_VALUES) of the floats: every frame's batched vertices, the slider
    value and the gestures' positions and scales]."""
    from ui.immediate import EditKey, Theme, Ui

    var ui = Ui(Theme.dark())
    var music = False
    var volume = Float32(0.5)
    var acc = UInt64(0xCBF29CE484222325)
    var floats = ParityStream()
    # x, y, pointer down, key (3 = left, 4 = right)
    var pts = [(10, 10, 0, 0), (10, 10, 1, 0), (10, 10, 0, 0), (10, 60, 0, 0), (10, 60, 1, 0), (10, 60, 0, 0),
               (50, 95, 0, 0), (50, 95, 1, 0), (150, 95, 1, 0), (500, 95, 1, 0), (100, 95, 0, 0),
               (600, 600, 0, 3), (600, 600, 0, 4), (600, 600, 0, 3), (130, 10, 0, 0)]
    for k in range(len(pts)):
        var p = pts[k]
        ui.begin_frame(Float32(p[0]), Float32(p[1]), p[2] == 1, EditKey.from_code(p[3]))
        var clicked = 0
        if ui.button(Rect(0, 0, 100, 30), "A"):
            clicked |= 1
        if ui.button(Rect(120, 0, 100, 30), "B"):
            clicked |= 2
        if ui.button(Rect(240, 0, 100, 30), "C", False):
            clicked |= 4
        music = ui.checkbox(Rect(0, 50, 160, 24), "Music", music)
        volume = ui.slider(Rect(0, 90, 200, 20), volume, 0, 1)
        var frame = build_batch(ui.list)
        floats.add_all(frame.verts)
        acc = (acc ^ UInt64(len(frame.segments))) * UInt64(0x100000001B3)
        floats.add(volume)
        acc = (acc ^ UInt64(clicked) ^ (UInt64(1) if music else UInt64(0))) * UInt64(0x100000001B3)
    # text field and list box: typed text (ASCII and CJK), edit keys, selection and a scrolling view
    var tf = Ui(Theme.dark())
    var text = String("ab")
    var items = List[String]()
    for i in range(8):
        items.append("row " + String(i))
    var sel = -1
    var top = 0
    var steps = [(10, 10, 0, 0, 0), (10, 10, 1, 0, 0), (10, 10, 0, 0, 0), (600, 600, 0, 0, 0x63), (600, 600, 0, 3, 0),
                 (600, 600, 0, 0, 0x4E2D), (600, 600, 0, 7, 0), (600, 600, 0, 8, 0), (10, 60, 0, 0, 0), (10, 60, 1, 0, 0),
                 (600, 600, 0, 6, 0), (600, 600, 0, 6, 0), (600, 600, 0, 6, 0), (600, 600, 0, 10, 0), (600, 600, 0, 9, 0)]
    for k in range(len(steps)):
        var st = steps[k]
        var typed = List[Int]()
        if st[4] != 0:
            typed.append(st[4])
        tf.begin_frame_typed(Float32(st[0]), Float32(st[1]), st[2] == 1, EditKey.from_code(st[3]), typed)
        text = tf.text_field(Rect(0, 0, 200, 24), text)
        sel = tf.list_box(Rect(0, 40, 100, 72), items, sel, top)
        var batch = build_batch(tf.list)
        floats.add_all(batch.verts)
        acc = (acc ^ UInt64(len(batch.segments))) * UInt64(0x100000001B3)
        acc = (acc ^ UInt64(sel + 1) ^ UInt64(top << 8) ^ UInt64(text.byte_length() << 16) ^ UInt64(tf.caret << 24)) * UInt64(0x100000001B3)
    # touch gestures: a tap, a drag and a pinch from scripted fingers
    from ui.gesture import GestureRecognizer, Touch
    var gr = GestureRecognizer()
    var t = 0
    var script = [(1, 50, 50, 0, 0), (1, 52, 51, 0, 0), (0, 0, 0, 0, 0), (1, 100, 100, 0, 0), (1, 131, 100, 0, 0),
                  (1, 137, 109, 0, 0), (0, 0, 0, 0, 0), (2, 100, 100, 200, 100), (2, 75, 100, 225, 100), (2, 85, 110, 235, 110),
                  (1, 85, 110, 0, 0), (0, 0, 0, 0, 0), (1, 10, 10, 0, 0)]
    for k in range(len(script)):
        var f = script[k]
        var touches = List[Touch]()
        if f[0] >= 1:
            touches.append(Touch(Float32(f[1]), Float32(f[2])))
        if f[0] == 2:
            touches.append(Touch(Float32(f[3]), Float32(f[4])))
        t += 16 if k < 12 else 700
        for e in gr.feed(touches, t):
            acc = (acc ^ UInt64(e.kind.code())) * UInt64(0x100000001B3)
            for v in [e.x, e.y, e.dx, e.dy, e.scale]:
                floats.add(v)
    var out = List[UInt64]()
    out.append(acc)
    floats.emit(out)
    return out^


comptime FONT_PARITY_TEXT = "臺灣繁體中文 Taiwan 永遠，「你好」😀 ÅÉÎÕÜ 0123"
comptime FONT_PARITY_VALUES = 2 + 5 * STREAM_VALUES


def font_parity_values(var file: List[UInt8]) raises -> List[UInt64]:
    """FONT_PARITY_VALUES values from an `.lfont` file's bytes, for the native / wasm64 comparison (`app/font_parity.mojo`):
    the hash of the glyph table (read from the file, exact), `ParityStream`s of the rasterised sample text at 16, 24 and
    48 px and of the glyph quads of the sample wrapped to 200 px at 20 px, the number of missing glyphs that wrapped layout
    counted, and (#198) a `ParityStream` of the sample with kerning, tabular digits, a 1.5 px outline and a shadow
    rasterised at 24 px. Rasters and quads are presentation output (bit for bit or within scripts/parity_tol.py's
    tolerance)."""
    var font = SdfFont(file^)
    var out = List[UInt64]()
    var h = UInt64(0xCBF29CE484222325)
    for i in range(len(font.m.glyphs)):
        ref g = font.m.glyphs[i]
        for v in [g.cp, g.x, g.y, g.w, g.h, g.xoff, g.yoff]:
            h = (h ^ UInt64(v + 40000)) * UInt64(0x100000001B3)
        h = fnv(h, g.advance)
    out.append(h)
    var sizes = [16, 24, 48]
    for k in range(3):
        var size = Float32(sizes[k])
        var raster = ParityStream()
        raster.add_bytes(render_text(font, FONT_PARITY_TEXT, size, 600, 640, Int(size * 1.6)))
        raster.emit(out)
    var verts = List[Float32]()
    font.reset_missing()
    append_text(verts, font, Rect(10, 10, 200, 0), FONT_PARITY_TEXT, Color.rgb(1, 1, 1), 20, Rect(0, 0, 0, 0), False)
    var quads = ParityStream()
    quads.add_all(verts)
    quads.emit(out)
    out.append(UInt64(font.missing))
    var st = TextStyle()  # #198: every option at once
    st.kerning = True
    st.tabular_digits = True
    st.outline_px = 1.5
    st.shadow_dx = 2
    st.shadow_dy = 2
    var styled = ParityStream()
    styled.add_bytes(render_text(font, FONT_PARITY_TEXT + " AVATAR To 1188", 24, 600, 640, 80, st))
    styled.emit(out)
    return out^


def check_min_target(ui: Ui, min_px: Float32) -> List[Int]:
    """The ids of this frame's widgets (as `Ui.ids` lists them) whose pointer area (drawn rectangle plus `hit_pad`) is narrower or
    shorter than `min_px`; empty when every target is large enough (#17: 44 px on a phone, 48 dp on Android)."""
    var out = List[Int]()
    for i in range(len(ui.hits)):
        if ui.hits[i].w < min_px or ui.hits[i].h < min_px:
            out.append(ui.ids[i])
    return out^
