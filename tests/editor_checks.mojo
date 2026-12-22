"""The save-time checks (ludens-engine #10, editor step 14c, T38): every kind of problem `editor/checks.mojo` finds,
its jump target and its fix, on a scene that has all of them at once. Native only, no GPU.
`pixi run -e wasm test-editor`."""
from std.time import perf_counter_ns
from editor.checks import (
    IssueTarget, Severity, SceneIssue, error_count, scene_issues, table_views,
)
from editor.command import Standard
from editor.journal import run_line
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


def issues(ed: Editor) raises -> List[SceneIssue]:
    return scene_issues(ed, table_views(ed))


def count(v: List[SceneIssue], go: String) -> Int:
    var n = 0
    for s in v:
        if s.go.page() == go:
            n += 1
    return n


def first(v: List[SceneIssue], go: String) -> SceneIssue:
    for s in v:
        if s.go.page() == go:
            return s.copy()
    return SceneIssue.at(Severity.error, IssueTarget.none(), String())


def is_cell(s: SceneIssue, table: Int, entry: String, field: String) -> Bool:
    if case .table(t, e, f) = s.go:
        return t == table and e == entry and f == field
    return False


def is_asset(s: SceneIssue, path: String) -> Bool:
    if case .asset(p) = s.go:
        return p == path
    return False


def world(n: Int) raises -> EmbedWorld:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    for i in range(n):
        _ = w.add_sphere(Vec3(Real(i), 2.0, 0.0, 0.0), 0.3, 1.0, False)
    return w^


def main() raises:
    var c = Check()
    print("a clean scene")
    var ed = Editor(world(5))
    c.ok(len(issues(ed)) == 0, "5 bodies and nothing else: no issue")

    print("the event sheet names a body that was deleted")
    run_line[Standard](ed, "sheet_insert 0 event 1 once")
    run_line[Standard](ed, "sheet_insert 1 when exists @4")
    run_line[Standard](ed, "sheet_insert 2 do remove @4")
    c.ok(len(issues(ed)) == 0, "@4 of 5 bodies: fine")
    var hs = ed.world.bodies()
    run_line[Standard](ed, "delete_body " + String(hs[4]))
    var v = issues(ed)
    c.ok(count(v, "sheet") == 2 and first(v, "sheet").go.line() == 1 and first(v, "sheet").fix == "sheet_delete 1",
        "body 4 deleted: sheet lines 2 and 3 name it, each jumps to its line, the fix deletes it: " + first(v, "sheet").text)
    run_line[Standard](ed, first(v, "sheet").fix)
    v = issues(ed)
    c.ok(count(v, "sheet") == 1 and first(v, "sheet").go.line() == 1, "after the fix one line is left, now line 1")
    run_line[Standard](ed, first(v, "sheet").fix)
    c.ok(count(issues(ed), "sheet") == 0, "both fixed")
    run_line[Standard](ed, "undo")
    run_line[Standard](ed, "undo")
    run_line[Standard](ed, "undo")
    c.ok(count(issues(ed), "sheet") == 0 and len(ed.world.bodies()) == 5, "undo the two fixes and the delete: body 4 back, no issue")

    print("a body's numbers cannot become non-finite")
    hs = ed.world.bodies()
    var inf = Float64(1e300) * Float64(1e300)
    var refused = 0
    try:
        ed.world.set_velocity(hs[2], Vec3(Real(inf), 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 0.0, 0.0))
    except:
        refused += 1
    try:
        ed.world.set_velocity(hs[2], Vec3(Real(inf - inf), 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 0.0, 0.0))
    except:
        refused += 1
    c.ok(refused == 2 and len(issues(ed)) == 0, "core refuses an infinite and a NaN velocity, so there is no body check")

    print("dialogue")
    run_line[Standard](ed, "dialogue_insert 0 === greet")
    run_line[Standard](ed, "dialogue_insert 1 merchant: Hi.")
    run_line[Standard](ed, "dialogue_insert 2 * Buy ? gold >= 10 -> END")
    run_line[Standard](ed, "dialogue_insert 3 * Leave -> END")
    v = issues(ed)
    c.ok(count(v, "dialogue") == 1 and first(v, "dialogue").severity == Severity.warning and first(v, "dialogue").go.line() == 2,
        "a condition on `gold` that nothing sets: one warning on dialogue line 2: " + first(v, "dialogue").text)
    run_line[Standard](ed, "dialogue_insert 0 var gold = 0")
    c.ok(count(issues(ed), "dialogue") == 0, "`var gold = 0` gives the flag a start: no warning")
    run_line[Standard](ed, "dialogue_replace 4 * Leave ? gold >= 20 -> END")
    v = issues(ed)
    var d = first(v, "dialogue")
    c.ok(count(v, "dialogue") == 1 and d.severity == Severity.error and d.go.line() == 3 and "卡住" in d.text,
        "both choices need gold (>= 10, >= 20): with less the player is stuck on line 3: " + d.text)
    run_line[Standard](ed, "dialogue_replace 4 * Leave ? gold < 10 -> END")
    c.ok(count(issues(ed), "dialogue") == 0, ">= 10 and < 10 cover every value: fine")
    run_line[Standard](ed, "dialogue_insert 5 === loop")
    run_line[Standard](ed, "dialogue_insert 6 merchant: Again.")
    run_line[Standard](ed, "dialogue_insert 7 * Again -> loop")
    v = issues(ed)
    d = first(v, "dialogue")
    c.ok(count(v, "dialogue") == 1 and d.severity == Severity.error and "走不到對話結束" in d.text, "a section whose only choice is itself: " + d.text)

    print("a data table with three refused cells")
    var sch = String("ludens-schema 1\nitems.schema.version = 1\nitems.schema.damage.kind = integer\nitems.schema.damage.required = true\nitems.schema.damage.min = 0\nitems.schema.damage.max = 100\n")
    var tab = String("ludens-table 1 schema 1\n")
    for i in range(600):
        tab += "items.i" + String(i) + ".damage = " + String(250 if i % 200 == 7 else i % 100) + "\n"
    var ssha = ed.shelf.put_blob(List[UInt8](sch.as_bytes()))
    var tsha = ed.shelf.put_blob(List[UInt8](tab.as_bytes()))
    run_line[Standard](ed, "table_open data/items.schema " + ssha + " data/items.table " + tsha)
    v = issues(ed)
    var t = first(v, "table")
    c.ok(count(v, "table") == 3 and is_cell(t, 0, "i7", "damage"), "3 cells above 100, each its own row: " + t.text)
    run_line[Standard](ed, "table_set items i7 damage 7")
    c.ok(count(issues(ed), "table") == 2, "one fixed with table_set: 2 left")

    print("assets")
    run_line[Standard](ed, "undo")
    ed.asset_text = "asset.hero = assets/hero.glb\n"
    v = issues(ed)
    var a = first(v, "asset")
    c.ok(count(v, "asset") == 1 and is_asset(a, "assets/hero.glb") and a.severity == Severity.warning and "沒有載入" in a.text,
        "a row whose bytes this editor does not hold: a warning, not an error: " + a.text)
    ed.asset_text = String()

    print("the node graph")
    run_line[Standard](ed, "graph_type animation")
    run_line[Standard](ed, "graph_add 1 blend2")
    v = issues(ed)
    c.ok(count(v, "graph") >= 1, "a blend node with nothing wired in: " + String(count(v, "graph")) + " problem(s), e.g. " + first(v, "graph").text)

    print("everything at once, and the cost")
    run_line[Standard](ed, "delete_body " + String(hs[4]))
    run_line[Standard](ed, "dialogue_insert 4 * Ask ? silver >= 1 -> END")
    var t0 = perf_counter_ns()
    var views = table_views(ed)
    var t1 = perf_counter_ns()
    v = scene_issues(ed, views)
    var t2 = perf_counter_ns()
    var kinds = 0
    for g in ["sheet", "dialogue", "graph", "table"]:
        if count(v, g) > 0:
            kinds += 1
    var sorted_ok = True
    var seen_warning = False
    for s in v:
        if s.severity == Severity.warning:
            seen_warning = True
        elif seen_warning:
            sorted_ok = False
    c.ok(kinds == 4 and sorted_ok and seen_warning and error_count(v) >= 5,
        String(len(v)) + " issues of 4 kinds, errors before the warning; parsing the 600-row table " + String(Float64(t1 - t0) / 1e6) + " ms, the checks " + String(Float64(t2 - t1) / 1e6) + " ms")

    print("a scene of 10000 bodies")
    var big = Editor(world(10000))
    t0 = perf_counter_ns()
    var bv = issues(big)
    c.ok(len(bv) == 0, "10000 finite bodies: no issue, " + String(Float64(perf_counter_ns() - t0) / 1e6) + " ms")
    print("editor_checks:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_checks failed")
