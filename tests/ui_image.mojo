"""UI images and nine-slice panels (ludens-engine #210): ui/image.mojo, the new DrawList commands and their batches,
the image widgets. Standard library only. `pixi run -e wasm test-ui`."""
from ui.batch import RangeKind, build_batch
from ui.draw import Color, DrawList
from ui.geom import Insets, Rect
from ui.image import IMAGE_VERT_FLOATS, ImageAtlas
from ui.draw import NineFill
from ui.immediate import Theme, Ui

comptime OLD_HASH = UInt64(16093881847445913691)  # the list below hashed by the DrawList before #210


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def atlas() -> ImageAtlas:
    """A 64 x 32 page: image 0 is a 24 x 24 panel at (0, 0) with 8-pixel corners, image 1 an 8 x 8 icon at (32, 0)."""
    var a = ImageAtlas(64, 32)
    _ = a.add(0, 0, 24, 24)
    _ = a.add(32, 0, 8, 8)
    return a^


def corner_quads(v: List[Float32], dst: Rect) -> List[Float32]:
    """The 4 corner quads of a stretched nine-slice (cells 0, 2, 6, 8, 6 vertices each) relative to dst's corners:
    for each, the first vertex's (x - corner x, y - corner y, u, v) and the quad's size."""
    var out = List[Float32]()
    var cells = [0, 2, 6, 8]
    for k in range(4):
        var b = cells[k] * 6 * IMAGE_VERT_FLOATS
        var x0 = v[b]
        var y0 = v[b + 1]
        var x1 = v[b + 4 * IMAGE_VERT_FLOATS]
        var y1 = v[b + 4 * IMAGE_VERT_FLOATS + 1]
        var cx = dst.x if k % 2 == 0 else dst.x + dst.w
        var cy = dst.y if k < 2 else dst.y + dst.h
        out.append(x0 - cx)
        out.append(y0 - cy)
        out.append(v[b + 2])
        out.append(v[b + 3])
        out.append(x1 - x0)
        out.append(y1 - y0)
    return out^


def main() raises:
    var c = Check()

    # a list with only the old commands hashes as before
    var l = DrawList()
    l.fill(Rect(1, 2, 3, 4), Color(0.1, 0.2, 0.3, 0.4))
    l.stroke(Rect(5, 6, 7, 8), Color.rgb(1, 0, 0), 2)
    l.push_clip(Rect(0, 0, 50, 50))
    l.text(Rect(9, 10, 11, 12), "HP 100", Color.rgb(1, 1, 1), 14)
    l.pop_clip()
    c.ok(l.hash() == OLD_HASH, "a list without images keeps its hash (" + String(l.hash()) + ")")
    var lb = build_batch(l)
    c.ok(len(lb.ranges) == 1 and lb.ranges[0].kind == RangeKind.solid and lb.ranges[0].count == lb.vertex_count() and len(lb.image_verts) == 0, "without images: one solid range over every vertex")

    # every field of an image command is in the hash
    var a = atlas()
    var base = DrawList()
    base.image(Rect(10, 10, 32, 32), 1)
    var h0 = base.hash()
    var d1 = DrawList()
    d1.image(Rect(10, 10, 32, 32), 0)
    var d2 = DrawList()
    d2.image(Rect(10, 10, 32, 32), 1, Color(1, 1, 1, 1), Rect(0, 0, 0.5, 1))
    var d3 = DrawList()
    d3.nine_slice(Rect(10, 10, 32, 32), 1, Insets(2, 2, 2, 2))
    var d4 = DrawList()
    d4.nine_slice(Rect(10, 10, 32, 32), 1, Insets(2, 2, 2, 3))
    var d5 = DrawList()
    d5.nine_slice(Rect(10, 10, 32, 32), 1, Insets(2, 2, 2, 2), Color(1, 1, 1, 1), NineFill.tile)
    c.ok(h0 != d1.hash() and h0 != d2.hash() and d3.hash() != d4.hash() and d3.hash() != d5.hash() and h0 != d3.hash(), "image id, source part, insets and mode change the hash")

    # an image: one quad, uv of the icon in the page
    var b = build_batch(base, a)
    c.ok(b.image_vertex_count() == 6 and len(b.ranges) == 1 and b.ranges[0].kind == RangeKind.image, "an image is 6 vertices in one image range")
    c.ok(b.image_verts[2] == 0.5 and b.image_verts[3] == 0.0 and b.image_verts[4 * IMAGE_VERT_FLOATS + 2] == 0.625 and b.image_verts[4 * IMAGE_VERT_FLOATS + 3] == 0.25, "its uv: (32, 0) .. (40, 8) of a 64 x 32 page")
    var half = build_batch(d2, a)
    c.ok(half.image_verts[4 * IMAGE_VERT_FLOATS + 2] == 0.5625, "src (0, 0, 0.5, 1) shows the left half: u1 = 36 / 64")
    var miss = DrawList()
    miss.image(Rect(0, 0, 4, 4), 7)
    c.ok(build_batch(miss, a).missing_images == 1 and build_batch(miss, a).image_vertex_count() == 0, "an unknown image id draws nothing and is counted")

    # painter order: fill, image, fill -> three ranges
    var order = DrawList()
    order.fill(Rect(0, 0, 10, 10), Color.rgb(1, 0, 0))
    order.image(Rect(0, 0, 10, 10), 1)
    order.fill(Rect(2, 2, 4, 4), Color.rgb(0, 1, 0))
    var ob = build_batch(order, a)
    c.ok(len(ob.ranges) == 3 and ob.ranges[0].kind == RangeKind.solid and ob.ranges[1].kind == RangeKind.image and ob.ranges[2].kind == RangeKind.solid and ob.ranges[2].first == 6, "fill, image, fill: three ranges in painter order")

    # nine-slice: the four corners are the same at three sizes
    var sizes = [Rect(10, 10, 40, 30), Rect(100, 50, 200, 120), Rect(0, 0, 17, 300)]
    var ref_c = List[Float32]()
    var same = True
    for i in range(3):
        var n = DrawList()
        n.nine_slice(sizes[i], 0, Insets(8, 8, 8, 8))
        var nb = build_batch(n, a)
        if nb.image_vertex_count() != 54:
            same = False
        var cq = corner_quads(nb.image_verts, sizes[i])
        if i == 0:
            ref_c = cq.copy()
        else:
            for k in range(len(cq)):
                if cq[k] != ref_c[k]:
                    same = False
    c.ok(same, "nine-slice at 40 x 30, 200 x 120, 17 x 300: 9 quads, the 4 corners at the same offsets, sizes and uv")
    c.ok(ref_c[4] == 8 and ref_c[5] == 8 and ref_c[6 * 3] == -8 and ref_c[6 * 3 + 1] == -8, "the corners are 8 x 8 pixels, the bottom-right one ending at the rectangle's corner")
    var small = DrawList()
    small.nine_slice(Rect(0, 0, 8, 8), 0, Insets(8, 8, 8, 8))
    var sb = build_batch(small, a)
    c.ok(sb.image_vertex_count() == 24 and sb.image_verts[4 * IMAGE_VERT_FLOATS] == 4.0, "8 x 8, smaller than two corners: 4 corners scaled to 4 x 4, no edges")
    var tile = DrawList()
    tile.nine_slice(Rect(0, 0, 40, 24), 0, Insets(8, 8, 8, 8), Color(1, 1, 1, 1), NineFill.tile)
    var tb = build_batch(tile, a)
    # centre 24 x 8 tiles 8 x 8: 3 quads; top and bottom edges 3 each; left and right 1 each; corners 4 -> 15 quads
    c.ok(tb.image_vertex_count() == 15 * 6, "tiled 40 x 24: the 24-pixel edges repeat the 8-pixel cell 3 times (" + String(tb.image_vertex_count() // 6) + " quads)")

    # clipping cuts the quad and its uv
    var cl = DrawList()
    cl.push_clip(Rect(0, 0, 14, 100))
    cl.image(Rect(10, 0, 8, 8), 1)
    cl.pop_clip()
    var cb = build_batch(cl, a)
    c.ok(cb.image_verts[IMAGE_VERT_FLOATS] == 14 and cb.image_verts[IMAGE_VERT_FLOATS + 2] == 0.5625, "a clip at x 14 cuts an 8-pixel icon at 10 to 4 pixels and its u to 36 / 64")

    # widgets
    var ui = Ui(Theme.dark())
    ui.begin_frame(0, 0, False, None)
    ui.progress_bar(Rect(0, 0, 100, 10), 0.25, 0, 1, 0, 0, Insets(8, 8, 8, 8))
    var pb = build_batch(ui.list, a)
    var clip_w = ui.list.cmds[1].rect().w
    c.ok(len(ui.list.cmds) == 4 and clip_w == 25, "progress bar with images: back panel, then the fill panel under a clip 25 % wide")
    c.ok(pb.missing_images == 0 and pb.image_vertex_count() > 54, "both panels are drawn")
    var ui2 = Ui(Theme.dark())
    ui2.begin_frame(0, 0, False, None)
    ui2.progress_bar(Rect(0, 0, 100, 10), 3, 0, 4)
    c.ok(ui2.list.cmds[2].rect().w == 75, "progress bar without images: a theme fill 75 % wide")
    var u4 = Ui(Theme.dark())
    u4.begin_frame(5, 5, False, None)
    _ = u4.image_button(Rect(0, 0, 10, 10), 1)
    u4.begin_frame(5, 5, True, None)
    _ = u4.image_button(Rect(0, 0, 10, 10), 1)
    u4.begin_frame(5, 5, False, None)
    var clicked = u4.image_button(Rect(0, 0, 10, 10), 1)
    c.ok(clicked, "an image button clicks on press and release over it")
    var dim = Ui(Theme.dark())
    dim.begin_frame(50, 50, False, None)
    _ = dim.image_button(Rect(0, 0, 10, 10), 1, False)
    c.ok(dim.list.cmds[0].color().r < 0.5, "a disabled image button is dimmed")

    # rounded rectangles: quarters of a disc and its centre, all images, covering the rectangle exactly
    var sizes_r = [Rect(10, 10, 60, 30), Rect(0, 0, 16, 16), Rect(5, 5, 9, 40), Rect(1, 2, 300, 4)]
    for r in sizes_r:
        var rl = DrawList()
        rl.round_fill(r, 8, Color.rgb(1, 1, 1), 1)
        var rb = build_batch(rl, a)
        var area = Float32(0)
        var inside = True
        for i in range(0, len(rb.image_verts), 6 * IMAGE_VERT_FLOATS):
            var x0 = rb.image_verts[i]
            var y0 = rb.image_verts[i + 1]
            var x1 = rb.image_verts[i + 4 * IMAGE_VERT_FLOATS]
            var y1 = rb.image_verts[i + 4 * IMAGE_VERT_FLOATS + 1]
            area += (x1 - x0) * (y1 - y0)
            if x0 < r.x - 0.001 or y0 < r.y - 0.001 or x1 > r.x + r.w + 0.001 or y1 > r.y + r.h + 0.001:
                inside = False
        c.ok(inside and abs(area - r.w * r.h) < 0.01 * r.w * r.h and len(rb.ranges) == 1,
            "round_fill " + String(r.w) + " x " + String(r.h) + ": inside, no gap or overlap (area " + String(area) + "), one range")
    var flat = DrawList()
    flat.round_fill(Rect(0, 0, 9, 9), 4, Color.rgb(1, 1, 1), None)
    flat.round_fill(Rect(0, 0, 9, 9), 0, Color.rgb(1, 1, 1), 1)
    flat.round_fill(Rect(0, 0, 0, 9), 4, Color.rgb(1, 1, 1), 1)
    var fb = build_batch(flat, a)
    c.ok(fb.image_vertex_count() == 0 and fb.vertex_count() == 12, "no disc or no radius: plain rectangles; no width: nothing")

    # lines: their length and thickness, and where a clip cuts them
    var ln = DrawList()
    ln.line(0, 0, 30, 40, 2, Color.rgb(1, 1, 1), 1)
    var v = build_batch(ln, a).image_verts.copy()
    var ex = v[IMAGE_VERT_FLOATS] - v[0]
    var ey = v[IMAGE_VERT_FLOATS + 1] - v[1]
    var tx = v[2 * IMAGE_VERT_FLOATS] - v[0]
    var ty = v[2 * IMAGE_VERT_FLOATS + 1] - v[1]
    c.ok(len(v) == 6 * IMAGE_VERT_FLOATS and abs(ex - 30) < 0.001 and abs(ey - 40) < 0.001 and abs(tx * ex + ty * ey) < 0.01
        and abs(tx * tx + ty * ty - 16) < 0.01, "a line to (30, 40): one quad 50 long, square to it, twice the width with its clear edges")
    var lc = DrawList()
    lc.push_clip(Rect(10, 0, 20, 100))
    lc.line(0, 50, 100, 50, 2, Color.rgb(1, 1, 1), 1)
    lc.line(0, 50, 5, 50, 2, Color.rgb(1, 1, 1), 1)
    lc.line(50, 0, 50, 90, 2, Color.rgb(1, 1, 1), 1)
    lc.line(20, 20, 20, 20, 2, Color.rgb(1, 1, 1), 1)
    lc.line(12, 20, 25, 20, 0, Color.rgb(1, 1, 1), 1)
    lc.pop_clip()
    var lcb = build_batch(lc, a)
    c.ok(lcb.image_vertex_count() == 6 and abs(lcb.image_verts[0] - 10) < 0.001 and abs(lcb.image_verts[IMAGE_VERT_FLOATS] - 30) < 0.001,
        "a clip cuts a line at 10 and 30; lines outside it, without length or width draw nothing")

    # layers: what comes before each
    var la = DrawList()
    la.fill(Rect(0, 0, 9, 9), Color.rgb(1, 0, 0))
    la.text(Rect(0, 0, 9, 9), "under", Color.rgb(1, 1, 1), 14)
    la.layer()
    la.fill(Rect(0, 0, 9, 9), Color.rgb(0, 1, 0))
    la.layer()
    la.layer()
    la.text(Rect(0, 0, 9, 9), "over", Color.rgb(1, 1, 1), 14)
    var lab = build_batch(la, a)
    c.ok(len(lab.layers) == 3 and lab.layers[0].ranges == 1 and lab.layers[0].texts == 1 and lab.layers[1].ranges == 2 and lab.layers[2].ranges == 2
        and lab.layers[2].texts == 1 and len(lab.ranges) == 2, "three layers, one empty: a fill after a layer starts its own range")
    c.ok(len(lb.layers) == 0, "a list that never calls layer() has none")

    # a line of text cut to its width
    var uc = Ui(Theme.dark())
    uc.begin_frame(0, 0, False, None)
    var long = String("大廳的第三根柱子 pillar 03")
    var full = uc.text_width(long)
    c.ok(uc.cut(long, uc.theme.font_size, full + 1) == long, "a text that fits is not cut")
    var fits = True
    for w in range(20, Int(full), 7):
        var got = uc.cut(long, uc.theme.font_size, Float32(w))
        if not got.endswith("…") or (uc.text_width(got) > Float32(w) and got != "…"):
            fits = False
    c.ok(fits, "cut at every width: ends with … and fits, never inside a character")
    c.ok(uc.cut(long, uc.theme.font_size, 0) == "…" and uc.cut("", uc.theme.font_size, 0) == "", "no room: only …; an empty text stays empty")

    print("ui_image:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_image: " + String(c.failed) + " checks failed")
