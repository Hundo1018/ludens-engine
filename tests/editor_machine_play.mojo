"""Play in the editor runs the scene's event sheet and its state machines (step 12b, T30): stepped before the physics of
each frame as `ludens run` does, kept in the seek snapshots, dropped on stop, and carried by a bug report."""

from editor.command import Standard
from editor.journal import run_line
from editor.report import make_report, replay_load
from editor.state import Editor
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


def state_of(ed: Editor) -> String:
    return ed.play_sheet.machines[0].state()


def main() raises:
    var c = Check()

    print("play runs the sheet; the machine moves at the ticks a plain `Sheet` run gives")
    var ed = scene()
    var before = ed.world.hash()
    var bodies = len(ed.world.bodies())
    run_line[Standard](ed, "play")
    c.ok(ed.play_sheet_on and state_of(ed) == "patrol", "play parses the sheet: boss starts in patrol")
    var path = List[Int]()
    var last = state_of(ed)
    for f in range(130):
        run_line[Standard](ed, "tick 1")
        if state_of(ed) != last:
            last = state_of(ed)
            path.append(f)
    # the same text run by `Sheet` alone, as `ludens run` steps it: one step per frame
    var plain = Sheet.parse(String(BOSS))
    var w2 = scene()
    var want = List[Int]()
    var pl = plain.machines[0].state()
    for f in range(130):
        plain.step(w2.world)
        for _ in range(w2.world.ticks_due(1.0 / 60.0)):
            w2.world.physics_tick()
        if plain.machines[0].state() != pl:
            pl = plain.machines[0].state()
            want.append(f)
    c.ok(len(path) == 3 and last == "calm" and path == want,
        "patrol -> angry -> phase2 -> calm at frames " + String(path[0]) + ", " + String(path[1]) + ", " + String(path[2]) + ", the frames a plain Sheet run gives")
    var spawned = len(ed.world.bodies()) - bodies
    c.ok(spawned == 5 and ed.play_sheet.get("hp") == -30, "phase2 spawned a box every 10th tick: " + String(spawned) + " boxes; hp " + String(ed.play_sheet.get("hp")))

    print("seek puts the sheet back with the world")
    run_line[Standard](ed, "seek 40")
    c.ok(state_of(ed) == "angry" and ed.play_sheet.get("hp") == 60 and len(ed.world.bodies()) == bodies,
        "frame 40: angry, hp 60, no box yet (" + state_of(ed) + ", " + String(ed.play_sheet.get("hp")) + ")")
    run_line[Standard](ed, "seek 130")
    c.ok(state_of(ed) == "calm" and len(ed.world.bodies()) - bodies == 5, "seek forward again: calm and the same 5 boxes")
    var h130 = ed.world.hash()

    print("stop drops what the sheet did")
    run_line[Standard](ed, "stop")
    c.ok(ed.world.hash() == before and len(ed.world.bodies()) == bodies and not ed.play_sheet_on, "the world hash is the one before play, the spawned boxes are gone")
    run_line[Standard](ed, "play")
    run_line[Standard](ed, "tick 130")
    c.ok(ed.world.hash() == h130, "a second play reaches the same world at frame 130")

    print("a bug report carries the sheet")
    var data = make_report(ed, "boss")
    run_line[Standard](ed, "stop")
    var other = scene()
    other.sheet_text = String()  # the report brings its own sheet
    replay_load(other, data)
    c.ok(other.world.hash() == h130 and other.play_sheet_on and state_of(other) == "calm", "replayed: same world hash at frame 130 and boss in calm")

    print("sheets that cannot run")
    var gone = scene()
    gone.sheet_text = String("event 1\n  when exists @-1\n  do add n 1\nevent 2\n  do add m 1\n")
    run_line[Standard](gone, "play")
    run_line[Standard](gone, "tick 10")
    c.ok(gone.play_sheet_on and gone.play_sheet.get("n") == 0 and gone.play_sheet.get("m") == 10, "@-1 names no body: its event never runs, the others do")
    run_line[Standard](gone, "stop")
    var broken = scene()
    broken.sheet_text = String("event 1\n  when sometimes\n")
    var hb = broken.world.hash()
    run_line[Standard](broken, "play")
    run_line[Standard](broken, "tick 10")
    c.ok(not broken.play_sheet_on, "a sheet that does not parse: play runs the world alone")
    run_line[Standard](broken, "stop")
    c.ok(broken.world.hash() == hb, "and stop restores it")

    print("editor_machine_play:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_machine_play failed")
