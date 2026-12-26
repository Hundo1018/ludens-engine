# tier: integration
"""Storylets (ludens-engine #170): game/storylets.mojo with tests/data/dialogue/tavern.ldlg.

- The storylet lines parse beside the dialogue; every storylet names a section of the script.
- A fixed seed gives the same 300 picks; another seed another sequence; save and load in the middle go on the same way.
- Preconditions, cooldown and play limits hold on every pick; the share of each storylet follows its weight when
  only weights decide.
- `royal_visit` (rep >= 100) cannot be met with rep's recorded range -10 .. 10 and is reported; with the dialogue
  checks of #145 and #169 the script has no other problem.
`pixi run -e wasm test-storylets`."""
from gameplay.flow import Flags
from game.dialogue_check import check_dialogue
from game.dialogue_text import parse
from game.narrative_cond import Cond
from game.narrative_walk import FlagRange, walk_dialogue
from game.storylets import StoryDirector, Storylet, missing_sections, parse_storylets, unmeetable
from gameplay.loc_keys import loc_id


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


def _run(seed: UInt64, text: String, n: Int, save_at: Int = -1) raises -> List[Optional[Int]]:
    """n evenings: rep walks -6 .. 8 and back, the hunt is done from evening 100; one pick per evening."""
    var flags = Flags()
    _ = parse(text, "dlg.tavern", flags)
    var d = StoryDirector(parse_storylets(text, flags), seed)
    var rep = flags.find("rep").value()
    var hunt = flags.find("quest_hunt").value()
    var out = List[Optional[Int]]()
    for t in range(n):
        flags.set(rep, (t % 29) - 6 if (t // 29) % 2 == 0 else 22 - (t % 29) - 6)
        flags.set(hunt, 2 if t >= 100 else 0)
        if t == save_at:
            var b = d.to_bytes()
            var d2 = StoryDirector(parse_storylets(text, flags), 999)
            d2.load(b)
            d = d2^
        out.append(d.pick(flags, t))
    return out^


def main() raises:
    var c = Check()
    var text = open("tests/data/dialogue/tavern.ldlg", "r").read()
    var flags = Flags()
    var script = parse(text, "dlg.tavern", flags)
    var st = parse_storylets(text, flags)
    c.ok(len(st) == 5 and st[0].name == "rumor_bandits" and st[0].weight == 5 and st[0].cooldown == 3 and st[0].max_plays == 2 and len(st[0].conds) == 2,
         "five storylets parsed with their fields")
    c.ok(len(missing_sections(st, script.section_names())) == 0, "every storylet names a section")
    var a = _run(42, text, 300)
    var b = _run(42, text, 300)
    var other = _run(7, text, 300)
    var resumed = _run(42, text, 300, save_at=150)
    c.ok(a == b, "the same seed gives the same 300 picks")
    c.ok(a != other, "another seed another sequence")
    c.ok(a == resumed, "save and load at evening 150 goes on the same way")
    # rules on every pick
    var counts = List[Int](length=5, fill=0)
    var last = List[Int](length=5, fill=-100)
    var rules_ok = True
    for t in range(300):
        guard case .some(id) = a[t] else:
            continue
        counts[id] += 1
        var rep = (t % 29) - 6 if (t // 29) % 2 == 0 else 22 - (t % 29) - 6
        if id == 0 and (rep < 3 or t - last[0] < 3):
            rules_ok = False
        if id == 2 and t < 100:
            rules_ok = False
        if id == 3 and (rep > -5 or t - last[3] < 2):
            rules_ok = False
        if id == 4:
            rules_ok = False
        last[id] = t
    c.ok(rules_ok, "conditions and cooldowns hold on every pick")
    c.ok(counts[0] <= 2 and counts[2] <= 1 and counts[4] == 0, "play limits: rumor <= 2, old friend <= 1, royal visit never")
    print("storylets: 300 evenings, seed 42: rumor", counts[0], "song", counts[1], "old friend", counts[2], "fight", counts[3], "royal", counts[4])
    # weights alone: two storylets 1 : 3, no conditions, 40 000 picks
    var w = List[Storylet]()
    w.append(Storylet("a", List[Cond](), weight=1))
    w.append(Storylet("b", List[Cond](), weight=3))
    var dw = StoryDirector(w^, 1)
    var nb = 0
    var f0 = Flags()
    for t in range(40000):
        if dw.pick(f0, t) == 1:
            nb += 1
    print("storylets: weights 1 : 3 over 40000 picks: b", nb, "=", Float64(nb) / 40000.0)
    c.ok(abs(Float64(nb) / 40000.0 - 0.75) < 0.01, "shares follow the weights within 1 point")
    # validation
    var ranges = List[FlagRange]()
    var rv = List[Int]()
    for v in range(-10, 11):
        rv.append(v)
    ranges.append(FlagRange(flags.find("rep").value(), rv^))
    var qv = List[Int]()
    qv.append(0)
    qv.append(1)
    qv.append(2)
    ranges.append(FlagRange(flags.find("quest_hunt").value(), qv^))
    var bad = unmeetable(st, flags, ranges)
    c.ok(len(bad) == 1 and st[bad[0]].name == "royal_visit", "royal_visit (rep >= 100) is reported as unmeetable")
    var keys = List[Int]()
    for t in script.texts:
        keys.append(loc_id(t.key))
    var game = List[String]()
    game.append("rep")
    game.append("quest_hunt")
    var issues = check_dialogue(script.graph, flags, script.starts(), keys, game, script.var_names())
    c.ok(len(issues) == 0, "the dialogue validator finds nothing, got " + String(len(issues)))
    var walk = walk_dialogue(script.graph, flags, script.starts(), ranges)
    c.ok(len(walk.unreached()) == 0 and len(walk.stuck) == 0, "every section reached, none stuck")
    var e1 = False
    var f1 = Flags()
    try:
        _ = parse_storylets("# @storylet x | speed 3\n", f1)
    except:
        e1 = True
    c.ok(e1, "an unknown field is refused")
    print("storylets: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("storylets: " + String(c.failed) + " checks failed")
