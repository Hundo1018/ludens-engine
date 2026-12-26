"""Event sheets (ludens-engine #24): parsing, the fixed tables of conditions and actions, bounded execution, determinism.
Native only, no GPU. `pixi run -e wasm test-editor`."""
from std.time import perf_counter_ns
from game.eventsheet import Sheet
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def make(mut ball: Int64, mut crate: Int64) raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -10.0, 0.0, 0.0), Vec3(20.0, 0.5, 20.0, 0.0), 0.0, True)
    ball = w.add_sphere(Vec3(0.0, 2.0, 0.0, 0.0), 0.3, 1.0, False)
    crate = w.add_box(Vec3(3.0, 5.0, 0.0, 0.0), Vec3(0.4, 0.4, 0.4, 0.0), 1.0, False)
    return w^


def run(mut sheet: Sheet, mut w: EmbedWorld, n: Int) raises:
    for _ in range(n):
        sheet.step(w)
        for _ in range(w.ticks_due(1.0 / 60.0)):
            w.physics_tick()


def parse_fails(text: String, needle: String) -> Bool:
    try:
        _ = Sheet.parse(text)
    except e:
        return needle in String(e)
    return False


def main() raises:
    var c = Check()
    var ball: Int64 = 0
    var crate: Int64 = 0

    # a small game: count seconds, score when the ball falls through y = 0, then remove it
    var game = String("event 1\\n  when tick_mod 60\\n  do add seconds 1\\n")
    game = String(
        "# count every 60th tick; score once when the ball drops below y = 0.5, then remove it\n"
        "event 1\n  when tick_mod 60\n  do add seconds 1\n"
        "event 2 once\n  when below BALL 0.5\n  do add score 10\n  do emit scored\n"
        "event 3\n  when on scored\n  do remove BALL\n"
        "event 4\n  when var score >= 10\n  do set done 1\n"
    )
    var w = make(ball, crate)
    var sheet = Sheet.parse(game.replace("BALL", String(ball)))
    run(sheet, w, 90)
    c.ok(sheet.get("seconds") == 2, "tick_mod 60 counted at ticks 0 and 60: seconds = 2")
    c.ok(sheet.get("score") == 10, "the 'once' event scored exactly once")
    c.ok(not w.is_alive(ball), "a signal in the same tick removed the ball (event 3 after event 2)")
    c.ok(sheet.get("done") == 1, "a variable comparison saw the new score")

    # parent: runs only in a tick where the parent held
    var w2 = make(ball, crate)
    var sh2 = Sheet.parse("event 1\n  when tick_mod 10\nevent 2 parent 1\n  do add child 1\nevent 3\n  do add always 1\n")
    run(sh2, w2, 100)
    c.ok(sh2.get("child") == 10 and sh2.get("always") == 100, "a child runs only when its parent's conditions held (10 of 100 ticks), an event without conditions every tick")

    # exists, velocity, impulse
    var w3 = make(ball, crate)
    var sh3 = Sheet.parse("event 1 once\n  when exists " + String(crate) + "\n  do velocity " + String(crate) + " 0 8 0\nevent 2 once\n  when tick_mod 5\n  do impulse " + String(ball) + " 0 3 0\n")
    var y0 = w3.state(crate).pos[1]
    run(sh3, w3, 30)
    c.ok(w3.state(crate).pos[1] > y0, "set velocity (0, 8, 0) lifted the crate above its start")
    c.ok(w3.state(ball).vel[1] > -9.81 * 0.5 + 2.0, "an impulse of +3 m/s gave the ball an upward kick")

    # an adversarial chain is cut at once and counted, it cannot loop
    var w4 = make(ball, crate)
    var sh4 = Sheet.parse("event 1\n  do emit b\nevent 2\n  when on b\n  do emit a\nevent 3\n  when on a\n  do emit b\n")
    run(sh4, w4, 50)
    c.ok(sh4.cut == 50, "E1 -> E2 -> E3 -> (E1 again) is cut once per tick: 50 ticks, 50 cuts (" + String(sh4.cut) + ")")

    # determinism: the same sheet and world twice give the same hash and variables; the sheet really acts
    var wa = make(ball, crate)
    var wb = make(ball, crate)
    var wc = make(ball, crate)
    var text = "event 1\n  when tick_mod 20\n  do impulse " + String(crate) + " 0 2 0\n  do add n 1\n"
    var sa = Sheet.parse(text)
    var sb = Sheet.parse(text)
    run(sa, wa, 200)
    run(sb, wb, 200)
    var nosheet = Sheet.parse("")
    run(nosheet, wc, 200)
    c.ok(wa.hash() == wb.hash() and sa.get("n") == sb.get("n") and sa.get("n") == 10, "same sheet, same world: same hash and variables")
    c.ok(wa.hash() != wc.hash(), "control: without the sheet the world ends differently")

    # actions on a body that is gone do nothing
    var w5 = make(ball, crate)
    var sh5 = Sheet.parse("event 1 once\n  do remove " + String(crate) + "\nevent 2\n  do velocity " + String(crate) + " 0 1 0\n  do impulse " + String(crate) + " 0 1 0\n  do add ticks 1\n")
    run(sh5, w5, 5)
    c.ok(not w5.is_alive(crate) and sh5.get("ticks") == 5, "velocity and impulse on a removed body do nothing and the sheet keeps running")

    # input conditions: held vs went down; the sheet reads only the table the host fills
    var w6 = make(ball, crate)
    var sh6 = Sheet.parse("event 1\n  when key fire\n  do add held 1\nevent 2\n  when pressed fire\n  do add edges 1\n")
    sh6.step(w6)
    sh6.set_input("fire", True)
    sh6.step(w6)
    sh6.step(w6)
    sh6.set_input("fire", False)
    sh6.step(w6)
    sh6.set_input("fire", True)
    sh6.step(w6)
    c.ok(sh6.get("held") == 3 and sh6.get("edges") == 2, "key held for 3 ticks, pressed fired on 2 down-edges (held " + String(sh6.get("held")) + ", edges " + String(sh6.get("edges")) + ")")
    var sh6b = Sheet.parse("event 1\n  when key never_reported\n  do add x 1\n")
    run(sh6b, w6, 5)
    c.ok(sh6b.get("x") == 0, "an input the host never reported is not down")

    # spawn actions: handle goes into a variable; the new body is alive and falls; capped
    var w7 = make(ball, crate)
    var sh7 = Sheet.parse("event 1 once\n  do spawn_box b 5 8 0 0.2 0.2 0.2 1\n  do spawn_sphere s -5 8 0 0.25 1\n")
    run(sh7, w7, 30)
    var hb = Int64(sh7.get("b"))
    var hs = Int64(sh7.get("s"))
    c.ok(hb != hs and w7.is_alive(hb) and w7.is_alive(hs) and w7.state(hb).pos[1] < 8.0 and w7.state(hs).pos[1] < 8.0 and w7.state(hb).pos[0] == 5.0, "spawn_box and spawn_sphere add bodies whose handles are in b and s, and they fall")
    var sh8 = Sheet.parse("event 1\n  do spawn_sphere s 0 50 0 0.1 1\n")
    var w8 = make(ball, crate)
    for _ in range(1010):
        sh8.step(w8)
    c.ok(sh8.spawned == 1000 and sh8.spawn_cut == 10, "spawns stop at 1000 per sheet, the 10 more are counted (" + String(sh8.spawned) + ", " + String(sh8.spawn_cut) + ")")
    c.ok(parse_fails("event 1\n  do spawn_box b 0 0 0 0 1 1 1\n", "must be > 0") and parse_fails("event 1\n  do spawn_sphere s 0 0 0 1\n", "needs"), "bad spawn arguments are refused with the event named")

    # touching: a box dropped 1.1 m lands at about tick 28 (free fall sqrt(2 * 1.1 / 9.81) = 0.47 s), then rests
    var wt = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var ground = wt.add_box(Vec3(0.0, -10.0, 0.0, 0.0), Vec3(20.0, 0.5, 20.0, 0.0), 0.0, True)
    var box = wt.add_box(Vec3(0.0, -8.0, 0.0, 0.0), Vec3(0.4, 0.4, 0.4, 0.0), 1.0, False)
    var far = wt.add_box(Vec3(10.0, -8.0, 0.0, 0.0), Vec3(0.4, 0.4, 0.4, 0.0), 1.0, False)
    var tsrc = String(
        "event 1 once\n  when touching BOX GROUND\n  do set landed 1\n"
        "event 2\n  when touching GROUND BOX\n  do add contact_ticks 1\n"
        "event 3\n  when touching BOX FAR\n  do add wrong 1\n"
    )
    var tsheet = Sheet.parse(tsrc.replace("BOX", String(box)).replace("GROUND", String(ground)).replace("FAR", String(far)))
    run(tsheet, wt, 10)
    c.ok(tsheet.get("landed") == 0 and tsheet.get("contact_ticks") == 0, "no contact while the box is still falling (tick 10)")
    run(tsheet, wt, 80)
    var ct = tsheet.get("contact_ticks")
    c.ok(tsheet.get("landed") == 1, "touching box ground held once the box landed")
    c.ok(ct > 50 and ct < 70, "touching ground box (other order) held on every tick after landing at about tick 28: " + String(ct) + " of 90")
    c.ok(tsheet.get("wrong") == 0, "two bodies that never meet are never touching")
    c.ok(parse_fails("event 1\n  when touching 3\n", "two body handles") and parse_fails("event 1\n  when touching 3 3\n", "two different"), "touching needs two different handles")

    # sound: a cue number for the host, in order, taken once
    var ws = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var snd = Sheet.parse(String("event 1\n  when tick_mod 3\n  do sound 2\n  do sound 5\nevent 2 once\n  do sound 9\n"))
    run(snd, ws, 4)  # ticks 0..3: event 1 at 0 and 3, event 2 once at 0
    var wq = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var quiet = Sheet.parse(String("event 1\n  when tick_mod 3\n  do add n 1\n"))
    run(quiet, wq, 4)
    var got = snd.take_sounds()
    c.ok(len(got) == 5 and got[0] == 2 and got[1] == 5 and got[2] == 9 and got[3] == 2 and got[4] == 5, "sound cues come out in the order the actions ran (" + String(len(got)) + ")")
    c.ok(len(snd.take_sounds()) == 0, "taken cues are gone")
    c.ok(ws.hash() == wq.hash(), "sound actions leave the world as a sheet without them does (same hash after 4 ticks)")
    var loud = Sheet.parse(String("event 1\n  do sound 1\n"))
    run(loud, ws, 100)
    c.ok(len(loud.take_sounds()) == 64 and loud.sound_cut == 36, "a host that never takes them keeps 64 pending cues, the rest are counted (" + String(loud.sound_cut) + ")")
    c.ok(parse_fails("event 1\n  do sound\n", "cue number") and parse_fails("event 1\n  do sound -1\n", ">= 0") and parse_fails("event 1\n  do sound x\n", "whole number"), "sound needs one cue number >= 0")

    # scene: the name of the scene asked for, taken once; the latest request wins
    var w_scene = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var sheet_sc = Sheet.parse(String("event 1 once\n  do scene level-2\nevent 2\n  when tick_mod 5\n  do scene boss_1\n"))
    c.ok(sheet_sc.take_scene().byte_length() == 0, "no scene is asked for before the sheet runs")
    run(sheet_sc, w_scene, 1)
    c.ok(sheet_sc.take_scene() == "boss_1", "two requests in one tick: the later event wins")
    c.ok(sheet_sc.take_scene().byte_length() == 0, "a taken scene request is gone")
    run(sheet_sc, w_scene, 3)
    c.ok(sheet_sc.take_scene().byte_length() == 0, "no request on ticks where no scene action runs")
    c.ok(parse_fails("event 1\n  do scene ../etc\n", "may only have") and parse_fails("event 1\n  do scene a/b\n", "may only have") and parse_fails("event 1\n  do scene\n", "scene name"), "a scene name cannot be a path")

    # errors name the line and the event
    c.ok(parse_fails("event 1\n  when sometimes\n", "line 2") and parse_fails("event 1\n  when sometimes\n", "event 1"), "unknown condition: line and event named")
    c.ok(parse_fails("event 1\n  do explode 3\n", "unknown action `explode`"), "unknown action named")
    c.ok(parse_fails("event 1\n  do velocity 3 0 x 0\n", "must be a number"), "a bad number is reported")
    c.ok(parse_fails("event 1\n  when var a ?? 3\n", "unknown comparison"), "unknown comparison operator")
    c.ok(parse_fails("event 1\nevent 1\n", "defined twice"), "duplicate event id")
    c.ok(parse_fails("event 2 parent 5\n", "does not exist"), "parent that does not exist")
    c.ok(parse_fails("when tick_mod 3\n", "before any `event`"), "a condition before any event")
    c.ok(parse_fails("event 1\n  when tick_mod 0\n", "divisor"), "tick_mod 0")
    c.ok(parse_fails("garbage\n", "unknown line start"), "a line that starts with nothing known")

    # state machines (T30): flat states, the first `go` from the current state whose condition holds, once per tick
    var w_m = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var boss = Sheet.parse(String(
        "event 1\n  when tick_mod 1\n  do add hp -1\nevent 0 once\n  do set hp 100\n"
        + "event 2\n  when in boss angry\n  do add rage 1\n"
        + "machine boss\n  state patrol\n  state angry\n  state phase2\n  state calm\n"
        + "  go patrol angry when var hp < 80\n  go angry phase2 when var hp < 50\n  go angry patrol when on calm\n"
        + "  go phase2 calm when var hp < 0\n"))
    var mi = boss.machine("boss")
    c.ok(mi == 0 and boss.machines[0].state() == "patrol" and len(boss.machines[0].transitions) == 4, "parsed: 4 states, 4 transitions, starts in the first state")
    var path = List[String]()
    var at = List[Int]()
    for t in range(130):
        var before = boss.machines[0].current
        boss.step(w_m)
        if boss.machines[0].current != before:
            path.append(boss.machines[0].state())
            at.append(t)
    c.ok(len(path) == 3 and path[0] == "angry" and path[1] == "phase2" and path[2] == "calm",
        "hp 100 down by 1 a tick: patrol -> angry -> phase2 -> calm at ticks " + String(at[0]) + ", " + String(at[1]) + ", " + String(at[2]))
    c.ok(boss.get("rage") == at[1] - at[0], "`when in boss angry` held in " + String(boss.get("rage")) + " ticks: from the tick after it was entered to the tick it was left (events see the previous tick's state)")
    c.ok(boss.machines[0].changed_tick == at[2] and boss.machines[0].last_go == 3, "the latest change: its tick and the transition taken (for the editor to light)")

    var one = Sheet.parse(String("machine m\n  state a\n  state b\n  state c\n  go a b when tick_mod 1\n  go b c when tick_mod 1\n"))
    one.step(w_m)
    c.ok(one.machines[0].state() == "b", "two transitions that both hold: one per tick, a -> b, not on to c")
    one.step(w_m)
    c.ok(one.machines[0].state() == "c", "the next tick takes b -> c")

    var sig = Sheet.parse(String("event 1\n  when tick_mod 3\n  do emit wake\nmachine m\n  state sleep\n  state awake\n  go sleep awake when on wake\n"))
    sig.step(w_m)
    c.ok(sig.machines[0].state() == "awake", "a signal emitted by an event in the same tick reaches the machine (machines step after events)")

    var ent = Sheet.parse(String("event 1\n  when key reset\n  do enter m a\nmachine m\n  state a\n  state b\n  go a b when tick_mod 1\n"))
    ent.step(w_m)
    c.ok(ent.machines[0].state() == "b", "a -> b")
    ent.set_input("reset", True)
    ent.step(w_m)
    c.ok(ent.machines[0].state() == "b" and ent.machines[0].last_go == 0, "`do enter m a` puts it back in a, and the same tick's step takes a -> b again")

    # T30's size: 12 states, 30 transitions; and 200 such machines for the cost of a tick
    var big = String("event 0 once\n  do set hp 1000\nevent 1\n  do add hp -3\n")
    for m in range(200):
        big += "machine m" + String(m) + "\n"
        for st in range(12):
            big += "  state s" + String(st) + "\n"
        for t in range(30):
            var frm = t % 12
            var to = (t * 7 + 1) % 12
            if to == frm:
                to = (to + 1) % 12
            big += "  go s" + String(frm) + " s" + String(to) + " when var hp < " + String(1000 - 10 * (t + 1) - m) + "\n"
    var bs = Sheet.parse(big)
    c.ok(len(bs.machines) == 200 and len(bs.machines[199].states) == 12 and len(bs.machines[199].transitions) == 30, "200 machines of 12 states and 30 transitions parse")
    var bs2 = Sheet.parse(big)
    var same = True
    var moves = 0
    var ns = 0
    for _ in range(300):
        var t0 = perf_counter_ns()
        bs.step(w_m)
        ns += Int(perf_counter_ns() - t0)
        bs2.step(w_m)
        for m in range(200):
            if bs.machines[m].current != bs2.machines[m].current:
                same = False
            if bs.machines[m].changed_tick == bs.tick - 1:
                moves += 1
    c.ok(same and moves > 200, "two runs of the same sheet take the same " + String(moves) + " transitions over 300 ticks; one tick of the 200 machines " + String(Float64(ns) / 300.0 / 1e3) + " us")

    c.ok(parse_fails("machine m\n  state a\n  go a b when tick_mod 1\n", "not a state of m"), "go to a state that does not exist")
    c.ok(parse_fails("machine m\n  go a b when tick_mod 1\n  state a\n", "states come before"), "states come before transitions")
    c.ok(parse_fails("machine m\n  state a\n  state a\n", "defined twice") and parse_fails("machine m\n  state a\nmachine m\n  state b\n", "defined twice"), "a state or a machine defined twice")
    var empty = Sheet.parse(String("machine m\n"))
    empty.step(w_m)
    c.ok(len(empty.machines[0].states) == 0 and empty.machines[0].state() == "", "a machine with no state yet parses and does nothing (the page adds the head first)")
    c.ok(parse_fails("state a\n", "outside a `machine`") and parse_fails("machine m\n  state a\n  when tick_mod 1\n", "inside a machine"), "lines in the wrong block")
    c.ok(parse_fails("event 1\n  when in boss x\n", "no machine `boss`") and parse_fails("event 1\n  when in m z\nmachine m\n  state a\n", "not a state of m"), "`in` names a machine and one of its states; a machine may come after its use")
    var three = String("machine m\n  state a\n  state b\n  go a b when in m a\nevent 1\n  do enter m b\n  when in m a\n")
    c.ok(parse_fails(three + "event 2\n  when in m z\n", "line 9") and parse_fails(three + "event 2\n  do enter q a\n", "line 9"),
        "a wrong reference after correct ones in a `go`, a `do` and a `when` is reported on its own line")
    c.ok(parse_fails("machine m\n  state a\n  state b\n  go a b tick_mod 1\n", "<from> <to> when") and parse_fails("machine m\n  state a\n  go a a when tick_mod 1\n", "same state"), "a `go` line without `when`, or to itself")
    c.ok(parse_fails("machine m\n  state a\n  state b\n  go a b when sometimes\n", "line 4") and parse_fails("machine m\n  state a\n  state b\n  go a b when sometimes\n", "machine m"), "errors in a machine name the line and the machine")

    print("hit: which lines ran in the latest step (breakpoints, step 12c)")
    var hit_b = Int64(0)
    var hit_c = Int64(0)
    var hit_w = make(hit_b, hit_c)
    var hit_s = Sheet.parse("event 1\n  when tick_mod 7\n  do add n 1\nevent 2 once\n  do set k 1\nevent 3 parent 1\n  when var n >= 3\n  do add m 1\nmachine q\n  state a\n  state b\n  go a b when var n == 2\n  go b a when var n >= 4\n")
    var t1 = List[Int]()
    var t2 = List[Int]()
    var t3 = List[Int]()
    var tg = List[Int]()
    var tb = List[Int]()
    var other = 0
    c.ok(not hit_s.hit(1), "before any step nothing has run")
    for t in range(40):
        hit_s.step(hit_w)
        if hit_s.hit(1):
            t1.append(t)
        if hit_s.hit(4):
            t2.append(t)
        if hit_s.hit(6):
            t3.append(t)
        if hit_s.hit(12):
            tg.append(t)
        if hit_s.hit(13):
            tb.append(t)
        for ln in [2, 3, 5, 7, 8, 9, 10, 11, 14, 99, 0, -1]:
            if hit_s.hit(ln):
                other += 1
    c.ok(t1 == [0, 7, 14, 21, 28, 35], "an event header hits on the ticks its conditions held: 0, 7, ... 35")
    c.ok(t2 == [0], "a `once` event hits once")
    c.ok(t3 == [14, 21, 28, 35], "a child hits only with its parent, once its own condition holds (n >= 3 from tick 14)")
    c.ok(tg == [7] and tb == [21], "a `go` line hits on the tick its transition is taken: a -> b at 7 (n == 2), b -> a at 21 (n 4), and no way back to b")
    c.ok(other == 0, "`when`, `do`, `machine` and `state` lines, and lines outside the sheet, never hit")

    print("eventsheet:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("eventsheet: " + String(c.failed) + " checks failed")
