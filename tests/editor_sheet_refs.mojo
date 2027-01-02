"""Event sheet `@<i>` words follow their body when bodies are deleted or added (#451).

Bodies are numbered in slot order: deleting body i moves every later body down one, and a new body that reuses a freed slot
moves the later ones up. Each world step that moves a number rewrites the sheet in a linked step, undone and redone with it.
A word naming a deleted body becomes `@-1`, which the 問題 page lists."""

from std.time import perf_counter_ns
from editor.checks import SceneIssue, scene_issues, table_views
from editor.command import Standard
from editor.journal import run_line
from editor.scene_text import sheet_renumber, sheet_with_handles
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
    for i in range(n):
        _ = w.add_sphere(Vec3(Real(i), 2.0, 0.0, 0.0), 0.3, 1.0, False)
    return w^


def resolved(ed: Editor) raises -> List[Int64]:
    """The handle each `@` word of the sheet names, in order; -1 for a word naming no body."""
    var out = List[Int64]()
    var text = sheet_with_handles(ed.sheet_text, ed.world.bodies(), True)
    var src = List(ed.sheet_text.split("\n"))
    var dst = List(text.split("\n"))
    for i in range(len(src)):
        var a = List(src[i].split())
        var b = List(dst[i].split())
        for k in range(len(a)):
            if String(a[k]).startswith("@"):
                out.append(Int64(Int(String(b[k]))))
    return out^


def sheet_errors(ed: Editor) raises -> List[SceneIssue]:
    var out = List[SceneIssue]()
    for s in scene_issues(ed, table_views(ed)):
        if s.go.page() == "sheet":
            out.append(s.copy())
    return out^


def has(hs: List[Int64], h: Int64) -> Bool:
    for x in hs:
        if x == h:
            return True
    return False


def main() raises:
    var c = Check()

    print("deleting a body in the middle")
    var ed = Editor(world(5))
    var hs = ed.world.bodies()
    run_line[Standard](ed, "sheet_insert 0 event 1 once")
    run_line[Standard](ed, "sheet_insert 1 when exists @1")
    run_line[Standard](ed, "sheet_insert 2 when exists @3")
    run_line[Standard](ed, "sheet_insert 3 do remove @4")
    var before = ed.sheet_text.copy()
    var want = List[Int64]()
    want.append(hs[1])
    want.append(hs[3])
    want.append(hs[4])
    var got = resolved(ed)
    c.ok(got == want, "@1 @3 @4 name handles " + String(hs[1]) + " " + String(hs[3]) + " " + String(hs[4]))
    run_line[Standard](ed, "delete_body " + String(hs[1]))
    got = resolved(ed)
    c.ok(got[0] == -1 and got[1] == hs[3] and got[2] == hs[4],
        "body 1 deleted: @1 became @-1, the other two still name their bodies: " + ed.sheet_text.replace("\n", " | "))
    c.ok("@2" in ed.sheet_text and "@3" in ed.sheet_text and "@4" not in ed.sheet_text, "@3 -> @2, @4 -> @3")
    var errs = sheet_errors(ed)
    c.ok(len(errs) == 1 and errs[0].go.line() == 1 and "已刪除" in errs[0].text, "檢查 lists the one line: " + (errs[0].text if len(errs) > 0 else String("none")))
    c.ok(ed.undo_name() == "delete_body", "the undo button says delete_body, not sheet: " + ed.undo_name())
    _ = ed.undo()
    c.ok(ed.sheet_text == before and len(ed.world.bodies()) == 5 and resolved(ed) == want, "one undo: body back and the sheet as written")
    _ = ed.redo()
    got = resolved(ed)
    c.ok(len(ed.world.bodies()) == 4 and got[0] == -1 and got[1] == hs[3], "one redo: both again")
    _ = ed.undo()

    print("deleting several bodies in one command")
    run_line[Standard](ed, "delete_body " + String(hs[0]) + " " + String(hs[2]))
    got = resolved(ed)
    c.ok(got[0] == hs[1] and got[1] == hs[3] and got[2] == hs[4] and "exists @0\n" in ed.sheet_text,
        "bodies 0 and 2 deleted: @1 @3 @4 -> @0 @1 @2: " + ed.sheet_text.replace("\n", " | "))
    _ = ed.undo()
    c.ok(ed.sheet_text == before, "undo")

    print("a new body that reuses a freed slot")
    run_line[Standard](ed, "delete_body " + String(hs[1]))
    run_line[Standard](ed, "add_box 9 1 0 0.5 0.5 0.5 1")
    var now = ed.world.bodies()
    got = resolved(ed)
    c.ok(got[0] == -1 and got[1] == hs[3] and got[2] == hs[4],
        "after delete and add (" + String(len(now)) + " bodies, new handle " + String(now[1]) + " in slot 1): the words still name the same bodies, @-1 stays")
    _ = ed.undo()
    _ = ed.undo()
    c.ok(ed.sheet_text == before and resolved(ed) == want, "two undos: as written")

    print("a sheet edit, then a delete, then undo of each")
    run_line[Standard](ed, "sheet_insert 4 do remove @2")
    run_line[Standard](ed, "delete_body " + String(hs[0]))
    _ = ed.undo()
    c.ok("@2" in ed.sheet_text and len(ed.world.bodies()) == 5 and ed.sheet_text.count("\n") >= 4, "undo of the delete keeps the earlier sheet edit")
    _ = ed.undo()
    c.ok(ed.sheet_text == before, "the next undo takes the sheet edit")

    print("random deletes, adds, undos and redos: every word names its body or @-1")
    var rnd = UInt64(0x9E3779B97F4A7C15)
    var ed2 = Editor(world(40))
    var h2 = ed2.world.bodies()
    run_line[Standard](ed2, "sheet_insert 0 event 1 once")
    for i in range(40):
        run_line[Standard](ed2, "sheet_insert " + String(i + 1) + " when exists @" + String(i))
    var bad = 0
    var steps = 0
    for _ in range(400):
        rnd ^= rnd << 13
        rnd ^= rnd >> 7
        rnd ^= rnd << 17
        var op = Int(rnd % 4)
        var live = ed2.world.bodies()
        try:
            if op == 0 and len(live) > 1:
                run_line[Standard](ed2, "delete_body " + String(live[Int((rnd >> 8) % UInt64(len(live)))]))
            elif op == 1:
                run_line[Standard](ed2, "add_box " + String(Int((rnd >> 8) % 50)) + " 3 0 0.4 0.4 0.4 1")
            elif op == 2:
                _ = ed2.undo()
            else:
                _ = ed2.redo()
        except:
            pass
        steps += 1
        var r = resolved(ed2)
        live = ed2.world.bodies()
        for k in range(len(r)):
            var ok = r[k] == h2[k] if has(live, h2[k]) else r[k] == -1
            if not ok:
                bad += 1
    c.ok(bad == 0, String(steps) + " random steps over 40 lines: " + String(bad) + " words naming the wrong body")

    print("10000 bodies, 2000 words, delete body 0")
    var big = Editor(world(10000))
    var text = String("event 1 once\n")
    for i in range(2000):
        text += "when exists @" + String(i * 5) + "\n"
    big.sheet_text = text^
    var hb = big.world.bodies()
    var t0 = perf_counter_ns()
    run_line[Standard](big, "delete_body " + String(hb[0]))
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    var rb = resolved(big)
    var ok_big = rb[0] == -1
    for i in range(1, 2000):
        if rb[i] != hb[i * 5]:
            ok_big = False
    c.ok(ok_big, "every word still names its body; the delete with the rewrite took " + String(ms) + " ms")
    var b0 = big.world.bodies()
    t0 = perf_counter_ns()
    var same = sheet_renumber(big.sheet_text, b0, b0)
    c.ok(same == big.sheet_text, "no body moved: the text is returned unchanged, " + String(Float64(perf_counter_ns() - t0) / 1e6) + " ms")

    print("editor_sheet_refs:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_sheet_refs failed")
