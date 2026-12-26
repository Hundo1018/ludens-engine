# tier: integration
"""Narrative state (ludens-engine #163, #164, #168): game/quest.mojo, game/standing.mojo, game/barks.mojo.

- Quests: a stage completes on its required objectives, a branch closes the others, a fail event, a fail condition on a
  flag and a time limit each fail the quest, a save in the middle of a stage loads back to the same hash and goes on the
  same way, and the journal lists what a journal screen shows.
- Standing: clamping, tier events on crossing, decay toward a value, the history with sources, flags for conditions,
  save and load.
- Barks: the same seed gives the same barks over 2 000 random events; a line inside its cooldown or past its repeat
  limit is never chosen; a higher priority interrupts a busy speaker, an equal one does not.
`pixi run -e wasm test-narrative`."""
from gameplay.flow import FlagKind, Flags
from game.barks import BarkDirector
from game.narrative_cond import Cond, Cmp
from game.quest import QuestFail, QuestStatus, QuestEventKind, QuestDef, QuestLog, StageDef
from game.standing import FX, Standing

comptime EV_KILL = 1
comptime EV_ITEM = 2
comptime EV_TALK = 3
comptime EV_ALARM = 4
comptime EV_BRIBE = 5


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


def _quests(alarm_flag: Int) raises -> QuestLog:
    var log = QuestLog()
    # 0: hunt: kill 3 (required) and pick up 1 (optional), then talk; an alarm event fails stage 0
    var hunt = QuestDef("hunt", "q.hunt")
    var s0 = StageDef("q.hunt.s0", next=1)
    _ = s0.objective(EV_KILL, 3, "q.hunt.kill", marker=7)
    _ = s0.objective(EV_ITEM, 1, "q.hunt.bonus", optional=True)
    s0.fail_events.append(EV_ALARM)
    _ = hunt.stage(s0^)
    var s1 = StageDef("q.hunt.s1", next=-1)
    _ = s1.objective(EV_TALK, 1, "q.hunt.report")
    _ = hunt.stage(s1^)
    _ = log.add(hunt^)
    # 1: gate: either fight (kill 2) or bribe (1); exclusive branches to stage 1 or 2
    var gate = QuestDef("gate", "q.gate")
    var g0 = StageDef("q.gate.s0")
    var fight = g0.objective(EV_KILL, 2, "q.gate.fight")
    var bribe = g0.objective(EV_BRIBE, 1, "q.gate.bribe")
    g0.branch(fight, 1)
    g0.branch(bribe, 2)
    _ = gate.stage(g0^)
    var g1 = StageDef("q.gate.fought")
    _ = g1.objective(EV_TALK, 1, "q.gate.after_fight")
    _ = gate.stage(g1^)
    var g2 = StageDef("q.gate.bribed")
    _ = g2.objective(EV_TALK, 1, "q.gate.after_bribe")
    _ = gate.stage(g2^)
    _ = log.add(gate^)
    # 2: escort: 100 ticks to talk; fails if the alarm flag is 1
    var esc = QuestDef("escort", "q.escort")
    var e0 = StageDef("q.escort.s0", time_limit=100)
    _ = e0.objective(EV_TALK, 1, "q.escort.arrive")
    e0.fail_conds.append(Cond(alarm_flag, Cmp.eq, 1))
    _ = esc.stage(e0^)
    _ = log.add(esc^)
    return log^


def test_quests(mut c: Check) raises:
    var flags = Flags()
    var alarm = flags.declare("alarm", FlagKind.int)
    var log = _quests(alarm)
    var hunt = log.find("hunt").value()
    var gate = log.find("gate").value()
    var esc = log.find("escort").value()
    c.ok(log.status(hunt) == QuestStatus.inactive, "not started")
    log.on_event(EV_KILL)
    c.ok(log.status(hunt) == QuestStatus.inactive, "an inactive quest counts nothing")
    _ = log.start(hunt)
    _ = log.start(gate)
    c.ok(not log.start(hunt), "start twice: refused")
    log.on_event(EV_KILL, 2)
    c.ok(log.progress(hunt, 0) == 2 and log.stage(hunt) == 0, "hunt: 2 of 3")
    c.ok(log.stage(gate) == 1, "gate: 2 kills took the fight branch (both quests count the same event)")
    c.ok(log.is_closed(gate, 0, 1), "gate: the bribe branch is closed")
    log.on_event(EV_BRIBE)
    c.ok(log.stage(gate) == 1, "gate: a bribe after the fight changes nothing")
    var ev = log.take_events()
    var branch_ev = 0
    for e in ev:
        if e.kind == QuestEventKind.branch and e.quest == gate and e.b == 1:
            branch_ev += 1
    c.ok(branch_ev == 1, "one branch event, to stage 1")

    # save in the middle of hunt's stage 0, then go on two ways
    var saved = log.to_bytes()
    var h_saved = log.hash()
    log.on_event(EV_KILL)
    c.ok(log.stage(hunt) == 1, "hunt: third kill completes stage 0 without the optional item")
    var h_after = log.hash()
    var other = _quests(alarm)
    other.load(saved)
    c.ok(other.hash() == h_saved, "load: same hash as at the save")
    other.on_event(EV_KILL)
    c.ok(other.hash() == h_after, "loaded log + the same event = the same hash")
    log.on_event(EV_TALK)
    c.ok(log.status(hunt) == QuestStatus.done and log.status(gate) == QuestStatus.done, "one talk completes hunt's last stage and gate's fought stage")

    # fail by event
    var f = _quests(alarm)
    _ = f.start(f.find("hunt").value())
    f.on_event(EV_KILL)
    f.on_event(EV_ALARM)
    c.ok(f.status(hunt) == QuestStatus.failed, "an alarm event fails hunt in stage 0")
    var fe = f.take_events()
    c.ok(fe[len(fe) - 1].kind == QuestEventKind.failed and fe[len(fe) - 1].a == QuestFail.event.code(), "failed: QuestFail.event")

    # time-out
    var t = _quests(alarm)
    _ = t.start(esc)
    for _ in range(99):
        t.tick()
    c.ok(t.status(esc) == QuestStatus.active, "escort: alive after 99 of 100 ticks")
    t.tick()
    c.ok(t.status(esc) == QuestStatus.failed, "escort: failed on tick 100")
    var te = t.take_events()
    c.ok(te[len(te) - 1].a == QuestFail.time.code(), "failed: QuestFail.time")
    var t2 = _quests(alarm)
    _ = t2.start(esc)
    for _ in range(99):
        t2.tick()
    t2.on_event(EV_TALK)
    t2.tick()
    c.ok(t2.status(esc) == QuestStatus.done, "escort: talk on tick 99 completes it")

    # fail condition
    var k = _quests(alarm)
    _ = k.start(esc)
    k.check(flags)
    c.ok(k.status(esc) == QuestStatus.active, "alarm 0: escort goes on")
    flags.set(alarm, 1)
    k.check(flags)
    c.ok(k.status(esc) == QuestStatus.failed, "alarm 1: escort fails at check")
    var ke = k.take_events()
    c.ok(ke[len(ke) - 1].a == QuestFail.cond.code(), "failed: QuestFail.cond")

    # journal
    var j = _quests(alarm)
    _ = j.start(hunt)
    _ = j.start(gate)
    j.on_event(EV_KILL)
    j.on_event(EV_BRIBE)
    var jr = j.journal()
    c.ok(len(jr) == 2 and jr[0].key == "q.hunt" and jr[0].stage_key == "q.hunt.s0", "journal: two started quests, hunt in s0")
    c.ok(len(jr[0].objectives) == 2 and jr[0].objectives[0].progress == 1 and jr[0].objectives[0].target == 3 and jr[0].objectives[0].marker == 7, "journal: kill 1 / 3 with marker 7")
    c.ok(jr[1].stage_key == "q.gate.bribed" and len(jr[1].passed_keys) == 1 and jr[1].passed_keys[0] == "q.gate.s0", "journal: gate bribed, passed s0")

    var bad = QuestDef("bad", "q.bad")
    var b0 = StageDef("q.bad.s0", next=5)
    _ = b0.objective(EV_KILL, 1, "x")
    _ = bad.stage(b0^)
    var raised = False
    try:
        _ = log.add(bad^)
    except:
        raised = True
    c.ok(raised, "a stage pointing outside the quest is refused at add")


def test_standing(mut c: Check) raises:
    var s = Standing(history_cap=4)
    s.tier("hostile", -100 * FX)
    s.tier("neutral", -10 * FX)
    s.tier("friendly", 20 * FX)
    var mira = s.subject("mira")
    var guild = s.subject("guild", initial=5 * FX, lo=-50 * FX, hi=50 * FX)
    c.ok(s.tier_name(mira) == "neutral", "mira starts neutral")
    s.change(mira, 15 * FX, "gift", 10)
    c.ok(len(s.take_events()) == 0, "15: still neutral, no event")
    s.change(mira, 10 * FX, "saved her", 20)
    var ev = s.take_events()
    c.ok(len(ev) == 1 and ev[0].old_tier == 1 and ev[0].new_tier == 2 and ev[0].tick == 20, "25: neutral -> friendly event")
    s.change(guild, 100 * FX, "quest", 30)
    c.ok(s.value(guild) == 50 * FX, "clamped to hi 50")
    c.ok(len(s.take_events()) == 1, "guild 5 -> 50: neutral -> friendly")
    var why = s.why(mira)
    c.ok(len(why) == 2 and why[1].source == "saved her" and why[1].delta == 10 * FX, "history with source")
    s.decay(1 * FX, every=10)
    s.set_toward(mira, 0)
    for _ in range(60):
        s.tick()
    c.ok(s.value(mira) == 19 * FX and s.tier_name(mira) == "neutral", "6 decays of 1: 25 -> 19, back to neutral")
    var dev = s.take_events()
    c.ok(len(dev) == 1 and dev[0].new_tier == 1, "decay crossing raises an event too")
    c.ok(s.history_dropped > 0 and len(s.history) == 4, "history capped at 4, drops counted")
    var flags = Flags()
    s.to_flags(flags)
    var cond = Cond(flags.find("standing.mira.tier").value(), Cmp.ge, 1)
    c.ok(cond.holds(flags) and flags.get(flags.find("standing.guild").value()) == 44 * FX, "flags: tier and value readable by a Cond")
    var bytes = s.to_bytes()
    var h = s.hash()
    var t = Standing(history_cap=4)
    t.tier("hostile", -100 * FX)
    t.tier("neutral", -10 * FX)
    t.tier("friendly", 20 * FX)
    _ = t.subject("mira")
    _ = t.subject("guild", initial=5 * FX, lo=-50 * FX, hi=50 * FX)
    t.decay(1 * FX, every=10)
    t.load(bytes)
    c.ok(t.hash() == h, "load: same hash")
    for _ in range(30):
        s.tick()
        t.tick()
    c.ok(t.hash() == s.hash() and t.value(mira) == s.value(mira), "loaded + 30 ticks == original + 30 ticks")


def _director(seed: UInt64) raises -> BarkDirector:
    var d = BarkDirector(seed, speaker_cooldown=20)
    var reload1 = d.line("bark.reload.1", priority=1, cooldown=120, duration=30, cue=4)
    var reload2 = d.line("bark.reload.2", priority=1, cooldown=120, duration=30, cue=4)
    var reload3 = d.line("bark.reload.3", priority=1, cooldown=120, duration=30, cue=4)
    var spot = d.line("bark.spotted", priority=5, cooldown=200, duration=40, cue=5)
    var idle = d.line("bark.idle", priority=0, cooldown=0, max_repeats=3, duration=60)
    d.rule(EV_ITEM, -1, List[Cond](), [reload1, reload2, reload3])
    d.rule(EV_ALARM, -1, List[Cond](), [spot])
    d.rule(EV_TALK, 0, List[Cond](), [idle])
    return d^


def _random_run(seed: UInt64, mut c: Check, check_rules: Bool) raises -> List[Int]:
    var d = _director(seed)
    var flags = Flags()
    var seq = List[Int]()
    var x = UInt64(12345)
    var violations = 0
    for t in range(2000):
        x = x * 6364136223846793005 + 1442695040888963407
        var r = Int(x >> 33)
        var topic = [EV_ITEM, EV_ALARM, EV_TALK][r % 3]
        var lasts = List[Int]()
        for i in range(len(d.lines)):
            lasts.append(d.lines[i].last)
        if d.on_event(topic, (r >> 4) % 3, flags, t):
            var b = d.take()[0].copy()
            seq.append(b.line)
            ref l = d.lines[b.line]
            if lasts[b.line] >= 0 and t - lasts[b.line] < l.cooldown:
                violations += 1
            if l.max_repeats > 0 and l.count > l.max_repeats:
                violations += 1
    if check_rules:
        c.ok(violations == 0, "2 000 events: no line inside its cooldown or past its repeat limit")
        c.ok(len(seq) > 20, "barks played: " + String(len(seq)))
        print("barks: seed", seed, ":", len(seq), "barks,", d.blocked, "blocked, hash", d.hash())
    return seq^


def test_barks(mut c: Check) raises:
    var a = _random_run(7, c, True)
    var b = _random_run(7, c, False)
    var d = _random_run(8, c, False)
    c.ok(a == b, "same seed: same sequence")
    c.ok(a != d, "another seed: another sequence")

    var dir = _director(1)
    var flags = Flags()
    c.ok(dir.on_event(EV_ITEM, 0, flags, 0), "speaker 0 says a reload line")
    c.ok(not dir.on_event(EV_ITEM, 0, flags, 5), "busy with priority 1: another priority-1 line is blocked")
    c.ok(dir.on_event(EV_ALARM, 0, flags, 6), "priority 5 interrupts")
    var o = dir.take()
    c.ok(len(o) == 2 and o[1].interrupted and o[1].key == "bark.spotted" and o[1].sound().cue == 5, "the interruption is marked and voiced by cue 5")
    c.ok(not dir.on_event(EV_ALARM, 1, flags, 7), "the spotted line is in its 200-tick cooldown for every speaker")
    c.ok(not dir.on_event(EV_TALK, 1, flags, 100), "idle rule is for speaker 0 only")
    var saved = dir.to_bytes()
    var h = dir.hash()
    var re = _director(99)
    re.load(saved)
    c.ok(re.hash() == h, "load: same hash (random state included)")


def main() raises:
    var c = Check()
    test_quests(c)
    test_standing(c)
    test_barks(c)
    print("narrative: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("narrative: " + String(c.failed) + " checks failed")
