# tier: unit
"""Lines with markup, variables and effects (ludens-engine #167): game/rich_text.mojo.

Markup parsing (colours, sizes, effects, escapes, unknown tags), variables (text, plural forms per locale, select),
reveal timing (characters a second, speed, pauses, skip), the translation tag check, and layout into `DrawList` runs
(grouping, wrapping, one baseline for mixed sizes, wave and shake off with reduced motion). The font is a synthetic
`FontMetrics`: em 10, every printable ASCII advance 6, space 4, so positions are worked out by hand.
`pixi run -e wasm test-rich-text`."""
from game.rich_text import FX_SHAKE, FX_WAVE, RichStyle, Typewriter, Vars, effect_offset, layout, markup_problems, parse, place
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.loc import Localizer, PLURAL_ONE_OTHER, PLURAL_OTHER, StringTable
from ui.sdf_font import FontMetrics, Glyph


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


def _metrics() -> FontMetrics:
    var g = List[Glyph]()
    g.append(Glyph(0, 0, 0, 6, 8, 0, -8, 6.0))
    for cp in range(32, 127):
        g.append(Glyph(cp, 0, 0, 0 if cp == 32 else 6, 8, 0, -8, Float32(4.0) if cp == 32 else Float32(6.0)))
    return FontMetrics(g^, 10.0, 4.0, 8.0, 2.0, 0.0)


def _loc() -> Localizer:
    var loc = Localizer()
    var en = StringTable("en", PLURAL_ONE_OTHER)
    en.add_plural("items.count", "{n} coins", one="{n} coin")
    loc.add_table(en^)
    var zh = StringTable("zh-TW", PLURAL_OTHER, fallback="en")
    zh.add_plural("items.count", "{n} 枚金幣")
    loc.add_table(zh^)
    return loc^


def test_markup(mut c: Check):
    var loc = _loc()
    var st = RichStyle(size=10.0, cps=40.0)
    var rt = parse("Hi [em]you[/em], [color=#ff0000]red[/color] [size=2]BIG[/size] [wave]wa[/wave][shake]s[/shake] [[x] {{y}", Vars(), loc, st)
    c.ok(rt.unknown == 0, "no unknown tags")
    c.ok(rt.plain == "Hi you, red BIG was [x] {y}", "plain text: " + rt.plain)
    c.ok(rt.glyphs[3].color.r == st.emphasis.r and rt.glyphs[3].color.b == st.emphasis.b, "[em] colour")
    c.ok(rt.glyphs[2].color.r == 1.0 and rt.glyphs[2].color.g == 1.0, "before [em]: the base colour")
    c.ok(rt.glyphs[8].color.r == 1.0 and rt.glyphs[8].color.g == 0.0, "[color=#ff0000]")
    c.ok(rt.glyphs[12].scale == 2.0 and rt.glyphs[15].scale == 1.0, "[size=2] on BIG only")
    c.ok(rt.glyphs[16].fx == FX_WAVE and rt.glyphs[18].fx == FX_SHAKE and rt.glyphs[19].fx == 0, "wave and shake spans")
    var bad = parse("a [blink]b[/em] {nobody}", Vars(), loc, st)
    c.ok(bad.unknown == 3 and bad.plain == "a [blink]b[/em] {nobody}", "unknown tag, stray closing tag and unknown variable drawn as written, counted: " + String(bad.unknown))
    c.ok(bad.glyphs[len(bad.glyphs) - 1].color.r == 1.0, "a stray [/em] does not pop the base colour")


def test_vars(mut c: Check):
    var loc = _loc()
    var st = RichStyle()
    var v = Vars()
    v.set("player", "Ada")
    v.set_int("n", 1)
    v.set("g", "f")
    var line = "{player} has {n:plural:items.count}. {g:select:f=She,m=He,other=They} waits."
    c.ok(parse(line, v, loc, st).plain == "Ada has 1 coin. She waits.", "en, n=1, f")
    v.set_int("n", 3)
    v.set("g", "x")
    c.ok(parse(line, v, loc, st).plain == "Ada has 3 coins. They waits.", "en, n=3, other")
    _ = loc.set_locale("zh-TW")
    c.ok(parse("{n:plural:items.count}", v, loc, st).plain == "3 枚金幣", "zh-TW plural form")


def test_reveal(mut c: Check):
    var loc = _loc()
    var st = RichStyle(size=10.0, cps=40.0)  # 25 ms a character
    var rt = parse("ab cd[pause=400]e[speed=2]fg[/speed]h", Vars(), loc, st)
    var want = List[Float32]()
    for x in [0.0, 25.0, 50.0, 50.0, 75.0, 500.0, 525.0, 537.5, 550.0]:
        want.append(Float32(x))
    var got_ok = len(rt.glyphs) == len(want)
    for i in range(min(len(want), len(rt.glyphs))):
        if rt.glyphs[i].reveal_ms != want[i]:
            got_ok = False
            print("    glyph", i, "at", rt.glyphs[i].reveal_ms, "want", want[i])
    c.ok(got_ok, "reveal times: 25 ms a char, a space takes none, a 400 ms pause, speed 2 halves")
    c.ok(rt.end_ms == 550.0, "end at 550 ms")
    var tw = Typewriter()
    c.ok(tw.visible(rt) == 1, "at 0 ms: the first glyph")
    tw.advance(60)
    c.ok(tw.visible(rt) == 4, "at 60 ms: 'ab ' and 'c'")
    tw.advance(400)
    c.ok(tw.visible(rt) == 5 and not tw.done(rt), "at 460 ms: waiting in the pause")
    tw.skip()
    c.ok(tw.visible(rt) == len(rt.glyphs) and tw.done(rt), "skip: everything")


def test_problems(mut c: Check):
    var src = "[em]{player}[/em] waits [pause=400]for {n:plural:items.count}."
    c.ok(len(markup_problems(src, "{n:plural:items.count} [pause=400] [em]{player}[/em] 等待")) == 0, "same tags in another order: fine")
    var p = markup_problems(src, "[em]{player}[/em] 等待 [pause=200] {n}")
    c.ok(len(p) == 4, "changed pause and plural: 2 missing, 2 extra, got " + String(len(p)))
    c.ok(p[0] == "missing [pause=400]", "first problem: " + (p[0] if len(p) > 0 else String("none")))


def test_layout(mut c: Check):
    var loc = _loc()
    var m = _metrics()
    var st = RichStyle(size=10.0, cps=40.0)
    var rt = parse("aaa [em]bb[/em] cc", Vars(), loc, st)
    var dl = DrawList()
    var runs = layout(dl, rt, m, st, Rect(100, 50, 0, 0), len(rt.glyphs))
    c.ok(runs == 3 and dl.count() == 3, "three runs: 'aaa ', 'bb', ' cc'")
    c.ok(dl.cmds[0].text_of() == "aaa " and dl.cmds[1].text_of() == "bb" and dl.cmds[2].text_of() == " cc", "run texts")
    c.ok(dl.cmds[1].rect().x == 100 + 3 * 6 + 4, "second run starts after 'aaa ' (22 px)")
    c.ok(dl.cmds[0].rect().y == 50, "top of the first line at the rect top")
    var wrapped = place(parse("aaaa bbbb cccc", Vars(), loc, st), m, st, 60)
    c.ok(wrapped[5].line == 0 and wrapped[10].line == 1 and wrapped[10].x == 0, "60 px: 'aaaa bbbb' fits (52), 'cccc' wraps")
    var mixed = parse("a[size=2]B[/size]", Vars(), loc, st)
    var dm = DrawList()
    _ = layout(dm, mixed, m, st, Rect(0, 0, 0, 0), 2)
    # line ascent 8 * 2 = 16: 'a' (ascent 8) top at 8, 'B' (ascent 16) top at 0: both baselines at 16
    c.ok(dm.cmds[0].rect().y == 8 and dm.cmds[1].rect().y == 0 and dm.cmds[1].size() == 20, "mixed sizes share a baseline")
    var fx = parse("[wave]ab[/wave][shake]c[/shake]", Vars(), loc, st)
    var moved = False
    for t in range(10):
        var o = effect_offset(fx.glyphs[0], 0, Float32(t) * 0.1, UInt64(t), st, False)
        if o[1] != 0:
            moved = True
    c.ok(moved, "wave moves a glyph")
    var still = True
    for t in range(10):
        for i in range(3):
            var o = effect_offset(fx.glyphs[i], i, Float32(t) * 0.1, UInt64(t), st, True)
            if o[0] != 0 or o[1] != 0:
                still = False
    c.ok(still, "reduced motion: no wave, no shake")
    var dfx = DrawList()
    c.ok(layout(dfx, fx, m, st, Rect(0, 0, 0, 0), 3) == 3, "each moving glyph is its own run")
    var partial = DrawList()
    c.ok(layout(partial, rt, m, st, Rect(0, 0, 0, 0), 5) == 2 and partial.cmds[1].text_of() == "b", "visible 5: 'aaa ' and 'b'")


def main() raises:
    var c = Check()
    test_markup(c)
    test_vars(c)
    test_reveal(c)
    test_problems(c)
    test_layout(c)
    print("rich_text: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("rich_text: " + String(c.failed) + " checks failed")
