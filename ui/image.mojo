"""Images for the UI (ludens-engine #210): the table of pictures in one RGBA8 page, and how `DrawList.image` and
`DrawList.nine_slice` turn into textured quads.

`ImageAtlas` is plain data: the page size and, per image id, its pixel rectangle in the page. `ui/` knows no file format
and no GPU; the host fills the table (from a sprite atlas: `app/ui_images.mojo`) and uploads the page. Image ids are
indices into the table.

Nine-slice: `insets` are pixels of the source image (left, top, right, bottom). The four corners are drawn at the
image's own pixel size; the edges stretch along their length (or repeat, `NINE_TILE`), the centre fills the rest. The
insets must leave at least one source pixel between them on each axis, or the edges and centre have nothing to show. A
rectangle smaller than the two corners together scales the corners down evenly so they still meet. Every quad is cut to
the clip rectangle on the CPU with its texture coordinates cut by the same fraction, like the glyph quads.

Vertex format: 8 floats, x y u v r g b a; u, v are normalised page coordinates."""
from ui.draw import Color
from ui.geom import Insets, Rect
from std.math import sqrt

comptime IMAGE_VERT_FLOATS = 8
comptime NINE_STRETCH = 0
comptime NINE_TILE = 1


struct ImageAtlas(Copyable, Movable):
    var page_w: Int
    var page_h: Int
    var rects: List[Rect]  # per image id: pixels in the page
    var linear: Bool  # sample with linear filtering (False: nearest, for pixel art)

    def __init__(out self, page_w: Int = 0, page_h: Int = 0, linear: Bool = False):
        self.page_w = page_w
        self.page_h = page_h
        self.rects = List[Rect]()
        self.linear = linear

    def add(mut self, x: Float32, y: Float32, w: Float32, h: Float32) -> Int:
        self.rects.append(Rect(x, y, w, h))
        return len(self.rects) - 1

    def has(self, id: Int) -> Bool:
        return id >= 0 and id < len(self.rects) and self.page_w > 0 and self.page_h > 0


def _v(mut out: List[Float32], x: Float32, y: Float32, u: Float32, v: Float32, c: Color):
    out.append(x)
    out.append(y)
    out.append(u)
    out.append(v)
    out.append(c.r)
    out.append(c.g)
    out.append(c.b)
    out.append(c.a)


def image_quad(
    mut out: List[Float32], dst: Rect, atlas: ImageAtlas, id: Int, sx0: Float32, sy0: Float32, sx1: Float32,
    sy1: Float32, tint: Color, clip: Rect, clipped: Bool,
) -> Int:
    """One quad: `dst` in target pixels shows source pixels (sx0, sy0) .. (sx1, sy1) of image `id`, cut to `clip`.
    Returns the vertices written (0 or 6)."""
    var x0 = dst.x
    var y0 = dst.y
    var x1 = dst.x + dst.w
    var y1 = dst.y + dst.h
    if not (x1 > x0 and y1 > y0):
        return 0
    var u0 = sx0
    var v0 = sy0
    var u1 = sx1
    var v1 = sy1
    if clipped:
        var cx0 = clip.x
        var cy0 = clip.y
        var cx1 = clip.x + clip.w
        var cy1 = clip.y + clip.h
        if x0 < cx0:
            u0 += (u1 - u0) * (cx0 - x0) / (x1 - x0)
            x0 = cx0
        if x1 > cx1:
            u1 -= (u1 - u0) * (x1 - cx1) / (x1 - x0)
            x1 = cx1
        if y0 < cy0:
            v0 += (v1 - v0) * (cy0 - y0) / (y1 - y0)
            y0 = cy0
        if y1 > cy1:
            v1 -= (v1 - v0) * (y1 - cy1) / (y1 - y0)
            y1 = cy1
        if not (x1 > x0 and y1 > y0):
            return 0
    var r = atlas.rects[id]
    var pw = Float32(atlas.page_w)
    var ph = Float32(atlas.page_h)
    var a0 = (r.x + u0) / pw
    var b0 = (r.y + v0) / ph
    var a1 = (r.x + u1) / pw
    var b1 = (r.y + v1) / ph
    _v(out, x0, y0, a0, b0, tint)
    _v(out, x1, y0, a1, b0, tint)
    _v(out, x0, y1, a0, b1, tint)
    _v(out, x1, y0, a1, b0, tint)
    _v(out, x1, y1, a1, b1, tint)
    _v(out, x0, y1, a0, b1, tint)
    return 6


def image_line(
    mut out: List[Float32], v: Rect, atlas: ImageAtlas, id: Int, width: Float32, tint: Color, clip: Rect, clipped: Bool,
) -> Int:
    """A line from (v.x, v.y) along (v.w, v.h) as one quad turned to its direction, `width` pixels thick; image `id` is its
    cross-section (`DrawList.line`). The line is cut where its middle leaves `clip`. Returns the vertices written (0 or 6)."""
    var t0 = Float32(0)
    var t1 = Float32(1)
    if clipped:  # Liang-Barsky
        var p = [-v.w, v.w, -v.h, v.h]
        var q = [v.x - clip.x, clip.x + clip.w - v.x, v.y - clip.y, clip.y + clip.h - v.y]
        for i in range(4):
            if p[i] == 0:
                if q[i] < 0:
                    return 0
            elif p[i] < 0:
                t0 = max(t0, q[i] / p[i])
            else:
                t1 = min(t1, q[i] / p[i])
    var length = sqrt(v.w * v.w + v.h * v.h)
    if not (length > 0) or not (t1 > t0) or not (width > 0):
        return 0
    var x0 = v.x + v.w * t0
    var y0 = v.y + v.h * t0
    var x1 = v.x + v.w * t1
    var y1 = v.y + v.h * t1
    var nx = -v.h / length * width  # the image's outer texels are clear: twice the width from edge to edge
    var ny = v.w / length * width
    var r = atlas.rects[id]
    var u = (r.x + r.w / 2) / Float32(atlas.page_w)
    var top = r.y / Float32(atlas.page_h)
    var low = (r.y + r.h) / Float32(atlas.page_h)
    _v(out, x0 + nx, y0 + ny, u, top, tint)
    _v(out, x1 + nx, y1 + ny, u, top, tint)
    _v(out, x0 - nx, y0 - ny, u, low, tint)
    _v(out, x1 + nx, y1 + ny, u, top, tint)
    _v(out, x1 - nx, y1 - ny, u, low, tint)
    _v(out, x0 - nx, y0 - ny, u, low, tint)
    return 6


def _tiled(
    mut out: List[Float32], dst: Rect, atlas: ImageAtlas, id: Int, sx0: Float32, sy0: Float32, sx1: Float32,
    sy1: Float32, scale: Float32, tile_x: Bool, tile_y: Bool, tint: Color, clip: Rect, clipped: Bool,
) -> Int:
    """The source cell repeated over dst at `scale` along the axes that tile (stretched along the others); the last
    tile on each axis shows only the part that fits."""
    var n = 0
    var step_x = (sx1 - sx0) * scale if tile_x else dst.w
    var step_y = (sy1 - sy0) * scale if tile_y else dst.h
    if not (step_x > 0 and step_y > 0):
        return 0
    var y = dst.y
    while y < dst.y + dst.h:
        var h = min(step_y, dst.y + dst.h - y)
        var ey = sy0 + (sy1 - sy0) * (h / step_y)
        var x = dst.x
        while x < dst.x + dst.w:
            var w = min(step_x, dst.x + dst.w - x)
            var ex = sx0 + (sx1 - sx0) * (w / step_x)
            n += image_quad(out, Rect(x, y, w, h), atlas, id, sx0, sy0, ex, ey, tint, clip, clipped)
            x += step_x
        y += step_y
    return n


def nine_slice_quads(
    mut out: List[Float32], dst: Rect, atlas: ImageAtlas, id: Int, insets: Insets, mode: Int, tint: Color, clip: Rect,
    clipped: Bool,
) -> Int:
    """The quads of a nine-slice panel; returns the vertices written."""
    var src = atlas.rects[id]
    var l = insets.left
    var t = insets.top
    var r = insets.right
    var b = insets.bottom
    var s = Float32(1)
    if l + r > 0 and dst.w < l + r:
        s = min(s, dst.w / (l + r))
    if t + b > 0 and dst.h < t + b:
        s = min(s, dst.h / (t + b))
    var xs = [dst.x, dst.x + l * s, dst.x + dst.w - r * s, dst.x + dst.w]
    var ys = [dst.y, dst.y + t * s, dst.y + dst.h - b * s, dst.y + dst.h]
    var us = [Float32(0), l, src.w - r, src.w]
    var vs = [Float32(0), t, src.h - b, src.h]
    var n = 0
    for j in range(3):
        for i in range(3):
            var cell = Rect(xs[i], ys[j], xs[i + 1] - xs[i], ys[j + 1] - ys[j])
            if not (cell.w > 0 and cell.h > 0) or not (us[i + 1] > us[i] and vs[j + 1] > vs[j]):
                continue
            var corner = i != 1 and j != 1
            if mode == NINE_TILE and not corner:
                n += _tiled(out, cell, atlas, id, us[i], vs[j], us[i + 1], vs[j + 1], s, i == 1, j == 1, tint, clip, clipped)
            else:
                n += image_quad(out, cell, atlas, id, us[i], vs[j], us[i + 1], vs[j + 1], tint, clip, clipped)
    return n
