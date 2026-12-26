"""合併 in the editor (#487): what is edited while the page of conflicts is open stays in the scene, a clash made there is
shown before anything is put in, and 套用 is one undo step among the others.

Two editors start from the demo scene; one's scene, as a draft file, is merged into the other's. Comparisons are of the
whole scene text, and for undo and redo of the live handles too."""

from editor.draft import draft_file, lineage_add, text_hash
from editor.editor_mode import EditorMode, Page
from editor.scene_file import scene_text_of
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


def do_lines(mut m: EditorMode, lines: String) raises:
    """Command lines, `#<i>` standing for the handle of body i; an error when one is refused."""
    for l in lines.split("\n"):
        var out = String()
        for w in l.split(" "):
            var word = String(w)
            if word.startswith("#"):
                word = String(m.ed.world.bodies()[Int(String(word[byte = 1 :]))])
            out += (" " if out.byte_length() > 0 else "") + word
        if not m.line(out):
            raise Error("refused: " + out + " (" + said(m) + ")")


def said(m: EditorMode) -> String:
    var n = len(m.ed.messages)
    return m.ed.messages[n - 1] if n > 0 else String()


def x_of(m: EditorMode, i: Int) raises -> Float64:
    return Float64(m.ed.world.state(m.ed.world.bodies()[i]).pos[0])


def near(a: Float64, b: Float64) -> Bool:
    return abs(a - b) < 1e-5


def draft_of(lines: String) raises -> List[UInt8]:
    """The draft of an editor that ran `lines` on the demo scene."""
    var m = EditorMode.create()
    do_lines(m, lines)
    var t = scene_text_of(m.ed)
    var lin = m.ed.lineage.copy()
    lineage_add(lin, text_hash(t))
    return draft_file(t, m.ed.base_text, lin)


def state(m: EditorMode) raises -> String:
    var out = scene_text_of(m.ed)
    for h in m.ed.world.bodies():
        out += String(h) + " "
    return out^


def has(m: EditorMode, row: String) raises -> Bool:
    return row in scene_text_of(m.ed)


def opened(lines: String, draft: List[UInt8]) raises -> EditorMode:
    """An editor that ran `lines` and opened the draft."""
    var m = EditorMode.create()
    do_lines(m, lines)
    m.merge_draft("b.ludensdraft", draft)
    return m^


comptime MINE = "set_body x 3 #1"
comptime THEIRS = "set_body x 9 #1"


def kept(mut c: Check) raises:
    print("edits made while the page is open")
    var d = draft_of(THEIRS)
    var m = opened(MINE, d)
    c.ok(m.page == Page.merge and len(m.merge.conflicts) == 1, "both moved box 1: the page lists 1 conflict")
    m.page_line("press merge_theirs")
    do_lines(m, "set_body x 7 #2\nsheet_insert 0 event 1 once\ndialogue_insert 0 === greet\ncurve_add 0 1 2\nselect #3\nmaterial_new mat1 pbr selection\ngraph_type animation\ngraph_add 0 clip")
    m.page_line("press merge_apply")
    c.ok(m.page != Page.merge and near(x_of(m, 1), 9), "套用: box 1 is the draft's (" + String(x_of(m, 1)) + ")")
    c.ok(near(x_of(m, 2), 7), "box 2, moved meanwhile, is at " + String(x_of(m, 2)))
    c.ok("event 1 once" in m.ed.sheet_text and "=== greet" in m.ed.dialogue_text and len(m.ed.curve) == 1, "so are the event, the dialogue and the curve's point")
    c.ok(has(m, "mat1") and has(m, "clip"), "so are the material and the graph's node")


def clashes(mut c: Check) raises:
    print("a clash made while the page is open")
    var d = draft_of(THEIRS + "\nset_body x 5 #2")
    var m = opened(MINE, d)
    m.page_line("press merge_theirs")
    do_lines(m, "set_body x 7 #2")
    var before = state(m)
    m.page_line("press merge_apply")
    c.ok(m.page == Page.merge and len(m.merge.conflicts) == 2 and state(m) == before, "the draft moved box 2 too: the page lists it, nothing is put in yet (" + String(len(m.merge.conflicts)) + ", " + said(m) + ")")
    if len(m.merge_take) == 2:
        c.ok(m.merge_take[0] and not m.merge_take[1], "box 1 is still the draft's, box 2 is the scene's")
    m.page_line("press merge_apply")
    c.ok(m.page != Page.merge and near(x_of(m, 1), 9) and near(x_of(m, 2), 7), "套用 again: boxes at " + String(x_of(m, 1)) + ", " + String(x_of(m, 2)))
    # the body whose conflict takes the draft is moved again
    m = opened(MINE, d)
    m.page_line("press merge_theirs")
    do_lines(m, "set_body x 4 #1")
    m.page_line("press merge_apply")
    c.ok(m.page == Page.merge and not m.merge_take[0] and near(x_of(m, 1), 4), "box 1 moved after 草稿 was taken: back to 目前, not put in yet")
    # an edit first and the choice after it: nothing to ask
    m = opened(MINE, d)
    do_lines(m, "set_body x 4 #1")
    m.page_line("press merge_theirs")
    m.page_line("press merge_apply")
    c.ok(m.page != Page.merge and near(x_of(m, 1), 9), "草稿 taken after the edit: in at once, box 1 at " + String(x_of(m, 1)))
    # the clash goes away by hand
    m = opened(MINE, d)
    do_lines(m, "undo")
    m.page_line("press merge_apply")
    c.ok(m.page != Page.merge and near(x_of(m, 1), 9) and near(x_of(m, 2), 5), "my move undone: no clash is left, the draft's moves are in (" + String(x_of(m, 1)) + ", " + String(x_of(m, 2)) + ")")
    # a body deleted while the draft moved others: the bodies' numbers no longer say the same bodies
    m = opened(MINE, d)
    m.page_line("press merge_theirs")
    do_lines(m, "delete_body #3")
    var n = len(m.ed.world.bodies())
    before = state(m)
    m.page_line("press merge_apply")
    c.ok(m.page == Page.merge and state(m) == before, "a body deleted meanwhile: the page asks again (" + String(len(m.merge.conflicts)) + " conflicts)")
    m.page_line("press merge_ours")
    m.page_line("press merge_apply")
    c.ok(m.page != Page.merge and len(m.ed.world.bodies()) == n and near(x_of(m, 1), 3), "目前: the body stays deleted, box 1 at " + String(x_of(m, 1)))
    # playing
    m = opened(MINE, d)
    m.page_line("press merge_theirs")
    before = state(m)
    do_lines(m, "play\ntick 20")
    m.page_line("press merge_apply")
    var told = said(m)
    do_lines(m, "stop")
    c.ok(told == "合併：先停止試玩" and m.page == Page.merge and state(m) == before, "套用 while playing: " + told)
    m.page_line("press merge_apply")
    c.ok(near(x_of(m, 1), 9), "after stop it goes in")


def history(mut c: Check) raises:
    print("undo and redo")
    var d = draft_of(THEIRS + "\nadd_sphere 2 3 0 0.4 1\nsheet_insert 0 event 1 once\nsheet_insert 1 when exists @2")
    var m = EditorMode.create()
    var texts: List[String] = [state(m)]
    for l in ["set_body x 7 #2", "delete_body #4", "undo", MINE, "curve_add 0 1 2"]:
        do_lines(m, l)
        if l != "undo":
            texts.append(state(m))
        else:
            _ = texts.pop()
    var base = m.ed.base_text.copy()
    var steps = len(m.ed.order)
    m.merge_draft("b.ludensdraft", d)
    m.page_line("press merge_theirs")
    m.page_line("press merge_apply")
    texts.append(state(m))
    c.ok(m.page != Page.merge and texts[len(texts) - 1] != texts[len(texts) - 2], "merged after " + String(steps) + " steps")
    c.ok("清空" not in said(m), "the notice: " + said(m))
    for l in ["set_body x 1 #3", "delete_body #2", "dialogue_insert 0 === greet"]:
        do_lines(m, l)
        texts.append(state(m))
    var wrong = 0
    for _ in range(3):
        for i in range(len(texts) - 2, -1, -1):
            do_lines(m, "undo")
            wrong += 0 if state(m) == texts[i] else 1
        for i in range(1, len(texts)):
            do_lines(m, "redo")
            wrong += 0 if state(m) == texts[i] else 1
    c.ok(wrong == 0, "back to the start and on to the end 3 times, " + String(len(texts)) + " states: " + String(wrong) + " differ")
    # undo to before the merge: the base is the old one again, so the same draft merges the same way
    for _ in range(4):
        do_lines(m, "undo")
    c.ok(m.ed.base_text == base, "the merge undone: the base is the one before it")
    m.merge_draft("b.ludensdraft", d)
    m.page_line("press merge_theirs")
    m.page_line("press merge_apply")
    c.ok(scene_text_of(m.ed) in texts[len(texts) - 4], "the same draft again gives the same scene")
    var length = len(m.ed.order)
    m.merge_draft("b.ludensdraft", d)
    if m.page == Page.merge:
        m.page_line("press merge_apply")
    c.ok(m.page != Page.merge and len(m.ed.order) == length, "and once more, with nothing new in it: no undo step")
    # a new edit after an undo ends the redo
    do_lines(m, "undo\nset_body x 2 #2")
    c.ok(not m.ed.can_redo(), "an edit after undoing a merge: no redo")
    do_lines(m, "undo")
    # no conflict: in at once, one step
    var q = opened("set_body x 7 #2", draft_of(THEIRS))
    c.ok(q.page != Page.merge and near(x_of(q, 1), 9) and len(q.ed.order) == 1, "no conflict: in at once")
    do_lines(q, "undo")
    c.ok(near(x_of(q, 1), x_of(EditorMode.create(), 1)) and near(x_of(q, 2), 7), "復原 takes the merge back, not my edit")


def random_walk(mut c: Check) raises:
    """Edits, merges, undos and redos in any order, against a list of the states passed through."""
    print("a random walk")
    var drafts = [draft_of(THEIRS), draft_of("set_body x 5 #2\nset_body y 4 #3"), draft_of("delete_body #4\nsheet_insert 0 event 1 once"), draft_of("add_box 3 1 0 0.5 0.25 0.5 2\ncurve_add 0 0 1")]
    var seed = UInt64(20261226)
    var wrong = 0
    var merges = 0
    var moves = 0
    for _ in range(6):
        var m = EditorMode.create()
        var texts: List[String] = [state(m)]
        var at = 0
        for _ in range(120):
            seed = seed * 6364136223846793005 + 1442695040888963407
            var r = Int(seed >> 33)
            var kind = r % 10
            var n = len(m.ed.world.bodies())
            var steps = len(m.ed.order)
            if kind < 3:
                if at > 0:
                    do_lines(m, "undo")
                    at -= 1
                    moves += 1
                    wrong += 0 if state(m) == texts[at] else 1
                continue
            if kind < 5:
                if at < len(texts) - 1:
                    do_lines(m, "redo")
                    at += 1
                    moves += 1
                    wrong += 0 if state(m) == texts[at] else 1
                continue
            if kind == 5:
                m.merge_draft("b.ludensdraft", drafts[(r // 10) % 4])
                if m.page == Page.merge:
                    if (r // 40) % 2 == 0:
                        m.page_line("press merge_theirs")
                    m.page_line("press merge_apply")
                merges += 1
            elif kind == 6 and n > 3:
                do_lines(m, "delete_body #" + String(1 + (r // 10) % (n - 1)))
            elif kind == 7:
                do_lines(m, "add_sphere " + String(r % 7) + " 2 0 0.4 1")
            elif kind == 8:
                do_lines(m, "curve_add " + String(r % 5) + " 0 0")
            else:
                do_lines(m, "set_body z " + String(r % 97 + 1) + " #" + String((r // 10) % n))
            if state(m) != texts[at] or len(m.ed.order) > steps:  # a merge that changes nothing is no step
                while len(texts) > at + 1:
                    _ = texts.pop()
                texts.append(state(m))
                at += 1
    c.ok(wrong == 0 and merges > 20, String(merges) + " merges, " + String(moves) + " undos and redos: " + String(wrong) + " gave another scene")


def main() raises:
    var c = Check()
    kept(c)
    clashes(c)
    history(c)
    random_walk(c)
    print("editor_merge:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_merge failed")
