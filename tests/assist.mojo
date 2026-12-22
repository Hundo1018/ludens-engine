# tier: integration
"""Difficulty, assists, hints and the dialogue validator (ludens-engine #145): game/difficulty.mojo, game/hints.mojo,
game/dialogue_check.mojo.

- Difficulty: profiles from a data table, damage and health scaling, a player override that survives a profile switch
  and clears with -1, a replay of the logged changes that hashes the same, save and load.
- Assists: aim turns toward the nearest target inside the cone by the given share, ignores targets outside it and
  leaves the aim alone at strength 0; steering pulls toward the lane.
- Hints: shown once, only after their conditions held for the delay, the higher priority first, at most one per gap,
  none when disabled, and seen hints stay seen after save and load.
- Dialogue validator: a clean graph gives no issue; an unreachable node, a loop with no exit, a node whose choices
  all have conditions, a missing key and a condition on a flag nothing sets each give their issue.
`pixi run -e wasm test-assist`."""
from gameplay.dialogue import FlagTest, DialogueGraph, FlagWrite
from gameplay.flow import FlagKind, Flags
from gameplay.loc_keys import loc_id
from game.dialogue_check import DialogueIssue, Issue, check_dialogue
from game.difficulty import DIFFICULTY_SCHEMA, Difficulty, DifficultyChange, Tune, assist_aim, assist_steer
from game.hints import HintBook
from game.narrative_cond import Cond, Cmp
from game.table import table_load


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


comptime TABLE = """ludens-table 1 schema 1
difficulty.story.damage_taken = 25
difficulty.story.damage_dealt = 200
difficulty.story.enemy_health = 50
difficulty.story.ai_reaction_ms = 800
difficulty.story.aim_assist = 60
difficulty.story.aim_cone_deg = 15
difficulty.story.steer_assist = 50
difficulty.story.auto_recover = 5
difficulty.normal.damage_taken = 100
difficulty.hard.damage_taken = 150
difficulty.hard.enemy_health = 140
difficulty.hard.ai_reaction_ms = 120
"""


def _diff() raises -> Difficulty:
    return Difficulty(table_load(DIFFICULTY_SCHEMA, "difficulty.schema", TABLE, "difficulty.table"), "normal")


def _near(a: Float64, b: Float64) -> Bool:
    return abs(a - b) < 1e-9


def test_difficulty(mut c: Check) raises:
    var d = _diff()
    c.ok(d.name() == "normal" and d.scale_taken(40) == 40 and d.get(Tune.aim_assist) == 0, "normal is the schema defaults")
    d.set_profile("story", 10)
    c.ok(d.scale_taken(40) == 10 and d.scale_dealt(40) == 80 and d.enemy_health(300) == 150, "story scales damage and health")
    d.set_profile("hard", 20)
    c.ok(d.scale_taken(40) == 60 and d.enemy_health(300) == 420 and d.get(Tune.aim_assist) == 0, "hard: unset fields take the defaults")
    d.set_assist(Tune.aim_assist, 40, 30)
    d.set_profile("normal", 40)
    c.ok(d.get(Tune.aim_assist) == 40, "an override stays across a profile switch")
    d.set_assist(Tune.aim_assist, -1, 50)
    c.ok(d.get(Tune.aim_assist) == 0, "-1 gives the profile's value back")
    d.set_assist(Tune.damage_taken, 300, 60)
    c.ok(d.scale_taken(10) == 30, "damage override above 100 percent")
    var bad = False
    try:
        d.set_assist(Tune.steer_assist, 101, 70)
    except:
        bad = True
    c.ok(bad, "an assist above 100 is refused")
    var unknown = False
    try:
        d.set_profile("nightmare", 70)
    except:
        unknown = True
    c.ok(unknown, "an unknown profile is refused")
    c.ok(len(d.log) == 6, "six changes logged, got " + String(len(d.log)))
    # replay: same log at the same ticks -> same hash
    var r = _diff()
    for t in range(0, 80):
        r.replay_to(d.log, t)
    c.ok(r.hash() == d.hash(), "replay of the log hashes the same")
    print("assist: difficulty hash", d.hash())
    var other = _diff()
    other.set_profile("story", 10)
    c.ok(other.hash() != d.hash(), "a different run hashes differently")
    # save / load
    var b = d.to_bytes()
    var l = _diff()
    l.load(b)
    c.ok(l.hash() == d.hash() and l.name() == "normal" and l.scale_taken(10) == 30, "save and load")
    var junk = List[UInt8](length=16, fill=0)
    var refused = False
    try:
        l.load(junk)
    except:
        refused = True
    c.ok(refused, "a foreign save is refused")


def test_assists(mut c: Check) raises:
    var eye = (0.0, 0.0, 0.0)
    var aim = (0.0, 0.0, 1.0)
    var targets = List[Tuple[Float64, Float64, Float64]]()
    targets.append((10.0, 0.0, 10.0))  # 45 degrees off: outside a 15 degree cone
    targets.append((1.0, 0.0, 10.0))  # about 5.7 degrees off
    targets.append((0.0, 3.0, 10.0))  # about 16.7 degrees off
    var r = assist_aim(aim, eye, targets, 100, 15)
    c.ok(r[1] == 1, "the nearest target inside the cone, got " + String(r[1]))
    var d = r[0]
    var l = (1.0 * 1.0 + 10.0 * 10.0) ** 0.5
    c.ok(_near(d[0], 1.0 / l) and _near(d[2], 10.0 / l), "strength 100 points at the target")
    var half = assist_aim(aim, eye, targets, 50, 15)
    c.ok(half[1] == 1 and half[0][0] > 0.0 and half[0][0] < 1.0 / l, "strength 50 turns part of the way")
    var off = assist_aim(aim, eye, targets, 0, 15)
    c.ok(off[1] == -1 and _near(off[0][2], 1.0), "strength 0 leaves the aim")
    var narrow = assist_aim(aim, eye, targets, 100, 5)
    c.ok(narrow[1] == -1, "nothing inside a 5 degree cone")
    var wide = assist_aim((0.0, 3.0, 10.0), eye, targets, 100, 30)
    c.ok(wide[1] == 2, "aiming near target 2 picks it")
    var s = assist_steer((1.0, 0.0), (0.0, 1.0), 50)
    c.ok(_near(s[0], s[1]) and _near(s[0] * s[0] + s[1] * s[1], 1.0), "steer 50 is halfway, normalised")
    var s0 = assist_steer((1.0, 0.0), (0.0, 1.0), 0)
    c.ok(_near(s0[0], 1.0), "steer 0 leaves the direction")


def test_hints(mut c: Check) raises:
    var flags = Flags()
    var near_door = flags.declare("near_door", FlagKind.int)
    var low_hp = flags.declare("low_hp", FlagKind.int)
    var hb = HintBook(gap=10)
    var conds_door = List[Cond]()
    conds_door.append(Cond(near_door, Cmp.eq, 1))
    var door = hb.add("hint.door", 1, conds_door^, delay=5)
    var conds_hp = List[Cond]()
    conds_hp.append(Cond(low_hp, Cmp.ge, 1))
    var heal = hb.add("hint.heal", 5, conds_hp^)
    var dup = False
    try:
        _ = hb.add("hint.door", 1, List[Cond]())
    except:
        dup = True
    c.ok(dup, "a key twice is refused")
    var shown = List[Int]()
    var at = List[Int]()
    for t in range(40):
        if t == 2:
            flags.set(near_door, 1)
        if t == 4:
            flags.set(low_hp, 1)
        var h = hb.tick(flags, t)
        if h >= 0:
            shown.append(h)
            at.append(t)
    c.ok(len(shown) == 2, "two hints shown, got " + String(len(shown)))
    if len(shown) == 2:
        # door condition from t=2 holds 5 ticks by t=7 but heal (priority 5) holds from t=4 and shows at t=4
        c.ok(shown[0] == heal and at[0] == 4, "the higher priority first, at " + String(at[0]))
        c.ok(shown[1] == door and at[1] == 14, "the next one after the gap, at " + String(at[1]))
    # door held only 3 ticks: not shown
    var hb2 = HintBook(gap=0)
    var f2 = Flags()
    var x = f2.declare("x", FlagKind.int)
    var cx = List[Cond]()
    cx.append(Cond(x, Cmp.eq, 1))
    _ = hb2.add("hint.x", 0, cx^, delay=5)
    var got = -1
    for t in range(20):
        f2.set(x, 1 if (t >= 2 and t < 5) or t >= 10 else 0)
        var h = hb2.tick(f2, t)
        if h >= 0:
            got = t
    c.ok(got == 15, "shown after the conditions held 6 ticks in a row, at " + String(got))
    # save and load: seen hints stay seen
    var b = hb.to_bytes()
    var hb3 = HintBook(gap=10)
    var c1 = List[Cond]()
    c1.append(Cond(near_door, Cmp.eq, 1))
    _ = hb3.add("hint.door", 1, c1^, delay=5)
    var c3 = List[Cond]()
    c3.append(Cond(low_hp, Cmp.ge, 1))
    _ = hb3.add("hint.new", 0, c3^)
    hb3.load(b)
    c.ok(hb3.hints[0].seen and not hb3.hints[1].seen, "seen by key after load; a new hint is not seen")
    var later = -1
    for t in range(5):
        var h = hb3.tick(flags, t)
        if h >= 0:
            later = h
    c.ok(later == 1, "only the new hint shows after load")
    var hb4 = HintBook(gap=0)
    var c4 = List[Cond]()
    c4.append(Cond(low_hp, Cmp.ge, 1))
    _ = hb4.add("hint.heal", 0, c4^)
    hb4.disabled = True
    var any = False
    for t in range(5):
        if hb4.tick(flags, t) >= 0:
            any = True
    c.ok(not any, "disabled shows nothing")


def _count(issues: List[DialogueIssue], kind: Issue) -> Int:
    var n = 0
    for i in issues:
        if i.kind == kind:
            n += 1
    return n


def _keys(names: List[String]) -> List[Int]:
    var k = List[Int]()
    for n in names:
        k.append(loc_id(n))
    return k^


def test_dialogue(mut c: Check) raises:
    var flags = Flags()
    var paid = flags.declare("paid", FlagKind.int)
    var rep = flags.declare("rep", FlagKind.int)
    var names = List[String]()
    for n in ["npc", "l.hi", "l.bye", "c.pay", "c.leave", "c.ok"]:
        names.append(n)
    var keys = _keys(names)
    # clean: 0 -> pay (sets paid) -> 1 ; leave -> end ; 1: ok if paid -> end, leave -> end
    var g = DialogueGraph()
    var n0 = g.node(loc_id("npc"), loc_id("l.hi"))
    g.choice(n0, loc_id("c.pay"), 1, eff=FlagWrite.set, eff_flag=paid, eff_value=1)
    g.choice(n0, loc_id("c.leave"), -1)
    var n1 = g.node(loc_id("npc"), loc_id("l.bye"))
    g.choice(n1, loc_id("c.ok"), -1, cmp=FlagTest.eq, cmp_flag=paid, cmp_value=1)
    g.choice(n1, loc_id("c.leave"), -1)
    var starts = List[Int]()
    starts.append(0)
    var clean = check_dialogue(g, flags, starts, keys, List[String]())
    c.ok(len(clean) == 0, "a clean graph has no issue, got " + String(len(clean)))
    # broken: 0 -> 1 <-> 2 loop with no end; 3 unreachable; 4 reached, only conditional choices on `rep`; a missing key
    var b = DialogueGraph()
    var m0 = b.node(loc_id("npc"), loc_id("l.hi"))
    b.choice(m0, loc_id("c.ok"), 1)
    b.choice(m0, loc_id("c.pay"), 4)
    var m1 = b.node(loc_id("npc"), loc_id("l.bye"))
    b.choice(m1, loc_id("c.ok"), 2)
    var m2 = b.node(loc_id("npc"), loc_id("l.missing"))
    b.choice(m2, loc_id("c.ok"), 1)
    _ = b.node(loc_id("npc"), loc_id("l.hi"))
    var m4 = b.node(loc_id("npc"), loc_id("l.hi"))
    b.choice(m4, loc_id("c.ok"), -1, cmp=FlagTest.ge, cmp_flag=rep, cmp_value=3)
    var issues = check_dialogue(b, flags, starts, keys, List[String]())
    for i in issues:
        print("assist: issue", i.kind, i.node, i.choice, i.detail)
    c.ok(_count(issues, Issue.unreachable) == 1, "one unreachable node")
    c.ok(_count(issues, Issue.no_end) == 2, "two nodes that cannot end")
    c.ok(_count(issues, Issue.stuck) == 1, "one stuck node")
    c.ok(_count(issues, Issue.missing_key) == 1, "one missing key")
    c.ok(_count(issues, Issue.unknown_var) == 1, "one condition on a flag nothing sets")
    var game = List[String]()
    game.append("rep")
    var known = check_dialogue(b, flags, starts, keys, game)
    c.ok(_count(known, Issue.unknown_var) == 0, "a flag the game names is known")
    var pre = List[String]()
    pre.append("rep")
    var preset = check_dialogue(b, flags, starts, keys, List[String](), pre)
    c.ok(_count(preset, Issue.unknown_var) == 0, "a flag with a starting value is known")
    test_cover(c, flags, rep, paid)


def _stuck(flags: Flags, ops: List[FlagTest], fl: List[Int], vals: List[Int]) raises -> Bool:
    """One node with one choice per (op, flag, value): whether check_dialogue calls it stuck (#304)."""
    var g = DialogueGraph()
    var n0 = g.node(loc_id("npc"), loc_id("l.hi"))
    for i in range(len(ops)):
        g.choice(n0, loc_id("c.ok"), -1, cmp=ops[i], cmp_flag=fl[i], cmp_value=vals[i])
    var starts = List[Int]()
    starts.append(0)
    var game = List[String]()
    for n in flags.names:
        game.append(n)
    return _count(check_dialogue(g, flags, starts, List[Int](), game), Issue.stuck) == 1


def test_cover(mut c: Check, flags: Flags, a: Int, b: Int) raises:
    """Complementary conditions on one flag always leave a choice open (ludens-engine #304)."""
    var A = List[Int]()
    for _ in range(3):
        A.append(a)
    var AB = List[Int]()
    AB.append(a)
    AB.append(b)
    c.ok(not _stuck(flags, [FlagTest.ge, FlagTest.lt], A, [2, 2]), ">= 2 with < 2 is not stuck")
    c.ok(not _stuck(flags, [FlagTest.ge, FlagTest.lt], A, [1, 3]), ">= 1 with < 3 (overlap) is not stuck")
    c.ok(_stuck(flags, [FlagTest.ge, FlagTest.lt], A, [3, 1]), ">= 3 with < 1 leaves 1 and 2: stuck")
    c.ok(not _stuck(flags, [FlagTest.lt, FlagTest.eq, FlagTest.ge], A, [2, 2, 3]), "< 2, == 2, >= 3 is not stuck")
    c.ok(_stuck(flags, [FlagTest.lt, FlagTest.eq, FlagTest.ge], A, [2, 2, 4]), "< 2, == 2, >= 4 leaves 3: stuck")
    c.ok(not _stuck(flags, [FlagTest.eq, FlagTest.ne], A, [5, 5]), "== 5 with != 5 is not stuck")
    c.ok(not _stuck(flags, [FlagTest.ne, FlagTest.ne], A, [1, 2]), "!= 1 with != 2 is not stuck")
    c.ok(_stuck(flags, [FlagTest.ne, FlagTest.ne], A, [1, 1]), "!= 1 twice misses 1: stuck")
    c.ok(not _stuck(flags, [FlagTest.ne, FlagTest.ge], A, [4, 4]), "!= 4 with >= 4 is not stuck")
    c.ok(_stuck(flags, [FlagTest.eq, FlagTest.eq], A, [0, 1]), "== 0 with == 1 is stuck")
    c.ok(_stuck(flags, [FlagTest.ge, FlagTest.lt], AB, [2, 2]), "a >= 2 with b < 2 (different flags) is stuck")


def main() raises:
    var c = Check()
    test_difficulty(c)
    test_assists(c)
    test_hints(c)
    test_dialogue(c)
    print("assist: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("assist: " + String(c.failed) + " checks failed")
