"""The editor's image atlas (#10): a white disc for rounded corners and the icons, drawn from polylines at start.

`editor_atlas()` is what `EditorMode.hud_images` gives the host: image `DISC` is a disc 128 px wide, and every icon of
editor/icon_lines.mojo (`IC_*`) is there twice, 64 and 32 px wide, so an icon shown at 22 dp is never shrunk more than
to half (the HUD samples without mipmaps). `line_image()` is the cross-section `DrawList.line` stretches. Every texel is white and only its alpha varies: the draw command's tint is
the icon's colour. `icon_id(ic, px)` picks the size for an icon `px` window pixels wide.

A shape is the set of points nearer than half the stroke's width to a segment (round ends and joints come from that),
or inside the polygon for a filled one; a texel's alpha is how far its centre is inside, over one texel."""
from editor.icon_lines import ICON_COUNT, icon_lines
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from std.math import sqrt

comptime DISC = 0
comptime DISC_PX = 128
comptime BIG_PX = 64
comptime SMALL_PX = 32
comptime GRID = Float32(440)  # the icons' 22 units in the data's 1/20 steps
comptime HALF_STROKE = Float32(18)  # 0.9 units
comptime PAGE_W = 1024
comptime GUARD = 2  # clear texels round every image


comptime LINE_PX = 4  # the cross-section of `DrawList.line`: clear, solid, solid, clear


def line_image() -> Int:
    return 1 + 2 * ICON_COUNT


def icon_id(ic: Int, px: Float32) -> Int:
    """The image of icon `ic` for a square of `px` window pixels."""
    return 1 + ic + (ICON_COUNT if px <= Float32(SMALL_PX) else 0)


def _numbers(shape: String) raises -> List[Float32]:
    var out = List[Float32]()
    for t in shape.split(" "):
        if len(out) == 0 and (t == "s" or t == "f"):
            continue
        out.append(Float32(Int(String(t))))
    return out^


def _draw(mut a: SpriteAtlas, x0: Int, y0: Int, px: Int, lines: String) raises:
    """One icon into the px x px square at (x0, y0)."""
    var k = Float32(px) / GRID
    var half = HALF_STROKE * k
    for shape in lines.split(";"):
        var filled = shape.startswith("f")
        var p = _numbers(String(shape))
        var n = len(p) // 2
        for i in range(n):
            var j = min(i + 1, n - 1)
            var ax = p[2 * i] * k
            var ay = p[2 * i + 1] * k
            var bx = p[2 * j] * k
            var by = p[2 * j + 1] * k
            var dx = bx - ax
            var dy = by - ay
            var len2 = dx * dx + dy * dy
            var reach = half + 1
            for ty in range(max(Int(min(ay, by) - reach), 0), min(Int(max(ay, by) + reach) + 1, px)):
                for tx in range(max(Int(min(ax, bx) - reach), 0), min(Int(max(ax, bx) + reach) + 1, px)):
                    var cx = Float32(tx) + 0.5
                    var cy = Float32(ty) + 0.5
                    var t = ((cx - ax) * dx + (cy - ay) * dy) / len2 if len2 > 0 else Float32(0)
                    t = min(max(t, Float32(0)), Float32(1))
                    var ex = cx - ax - t * dx
                    var ey = cy - ay - t * dy
                    _cover(a, x0 + tx, y0 + ty, half - sqrt(ex * ex + ey * ey) + 0.5)
        if filled:
            for ty in range(px):
                for tx in range(px):
                    var cx = Float32(tx) + 0.5
                    var cy = Float32(ty) + 0.5
                    var inside = False
                    for i in range(n - 1):
                        var ay = p[2 * i + 1] * k
                        var by = p[2 * i + 3] * k
                        if (ay > cy) != (by > cy) and cx < p[2 * i] * k + (cy - ay) / (by - ay) * (p[2 * i + 2] - p[2 * i]) * k:
                            inside = not inside
                    if inside:
                        _cover(a, x0 + tx, y0 + ty, 1)


def _cover(mut a: SpriteAtlas, x: Int, y: Int, alpha: Float32):
    var v = UInt8(Int(min(max(alpha, Float32(0)), Float32(1)) * 255 + 0.5))
    var at = (y * a.width + x) * 4 + 3
    if v > a.pixels[at]:
        a.pixels[at] = v


def editor_atlas() raises -> SpriteAtlas:
    var lines = icon_lines()
    var per_big = (PAGE_W - GUARD) // (BIG_PX + GUARD)
    var per_small = (PAGE_W - GUARD) // (SMALL_PX + GUARD)
    var top_big = DISC_PX + 2 * GUARD
    var top_small = top_big + (ICON_COUNT + per_big - 1) // per_big * (BIG_PX + GUARD)
    var a = SpriteAtlas(PAGE_W, top_small + (ICON_COUNT + per_small - 1) // per_small * (SMALL_PX + GUARD) + GUARD)
    a.linear = True
    for i in range(a.width * a.height):
        a.pixels[4 * i] = 255
        a.pixels[4 * i + 1] = 255
        a.pixels[4 * i + 2] = 255
    _ = a.add_frame("disc", AtlasFrame(GUARD, GUARD, DISC_PX, DISC_PX, 0, 0, 0))
    var r = Float32(DISC_PX) / 2
    for y in range(DISC_PX):
        for x in range(DISC_PX):
            var dx = Float32(x) + 0.5 - r
            var dy = Float32(y) + 0.5 - r
            _cover(a, GUARD + x, GUARD + y, r - sqrt(dx * dx + dy * dy) + 0.5)
    for size in range(2):
        var px = BIG_PX if size == 0 else SMALL_PX
        var per = per_big if size == 0 else per_small
        var top = top_big if size == 0 else top_small
        for i in range(ICON_COUNT):
            var x = GUARD + i % per * (px + GUARD)
            var y = top + i // per * (px + GUARD)
            _ = a.add_frame("icon" + String(i) + "_" + String(px), AtlasFrame(x, y, px, px, 0, 0, 0))
            _draw(a, x, y, px, lines[i])
    var lx = 3 * GUARD + DISC_PX
    _ = a.add_frame("line", AtlasFrame(lx, GUARD, LINE_PX, LINE_PX, 0, 0, 0))
    for y in range(1, LINE_PX - 1):
        for x in range(-1, LINE_PX + 1):
            _cover(a, lx + x, GUARD + y, 1)
    return a^
