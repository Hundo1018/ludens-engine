# Dialogue presentation state of game/dialogue_view.mojo (ludens-engine #216), CPU only: the reveal timetable for English
# and CJK lines with punctuation pauses, markup pauses and speed changes; the advance button; auto play hold times;
# skipping read lines and stopping at unread ones and at choices; the backlog ring and its bytes; the read set's rows.
from harness.runner import Suite
from game.dialogue_view import (
    ADV_NEXT, ADV_REVEALED, NO_CHOICE, PLAY_AUTO, PLAY_MANUAL, PLAY_SKIP, VIEW_NEXT, VIEW_NONE,
    Backlog, BacklogEntry, DialogueView, ReadSet, RevealConfig, Typewriter,
)


def shown_at(text: String, ms: Int) -> String:
    var tw = Typewriter()
    tw.start(text, RevealConfig())
    var t = 0
    while t < ms:
        tw.step(1)
        t += 1
    return tw.visible_text()


def run_until_next(mut v: DialogueView, limit_ms: Int) -> Int:
    """Fixed steps of 10 ms until the view asks for the next line; the time taken, or -1."""
    var t = 0
    while t < limit_ms:
        t += 10
        if v.step(10) == VIEW_NEXT:
            return t
    return -1


def main() raises:
    var s = Suite("game_dialogue_view")

    # English: 25 ms a letter at 40/s, 120 ms after the comma, the space free, 300 ms would follow the full stop.
    var tw = Typewriter()
    tw.start("Hello, world.", RevealConfig())
    s.check(tw.count() == 13, "13 code points")
    s.check(tw.total_ms() == 420, "Hello, world. takes 420 ms, got " + String(tw.total_ms()))
    s.check(shown_at("Hello, world.", 80) == "Hel", "80 ms shows Hel")
    s.check(shown_at("Hello, world.", 150) == "Hello,", "150 ms shows Hello,")
    s.check(shown_at("Hello, world.", 269) == "Hello,", "the pause after the comma holds until 270 ms")
    s.check(shown_at("Hello, world.", 270) == "Hello, ", "270 ms shows the space")
    s.check(shown_at("Hello, world.", 295) == "Hello, w", "295 ms shows w")

    # CJK: one code point each (3 bytes), full-width comma pauses short.
    var cjk = Typewriter()
    cjk.start("你好，世界。", RevealConfig())
    s.check(cjk.count() == 6, "6 CJK code points")
    s.check(cjk.total_ms() == 270, "你好，世界。 takes 270 ms, got " + String(cjk.total_ms()))
    s.check(shown_at("你好，世界。", 75) == "你好，", "75 ms shows 你好，")
    s.check(shown_at("你好，世界。", 219) == "你好，", "the full-width comma holds until 220 ms")
    s.check(shown_at("你好，世界。", 220) == "你好，世", "220 ms shows 世")
    for ms in range(0, 300, 7):
        var tw2 = Typewriter()
        tw2.start("你好，世界。", RevealConfig())
        tw2.step(ms)
        if tw2.visible_bytes() % 3 != 0:
            s.check(False, "visible bytes cut a character at " + String(ms) + " ms")

    # Markup pauses and speed (what #167 will call): a pause of 100 ms before c, then the line at double speed.
    var mk = Typewriter()
    mk.start("abcd", RevealConfig())
    mk.add_pause(2, 100)
    s.check(mk.total_ms() == 200, "a 100 ms pause before c: 200 ms, got " + String(mk.total_ms()))
    mk.set_speed(0, 200)
    s.check(mk.total_ms() == 150, "at 200 %: 150 ms, got " + String(mk.total_ms()))
    var instant = Typewriter()
    instant.start("abc", RevealConfig(0, 120, 300))
    s.check(instant.whole and instant.visible() == 3, "0 chars/s shows the line at once")

    # The advance button: first press reveals, second asks for the next line.
    var pr = Typewriter()
    pr.start("Press me.", RevealConfig())
    pr.step(30)
    s.check(pr.press() == ADV_REVEALED and pr.visible_text() == "Press me.", "a press mid-line shows the whole line")
    s.check(pr.press() == ADV_NEXT, "the second press asks for the next line")

    # Manual view: press, press -> next; the line is read and in the backlog.
    var v = DialogueView()
    v.show(7, 100, "Hi there.")
    s.check(v.press() == VIEW_NONE, "manual: the first press only reveals")
    s.check(v.press() == VIEW_NEXT, "manual: the second press asks for the next line")
    s.check(v.read.contains(100) and len(v.backlog) == 1, "the line is read and in the backlog")

    # Auto: once the 9 code points are shown, the line is held 1000 + 50 * 9 ms.
    v.set_mode(PLAY_AUTO)
    v.show(7, 101, "Auto line")
    var reveal = v.typewriter.total_ms()
    var t_auto = run_until_next(v, 5000)
    s.check(v.hold_ms() == 1450, "auto holds 1000 + 50 x 9 = 1450 ms, got " + String(v.hold_ms()))
    s.check(t_auto >= reveal + 1450 and t_auto < reveal + 1450 + 20, "auto asks for the next line after reveal + hold: " + String(t_auto) + " ms, reveal " + String(reveal))

    # Skip: read lines go by in skip_ms, the unread line stops skipping and reveals normally.
    var sk = DialogueView()
    sk.read.mark(200)
    sk.read.mark(201)
    sk.set_mode(PLAY_SKIP)
    sk.show(1, 200, "Already seen, line one.")
    s.check(sk.typewriter.whole, "a read line shows at once while skipping")
    s.check(run_until_next(sk, 1000) == 50, "a read line is left after 50 ms")
    sk.show(1, 201, "Already seen, line two.")
    s.check(run_until_next(sk, 1000) == 50, "the second read line too")
    sk.show(1, 202, "Never seen.")
    s.check(sk.mode == PLAY_MANUAL and not sk.typewriter.whole, "an unread line stops skipping and reveals letter by letter")
    s.check(run_until_next(sk, 3000) == -1, "and waits for the player")
    var sc = DialogueView()
    sc.read.mark(300)
    sc.set_mode(PLAY_SKIP)
    sc.show(1, 300, "Pick one.", True)
    s.check(sc.mode == PLAY_MANUAL, "a read line followed by choices stops skipping")
    sc.pick(901)
    s.check(sc.backlog.get(0).choice == 901 and sc.backlog.get(0).line == 300, "the pick is in the backlog with its line")
    var press_stop = DialogueView()
    press_stop.set_mode(PLAY_AUTO)
    press_stop.show(1, 400, "x")
    _ = run_until_next(press_stop, 20)
    s.check(press_stop.press() == VIEW_NONE and press_stop.mode == PLAY_MANUAL, "a press during auto play stops it")

    # Backlog ring and bytes.
    var bl = Backlog(3)
    for i in range(5):
        bl.push(BacklogEntry(1, 10 + i, NO_CHOICE))
    s.check(len(bl) == 3 and bl.get(0).line == 12 and bl.get(2).line == 14, "a 3-line backlog keeps lines 12, 13, 14")
    bl.set_choice(77)
    var bytes = bl.encode()
    s.check(len(bytes) == 12 + 36, "3 entries are 48 bytes, got " + String(len(bytes)))
    var back = Backlog(3)
    s.check(back.decode(bytes) and back.get(0).line == 12 and back.get(2).choice == 77, "the backlog round-trips")
    bytes[4] = 9
    s.check(not back.decode(bytes) and len(back) == 3, "a wrong version is refused and changes nothing")

    # Read set rows.
    var rs = ReadSet()
    for id in [9, 3, 4, 5, 12, 40, 41, 6, 7, 8, 4]:
        rs.mark(id)
    s.check(rs.rows() == "read 3-9 12 40-41\n", "rows: " + rs.rows())
    var rs2 = ReadSet()
    var bad = rs2.load_rows("access captions on\n" + rs.rows() + "read x 5-2\n")
    s.check(len(rs2) == 10 and rs2.contains(12) and not rs2.contains(10), "the rows read back to 10 ids")
    s.check(bad == 2, "x and 5-2 are 2 bad fields, got " + String(bad))
    s.finish()
