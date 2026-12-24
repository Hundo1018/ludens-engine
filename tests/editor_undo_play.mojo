"""Undo and redo across play (#458): stopping play loads the bytes kept when it began, and that load must keep every
body's handle and every freed slot, or an earlier delete can no longer be undone.

The scene is a row of boxes and spheres, every third pair held by a joint. Each comparison is of the whole scene text and
of the live handles, so a body that comes back in another slot, or without its joint, fails."""

from editor.command import Standard
from editor.journal import run_line
from editor.scene_file import scene_text_of
from editor.state import Editor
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


def world(n: Int) raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -0.5, 0.0, 0.0), Vec3(60.0, 0.5, 20.0, 0.0), 0.0, True)
    for i in range(n):
        var at = Vec3(Real(i), 2.0 + 0.1 * Real(i % 7), 0.0, 0.0)
        if i % 2 == 0:
            _ = w.add_box(at, Vec3(0.3, 0.3, 0.3, 0.0), 1.0, False)
        else:
            _ = w.add_sphere(at, 0.3, 1.0, False)
    var hs = w.bodies()
    for i in range(1, n, 3):
        _ = w.add_ball_joint(hs[i], hs[i + 1], Vec3(0.5, 0.0, 0.0, 0.0), Vec3(-0.5, 0.0, 0.0, 0.0))
    return w^


def state(ed: Editor) raises -> String:
    """The scene file and the live handles, in order."""
    var out = scene_text_of(ed)
    for h in ed.world.bodies():
        out += String(h) + " "
    return out^


def run(mut ed: Editor, lines: String) raises:
    for l in lines.split("\n"):
        run_line[Standard](ed, String(l))


def steps(mut ed: Editor, back: Bool) -> String:
    """Undo (or redo) to the end; the refusal, or an empty text."""
    try:
        while ed.undo() if back else ed.redo():
            pass
    except e:
        return String(e)
    return String()


def main() raises:
    var c = Check()

    print("delete, play, stop, undo")
    var ed = Editor(world(12))
    var start = state(ed)
    var hs = ed.world.bodies()
    run(ed, "delete_body " + String(hs[1]))
    var gone = state(ed)
    run(ed, "play\ntick 5\nstop")
    c.ok(state(ed) == gone, "stop puts back the scene play began with")
    var why = steps(ed, True)
    c.ok(why == "" and state(ed) == start, "undo brings the body and its joint back, scene text and handles as before the delete " + why)
    run(ed, "play\ntick 5\nstop")
    why = steps(ed, False)
    c.ok(why == "" and state(ed) == gone, "play again, then redo: deleted again " + why)

    print("a freed slot used again before play")
    run(ed, "add_sphere 3 5 0 0.4 2\nplay\ntick 30\nseek 10\nstop")
    var now = ed.world.bodies()
    run(ed, "delete_body " + String(now[1]) + "\nplay\ntick 1\nstop\nadd_box 1 6 0 0.2 0.2 0.2 1\nplay\nstop")
    var top = state(ed)
    why = steps(ed, True)
    c.ok(why == "" and state(ed) == start, "undone to the first scene " + why)
    why = steps(ed, False)
    c.ok(why == "" and state(ed) == top, "redone to the last " + why)

    print("every body deleted")
    ed = Editor(world(12))
    run(ed, "select_many " + _words(ed.world.bodies()) + "\ndelete_body selection\nplay\ntick 3\nstop")
    why = steps(ed, True)
    c.ok(why == "" and state(ed) == start, "undo brings all 13 back " + why)

    print("values kept from play")
    ed = Editor(world(12))
    hs = ed.world.bodies()
    run(ed, "delete_body " + String(hs[2]) + "\nplay\ntick 4\nset_body friction 0.9 " + String(hs[3]) + "\ntick 4\nstop\nkeep_tuned")
    top = state(ed)
    why = steps(ed, True)
    c.ok(why == "" and state(ed) == start, "undone " + why)
    why = steps(ed, False)
    c.ok(why == "" and state(ed) == top, "redone " + why)

    print("random deletes, adds, copies, moves, plays, undos and redos")
    var refused = 0
    var wrong = 0
    var plays = 0
    var undos = 0
    for seed in range(20):
        var rnd = UInt64(0x9E3779B97F4A7C15) * UInt64(seed + 1)
        ed = Editor(world(12))
        for _ in range(120):
            rnd ^= rnd << 13
            rnd ^= rnd >> 7
            rnd ^= rnd << 17
            var op = Int(rnd % 8)
            var live = ed.world.bodies()
            var pick = String(live[Int((rnd >> 8) % UInt64(len(live)))]) if len(live) > 0 else String()
            var x = String(Int((rnd >> 24) % 40))
            var line = String()
            if op <= 1 and len(live) > 0:
                line = "delete_body " + pick
            elif op == 2:
                line = "add_box " + x + " 4 0 0.3 0.3 0.3 1"
            elif op == 3 and len(live) > 0:
                line = "duplicate_body " + pick + " " + x + " 6 1"
            elif op == 4 and len(live) > 0:
                line = "move_body " + pick + " " + x + " 3 2"
            elif op == 5:
                var before = state(ed)
                run(ed, "play\ntick " + String(Int((rnd >> 32) % 8)) + "\nstop")
                plays += 1
                if state(ed) != before:
                    wrong += 1
            else:
                undos += 1
                try:
                    _ = ed.undo() if op == 6 else ed.redo()
                except:
                    refused += 1
            if line.byte_length() > 0:
                run(ed, line)
        var last = state(ed)
        why = steps(ed, False)
        if why != "":
            refused += 1
        last = state(ed)
        run(ed, "play\ntick 2\nstop")
        why = steps(ed, True)
        if why != "":
            refused += 1
        if state(ed) != start:
            wrong += 1
        run(ed, "play\ntick 2\nstop")
        why = steps(ed, False)
        if why != "":
            refused += 1
        if state(ed) != last:
            wrong += 1
    c.ok(refused == 0, "20 runs of 120 steps, " + String(plays) + " plays, " + String(undos) + " undos and redos: refused " + String(refused))
    c.ok(wrong == 0, "every stop, full undo and full redo gives the scene it should: wrong " + String(wrong))

    print("editor_undo_play:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_undo_play failed")


def _words(hs: List[Int64]) -> String:
    var out = String()
    for h in hs:
        out += String(h) + " "
    return String(out.strip())
