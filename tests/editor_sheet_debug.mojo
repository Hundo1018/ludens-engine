"""Breakpoints and watched variables in play (step 12c, T32): play stops after a tick that ran an `event` header or took a
`go` transition with a breakpoint, at the frame a plain `Sheet` run gives; a seek never stops; breakpoints and watches
are not undo steps and leave the scene as it was."""

from std.time import perf_counter_ns

from editor.command import Standard
from editor.journal import run_line
from editor.state import Editor, sheet_lines
from embed.world import EmbedWorld
from game.eventsheet import Sheet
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


comptime BOSS = (
    "event 0 once\n  do set hp 100\nevent 1\n  do add hp -1\n"
    + "event 2\n  when in boss phase2\n  when tick_mod 10\n  do spawn_box b 0 6 0 .3 .3 .3 1\n"
    + "machine boss\n  state patrol\n  state angry\n  state phase2\n  state calm\n"
    + "  go patrol angry when var hp < 80\n  go angry phase2 when var hp < 50\n  go phase2 calm when var hp < 0\n"
)


def scene() raises -> Editor:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -0.5, 0.0, 0.0), Vec3(20.0, 0.5, 20.0, 0.0), 0.0, True)
    for i in range(4):
        _ = w.add_sphere(Vec3(Real(i), 2.0, 0.0, 0.0), 0.3, 1.0, False)
    var ed = Editor(w^)
    ed.sheet_text = String(BOSS)
    return ed^


def line_of(ed: Editor, text: String) -> Int:
    var lines = sheet_lines(ed.sheet_text)
    for i in range(len(lines)):
        if lines[i] == text:
            return i
    return -1


def plain_hits(line1: Int, frames: Int) raises -> List[Int]:
    """The play frames (after the frame ran) at which sheet line `line1` (1-based) ran, from `Sheet` alone."""
    var s = Sheet.parse(String(BOSS))
    var w = scene()
    var out = List[Int]()
    for f in range(frames):
        s.step(w.world)
        for _ in range(w.world.ticks_due(1.0 / 60.0)):
            w.world.physics_tick()
        if s.hit(line1):
            out.append(f + 1)
    return out^


def refused(mut ed: Editor, line: String) -> Bool:
    try:
        run_line[Standard](ed, line)
        return False
    except:
        return True


def main() raises:
    var c = Check()

    print("a breakpoint on a `go` line stops play after the tick that took it")
    var ed = scene()
    var text0 = ed.sheet_text.copy()
    var undo0 = ed.can_undo()
    var go = line_of(ed, "go angry phase2 when var hp < 50")
    run_line[Standard](ed, "sheet_break " + String(go))
    c.ok(len(ed.breaks) == 1 and ed.sheet_text == text0 and ed.can_undo() == undo0, "sheet_break: one breakpoint, the sheet and the undo history unchanged")
    run_line[Standard](ed, "play")
    run_line[Standard](ed, "tick 300")
    var want = plain_hits(go + 1, 300)
    c.ok(len(want) == 1 and ed.play_frame == want[0] and ed.break_frame == want[0] and ed.break_line == go,
        "stopped at frame " + String(ed.play_frame) + ", the frame a plain Sheet run takes it (" + String(want[0] if len(want) > 0 else -1) + ")")
    c.ok(ed.play_sheet.machines[0].state() == "phase2" and ed.play_sheet.get("hp") == 49, "there: phase2, hp 49")
    run_line[Standard](ed, "tick 100")
    c.ok(ed.play_frame == want[0] + 100 and ed.break_hits == 1, "the transition is taken once: the next tick 100 runs 100 frames")

    print("a breakpoint on an `event` header stops each tick its conditions hold")
    run_line[Standard](ed, "stop")
    run_line[Standard](ed, "play")
    var ev = line_of(ed, "event 2")
    run_line[Standard](ed, "tick 20")
    run_line[Standard](ed, "sheet_break " + String(ev))  # while playing
    var hits_go = plain_hits(go + 1, 400)
    var hits_ev = plain_hits(ev + 1, 400)
    var expect = List[Int]()
    for f in range(21, 401):
        var hit = False
        for h in hits_go:
            hit = hit or h == f
        for h in hits_ev:
            hit = hit or h == f
        if hit:
            expect.append(f)
    var stops = List[Int]()
    while ed.play_frame < 400:
        run_line[Standard](ed, "tick " + String(400 - ed.play_frame))
        if ed.play_frame < 400:
            stops.append(ed.play_frame)
    c.ok(len(expect) == 6 and stops == expect and stops[2] - stops[1] == 10,
        "set while playing at frame 20: stops at " + String(stops[0] if len(stops) > 0 else -1) + " (go), then " + String(stops[1] if len(stops) > 1 else -1) + " ... every 10 frames in phase2 (" + String(len(stops)) + " stops, as the plain run)")
    run_line[Standard](ed, "sheet_break " + String(ev))
    var f0 = ed.play_frame
    run_line[Standard](ed, "tick 50")
    c.ok(ed.play_frame == f0 + 50 and len(ed.breaks) == 1, "the same line again clears it: tick 50 runs 50 frames")

    print("a seek runs frames without stopping")
    var hits_before = ed.break_hits
    run_line[Standard](ed, "seek 0")
    run_line[Standard](ed, "seek " + String(ed.play_len))
    c.ok(ed.break_hits == hits_before and ed.play_frame == ed.play_len, "seek 0 then to the end: no stop")
    run_line[Standard](ed, "stop")
    c.ok(sheet_lines(ed.sheet_text) == sheet_lines(text0) and ed.break_line == -1 and len(ed.breaks) == 1, "stop: the sheet as it was, the breakpoint kept for the next play")

    print("refused lines")
    c.ok(refused(ed, "sheet_break " + String(go + 100)), "a line past the end")
    c.ok(refused(ed, "sheet_break 1"), "a `do` line cannot have a breakpoint")
    c.ok(refused(ed, "sheet_break " + String(line_of(ed, "machine boss"))), "nor a `machine` or `state` line")
    c.ok(refused(ed, "sheet_watch @3") and refused(ed, "sheet_watch"), "a body word is not a variable; a name is needed")
    c.ok(len(ed.breaks) == 1 and len(ed.watches) == 0, "a refused line changes nothing")

    print("an edit of the line drops its breakpoint")
    run_line[Standard](ed, "sheet_replace " + String(go) + " go angry phase2 when var hp < 40")
    var hits_edit = ed.break_hits
    run_line[Standard](ed, "play")
    run_line[Standard](ed, "tick 200")
    c.ok(ed.play_frame == 200 and ed.break_hits == hits_edit and len(ed.play_break_lines) == 0, "the edited line is another line: 200 frames, no stop")
    run_line[Standard](ed, "stop")
    run_line[Standard](ed, "undo")
    run_line[Standard](ed, "play")
    run_line[Standard](ed, "tick 300")
    c.ok(ed.play_frame == want[0], "undo brings the text back, and the breakpoint with it: stops at " + String(ed.play_frame))
    run_line[Standard](ed, "stop")

    print("watched variables")
    run_line[Standard](ed, "sheet_watch hp")
    run_line[Standard](ed, "sheet_watch b")
    c.ok(len(ed.watches) == 2 and ed.watches[0] == "hp", "sheet_watch hp, b: two watched")
    run_line[Standard](ed, "sheet_watch hp")
    c.ok(len(ed.watches) == 1 and ed.watches[0] == "b" and sheet_lines(ed.sheet_text) == sheet_lines(text0), "hp again: unwatched; the sheet unchanged")

    print("many breakpoints: the check after each frame")
    var big = String()
    for i in range(1000):
        big += "event " + String(i) + "\n  when tick_mod " + String(i % 50 + 7) + "\n  do add v" + String(i % 20) + " 1\n"
    var ed2 = scene()
    ed2.sheet_text = big^
    for i in range(0, 300, 3):
        run_line[Standard](ed2, "sheet_break " + String(i * 3))
    run_line[Standard](ed2, "play")
    var t0 = perf_counter_ns()
    var stops2 = 0
    while ed2.play_frame < 600:
        run_line[Standard](ed2, "tick " + String(600 - ed2.play_frame))
        stops2 += 1
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    c.ok(len(ed2.breaks) == 100 and stops2 > 100, "1000 events, 100 breakpoints: 600 frames in " + String(stops2) + " stops")
    print("  1000 events, 100 breakpoints, 600 frames:", ms, "ms (", ms / 600.0, "ms a frame )")

    print("editor_sheet_debug:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_sheet_debug failed")
