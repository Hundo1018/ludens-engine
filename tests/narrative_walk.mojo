# tier: integration
"""Run-time branch coverage of dialogue and quests (ludens-engine #169): game/narrative_walk.mojo.

- Every .ldlg file in tests/data/dialogue walked from each section with the recorded flag ranges: nodes reached,
  never reached, stuck, endings; the report text per file is printed and is the same on a second run.
- A hand-built graph: a node only open when a flag nothing sets has a value outside its range is reported stuck;
  a node no choice leads to is never reached; a tight state bound is reported.
- Quests: a quest that completes, one that can fail by a flag, and one whose stage needs an event that never comes
  (reported as never finishable, with dead states).
`pixi run -e wasm test-narrative-walk`."""
from gameplay.dialogue import FlagTest, DialogueGraph, FlagWrite
from gameplay.flow import FlagKind, Flags
from gameplay.loc_keys import loc_id
from game.dialogue_text import parse
from game.narrative_cond import Cond, Cmp
from game.narrative_walk import FlagRange, coverage_text, walk_dialogue, walk_quests
from game.quest import QuestDef, QuestLog, StageDef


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


def _vals(*v: Int) -> List[Int]:
    var out = List[Int]()
    for x in v:
        out.append(x)
    return out^


def _files(mut c: Check) raises -> String:
    var all = String()
    for stem in ["shop_ink", "shop_yarn", "gate_twee"]:
        var flags = Flags()
        var s = parse(open("tests/data/dialogue/" + stem + ".ldlg", "r").read(), "dlg." + stem, flags)
        var ranges = List[FlagRange]()
        for i in range(len(s.vars)):  # each variable over a range around its starting value
            var f = flags.find(s.vars[i].name).value()
            var v0 = s.vars[i].value
            ranges.append(FlagRange(f, _vals(0, v0, v0 + 20) if v0 != 0 else _vals(0, 1)))
        var names = List[String]()
        for _ in range(len(s.graph.nodes)):
            names.append(String())
        for sec in s.sections:
            if case .some(node) = sec.node:
                names[node] = sec.name
        var w = walk_dialogue(s.graph, flags, s.starts(), ranges)
        var t = coverage_text(stem + ".ldlg", w, names)
        print("narrative_walk:", t)
        all += t + "\n"
        c.ok(len(w.stuck) == 0 and len(w.unreached()) == 0 and not w.bound_hit and w.endings > 0, stem + ": every node reached, none stuck")
    return all^


def test_graph(mut c: Check) raises:
    var flags = Flags()
    var met = flags.declare("met", FlagKind.int)
    var paid = flags.declare("paid", FlagKind.int)
    var k = loc_id("k")
    var g = DialogueGraph()
    var n0 = g.node(k, k)
    g.choice(n0, k, 1, eff=FlagWrite.set, eff_flag=met, eff_value=1)
    g.choice(n0, k, 2, cmp=FlagTest.eq, cmp_flag=met, cmp_value=1)
    var n1 = g.node(k, k)
    g.choice(n1, k, -1)
    var n2 = g.node(k, k)
    g.choice(n2, k, -1, cmp=FlagTest.ge, cmp_flag=paid, cmp_value=5)  # paid comes from the game: 0 or 2 recorded
    _ = g.node(k, k)  # 3: nothing leads here
    var starts = List[Int]()
    starts.append(0)
    var ranges = List[FlagRange]()
    ranges.append(FlagRange(met, _vals(0, 1)))
    ranges.append(FlagRange(paid, _vals(0, 2)))
    var w = walk_dialogue(g, flags, starts, ranges)
    var un = w.unreached()
    c.ok(len(un) == 1 and un[0] == 3, "node 3 never reached")
    c.ok(len(w.stuck) == 1 and w.stuck[0] == 2, "node 2 stuck: paid never reaches 5 in its range")
    print("narrative_walk: graph:", w.states, "states,", w.endings, "endings; stuck example flags", w.stuck_example[0][0], w.stuck_example[0][1])
    var ranges2 = List[FlagRange]()
    ranges2.append(FlagRange(met, _vals(0, 1)))
    ranges2.append(FlagRange(paid, _vals(0, 2, 5)))
    var w2 = walk_dialogue(g, flags, starts, ranges2)
    c.ok(len(w2.stuck) == 1 and w2.reached[2], "with paid 5 in the range node 2 opens for some states; it stays stuck for the others")
    var tight = walk_dialogue(g, flags, starts, ranges, max_depth=64, max_states=2)
    c.ok(tight.bound_hit and tight.states == 2, "a state bound of 2 is reported")
    var shallow = walk_dialogue(g, flags, starts, ranges, max_depth=0)
    c.ok(shallow.bound_hit and not shallow.reached[1], "a depth bound of 0 is reported")


comptime EV_KILL = 1
comptime EV_TALK = 2
comptime EV_GEM = 3  # no source in the game: the walker is not given it


def test_quests(mut c: Check) raises:
    var flags = Flags()
    var alarm = flags.declare("alarm", FlagKind.int)
    var log = QuestLog()
    var hunt = QuestDef("hunt", "q.hunt")
    var h0 = StageDef("q.hunt.s0", next=1)
    _ = h0.objective(EV_KILL, 2, "q.hunt.kill")
    _ = hunt.stage(h0^)
    var h1 = StageDef("q.hunt.s1", next=-1)
    _ = h1.objective(EV_TALK, 1, "q.hunt.report")
    _ = hunt.stage(h1^)
    _ = log.add(hunt^)
    var esc = QuestDef("escort", "q.escort")
    var e0 = StageDef("q.escort.s0")
    _ = e0.objective(EV_TALK, 2, "q.escort.arrive")
    e0.fail_conds.append(Cond(alarm, Cmp.eq, 1))
    _ = esc.stage(e0^)
    _ = log.add(esc^)
    var gem = QuestDef("gem", "q.gem")
    var g0 = StageDef("q.gem.s0", next=1)
    _ = g0.objective(EV_KILL, 1, "q.gem.find_cave")
    _ = gem.stage(g0^)
    var g1 = StageDef("q.gem.s1", next=-1)
    _ = g1.objective(EV_GEM, 1, "q.gem.take")
    _ = gem.stage(g1^)
    _ = log.add(gem^)
    var start = _vals(0, 1, 2)
    var events = _vals(EV_KILL, EV_TALK)
    var ranges = List[FlagRange]()
    ranges.append(FlagRange(alarm, _vals(0, 1)))
    var w = walk_quests(log, flags, start, events, ranges, max_depth=8)
    for q in range(3):
        var reached = 0
        for r in w.stages_reached[q]:
            if r:
                reached += 1
        print("narrative_walk: quest", log.defs[q].name, ": stages", reached, "/", len(w.stages_reached[q]), "finish", w.can_finish[q],
              "fail", w.can_fail[q], "dead states", w.dead[q])
    print("narrative_walk: quests:", w.states, "states, bound hit", w.bound_hit)
    c.ok(w.can_finish[0] and w.dead[0] == 0, "hunt completes and never gets stuck")
    c.ok(w.can_finish[1] and w.can_fail[1], "escort can finish and can fail by the alarm flag")
    c.ok(not w.can_finish[2] and w.stages_reached[2][1] and w.dead[2] > 0, "gem reaches stage 1 and then can never end")
    c.ok(log.status(0) == .inactive, "the log is back in its starting state")


def main() raises:
    var c = Check()
    var a = _files(c)
    var b = _files(c)
    c.ok(a == b, "the same report twice")
    test_graph(c)
    test_quests(c)
    print("narrative_walk: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("narrative_walk: " + String(c.failed) + " checks failed")
