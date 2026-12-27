"""`duplicate_body` for several bodies (#10): the editor's paste of a selection.

Checked here: the first body goes to the position and the others keep their places beside it; one undo step, which undo and
redo give back exactly; the copies are selected and have the names, groups and draw materials of their bodies; a joint with
both ends among the bodies is copied with its limits and its break force, one with only one end is not, and the copies
hang together as the bodies do while playing; a body named twice is copied once; refused lines change nothing; the line
for one body is as it was; 413 bodies through the word `selection`; and 1500 random lines with undo and redo.
`pixi run -e wasm test-editor`."""
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import run_line
from editor.scene_file import scene_text_of
from editor.state import Editor
from embed.scene_io import body_record
from embed.world import EmbedWorld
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


struct Dice:
    """A fixed sequence of whole numbers, the same in every run."""
    var x: Int

    def __init__(out self, seed: Int):
        self.x = seed

    def to(mut self, n: Int) -> Int:
        self.x = (self.x * 1103515245 + 12345) % 2147483648
        return (self.x >> 8) % n


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def refused(mut ed: Editor, text: String) -> String:
    try:
        run_line[Standard](ed, text)
    except e:
        return String(e)
    return String()


def field(hs: List[Int64]) -> String:
    var out = String()
    for h in hs:
        out += " " + String(h)
    return out


def live_joints(ed: Editor) raises -> Int:
    var n = 0
    for j in range(ed.world.joint_count()):
        if ed.world.joint_record(j).kind != .broken:
            n += 1
    return n


def places(ed: Editor, of: List[Int64], copies: List[Int64]) raises -> Bool:
    """Each copy stands from the first copy as its body from the first body."""
    if len(of) != len(copies):
        return False
    var a = body_record(ed.world, of[0]).pos
    var b = body_record(ed.world, copies[0]).pos
    for i in range(len(of)):
        var want = body_record(ed.world, of[i])
        var got = body_record(ed.world, copies[i])
        for k in range(3):
            if abs(Float64((want.pos[k] - a[k]) - (got.pos[k] - b[k]))) > 1e-4 or want.size[k] != got.size[k]:
                return False
        if want.rot.y != got.rot.y or want.rot.w != got.rot.w or want.mass != got.mass or want.kind != got.kind:
            return False
    return True


def several(mut c: Check) raises:
    var ed = demo()
    var hs = ed.world.bodies()
    var of: List[Int64] = [hs[3], hs[1], hs[2]]
    line(ed, "rotate_body " + String(hs[1]) + " 0 0.3826834 0 0.9238795")
    line(ed, "material_new brick uv " + String(hs[1]))
    line(ed, "select" + field([hs[2]]))
    line(ed, "name_selection 火把")
    line(ed, "select_many" + field(of))
    line(ed, "group_selection 大廳")
    var before = scene_text_of(ed)
    var steps = len(ed.order)
    line(ed, "duplicate_body " + String(hs[3]) + " 20 3 -4" + field([hs[1], hs[2]]))
    var copies = ed.selection.copy()
    var after = scene_text_of(ed)
    c.ok(len(ed.world.bodies()) == len(hs) + 3 and len(copies) == 3 and copies[0] not in hs and copies[1] not in hs and copies[2] not in hs, "three bodies: three copies, and those are selected")
    var p = body_record(ed.world, copies[0]).pos
    c.ok(p[0] == 20 and p[1] == 3 and p[2] == -4 and places(ed, of, copies), "the first is at the position, the others beside it as before")
    c.ok(ed.names.names.get(copies[2]).or_else("") == "火把" and ed.names.groups.get(copies[0]).or_else("") == "大廳" and Bool(ed.materials.uses.get(copies[1])) and not ed.materials.uses.get(copies[0]), "names, groups and draw materials go with them")
    c.ok(len(ed.order) == steps + 1, "one undo step")
    line(ed, "undo")
    c.ok(scene_text_of(ed) == before, "undo: the scene as it was")
    line(ed, "redo")
    c.ok(scene_text_of(ed) == after, "redo: the copies are back")

    line(ed, "undo")
    line(ed, "duplicate_body " + String(hs[3]) + " 20 3 -4" + field([hs[1], hs[3], hs[1]]))
    c.ok(len(ed.world.bodies()) == len(hs) + 2, "a body named twice is copied once")
    line(ed, "undo")
    line(ed, "select_many" + field(of))
    line(ed, "duplicate_body " + String(hs[3]) + " 20 3 -4 selection")
    c.ok(scene_text_of(ed) == after, "the word `selection`: the same as naming them")
    line(ed, "undo")
    var none = len(ed.order)
    var bad = 0
    for text in ["duplicate_body", "duplicate_body " + String(hs[3]) + " 1 2", "duplicate_body " + String(hs[3]) + " 1 2 x " + String(hs[1]), "duplicate_body " + String(hs[3]) + " 1 2 3 99999",
                 "duplicate_body " + String(hs[3]) + " 1 2 3 foo", "duplicate_body 99999 1 2 3 " + String(hs[1]), "duplicate_body " + String(hs[3]) + " nan 2 3 " + String(hs[1]),
                 "duplicate_body " + String(hs[3]) + " inf 0 0"]:
        bad += 1 if refused(ed, String(text)) == "" or scene_text_of(ed) != before or len(ed.order) != none else 0
    c.ok(bad == 0, "refused lines change nothing (" + String(bad) + " did)")
    line(ed, "play")
    c.ok(refused(ed, "duplicate_body " + String(hs[3]) + " 1 2 3 " + String(hs[1])) != "", "refused while playing")


def joints(mut c: Check) raises:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var hs = List[Int64]()
    for i in range(4):  # a chain hanging from a fixed box
        hs.append(w.add_box(Vec3(Float32(i) * 1.5, 9.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), Float32(0.0) if i == 0 else Float32(1.0), i == 0))
    for i in range(3):
        _ = w.add_hinge_joint(hs[i], hs[i + 1], Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0))
    w.set_joint_limits(0, -0.5, 0.5)
    w.set_joint_break(1, 5000.0, 4000.0)
    var ed = Editor(w^)
    var before = scene_text_of(ed)
    line(ed, "duplicate_body " + String(hs[2]) + " 0 9 20 " + String(hs[3]))
    c.ok(live_joints(ed) == 4, "two bodies of the chain: the joint between them is copied, the one to the rest is not")
    line(ed, "undo")
    c.ok(live_joints(ed) == 3 and scene_text_of(ed) == before, "undo takes the joint too")
    line(ed, "duplicate_body " + String(hs[0]) + " 0 9 20" + field([hs[1], hs[2], hs[3]]))
    var copies = ed.selection.copy()
    var after = scene_text_of(ed)
    ref e0 = ed.world.scene.jext[ed.world.joint_count() - 3]
    c.ok(live_joints(ed) == 6 and e0.lim_on and e0.lo == -0.5 and e0.hi == 0.5 and ed.world.scene.break_force[ed.world.joint_count() - 2] == 5000.0, "the whole chain: three joints, with the limits and the break force")
    line(ed, "undo")
    line(ed, "redo")
    c.ok(scene_text_of(ed) == after, "undone and redone: the same text")
    line(ed, "play")
    line(ed, "tick 120")
    var far = 0.0
    for i in range(4):
        var a = body_record(ed.world, hs[i]).pos
        var b = body_record(ed.world, copies[i]).pos
        far = max(far, abs(Float64(a[0] - b[0])), abs(Float64(a[1] - b[1])), abs(Float64(b[2] - a[2]) - 20.0))
    var hang = Float64(body_record(ed.world, hs[3]).pos[1])
    c.ok(far < 0.01 and hang < 8.5, "120 ticks: the copy hangs as the chain does (at most " + String(far) + " m apart; its end came down to " + String(hang) + ")")
    line(ed, "stop")
    line(ed, "delete_body" + field(hs))
    c.ok(live_joints(ed) == 3 and ed.world.is_alive(copies[0]), "the first chain deleted: the copy keeps its joints")


def big(mut c: Check) raises:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    for i in range(3000):
        _ = w.add_box(Vec3(Float32(i % 60) * 1.5, 1.0, Float32(i // 60) * 1.5, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    var hs = w.bodies()
    for i in range(2999):
        if i % 60 != 59:
            _ = w.add_ball_joint(hs[i], hs[i + 1], Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0))
    var ed = Editor(w^)
    var n = live_joints(ed)
    ed.add_to_selection(hs)
    var t = perf_counter_ns()
    line(ed, "duplicate_body " + String(hs[7]) + " 0 9 200 selection")
    var ms = Float64(perf_counter_ns() - t) / 1e6
    c.ok(len(ed.world.bodies()) == 6000 and live_joints(ed) == 2 * n and len(ed.selection) == 3000, "3000 bodies and " + String(n) + " joints in one line: " + String(ms) + " ms")
    line(ed, "undo")
    c.ok(len(ed.world.bodies()) == 3000 and live_joints(ed) == n, "and one undo")


def at_random(mut c: Check) raises:
    var ed = demo()
    var d = Dice(451)
    var past: List[String] = [scene_text_of(ed)]
    var future = List[String]()
    var copied = 0
    var redone = 0
    var said = String()
    for i in range(1500):
        var hs = ed.world.bodies()
        var some = List[Int64]()
        for _ in range(1 + d.to(4)):
            some.append(hs[d.to(len(hs))])
        var says = String("undo")
        var did = d.to(10)
        if did >= 3 and did < 6:
            says = "redo"
        elif did == 6 or did == 7:
            says = "duplicate_body " + String(some[0]) + " " + String(d.to(9)) + " 5 " + String(d.to(9)) + field(some) if len(hs) < 60 else "delete_body" + field(some)
        elif did == 8:
            says = "delete_body" + field(some) if len(hs) > 12 else "add_box 0 9 0 1 1 1 1"
        elif did == 9:
            line(ed, "select_many" + field(some))
            says = "group_selection 組" + String(d.to(3))
        if refused(ed, says) != "":
            continue
        var text = scene_text_of(ed)
        if says == "undo":
            future.append(past.pop())
        elif says == "redo":
            past.append(future.pop())
            redone += 1
        else:
            past.append(text)
            future = List[String]()
            copied += 1 if says.startswith("duplicate") else 0
        if text != past[len(past) - 1]:
            said = "step " + String(i) + ", " + says
            break
    c.ok(said == "" and copied > 50 and redone > 100, String(copied) + " copies of up to 4 and " + String(redone) + " redone at random: undo and redo give the text back " + said)


def main() raises:
    var c = Check()
    several(c)
    joints(c)
    big(c)
    at_random(c)
    print("editor_duplicate:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_duplicate failed")
