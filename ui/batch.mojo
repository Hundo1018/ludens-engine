"""From draw list to GPU-ready batches (ludens-engine #17): the part of the wgpu draw path that needs no device.

`build_batch` turns a `DrawList` into one vertex array of coloured triangles (6 vertices per rectangle, each
`x y r g b a`), cut into segments wherever the clip rectangle changes, and a list of text runs with the segment they
belong to. Strokes become four rectangles inside the stroked one. Nested clips are intersected, so a segment's scissor
is always the visible area. Every rectangle is cut to it here, as images and glyphs are: a renderer draws the ranges
below in order and sets no scissor (`app/hud.mojo`). Text is not turned into glyph quads here: that
needs a font atlas, which belongs to the renderer; the run carries the string, colour, size and rectangle.
`build_batch_font` also turns every text run into glyph quads with an `SdfFont` (`Batch.glyph_verts`, 9 floats per vertex,
see ui/sdf_font.mojo), cut to the scissor of the segment the run belongs to.

Images (#210): with an `ImageAtlas`, `DrawList.image` and `nine_slice` become textured quads in `Batch.image_verts`
(8 floats per vertex, ui/image.mojo), cut to the clip on the CPU. `Batch.ranges` lists the solid and image vertices in
painter order (a solid range, then an image range, ...), so a renderer that draws the ranges in order keeps a fill drawn
after an image on top of it. A list without images has one solid range, and its `verts` are unchanged.

Layers: `DrawList.layer()` starts a new one. `Batch.layers` says how many ranges, text runs and glyph vertices come
before each start; a renderer draws a layer's ranges, then its glyphs, then the next layer. A list that never calls
`layer()` has no entry there and is drawn as before: every range, then all text.

Standard library only, so a renderer other than wgpu (or a test) can use the same batches."""
from ui.draw import Color, DrawList, TextStyle
from ui.geom import Rect
from ui.image import IMAGE_VERT_FLOATS, ImageAtlas, image_line, image_quad, nine_slice_quads
from ui.sdf_font import GLYPH_VERT_FLOATS, SdfFont, append_text

comptime FLOATS_PER_VERTEX = 6
comptime VERTS_PER_QUAD = 6


@fieldwise_init
struct Segment(Copyable, Movable):
    var first_vertex: Int
    var vertex_count: Int
    var scissor: Rect
    var clipped: Bool  # False = the whole target


enum RangeKind(Equatable, ImplicitlyCopyable, Writable):
    """Which vertices a range counts: `verts` or `image_verts`."""

    case solid
    case image


@fieldwise_init
struct DrawRange(Copyable, ImplicitlyCopyable, Movable):
    var kind: RangeKind
    var first: Int
    var count: Int


@fieldwise_init
struct LayerStart(Copyable, ImplicitlyCopyable, Movable):
    """What comes before a layer: the counts of `ranges`, solid vertices, `texts` and glyph vertices."""
    var ranges: Int
    var verts: Int
    var texts: Int
    var glyphs: Int  # vertices of `glyph_verts` (`build_batch_font`)


@fieldwise_init
struct TextRun(Copyable, Movable):
    var rect: Rect
    var text: String
    var color: Color
    var size: Float32
    var segment: Int  # index into Batch.segments, for the scissor
    var style: TextStyle


struct Batch(Movable):
    var verts: List[Float32]
    var segments: List[Segment]
    var texts: List[TextRun]
    var glyph_verts: List[Float32]  # `build_batch_font` only
    var image_verts: List[Float32]
    var ranges: List[DrawRange]
    var layers: List[LayerStart]  # one per `DrawList.layer()`
    var missing_images: Int  # image commands whose id the atlas does not have (drawn as nothing)

    def __init__(out self):
        self.image_verts = List[Float32]()
        self.ranges = List[DrawRange]()
        self.layers = List[LayerStart]()
        self.missing_images = 0
        self.verts = List[Float32]()
        self.segments = List[Segment]()
        self.texts = List[TextRun]()
        self.glyph_verts = List[Float32]()

    def vertex_count(self) -> Int:
        return len(self.verts) // FLOATS_PER_VERTEX

    def image_vertex_count(self) -> Int:
        return len(self.image_verts) // IMAGE_VERT_FLOATS

    def _extend(mut self, kind: RangeKind, first: Int, count: Int):
        if count <= 0:
            return
        var n = len(self.ranges)
        var fresh = len(self.layers) > 0 and self.layers[len(self.layers) - 1].ranges == n  # a layer starts its own range
        if n > 0 and self.ranges[n - 1].kind == kind and not fresh:
            self.ranges[n - 1].count += count
        else:
            self.ranges.append(DrawRange(kind, first, count))


def _intersect(a: Rect, b: Rect) -> Rect:
    var x0 = a.x if a.x > b.x else b.x
    var y0 = a.y if a.y > b.y else b.y
    var x1 = a.x + a.w if a.x + a.w < b.x + b.w else b.x + b.w
    var y1 = a.y + a.h if a.y + a.h < b.y + b.h else b.y + b.h
    return Rect(x0, y0, x1 - x0 if x1 > x0 else Float32(0), y1 - y0 if y1 > y0 else Float32(0))


def _vertex(mut out: List[Float32], x: Float32, y: Float32, c: Color):
    out.append(x)
    out.append(y)
    out.append(c.r)
    out.append(c.g)
    out.append(c.b)
    out.append(c.a)


def _quad(mut out: List[Float32], r: Rect, c: Color) -> Bool:
    if not (r.w > 0 and r.h > 0):
        return False
    var x1 = r.x + r.w
    var y1 = r.y + r.h
    _vertex(out, r.x, r.y, c)
    _vertex(out, x1, r.y, c)
    _vertex(out, r.x, y1, c)
    _vertex(out, x1, r.y, c)
    _vertex(out, x1, y1, c)
    _vertex(out, r.x, y1, c)
    return True


def _segment(mut b: Batch, clips: List[Rect], mut seg_open: Bool):
    """Open the segment draws go into, on first use after a clip change."""
    if not seg_open:
        var clipped = len(clips) > 0
        b.segments.append(Segment(b.vertex_count(), 0, clips[len(clips) - 1] if clipped else Rect(0, 0, 0, 0), clipped))
        seg_open = True


def _add_quad(mut b: Batch, clips: List[Rect], mut seg_open: Bool, r: Rect, c: Color):
    _segment(b, clips, seg_open)
    var first = b.vertex_count()
    var seen = r
    if len(clips) > 0:
        ref clip = clips[len(clips) - 1]
        if r.x < clip.x or r.y < clip.y or r.x + r.w > clip.x + clip.w or r.y + r.h > clip.y + clip.h:
            seen = _intersect(r, clip)
    if _quad(b.verts, seen, c):
        b.segments[len(b.segments) - 1].vertex_count += VERTS_PER_QUAD
        b._extend(RangeKind.solid, first, VERTS_PER_QUAD)


def _image_segment(mut b: Batch, clips: List[Rect], mut seg_open: Bool, images: ImageAtlas, id: Int) -> Bool:
    """Opens the segment an image command draws in; False, and the image counted as missing, when the atlas lacks it."""
    _segment(b, clips, seg_open)
    if not images.has(id):
        b.missing_images += 1
        return False
    return True


def build_batch(list: DrawList, images: ImageAtlas = ImageAtlas()) -> Batch:
    var b = Batch()
    var clips = List[Rect]()
    var seg_open = False
    for i in range(len(list.cmds)):
        match list.cmds[i]:
            case .fill(r, color):
                _add_quad(b, clips, seg_open, r, color)
            case .stroke(r, color, w):
                if w > 0 and r.w > 0 and r.h > 0:
                    if w * 2 >= r.w or w * 2 >= r.h:
                        _add_quad(b, clips, seg_open, r, color)  # thicker than half the rectangle: it is solid
                    else:
                        _add_quad(b, clips, seg_open, Rect(r.x, r.y, r.w, w), color)
                        _add_quad(b, clips, seg_open, Rect(r.x, r.y + r.h - w, r.w, w), color)
                        _add_quad(b, clips, seg_open, Rect(r.x, r.y + w, w, r.h - 2 * w), color)
                        _add_quad(b, clips, seg_open, Rect(r.x + r.w - w, r.y + w, w, r.h - 2 * w), color)
            case .image(r, tint, id, src):
                if _image_segment(b, clips, seg_open, images, id):
                    var clip = clips[len(clips) - 1] if len(clips) > 0 else Rect(0, 0, 0, 0)
                    var first = b.image_vertex_count()
                    ref ir = images.rects[id]
                    var n = image_quad(
                        b.image_verts, r, images, id, src.x * ir.w, src.y * ir.h, (src.x + src.w) * ir.w, (src.y + src.h) * ir.h,
                        tint, clip, len(clips) > 0,
                    )
                    b._extend(RangeKind.image, first, n)
            case .nine(r, tint, id, insets, mode):
                if _image_segment(b, clips, seg_open, images, id):
                    var clip = clips[len(clips) - 1] if len(clips) > 0 else Rect(0, 0, 0, 0)
                    var first = b.image_vertex_count()
                    var n = nine_slice_quads(b.image_verts, r, images, id, insets, mode, tint, clip, len(clips) > 0)
                    b._extend(RangeKind.image, first, n)
            case .line(r, tint, width, id):
                if _image_segment(b, clips, seg_open, images, id):
                    var clip = clips[len(clips) - 1] if len(clips) > 0 else Rect(0, 0, 0, 0)
                    var first = b.image_vertex_count()
                    var n = image_line(b.image_verts, r, images, id, width, tint, clip, len(clips) > 0)
                    b._extend(RangeKind.image, first, n)
            case .layer():
                b.layers.append(LayerStart(len(b.ranges), b.vertex_count(), len(b.texts), 0))
            case .text(r, color, size, s, style):
                _segment(b, clips, seg_open)
                b.texts.append(TextRun(r, s, color, size, len(b.segments) - 1, style))
            case .clip_push(r):
                clips.append(_intersect(r, clips[len(clips) - 1]) if len(clips) > 0 else r)
                seg_open = False
            case .clip_pop():
                if len(clips) > 0:
                    _ = clips.pop()
                    seg_open = False
    return b^


def build_batch_font(list: DrawList, mut font: SdfFont, images: ImageAtlas = ImageAtlas()) -> Batch:
    """`build_batch` plus the glyph quads of every text run, drawn from `font`. Code points the font lacks are counted in `font.missing`."""
    var b = build_batch(list, images)
    var at = 0
    for i in range(len(b.texts)):
        while at < len(b.layers) and b.layers[at].texts <= i:
            b.layers[at].glyphs = len(b.glyph_verts) // GLYPH_VERT_FLOATS
            at += 1
        ref t = b.texts[i]
        ref seg = b.segments[t.segment]
        append_text(b.glyph_verts, font, t.rect, t.text, t.color, t.size, seg.scissor, seg.clipped, t.style)
    while at < len(b.layers):
        b.layers[at].glyphs = len(b.glyph_verts) // GLYPH_VERT_FLOATS
        at += 1
    return b^
