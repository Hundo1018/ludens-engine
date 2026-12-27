"""Move, turn and scale the whole selection (the scene's handles send these lines): natively, no GPU.

Checked: each command on one body and on several, about their middle; sizes of a box, a sphere and a capsule; a body on a
joint, no selection and bad numbers refused with nothing changed; a drag of hundreds of steps as one line and one undo
step, back at the start as none, and the journal replayed to the same bits; the cost with 413 bodies."""
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import Journal, run_line
from editor.scene_file import scene_hash
from editor.state import Editor
from embed.scene_io import SceneBody, body_record
from geometry.vec import Vec3
from std.time import perf_counter_ns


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


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def refused(mut ed: Editor, text: String) raises -> Bool:
    """Whether `text` is refused and changes nothing."""
    var h = ed.world.hash()
    var n = len(ed.order)
    try:
        run_line[Standard](ed, text)
    except:
        return ed.world.hash() == h and len(ed.order) == n
    return False


def rec(ed: Editor, h: Int64) raises -> SceneBody:
    return body_record(ed.world, h)


def at(r: SceneBody, x: Float64, y: Float64, z: Float64) -> Bool:
    return abs(Float64(r.pos[0]) - x) < 1e-4 and abs(Float64(r.pos[1]) - y) < 1e-4 and abs(Float64(r.pos[2]) - z) < 1e-4


def is_near(a: Float64, b: Float64) -> Bool:
    return abs(a - b) < 1e-4


def commands(mut c: Check) raises:
    print("commands")
    var ed = demo()
    line(ed, "add_box 4 3 0 0.5 0.25 1 2")
    var a = ed.selection[0]
    line(ed, "add_sphere 8 3 0 0.5 1")
    var b = ed.selection[0]
    line(ed, "add_capsule 6 3 6 0.25 0.5 1")
    var p = ed.selection[0]
    var w0 = ed.world.hash()
    var steps = len(ed.order)
    line(ed, "select " + String(a))
    line(ed, "move_selection 0.1 -0.2 1.5")
    c.ok(at(rec(ed, a), 4.1, 2.8, 1.5) and len(ed.order) == steps + 1, "move one: by the three numbers, one step")
    line(ed, "turn_selection y 90")
    var q = rec(ed, a).rot
    c.ok(at(rec(ed, a), 4.1, 2.8, 1.5) and is_near(Float64(q.y), 0.70710678) and is_near(Float64(q.w), 0.70710678), "turn one: in place, 90 degrees about y")
    line(ed, "scale_selection 2")
    var s = rec(ed, a).size
    c.ok(s[0] == 1.0 and s[1] == 0.5 and s[2] == 2.0 and at(rec(ed, a), 4.1, 3.05, 1.5) and rec(ed, a).mass == 2, "scale one: twice as large, its lowest point and the mass stay")
    for _ in range(3):
        line(ed, "undo")
    c.ok(ed.world.hash() == w0, "three undos: the bits from before")
    line(ed, "select_many " + String(a) + " " + String(b))
    line(ed, "move_selection 0 1 0")
    c.ok(at(rec(ed, a), 4, 4, 0) and at(rec(ed, b), 8, 4, 0) and at(rec(ed, p), 6, 3, 6), "move two: both, and nothing else")
    line(ed, "turn_selection y 90")
    c.ok(at(rec(ed, a), 6, 4, 2) and at(rec(ed, b), 6, 4, -2), "turn two about y: around (6, 4, 0), x towards -z")
    line(ed, "scale_selection 0.5")
    c.ok(at(rec(ed, a), 6, 3.75, 1) and at(rec(ed, b), 6, 3.75, -1) and rec(ed, b).size[0] == 0.25, "scale two: half as large and half as far apart")
    for _ in range(3):
        line(ed, "undo")
    c.ok(ed.world.hash() == w0, "undone: the bits from before")
    line(ed, "resize_body " + String(p) + " 0.5 1.5")
    c.ok(rec(ed, p).size[0] == 0.5 and rec(ed, p).size[1] == 1.5, "resize_body on a capsule: radius and half length")
    line(ed, "undo")
    c.ok(refused(ed, "resize_body " + String(p) + " 0.5") and refused(ed, "resize_body " + String(p) + " 0.5 0") and refused(ed, "resize_body " + String(b) + " 1 1"),
        "resize_body: a capsule takes two sizes > 0, a sphere one")
    # one side: the opposite one stays
    line(ed, "rotate_body " + String(a) + " 0 0 0.7071067811865476 0.7071067811865476")  # its x points up
    var r0 = rec(ed, a)
    line(ed, "pull_side " + String(a) + " x 1")
    var r1 = rec(ed, a)
    c.ok(r1.size[0] == r0.size[0] + 0.5 and r1.size[1] == r0.size[1] and is_near(Float64(r1.pos[1]), Float64(r0.pos[1]) + 0.5) and is_near(Float64(r1.pos[0]), Float64(r0.pos[0])), "pull_side x of a box on its side: 1 m up, the lower side stays")
    line(ed, "pull_side " + String(a) + " -x -1")
    c.ok(is_near(Float64(rec(ed, a).pos[1]), Float64(r0.pos[1]) + 1) and is_near(Float64(rec(ed, a).size[0]), Float64(r0.size[0])), "the other side in by as much: the box is 1 m higher")
    for _ in range(3):
        line(ed, "undo")
    line(ed, "pull_side " + String(p) + " x 0.2")
    c.ok(is_near(Float64(rec(ed, p).size[0]), 0.35) and is_near(Float64(rec(ed, p).size[1]), 0.4), "a capsule 0.2 m thicker is as long as before")
    line(ed, "undo")
    c.ok(ed.world.hash() == w0, "undone: the bits from before")
    for t in [" x 1", " z 0.1"]:
        c.ok(refused(ed, "pull_side " + String(b if t == " x 1" else p) + t), "no such side:" + t)
    c.ok(refused(ed, "pull_side " + String(a) + " x -1") and refused(ed, "pull_side " + String(a) + " -- 1") and refused(ed, "pull_side " + String(a) + " x-y 1") and refused(ed, "pull_side " + String(p) + " x 1") and refused(ed, "pull_side 77 x 1"), "a side past the other, no axis, no body: refused")
    var bad = 0
    var words: List[String] = ["move_selection", "move_selection 1 2", "move_selection 1 2 nan", "move_selection 1 2 3 4", "move_selection 0 1e400 0", "turn_selection", "turn_selection w 5",
        "turn_selection x", "turn_selection x inf", "turn_selection x y", "scale_selection", "scale_selection 0", "scale_selection -1", "scale_selection nan", "scale_selection 1e39",
        "scale_selection 1e-46", "scale_selection 1 2"]
    for t in words:
        if not refused(ed, t):
            bad += 1
            print("    not refused:", t)
    c.ok(bad == 0, String(len(words)) + " bad lines refused, nothing changed")
    line(ed, "deselect")
    c.ok(refused(ed, "move_selection 1 0 0") and refused(ed, "turn_selection x 5") and refused(ed, "scale_selection 2"), "nothing selected: refused")
    line(ed, "select " + String(a))
    line(ed, "play")
    c.ok(refused(ed, "move_selection 1 0 0") and refused(ed, "scale_selection 2"), "playing: refused")
    line(ed, "stop")


def jointed(mut c: Check) raises:
    print("joints")
    var ed = demo()
    var post = ed.world.add_box(Vec3(9.0, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 0.0, True)
    var held = ed.world.add_box(Vec3(10.5, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = ed.world.add_hinge_joint(post, held, Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0))
    ed.select(held, False)
    c.ok(refused(ed, "scale_selection 1.5") and refused(ed, "pull_side " + String(held) + " x 1"), "a body on a hinge: not scaled, no side pulled")
    var y = Float64(rec(ed, held).pos[1])
    line(ed, "move_selection 0 0.5 0")
    c.ok(is_near(Float64(rec(ed, held).pos[1]), y + 0.5), "it still moves")
    line(ed, "add_box 9 5 9 1 1 1 1")
    var free = ed.selection[0]
    ed.select(held, True)
    c.ok(refused(ed, "scale_selection 1.5") and rec(ed, free).size[0] == 1.0, "with a free body beside it: neither is scaled")


def drags(mut c: Check) raises:
    print("drags")
    var ed = demo()
    var j = Journal()
    _ = j.run[Standard](ed, "add_box 4 3 0 0.5 0.25 1 2")
    _ = j.run[Standard](ed, "add_capsule 6 3 6 0.25 0.5 1")
    var hs = ed.world.bodies()
    _ = j.run[Standard](ed, "select_many " + String(hs[len(hs) - 1]) + " " + String(hs[len(hs) - 2]))
    var n = len(j.lines)
    var steps = len(ed.order)
    var w0 = ed.world.hash()
    var undos = ed.undos
    for i in range(1, 400):
        _ = j.run_whole[Standard](ed, "move_selection " + String(Float64(i) / 10) + " 0 0", 1000001)
    c.ok(len(j.lines) == n + 1 and j.lines[n] == "move_selection 39.9 0 0" and len(ed.order) == steps + 1 and ed.undos == undos, "a move of 399 steps: one line, one undo step")
    for i in range(1, 73):
        _ = j.run_whole[Standard](ed, "turn_selection z " + String(i * 5), 1000002)
    for i in range(1, 50):
        _ = j.run_whole[Standard](ed, "scale_selection " + String(1 + Float64(i) * 0.05), 1000003)
    c.ok(len(j.lines) == n + 3 and len(ed.order) == steps + 3, "then a turn and a scale: a line and a step each")
    var again = demo()
    for l in j.lines:
        run_line[Standard](again, l)
    c.ok(again.world.hash() == ed.world.hash() and scene_hash(again) == scene_hash(ed), "the journal played on a new scene: the same bits")
    var end = ed.world.hash()
    for _ in range(3):
        _ = j.run[Standard](ed, "undo")
    c.ok(ed.world.hash() == w0, "three undos: the bits from before the drags")
    for _ in range(3):
        _ = j.run[Standard](ed, "redo")
    c.ok(ed.world.hash() == end, "three redos: the bits after them")
    n = len(j.lines)
    steps = len(ed.order)
    for i in range(1, 20):
        _ = j.run_whole[Standard](ed, "move_selection 0 " + String(i) + " 0", 1000004)
    _ = j.run_whole[Standard](ed, "", 1000004)
    c.ok(len(j.lines) == n and len(ed.order) == steps and ed.world.hash() == end and not ed.can_redo(), "dragged back to where it began: no line, no step, nothing to redo")
    _ = j.run_whole[Standard](ed, "move_selection 0 2 0", 1000004)
    _ = j.run[Standard](ed, "undo")
    c.ok(ed.world.hash() == end, "and on again: one undo takes it back")
    var ok = j.run_whole[Standard](ed, "scale_selection -1", 1000005)
    c.ok(not ok and ed.world.hash() == end and len(ed.order) == steps, "a refused line in a drag changes nothing")


def cost(mut c: Check) raises:
    print("cost")
    var ed = demo()
    for i in range(400):
        line(ed, "add_box " + String(i % 20 * 3) + " 5 " + String(i // 20 * 3) + " 0.5 0.5 0.5 1")
    ed.selection = List[Int64]()
    var hs = ed.world.bodies()
    for i in range(len(hs)):
        ed.selection.append(hs[i])
    for what in ["move_selection 0 ", "turn_selection y ", "scale_selection "]:
        var j = Journal()
        var worst = 0.0
        var sum = 0.0
        for i in range(60):
            var t0 = perf_counter_ns()
            var ran = j.run_whole[Standard](ed, String(what) + String(1 + Float64(i) * 0.1) + (" 0" if what == "move_selection 0 " else ""), 7)
            var ms = Float64(perf_counter_ns() - t0) / 1e6
            if not ran:
                raise Error("refused")
            sum += ms
            worst = max(worst, ms)
        c.ok(sum / 60 < 4.0, String(len(ed.selection)) + " bodies, " + String(what) + ": mean " + String(Int(sum / 60 * 1000)) + " us, worst " + String(Int(worst * 1000)) + " us (limit 4 ms)")


def main() raises:
    var c = Check()
    commands(c)
    jointed(c)
    drags(c)
    cost(c)
    print("editor_transform:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_transform failed")
