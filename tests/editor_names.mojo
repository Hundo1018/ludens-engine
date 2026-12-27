"""Names and groups of bodies in the editor (#10): `name_selection`, `group_selection`, `select_group`, `ungroup`, and the
scene rows `body_name.<i>` and `body_group.<i>`.

Checked here: each line that changes something is one undo step, and undo and redo give back the scene text exactly;
several bodies named at once get numbers in the order of the list; refused lines (too long, control characters, nothing
selected, nothing changing, while playing) leave the scene and the history as they were; through 3000 random lines
(bodies added, copied, deleted, named, grouped, undone, redone, played) every name stays with the body it was given to, by
a record kept beside the editor, and the text loads to the same names; a scene without names is the same text as before;
damaged rows are refused naming the line; a merge takes both sides' names; the journal gives the same scene in a fresh
editor; and 10,000 bodies are named, grouped and undone in one step each. `pixi run -e wasm test-editor`."""
from editor.command import Standard
from editor.demo_scene import DEMO_DT
from editor.draft import merge_scenes, resolve
from editor.journal import Journal, run_line
from editor.names import MAX_LABEL, names_from_text
from editor.scene_apply import apply_scene_text, merge_scene_text
from editor.scene_file import scene_hash, scene_text_of
from editor.scene_text import scene_rows_from_text
from editor.state import Editor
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


def empty_scene() raises -> Editor:
    return Editor(EmbedWorld(DEMO_DT, Vec3(0.0, -9.81, 0.0, 0.0)))


def boxes(n: Int) raises -> Editor:
    var ed = empty_scene()
    for i in range(n):
        line(ed, "add_box " + String(i * 2) + " 0 0 0.5 0.5 0.5 1")
    return ed^


def pick(mut ed: Editor, places: List[Int]) raises:
    """Select the bodies at these places in slot order."""
    var hs = ed.world.bodies()
    var out = String("select_many")
    for p in places:
        out += " " + String(hs[p])
    line(ed, out)


def name_of(ed: Editor, i: Int) raises -> String:
    return ed.names.names.get(ed.world.bodies()[i]).or_else(String())


def group_of(ed: Editor, i: Int) raises -> String:
    return ed.names.groups.get(ed.world.bodies()[i]).or_else(String())


def one_step(mut c: Check, mut ed: Editor, text: String, label: String) raises:
    """`text` is one undo step; undo and redo give the scene text before and after it."""
    var before = scene_text_of(ed)
    var steps = len(ed.order)
    line(ed, text)
    var after = scene_text_of(ed)
    var good = len(ed.order) == steps + 1 and before != after
    line(ed, "undo")
    good = good and scene_text_of(ed) == before
    line(ed, "redo")
    c.ok(good and scene_text_of(ed) == after, label)


def lines_test(mut c: Check) raises:
    print("lines")
    var ed = boxes(5)
    var plain = scene_text_of(ed)
    c.ok("body_name" not in plain and "body_group" not in plain, "a scene without names has no rows for them")
    pick(ed, [2])
    one_step(c, ed, "name_selection 左邊 的火把 = #1", "one body named: one step")
    c.ok(name_of(ed, 2) == "左邊 的火把 = #1" and "body_name.2 = 左邊 的火把 = #1\n" in scene_text_of(ed), "Chinese, a space, = and # stay")
    pick(ed, [4, 0, 3])
    one_step(c, ed, "name_selection 磚柱", "three named: one step")
    c.ok(name_of(ed, 0) == "磚柱 1" and name_of(ed, 3) == "磚柱 2" and name_of(ed, 4) == "磚柱 3", "numbered in the order of the list, not of the selection")
    one_step(c, ed, "group_selection 大廳", "three in a group: one step")
    c.ok(group_of(ed, 0) == "大廳" and group_of(ed, 1) == "" and group_of(ed, 4) == "大廳", "the others are in none")
    line(ed, "select " + String(ed.world.bodies()[1]))
    line(ed, "select_group " + String(ed.world.bodies()[3]))
    c.ok(ed.selection == [ed.world.bodies()[0], ed.world.bodies()[3], ed.world.bodies()[4]], "select_group: every body of the group and no other")
    line(ed, "select " + String(ed.world.bodies()[1]))
    line(ed, "select_group " + String(ed.world.bodies()[3]) + " add")
    c.ok(len(ed.selection) == 4, "add: to what is selected")
    line(ed, "select " + String(ed.world.bodies()[1]))
    one_step(c, ed, "ungroup " + String(ed.world.bodies()[0]), "ungroup: one step")
    c.ok(len(ed.names.groups) == 0 and len(ed.selection) == 1, "nobody is in it, and the selection is what it was")
    line(ed, "undo")
    pick(ed, [0])
    one_step(c, ed, "group_selection", "one body leaves its group: one step")
    c.ok(group_of(ed, 0) == "" and group_of(ed, 3) == "大廳", "only that one")
    one_step(c, ed, "name_selection", "a name taken away: one step")
    c.ok(name_of(ed, 0) == "" and name_of(ed, 3) == "磚柱 2", "only that one's")
    pick(ed, [0, 1])
    line(ed, "name_selection 磚柱")
    c.ok(name_of(ed, 0) == "磚柱 1" and name_of(ed, 1) == "磚柱 4", "two more: the numbers that others have are left out")
    line(ed, "undo")
    pick(ed, [3])
    line(ed, "duplicate_body " + String(ed.world.bodies()[3]) + " 9 9 9")
    c.ok(name_of(ed, 5) == "磚柱 2" and group_of(ed, 5) == "大廳", "a copy has the name and the group")


def refused_test(mut c: Check) raises:
    print("refused")
    var ed = boxes(3)
    pick(ed, [1])
    line(ed, "name_selection a")
    line(ed, "group_selection g")
    var was = scene_hash(ed)
    var steps = len(ed.order)
    var long = String()
    for _ in range(MAX_LABEL):
        long += "火"
    c.ok(refused(ed, "name_selection a") != "" and refused(ed, "group_selection g") != "", "the same again")
    c.ok(refused(ed, "name_selection " + long + "火") != "" and refused(ed, "group_selection " + long + "火") != "", "one character too long")
    c.ok(refused(ed, "name_selection \u200b") != "" and refused(ed, "group_selection \u3000\u2060") != "", "nothing to see")
    c.ok(refused(ed, "name_selection a\tb") != "" and refused(ed, "name_selection a\x07b") != "", "control characters")
    c.ok(refused(ed, "select_group " + String(ed.world.bodies()[0])) != "" and refused(ed, "ungroup " + String(ed.world.bodies()[0])) != "", "a body in no group")
    c.ok(refused(ed, "select_group 99999") != "" and refused(ed, "ungroup x") != "", "no such body")
    line(ed, "deselect")
    c.ok(refused(ed, "name_selection b") != "" and refused(ed, "group_selection b") != "", "nothing selected")
    c.ok(scene_hash(ed) == was and len(ed.order) == steps, "the scene and its history are as they were")
    pick(ed, [1])
    line(ed, "play")
    c.ok(refused(ed, "name_selection b") != "" and refused(ed, "group_selection b") != "" and refused(ed, "ungroup " + String(ed.world.bodies()[1])) != "", "while playing")
    line(ed, "stop")
    line(ed, "name_selection " + long)
    c.ok(name_of(ed, 1) == long, "the longest one is taken")
    pick(ed, [0, 1])
    c.ok(refused(ed, "name_selection " + long) != "" and name_of(ed, 1) == long, "but not with a number after it")
    for bad in ["body_name.9 = x", "body_name.-1 = x", "body_name.a = x", "body_name.0 =", "body_group.0 = " + long + "火", "body_name. = x"]:
        var said = String()
        try:
            _ = names_from_text("# ludens scene\n" + bad + "\n", ed.world.bodies())
        except e:
            said = String(e)
        c.ok(said.startswith("line 2: "), "row `" + String(bad[byte=:min(bad.byte_length(), 24)]) + "`: " + said)


def same_names(ed: Editor, names: Dict[Int64, String], groups: Dict[Int64, String]) raises -> Bool:
    for h in ed.world.bodies():
        if ed.names.names.get(h).or_else(String()) != names.get(h).or_else(String()):
            return False
        if ed.names.groups.get(h).or_else(String()) != groups.get(h).or_else(String()):
            return False
    return True


def random_test(mut c: Check) raises:
    print("random lines")
    var ed = boxes(6)
    var d = Dice(20261227)
    # the record: the names after each step of the history, as far as it was undone
    var past = List[Dict[Int64, String]]()
    var gpast = List[Dict[Int64, String]]()
    var at = -1
    while len(past) <= len(ed.order):
        past.append(Dict[Int64, String]())
        gpast.append(Dict[Int64, String]())
        at += 1
    var bad = -1
    var loads = True
    for step in range(3000):
        var hs = ed.world.bodies()
        var names = past[at].copy()
        var groups = gpast[at].copy()
        var made = False
        var what = d.to(10)
        if what == 0 or len(hs) < 3:
            line(ed, "add_box " + String(d.to(50)) + " " + String(d.to(9)) + " 0 0.5 0.5 0.5 1")
            made = True
        elif what == 1:
            var src = hs[d.to(len(hs))]
            line(ed, "duplicate_body " + String(src) + " 1 2 " + String(d.to(9)))
            var new = ed.selection[0]
            if src in names:
                names[new] = names[src]
            if src in groups:
                groups[new] = groups[src]
            made = True
        elif what == 2:
            line(ed, "delete_body " + String(hs[d.to(len(hs))]))
            made = True
        elif what == 3:
            _ = refused(ed, "undo")
            at = max(at - 1, 0)
        elif what == 4:
            var can = ed.can_redo()
            _ = refused(ed, "redo")
            at += 1 if can else 0
        elif what == 5:
            line(ed, "play")
            line(ed, "tick " + String(d.to(5) + 1))
            line(ed, "stop")
        else:
            var h = hs[d.to(len(hs))]
            line(ed, "select " + String(h))
            var text = String(step % 7)
            var steps = len(ed.order)
            if what < 8:
                _ = refused(ed, "name_selection 名 " + text)
                names[h] = "名 " + text
            else:
                _ = refused(ed, "group_selection 組 " + text)
                groups[h] = "組 " + text
            made = len(ed.order) != steps
        if made:
            at += 1
            past.resize(at, Dict[Int64, String]())
            gpast.resize(at, Dict[Int64, String]())
            past.append(names^)
            gpast.append(groups^)
        if bad < 0 and (at != len(ed.order) or not same_names(ed, past[at], gpast[at])):
            bad = step
        if step % 100 == 0:
            var text = scene_text_of(ed)
            var other = empty_scene()
            apply_scene_text(other, text)
            loads = loads and scene_text_of(other) == text
    c.ok(bad < 0, "every name with its body after each of 3000 lines (first wrong: " + String(bad) + ")")
    c.ok(loads, "the text loads to the same names, 30 times on the way")


def merge_test(mut c: Check) raises:
    print("merge, journal")
    var ed = boxes(3)
    var base = scene_text_of(ed)
    pick(ed, [0])
    line(ed, "name_selection 我的")
    var ours = scene_text_of(ed)
    var other = boxes(3)
    pick(other, [2])
    line(other, "name_selection 對方的")
    line(other, "group_selection 組")
    var m = merge_scenes(base, ours, scene_text_of(other))
    c.ok(len(m.conflicts) == 0, "names of different bodies: no conflict")
    merge_scene_text(ed, resolve(m, List[Bool]()))
    c.ok(name_of(ed, 0) == "我的" and name_of(ed, 2) == "對方的" and group_of(ed, 2) == "組", "both are there")
    line(ed, "undo")
    c.ok(scene_text_of(ed) == ours, "and undo takes the merge back")
    line(other, "undo")
    line(other, "undo")
    pick(other, [0])
    line(other, "name_selection 他的")
    m = merge_scenes(base, ours, scene_text_of(other))
    c.ok(len(m.conflicts) == 1 and m.conflicts[0].label == "物件 0", "the same body: a conflict of that body")
    line(other, "delete_body " + String(other.world.bodies()[1]))
    m = merge_scenes(base, ours, scene_text_of(other))
    c.ok(len(m.conflicts) == 1 and m.conflicts[0].label == "場景結構", "a body deleted on the other side: names go with the bodies")
    m = merge_scenes(base, ours, scene_text_of(other))
    var got = resolve(m, [True])
    c.ok(got == scene_text_of(other), "theirs: the other scene, no name left behind")


def journal_test(mut c: Check) raises:
    var ed = boxes(4)
    var j = Journal()
    var hs = ed.world.bodies()
    for text in ["select_many " + String(hs[1]) + " " + String(hs[2]), "name_selection  兩個  空格 ", "group_selection 甲 乙", "delete_body " + String(hs[0]), "undo", "duplicate_body " + String(hs[2]) + " 5 5 5", "undo", "undo", "undo", "redo", "redo", "redo"]:
        ed.request(String(text))
    j.run_requests[Standard](ed)
    var again = boxes(4)
    for text in j.lines:
        line(again, text)
    c.ok(j.refused == 0 and scene_text_of(again) == scene_text_of(ed) and group_of(ed, 4) == "甲 乙", "the journal's lines give the same scene, " + String(len(j.lines)) + " lines")
    c.ok(name_of(ed, 1) == "兩個  空格 1", "two spaces inside a name stay: `" + name_of(ed, 1) + "`")


def many_test(mut c: Check) raises:
    print("10,000 bodies")
    var ed = boxes(10000)
    var n = len(ed.world.bodies())
    ed.clear_selection()
    ed.add_to_selection(ed.world.bodies())
    var plain = scene_hash(ed)
    var t0 = perf_counter_ns()
    line(ed, "name_selection 箱子")
    var t1 = perf_counter_ns()
    line(ed, "group_selection 全部")
    var t2 = perf_counter_ns()
    line(ed, "undo")
    line(ed, "undo")
    var t3 = perf_counter_ns()
    print("  name", Float64(t1 - t0) / 1e6, "ms, group", Float64(t2 - t1) / 1e6, "ms, both undone", Float64(t3 - t2) / 1e6, "ms")
    c.ok(scene_hash(ed) == plain, "undone: the scene is as it was")
    line(ed, "redo")
    line(ed, "redo")
    c.ok(name_of(ed, n - 1) == "箱子 " + String(n) and len(ed.names.groups) == n, "redone: every body has a number and the group")
    c.ok(t1 - t0 < 100_000_000 and t2 - t1 < 100_000_000, "each in under 100 ms")
    var text = scene_text_of(ed)
    _ = scene_rows_from_text(text)
    c.ok(names_from_text(text, ed.world.bodies()) == ed.names, "saved and read back")


def main() raises:
    var c = Check()
    lines_test(c)
    refused_test(c)
    random_test(c)
    merge_test(c)
    journal_test(c)
    many_test(c)
    print("editor_names:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_names failed")
