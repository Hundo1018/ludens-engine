"""Typography on the committed atlas (ludens-engine #198): the `.lfont` v2 heights and kerning table, kerning in measuring,
wrapping and drawing, tabular digits, ink bounds, outline and shadow coverage, a v1 file still loading, the default style
giving the quads and pixels it gave before, and baseline alignment in ui/layout.mojo. Standard library only.
`pixi run -e wasm test-ui`."""
from ui.batch import build_batch_font
from ui.draw import Color, DrawList, TextStyle
from ui.geom import Insets, Rect
from ui.layout import ALIGN_BASELINE, ROW, Node, Tree
from ui.sdf_font import FontMetrics, Glyph, GLYPH_QUAD_VERTS, GLYPH_VERT_FLOATS, SdfFont, append_text, hash_bytes, render_text
from ui.text import TEXT_KERN, TEXT_TABULAR

comptime FONT = "assets/fonts/NotoSansTC-Regular-24.lfont"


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


def file_bytes() raises -> List[UInt8]:
    with open(FONT, "r") as f:
        return f.read_bytes()


def as_v1(b: List[UInt8]) -> List[UInt8]:
    """The same font written as version 1: no heights, no kerning table, the atlas moved up to its v1 offset."""
    var n = Int(b[16]) | (Int(b[17]) << 8) | (Int(b[18]) << 16) | (Int(b[19]) << 24)
    var kat = 48 + 20 * n
    var kn = Int(b[kat]) | (Int(b[kat + 1]) << 8) | (Int(b[kat + 2]) << 16) | (Int(b[kat + 3]) << 24)
    var v2_atlas = (kat + 4 + 12 * kn + 15) // 16 * 16
    var v1_atlas = (kat + 15) // 16 * 16
    var out = List[UInt8]()
    for i in range(kat):
        out.append(b[i])
    out[4] = 1
    for i in range(40, 48):
        out[i] = 0
    while len(out) < v1_atlas:
        out.append(0)
    for i in range(v2_atlas, len(b)):
        out.append(b[i])
    return out^


def ink(img: List[UInt8]) -> Int:
    var n = 0
    for i in range(len(img)):
        if img[i] >= 128:
            n += 1
    return n


def main() raises:
    var c = Check()
    var font = SdfFont(file_bytes())
    var m = font.m.copy()
    print("  cap height", m.cap_height, "x height", m.x_height, "kerning pairs", len(m.kerns), "digit advance", m.digit_advance)
    c.ok(abs(m.cap_height - 17.592) < 1e-3 and abs(m.x_height - 13.032) < 1e-3, "v2 heights: 733 and 543 of 1000 units at em 24")
    c.ok(len(m.kerns) == 3351, "3351 kerning pairs")

    # kerning
    var av = font.measure("AV", 24, TEXT_KERN)
    var av0 = font.measure("AV", 24)
    var to = font.measure("To", 24, TEXT_KERN)
    var to0 = font.measure("To", 24)
    print("  AV", av0, "->", av, " To", to0, "->", to, " kern(A,V)", m.kern(0x41, 0x56), "kern(T,o)", m.kern(0x54, 0x6F))
    c.ok(av < av0 and to < to0, "kerning: AV and To are narrower than without it")
    c.ok(abs((to0 - to) - (-m.kern(0x54, 0x6F))) < 1e-4, "the difference is the pair's value (at em 24 = size 24)")
    c.ok(m.kern(0x41, 0x42) == 0 and m.kern(0x6C34, 0x6C34) == 0, "no pair: 0 (AB, CJK)")
    c.ok(font.measure("A\nV", 24, TEXT_KERN) == font.measure("A\nV", 24), "no kerning across a line break")
    # wrapping with kerning: the line widths are the kerned ones
    var lines = font.wrap("AVATAR To AVATAR", 24, 1e30, TEXT_KERN)
    c.ok(len(lines) == 1 and abs(lines[0].width - font.measure("AVATAR To AVATAR", 24, TEXT_KERN)) < 1e-3, "wrap with kerning: the line's width is the kerned width")
    # drawing with kerning: the V of AV starts closer to the A
    var plain = List[Float32]()
    append_text(plain, font, Rect(0, 0, 0, 0), "AV", Color.rgb(1, 1, 1), 24, Rect(0, 0, 0, 0), False)
    var kst = TextStyle()
    kst.kerning = True
    var kerned = List[Float32]()
    append_text(kerned, font, Rect(0, 0, 0, 0), "AV", Color.rgb(1, 1, 1), 24, Rect(0, 0, 0, 0), False, kst)
    var q = GLYPH_QUAD_VERTS * GLYPH_VERT_FLOATS
    c.ok(abs((plain[q] - kerned[q]) + m.kern(0x41, 0x56)) < 1e-4 and plain[0] == kerned[0], "drawn: the V moves left by the pair, the A stays")

    # tabular digits
    var one = font.measure("1", 24, TEXT_TABULAR)
    var eight = font.measure("8", 24, TEXT_TABULAR)
    print("  1 and 8:", font.measure("1", 24), font.measure("8", 24), "proportional;", one, eight, "tabular")
    c.ok(one == eight and one == m.digit_advance, "tabular: 1 and 8 take the same width, the widest digit's")
    c.ok(font.measure("1111", 24, TEXT_TABULAR) == font.measure("8888", 24, TEXT_TABULAR), "a changing number keeps its width")
    c.ok(font.measure("AbC", 24, TEXT_TABULAR) == font.measure("AbC", 24), "letters are untouched")
    # Noto Sans CJK's digits are all 13.5 px already; a font with proportional digits (1 narrower than 8) shows the change
    var gl = List[Glyph]()
    gl.append(Glyph(0, 0, 0, 0, 0, 0, 0, 10))
    gl.append(Glyph(0x31, 0, 0, 0, 0, 0, 0, 6))
    gl.append(Glyph(0x38, 0, 0, 0, 0, 0, 0, 12))
    gl.append(Glyph(0x41, 0, 0, 0, 0, 0, 0, 14))
    var prop = FontMetrics(gl^, 24, 4, 20, 4, 0)
    print("  proportional digits: 1", prop.measure("1", 24), "8", prop.measure("8", 24), "; tabular", prop.measure("1", 24, TEXT_TABULAR), prop.measure("8", 24, TEXT_TABULAR))
    c.ok(prop.measure("1", 24) < prop.measure("8", 24) and prop.measure("1", 24, TEXT_TABULAR) == prop.measure("8", 24, TEXT_TABULAR), "proportional digits: 6 and 12 wide, tabular: both 12")
    c.ok(prop.measure("1A", 24, TEXT_TABULAR) == 26, "a letter after a tabular digit keeps its own advance")

    # ink bounds
    var ib = font.ink_bounds("x", 24)
    var cap = font.ink_bounds("H", 24)
    print("  ink x", ib.x, ib.y, ib.w, ib.h, " ink H", cap.x, cap.y, cap.w, cap.h, " baseline", font.baseline(24))
    c.ok(abs(cap.h - m.cap_height) <= 1.0, "the ink of H is the cap height within a pixel")
    c.ok(abs(ib.h - m.x_height) <= 1.5, "the ink of x is the x height within 1.5 px")
    c.ok(abs((cap.y + cap.h) - font.baseline(24)) <= 1.0 and abs((ib.y + ib.h) - font.baseline(24)) <= 1.0, "both sit on the baseline")
    var hh = font.ink_bounds("HH", 24)
    c.ok(abs(hh.w - (font.measure("H", 24) + cap.w)) <= 1.0, "two H: the second H's ink one advance to the right")
    var e = font.ink_bounds("   ", 24)
    c.ok(e.w == 0 and e.h == 0, "spaces have no ink")

    # outline and shadow coverage
    var base_img = render_text(font, "Score 1234", 24, 0, 200, 40)
    var ost = TextStyle()
    ost.outline_px = 2
    var out_img = render_text(font, "Score 1234", 24, 0, 200, 40, ost)
    var sst = TextStyle()
    sst.shadow_dx = 3
    sst.shadow_dy = 3
    var sh_img = render_text(font, "Score 1234", 24, 0, 200, 40, sst)
    print("  covered pixels: plain", ink(base_img), " outline 2 px", ink(out_img), " shadow", ink(sh_img))
    c.ok(ink(out_img) > ink(base_img) * 3 // 2, "a 2 px outline covers more than 1.5 x the pixels")
    var inside = True
    for i in range(len(base_img)):
        if out_img[i] < base_img[i]:
            inside = False
    c.ok(inside, "the outline never covers less than the text")
    c.ok(ink(sh_img) > ink(base_img), "the shadow adds pixels")
    var verts = List[Float32]()
    var both = TextStyle()
    both.outline_px = 1
    both.shadow_dx = 2
    append_text(verts, font, Rect(0, 0, 0, 0), "Ab", Color.rgb(1, 1, 1), 24, Rect(0, 0, 0, 0), False, both)
    c.ok(len(verts) == 3 * 2 * q, "shadow, outline and text: three quads per glyph")
    c.ok(verts[8] == 1 and verts[2 * q + 8] == 1 and verts[4 * q + 8] == 0, "bias: the shadow and outline carry 1 px, the text 0")
    c.ok(verts[0] == verts[4 * q] + 2, "the shadow is 2 px right of the text")

    # the default style gives what plain text gave
    var dl = DrawList()
    dl.text(Rect(0, 0, 0, 0), "AV 1188", Color.rgb(1, 1, 1), 24)
    var dl2 = DrawList()
    dl2.text_styled(Rect(0, 0, 0, 0), "AV 1188", Color.rgb(1, 1, 1), 24, TextStyle())
    c.ok(dl.hash() == dl2.hash(), "a default TextStyle hashes as plain text")
    var dl3 = DrawList()
    dl3.text_styled(Rect(0, 0, 0, 0), "AV 1188", Color.rgb(1, 1, 1), 24, kst)
    c.ok(dl.hash() != dl3.hash(), "a style changes the hash")
    var b1 = build_batch_font(dl, font)
    var b2 = build_batch_font(dl2, font)
    var same = len(b1.glyph_verts) == len(b2.glyph_verts)
    for i in range(len(b1.glyph_verts)):
        if same and b1.glyph_verts[i] != b2.glyph_verts[i]:
            same = False
    c.ok(same, "and the same glyph quads")

    # a v1 file
    var v1 = SdfFont(as_v1(file_bytes()))
    c.ok(len(v1.m.kerns) == 0 and v1.m.cap_height == 0, "v1: loads, no kerning, no heights")
    c.ok(hash_bytes(render_text(v1, "Score 1234 永遠", 24, 0, 240, 40)) == hash_bytes(render_text(font, "Score 1234 永遠", 24, 0, 240, 40)), "v1 and v2 draw the same pixels")
    c.ok(v1.measure("AV", 24, TEXT_KERN) == av0, "v1 with kerning asked: no pairs, the plain width")

    # baseline alignment: a 16 px and a 32 px label in one row share a baseline
    var tree = Tree()
    var row = Node()
    row.direction = ROW
    row.align = ALIGN_BASELINE
    row.padding = Insets(4, 4, 4, 4)
    var root = tree.add(row^)
    var sizes = [Float32(16), Float32(32), Float32(24)]
    var ids = List[Int]()
    for i in range(3):
        var n = Node()
        n.content_w = font.measure("Hg", sizes[i])
        n.content_h = font.line_height(sizes[i])
        n.baseline = font.baseline(sizes[i])
        ids.append(tree.add(n^, root))
    var icon = Node()  # no baseline: its bottom edge sits on the line
    icon.width = 10
    icon.height = 12
    var icon_id = tree.add(icon^, root)
    tree.layout(root, Rect(0, 0, 400, 200))
    var line = tree.rect(ids[1]).y + font.baseline(32)
    var aligned = True
    for i in range(3):
        if abs(tree.rect(ids[i]).y + font.baseline(sizes[i]) - line) > 1e-4:
            aligned = False
    print("  baseline at", line, "; rows", tree.rect(ids[0]).y, tree.rect(ids[1]).y, tree.rect(ids[2]).y, "; icon", tree.rect(icon_id).y, "; row height", tree.rect(root).h)
    c.ok(aligned, "ALIGN_BASELINE: 16, 32 and 24 px labels share one baseline")
    c.ok(abs(tree.rect(icon_id).y + 12 - line) < 1e-4, "a child with no baseline sits on it with its bottom edge")
    c.ok(abs(tree.rect(ids[1]).y - 4) < 1e-4, "the tallest ascent starts at the padding")
    var want_h = Float32(4 + 4) + font.baseline(32) + (font.line_height(32) - font.baseline(32))
    c.ok(abs(tree.measure(root)[1] - want_h) < 1e-3, "the row measures ascent + descent + padding")
    c.ok(abs(tree.baseline_of(root) - line) < 1e-4, "the row reports the shared baseline to its parent")

    print("ui_typography:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("ui_typography failed")
