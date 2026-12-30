# tier: integration
"""Quests as text (ludens-engine #161): game/quest_text.mojo.

- `tests/data/quests/village.lquest` parses to the quests tests/narrative.mojo builds by hand: 4 000 random events, flag
  changes and ticks leave both logs with the same hash at every step.
- Round trip: `parse(write(parse(x)))` is `parse(x)` for that file and for 300 generated scripts (up to 6 quests of up
  to 40 stages) whose texts contain the format's own marks.
- Every kind of mistake is reported with its line.
- Keys: automatic, named, and every key of the quests has its source text and a context. The texts as a PO file are
  `tests/data/quests/en.po`, which `scripts/loc.py check` reads in the same task.
`pixi run -e wasm test-quest-text`."""
from gameplay.flow import FlagKind, Flags
from game.dialogue_text import source_po
from game.narrative_cond import Cmp, Cond
from game.quest import QuestDef, QuestLog, QuestStatus, StageDef
from game.quest_text import EventNames, QuestScript, parse_quests, same_quests, write_quests

comptime EVENTS = "event kill = 1\nevent item = 2\nevent talk = 3\n"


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


struct Rng:
    var s: UInt64

    def __init__(out self, seed: Int):
        self.s = UInt64(seed) * 0x9E3779B97F4A7C15 + 1

    def below(mut self, n: Int) -> Int:
        self.s ^= self.s << 13
        self.s ^= self.s >> 7
        self.s ^= self.s << 17
        return Int((self.s >> 8) % UInt64(n))


def _by_hand(alarm: Int) raises -> QuestLog:
    """The same three quests as tests/narrative.mojo, with the keys of the text."""
    var log = QuestLog()
    var hunt = QuestDef("hunt", "q.hunt")
    var s0 = StageDef("q.hunt.track", next=1)
    _ = s0.objective(1, 3, "q.hunt.track.1", marker=7)
    _ = s0.objective(2, 1, "q.hunt.track.2", optional=True)
    s0.fail_events.append(4)
    _ = hunt.stage(s0^)
    var s1 = StageDef("q.hunt.report")
    _ = s1.objective(3, 1, "q.hunt.report.1")
    _ = hunt.stage(s1^)
    _ = log.add(hunt^)
    var gate = QuestDef("gate", "q.gate")
    var g0 = StageDef("q.gate.choose")
    var fight = g0.objective(1, 2, "q.gate.choose.1")
    var bribe = g0.objective(5, 1, "gate.pay")
    g0.branch(fight, 1)
    g0.branch(bribe, 2)
    _ = gate.stage(g0^)
    var g1 = StageDef("q.gate.fought")
    _ = g1.objective(3, 1, "q.gate.fought.1")
    _ = gate.stage(g1^)
    var g2 = StageDef("q.gate.bribed")
    _ = g2.objective(3, 1, "q.gate.bribed.1")
    _ = gate.stage(g2^)
    _ = log.add(gate^)
    var esc = QuestDef("escort", "cart.title")
    var e0 = StageDef("q.escort.walk", time_limit=100)
    _ = e0.objective(3, 1, "q.escort.walk.1")
    e0.fail_conds.append(Cond(alarm, Cmp.eq, 1))
    _ = esc.stage(e0^)
    _ = log.add(esc^)
    return log^


def _same_journal(a: QuestLog, b: QuestLog) -> Bool:
    var x = a.journal()
    var y = b.journal()
    if len(x) != len(y):
        return False
    for i in range(len(x)):
        if x[i].key != y[i].key or x[i].stage_key != y[i].stage_key or len(x[i].objectives) != len(y[i].objectives):
            return False
        for k in range(len(x[i].objectives)):
            if x[i].objectives[k].key != y[i].objectives[k].key or x[i].objectives[k].marker != y[i].objectives[k].marker:
                return False
    return True


def test_same_as_hand(mut c: Check, src: String) raises:
    var ended = List[Int](length=3, fill=0)
    var same = True
    var rng = Rng(161)
    for _ in range(40):
        var flags = Flags()
        var alarm = flags.declare("alarm", FlagKind.int)
        var events = EventNames()
        var s = parse_quests(src, "q", flags, events)
        var hand = _by_hand(alarm)
        var log = QuestLog()
        for q in range(3):
            _ = log.add(s.quests[q].copy())
        for q in range(3):
            _ = hand.start(q)
            _ = log.start(q)
        for _ in range(100):
            var what = rng.below(12)
            if what < 8:
                # an alarm or a kill ends most quests, so they are the rarer ones
                var ev = [1, 2, 3, 5, 2, 2, 1, 4][what]
                hand.on_event(ev)
                log.on_event(ev)
            elif what == 8 and rng.below(10) == 0:
                flags.set(alarm, 1)
            hand.check(flags)
            log.check(flags)
            hand.tick()
            log.tick()
            same = same and hand.hash() == log.hash() and _same_journal(hand, log)
        for q in range(3):
            if log.status(q) == QuestStatus.done:
                ended[q] += 1
    c.ok(same, "4 000 random steps: the parsed quests and the hand-built ones have the same hash and journal")
    c.ok(ended[0] > 0 and ended[0] < 40 and ended[1] > 0 and ended[2] > 0, "the runs both finish and fail quests")


def test_file(mut c: Check, src: String) raises:
    var flags = Flags()
    var events = EventNames()
    var s = parse_quests(src, "q", flags, events)
    c.ok(len(s.quests) == 4 and len(s.events) == 5, "4 quests, 5 events")
    ref e = s.quests[3]
    ref a = e.stages[0]
    ref b = e.stages[1]
    c.ok(s.text_of("q.everything") == '任務:全部 -> 用到 @3 #1號', "a title keeps every mark; #1號 is not a key")
    c.ok(s.text_of("q.everything.first") == '第一步: 冒號 "引號" @5', "a stage text keeps '@5' and colons")
    c.ok(a.objectives[0].target == 999999999999999999 and a.objectives[0].marker == 2147483647, "18-digit count, large marker")
    c.ok(s.text_of(a.objectives[0].key) == "收集 #3 個", "'#3 個' is text")
    c.ok(s.text_of(a.objectives[1].key) == "a -> b" and a.objectives[1].optional, "the last '->' is the target")
    c.ok(len(a.branches) == 1 and a.branches[0].objective == 1 and a.branches[0].next == 1, "a branch on the second objective")
    c.ok(a.objectives[2].marker == -1 and s.text_of(a.objectives[2].key) == "Trailing @marks @-1", "'@-1' is text")
    c.ok(b.objectives[0].marker == 1 and s.text_of("q.everything.second.1") == "x #not.the.key #everything.x", "a key must come last")
    c.ok(b.key == "a.b.c" and b.next == 0 and b.time_limit == 1 and len(b.fail_events) == 2, "named key, jump back, limit, two fail events")
    c.ok(len(b.fail_conds) == 3 and b.fail_conds[0].value == -3 and b.fail_conds[2].op == Cmp.gt, "three conditions")
    c.ok(s.quests[0].stages[0].next == 1 and s.quests[0].stages[1].next == -1, "the next stage follows by default; the last one ends")
    c.ok(s.quests[1].stages[1].next == -1, "-> END")
    var all_there = True
    for q in s.quests:
        all_there = all_there and s.text_of(q.key) != ""
        for st in q.stages:
            all_there = all_there and s.text_of(st.key) != ""
            for o in st.objectives:
                all_there = all_there and s.text_of(o.key) != ""
    for t in s.texts:
        all_there = all_there and t.context != ""
    var po = source_po(s.texts)
    var same_po = po == open("tests/data/quests/en.po", "r").read()
    if not same_po:
        with open("build/quests_en.po", "w") as f:
            f.write(po)
    c.ok(same_po, "tests/data/quests/en.po is the quests' texts (this run's is build/quests_en.po)")
    c.ok(all_there, "every key has its source text, every text a context")


def _round(src: String) raises -> Bool:
    """Parse, write, parse, write: the same quests and the same text."""
    var flags = Flags()
    var ev1 = EventNames()
    var a = parse_quests(src, "q", flags, ev1)
    var once = write_quests(a, flags, ev1)
    var ev2 = EventNames()
    var b = parse_quests(once, "q", flags, ev2)
    var log = QuestLog()
    for q in b.quests:
        _ = log.add(q.copy())
    return same_quests(a, b) and write_quests(b, flags, ev2) == once


def _text(mut rng: Rng) -> String:
    var parts: List[String] = ["wolf", "->", "#Key", "@3", ":", "=", "--", "*", "END", "任務", "🐺", "fail on", "#", "@x", "and", "  ", "\\", "\"", "limit 3"]
    var out = String("t")
    for _ in range(rng.below(7)):
        out += " " + parts[rng.below(len(parts))]
        if rng.below(12) == 0:
            out += " #k" + String(rng.below(1000000000))  # read as the key when it comes last
    return out


def _generated(mut rng: Rng) -> String:
    var out = String(EVENTS)
    var names: List[String] = ["kill", "item", "talk"]
    var ops: List[String] = ["==", "!=", "<", "<=", ">", ">="]
    for q in range(1 + rng.below(6)):
        out += "=== q" + String(q) + ": " + _text(rng) + "\n"
        var n = 1 + rng.below(40)
        for st in range(n):
            out += "-- s" + String(st) + ": " + _text(rng) + "\n"
            var branches = rng.below(3) == 0
            for o in range(1 + rng.below(4)):
                var is_branch = branches and (o == 0 or rng.below(2) == 0)
                var required = is_branch or (not branches and (o == 0 or rng.below(2) == 0))
                var t = _text(rng).replace("->", "to")
                out += ("* " if required else "- ") + names[rng.below(3)] + " " + String(1 + rng.below(9)) + ": " + t
                if rng.below(3) == 0:
                    out += " @" + String(rng.below(100))
                if rng.below(3) == 0:
                    out += " #n" + String(q) + "." + String(st) + "." + String(o)
                if is_branch:
                    out += " -> " + (String("END") if rng.below(4) == 0 else "s" + String(rng.below(n)))
                out += "\n"
            if rng.below(4) == 0:
                out += "fail on " + names[rng.below(3)] + "\n"
            if rng.below(4) == 0:
                out += "fail if f" + String(rng.below(5)) + " " + ops[rng.below(6)] + " " + String(rng.below(9) - 4) + "\n"
            if rng.below(4) == 0:
                out += "limit " + String(1 + rng.below(9999)) + "\n"
            if not branches and rng.below(4) == 0:
                out += "-> " + (String("END") if rng.below(4) == 0 else "s" + String(rng.below(n))) + "\n"
    return out


def test_round_trip(mut c: Check, src: String) raises:
    c.ok(_round(src), "round trip: village.lquest")
    c.ok(_round(src.replace("\n", "\r\n")), "round trip: Windows line ends")
    c.ok(_round(""), "round trip: an empty text")
    c.ok(_round("event kill = 1\n=== a: A #b #q.a\n-- s: S #t #q.a.s\n* kill: K #x #q.a.s.1\n"), "round trip: texts that end like a key, under their automatic keys")
    var rng = Rng(7)
    var good = 0
    var refused = 0
    for i in range(300):
        var g = _generated(rng)
        try:
            if _round(g):
                good += 1
            else:
                print("    script", i, "differs after a round trip")
        except e:
            # two random keys can be the same number
            if "already has another text" in String(e):
                refused += 1
            else:
                print("    script", i, String(e))
    c.ok(good + refused == 300 and good >= 290, "round trip: 300 generated scripts")
    print("quest_text: generated scripts:", good, "the same after a round trip,", refused, "refused for one key with two texts")


def _err(body: String) -> String:
    """The message for `body` after the three event lines (so its first line is line 4); "" when it parses."""
    var flags = Flags()
    var events = EventNames()
    try:
        _ = parse_quests(EVENTS + body, "q", flags, events)
    except e:
        return String(e)
    return String()


def test_errors(mut c: Check) raises:
    var stage: String = "=== a: A\n-- s: S\n"
    var cases: List[Tuple[String, String]] = [
        ("event kill = 2\n", "quest line 4: event kill is already 1"),
        ("event other = 1\n", "quest line 4: event number 1 is already kill"),
        ("event Kill = 9\n", "quest line 4: expected 'event name = n'"),
        ("event x = 1234567890123456789\n", "quest line 4: expected 'event name = n'"),
        ("event x\n", "quest line 4: expected 'event name = n'"),
        ("-- s: S\n", "quest line 4: text before the first"),
        ("=== a\n", "quest line 4: expected '=== name: title'"),
        ("=== a b: A\n", "quest line 4: bad quest name 'a b'"),
        ("=== a:\n", "quest line 4: quest a needs a title"),
        ("=== a: A\n", "quest line 4: quest a has no stage"),
        ("=== a: A\n=== b: B\n-- s: S\n* kill: K\n", "quest line 4: quest a has no stage"),
        (stage + "* kill: K\n=== a: A\n", "quest line 7: quest a twice"),
        ("=== a: A\n* kill: K\n", "quest line 5: expected '-- stage: text' first"),
        (stage + "* kill: K\n-- s: S\n", "quest line 7: stage s twice"),
        ("=== a: A\n-- END: S\n", "quest line 5: bad stage name 'END'"),
        ("=== a: A\n-- s:\n", "quest line 5: stage s needs a text"),
        (stage, "quest line 5: stage s needs a '*' objective"),
        (stage + "- kill: K\n", "quest line 5: stage s needs a '*' objective"),
        (stage + "* kil: K\n", "quest line 6: no event 'kil'"),
        (stage + "* kill 0: K\n", "quest line 6: expected '* event n: text' with n >= 1"),
        (stage + "* kill -2: K\n", "quest line 6: expected '* event n: text' with n >= 1"),
        (stage + "* kill 1 2: K\n", "quest line 6: expected '* event n: text' with n >= 1"),
        (stage + "* : K\n", "quest line 6: expected '* event n: text' with n >= 1"),
        (stage + "* kill K\n", "quest line 6: expected '* event n: text'"),
        (stage + "* kill:\n", "quest line 6: an objective needs text"),
        (stage + "* kill: @4 -> s\n", "quest line 6: an objective needs text"),
        (stage + "* kill: #only.a.key\n", "quest line 6: an objective needs text"),
        (stage + "* kill: K -> t\n", "quest line 6: no stage 't' in quest a"),
        (stage + "* kill: K ->\n", "quest line 6: no stage '' in quest a"),
        (stage + "* kill: K -> END\n* item: I\n", "quest line 5: stage s ends at its first branch"),
        (stage + "* kill: K -> END\n-> s\n", "quest line 5: stage s has branches and a '->' of its own"),
        (stage + "* kill: K\n-> END\n-> s\n", "quest line 8: stage s has two '->' lines"),
        (stage + "* kill: K\n-> nowhere\n=== b: B\n", "quest line 7: no stage 'nowhere' in quest a"),
        (stage + "* kill: K\nfail on kil\n", "quest line 7: no event 'kil'"),
        (stage + "* kill: K\nfail on item\nfail on item\n", "quest line 8: this stage already fails on that event"),
        (stage + "* kill: K\nfail if x = 1\n", "quest line 7: bad condition 'x = 1'"),
        (stage + "* kill: K\nfail if x == 1 and\n", "quest line 7: expected 'fail if flag op n', joined by 'and'"),
        (stage + "* kill: K\nfail if x == 1\nfail if y == 1\n", "quest line 8: one 'fail if' line per stage"),
        (stage + "* kill: K\nlimit 0\n", "quest line 7: expected one 'limit n' per stage"),
        (stage + "* kill: K\nlimit 5\nlimit 6\n", "quest line 8: expected one 'limit n' per stage"),
        (stage + "* kill: K #k\n* item: I #k\n", "quest line 7: key k already has another text"),
        (stage + "* kill: K\nevent y = 8\n", "quest line 7: not a line of a stage"),
        (stage + "* kill: K\n*item: I\n", "quest line 7: not a line of a stage"),
    ]
    for t in cases:
        var got = _err(t[0])
        c.ok(got.startswith(t[1]), "error '" + t[1] + "', got '" + got + "'")
    c.ok(_err(stage + "* kill: K\n") == "", "the smallest quest parses")

    # names the game declares itself; the text then needs no `event` line and is written without one
    var flags = Flags()
    var events = EventNames()
    events.declare("kill", 77)
    var s = parse_quests(stage + "* kill: K\n", "q", flags, events)
    c.ok(s.quests[0].stages[0].objectives[0].event_type == 77, "the game's own event names")
    c.ok(write_quests(s, flags, events) == stage + "* kill: K\n", "written without event lines")
    var raised = False
    try:
        _ = write_quests(s, flags, EventNames())
    except:
        raised = True
    c.ok(raised, "writing an event type with no name raises")


def main() raises:
    var c = Check()
    var src = open("tests/data/quests/village.lquest", "r").read()
    test_file(c, src)
    test_same_as_hand(c, src)
    test_round_trip(c, src)
    test_errors(c)
    print("quest_text: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("quest_text checks failed")
