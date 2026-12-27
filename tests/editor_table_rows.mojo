"""Adding and deleting the entries of a data table (ludens-engine #10): the commands, the `.table` they give, the scene
file, undo, a newer file under the edits, and the merge of two drafts. Native only, no GPU. `pixi run -e wasm test-editor`."""
from std.random import random_ui64, seed
from std.time import perf_counter_ns
from editor.checks import scene_issues, table_views
from editor.command import Standard
from editor.draft import merge_scenes, resolve
from editor.journal import run_line
from editor.scene_apply import apply_scene_text
from editor.scene_file import scene_text_of
from editor.state import Editor
from editor.tables import tables_from_text
from embed.world import EmbedWorld
from geometry.vec import Vec3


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

    def same(mut self, got: String, want: String, label: String):
        self.ok(got == want, label + ("" if got == want else ":\n--- got\n" + got + "\n--- not\n" + want))


comptime SCHEMA = "ludens-schema 1\nloot.schema.version = 1\nloot.schema.damage.kind = integer\nloot.schema.damage.required = true\nloot.schema.damage.max = 100\nloot.schema.note.kind = string\nloot.schema.note.optional = true\nloot.schema.tags.kind = list\nloot.schema.tags.of = string\n"
comptime HEAD = "ludens-table 1 schema 1\n"
comptime TABLE = "ludens-table 1 schema 1\n# the first two\nloot.a.damage = 1\nloot.a.tags.1 = \"x = y\"\nloot.a.tags.2.5 = \"z\"\n\nloot.ab.damage = 2\n# the last\nloot.c = +\nloot.c.damage = 3\n# end\n"


def new_editor() raises -> Editor:
    return Editor(EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0)))


def open_line(mut ed: Editor, schema: String, table: String) raises -> String:
    """Puts both files on the shelf; the command that opens them."""
    var s = ed.shelf.put_blob(List[UInt8](schema.as_bytes()))
    var t = ed.shelf.put_blob(List[UInt8](table.as_bytes()))
    return "table_open data/loot.schema " + s + " data/loot.table " + t


def opened(schema: String, table: String) raises -> Editor:
    var ed = new_editor()
    run_line[Standard](ed, open_line(ed, schema, table))
    return ed^


def refused(mut ed: Editor, line: String) -> String:
    """Why `line` was refused; empty: it was not."""
    try:
        run_line[Standard](ed, line)
    except e:
        return String(e)
    return String()


def reopened(ed: Editor, schema: String, table: String) raises -> Editor:
    """The scene file of `ed` read into another editor that has the table's files."""
    var out = new_editor()
    _ = open_line(out, schema, table)
    apply_scene_text(out, scene_text_of(ed))
    return out^


def add_and_remove(mut c: Check) raises:
    print("add, copy, delete: the file that comes out")
    var ed = opened(SCHEMA, TABLE)
    run_line[Standard](ed, "table_add loot d")
    c.same(ed.table_file(0), String(TABLE).replace("loot.c.damage = 3\n", "loot.c.damage = 3\nloot.d = +\n"), "an empty entry is one row after the last one; every other byte stays")
    var v = ed.table_view_of(0)
    c.ok(len(v.ids) == 4 and v.ids[3] == "d" and v.bad_cells == 1 and "required field has no row" in v.cell(3, 0).error, "what the schema requires of it is named, not made up")
    run_line[Standard](ed, "table_set loot d damage 7")
    run_line[Standard](ed, "table_add loot e a")
    var with_e = String(TABLE).replace("loot.c.damage = 3\n", "loot.c.damage = 3\nloot.d = +\nloot.d.damage = 7\nloot.e = +\nloot.e.damage = 1\nloot.e.tags.1 = \"x = y\"\nloot.e.tags.2.5 = \"z\"\n")
    c.same(ed.table_file(0), with_e, "a copy has the rows of its list too, with a `=` in a text and an index 2.5")
    run_line[Standard](ed, "table_set loot d note \"late\"")
    c.same(ed.table_file(0), with_e.replace("loot.d.damage = 7\n", "loot.d.damage = 7\nloot.d.note = \"late\"\n"), "a cell set after another entry came still goes with its own entry")
    _ = ed.undo()
    run_line[Standard](ed, "table_set loot a damage 50")
    run_line[Standard](ed, "table_remove loot a")
    var rows = "loot.a.damage = 1\nloot.a.tags.1 = \"x = y\"\nloot.a.tags.2.5 = \"z\"\n"
    c.same(ed.table_file(0), with_e.replace(rows, ""), "deleting `a` takes its rows and its edit, not those of `ab`, nor the comments; its copy `e` stays")
    c.ok(ed.tables[0].find("a.damage") < 0 and ed.tables[0].changes() == 3, "changes: d, e and the deleted a (" + String(ed.tables[0].changes()) + ")")

    var twice = opened(SCHEMA, HEAD + "loot.a.damage = 1\nloot.a.damage = 2\n")
    run_line[Standard](twice, "table_add loot b a")
    c.same(twice.table_file(0), HEAD + "loot.a.damage = 1\nloot.a.damage = 2\nloot.b = +\nloot.b.damage = 2\n", "a row that has a line twice: the copy has it once, with the last value")
    c.same(refused(twice, "table_set loot b damage 50"), "", "and its cell can be set")
    try:
        c.ok(reopened(twice, SCHEMA, HEAD + "loot.a.damage = 1\nloot.a.damage = 2\n").table_file(0) == twice.table_file(0), "and the scene file can be read back")
    except e:
        c.ok(False, "and the scene file can be read back: " + String(e))
    print("the same id again")
    run_line[Standard](ed, "table_add loot a")
    c.same(ed.table_file(0), with_e.replace(rows, "").replace("# end", "loot.a = +\n# end"), "`a` again is a new entry at the end: nothing of the old one shows")
    c.ok(refused(ed, "table_set loot a note none") != "" and refused(ed, "table_set loot a damage 1") == "", "its cells: `none` is what it has, 1 is an edit although the deleted row had 1")
    c.same(reopened(ed, SCHEMA, TABLE).table_file(0), ed.table_file(0), "the scene file keeps all of it")
    run_line[Standard](ed, "table_remove loot a")
    c.same(ed.table_file(0), with_e.replace(rows, ""), "deleted again: the file's own rows do not come back")
    run_line[Standard](ed, "table_remove loot e")
    c.ok("loot.e" not in ed.table_file(0) and len(ed.tables[0].gone) == 1, "an added entry that is deleted leaves nothing behind")
    while ed.undo():
        pass
    while ed.redo():
        pass
    c.ok("loot.e" not in ed.table_file(0) and "loot.d.damage = 7" in ed.table_file(0) and "loot.a" not in ed.table_file(0).replace("loot.ab", ""), "undo to the start, redo to the end: the same")


def refusals(mut c: Check) raises:
    print("what is refused, without a step")
    var ed = opened(SCHEMA, TABLE)
    var steps = len(ed.order)
    var lines: List[String] = ["table_add loot a", "table_add loot a b", "table_add loot x nope", "table_add nope x", "table_add loot schema", "table_add loot x.y", "table_add loot 劍",
        "table_add loot x a b", "table_add loot", "table_add", "table_remove loot", "table_remove loot nope", "table_remove nope a", "table_remove loot a b", "table_remove loot a.damage",
        "table_add loot " + String("x") * 65]
    var through = String()
    for line in lines:
        if refused(ed, line) == "":
            through += " | " + line
    c.ok(through == "" and len(ed.order) == steps, "a taken, unknown, reserved, dotted, foreign or 65-letter id, too few and too many words" + through)
    run_line[Standard](ed, "table_add loot " + String("x") * 64)
    run_line[Standard](ed, "play")
    c.ok("while playing" in refused(ed, "table_add loot y") and "while playing" in refused(ed, "table_remove loot a"), "neither while playing")


def empty_tables(mut c: Check) raises:
    print("tables without an entry")
    for text in [String(HEAD), String("ludens-table 1 schema 1"), String("ludens-table 1 schema 1\n# only a comment\n\n"), String()]:
        var ed = opened(SCHEMA, text)
        run_line[Standard](ed, "table_add loot first")
        var v = ed.table_view_of(0)
        c.ok(len(v.ids) == 1 and v.ids[0] == "first" and (text == "" or ed.table_file(0).startswith(String(text.strip()))), "a first entry in " + repr(text))
    var ed = opened(SCHEMA, TABLE)
    for id in ["a", "ab", "c"]:
        run_line[Standard](ed, "table_remove loot " + String(id))
    c.same(ed.table_file(0), HEAD + "# the first two\n\n# the last\n# end\n", "every entry deleted: the header and the comments are left")
    c.ok(len(ed.table_view_of(0).ids) == 0, "no entries, no crash")
    run_line[Standard](ed, "table_add loot z")
    c.ok(ed.table_view_of(0).ids == [String("z")], "and one can be added again")


def newer_file(mut c: Check) raises:
    print("a newer file under the edits")
    var ed = opened(SCHEMA, TABLE)
    for line in ["table_add loot new a", "table_set loot new damage 9", "table_remove loot ab"]:
        run_line[Standard](ed, String(line))
    run_line[Standard](ed, open_line(ed, SCHEMA, String(HEAD) + "loot.new.damage = 5\nloot.new.note = \"theirs\"\nloot.ab.damage = 8\nloot.q.damage = 4\n"))
    c.same(ed.table_file(0), String(HEAD) + "loot.new.damage = 9\nloot.new.note = \"theirs\"\nloot.new.tags.1 = \"x = y\"\nloot.new.tags.2.5 = \"z\"\nloot.q.damage = 4\n",
        "`new` came in the file too: one entry, our cells over it; the deleted `ab` stays deleted")
    c.ok(len(ed.table_view_of(0).loose) == 0, "and no row twice")


def random_edits(mut c: Check) raises:
    print("400 random edits against a plain list")
    seed(7)
    var ed = opened(SCHEMA, TABLE)
    var ids: List[String] = ["a", "ab", "c"]
    var history = List[String]()
    history.append(ed.table_file(0))
    var wrong = 0
    for i in range(400):
        var pick = Int(random_ui64(0, 9))
        var id = "n" + String(random_ui64(0, 12))
        if pick < 4 and id not in ids:
            var of = (" " + ids[Int(random_ui64(0, UInt64(len(ids) - 1)))]) if len(ids) > 0 and pick % 2 == 0 else String()
            run_line[Standard](ed, "table_add loot " + id + of)
            ids.append(id)
        elif pick < 7 and len(ids) > 0:
            run_line[Standard](ed, "table_remove loot " + ids.pop(Int(random_ui64(0, UInt64(len(ids) - 1)))))
        elif len(ids) > 0:
            if refused(ed, "table_set loot " + ids[Int(random_ui64(0, UInt64(len(ids) - 1)))] + " damage " + String(i % 101)) != "":
                continue
        else:
            continue
        history.append(ed.table_file(0))
        var v = ed.table_view_of(0)
        var got = v.ids.copy()
        for have in ids:
            if have not in got:
                wrong += 1
        if len(got) != len(ids) or len(v.loose) > 0 or reopened(ed, SCHEMA, TABLE).table_file(0) != history[len(history) - 1]:
            wrong += 1
    c.ok(wrong == 0 and len(history) > 200, "the same entries, no bad row, the scene file gives the same table, after each of " + String(len(history) - 1))
    for i in range(len(history) - 2, -1, -1):
        _ = ed.undo()
        if ed.table_file(0) != history[i]:
            wrong += 1
    for i in range(1, len(history)):
        _ = ed.redo()
        if ed.table_file(0) != history[i]:
            wrong += 1
    c.ok(wrong == 0, "every undo and every redo gives the file it had then")


def after(base: String, lines: List[String]) raises -> String:
    """The scene `base` with these commands run."""
    var ed = new_editor()
    _ = open_line(ed, SCHEMA, TABLE)
    apply_scene_text(ed, base)
    for line in lines:
        run_line[Standard](ed, line)
    return scene_text_of(ed)


def merged_file(text: String) raises -> String:
    var ed = new_editor()
    _ = open_line(ed, SCHEMA, TABLE)
    apply_scene_text(ed, text)
    return ed.table_file(0)


def merges(mut c: Check) raises:
    print("two drafts")
    var base = scene_text_of(opened(SCHEMA, TABLE))
    var m = merge_scenes(base, after(base, ["table_add loot mine a"]), after(base, ["table_add loot theirs", "table_remove loot c"]))
    var got = merged_file(resolve(m, []))
    c.ok(len(m.conflicts) == 0 and "loot.mine.tags.2.5" in got and "loot.theirs = +" in got and "loot.c" not in got, "each added an entry, one deleted another: all kept, no conflict")
    m = merge_scenes(base, after(base, ["table_set loot a damage 40"]), after(base, ["table_remove loot a"]))
    c.ok(len(m.conflicts) == 1 and m.conflicts[0].label == "資料表 loot.a", "a cell changed here, its entry deleted there: one conflict")
    c.ok("loot.a.damage = 40" in merged_file(resolve(m, [False])) and "loot.a.tags.1" in merged_file(resolve(m, [False])), "ours: the entry with the new value and its other rows")
    c.ok("loot.a." not in merged_file(resolve(m, [True])), "theirs: no row of it is left")
    m = merge_scenes(base, after(base, ["table_add loot x a"]), after(base, ["table_add loot x c", "table_set loot x note \"t\""]))
    c.ok(len(m.conflicts) == 1 and "loot.x.note" not in merged_file(resolve(m, [False])) and "loot.x.tags" not in merged_file(resolve(m, [True])), "both added `x`: one or the other, never cells of both")
    m = merge_scenes(base, after(base, ["table_set loot a damage 40"]), after(base, ["table_set loot a note \"n\""]))
    c.ok(len(m.conflicts) == 0 and "loot.a.damage = 40" in merged_file(resolve(m, [])) and "loot.a.note = \"n\"" in merged_file(resolve(m, [])), "two cells of one entry: both kept, as before")


def references(mut c: Check) raises:
    print("a value that names a deleted entry")
    var schema = SCHEMA + "loot.schema.next.kind = ref\nloot.schema.next.ref = loot\nloot.schema.next.optional = true\nloot.schema.also.kind = list\nloot.schema.also.of = ref\nloot.schema.also.ref = loot\n"
    var ed = opened(schema, HEAD + "loot.a.damage = 1\nloot.b.damage = 2\nloot.b.next = a\nloot.b.also.1 = a\nloot.b.also.2 = b\n")
    var before = len(scene_issues(ed, table_views(ed)))
    run_line[Standard](ed, "table_remove loot a")
    var says = String()
    for s in scene_issues(ed, table_views(ed)):
        says += s.text + "\n"
    c.ok(before == 0 and "資料表 loot b.next：資料表 loot 沒有 a\n" in says and "資料表 loot b.also：資料表 loot 沒有 a\n" in says and says.count("\n") == 2, "問題 names both cells: " + says)


def large(mut c: Check) raises:
    print("600 entries of 14 rows")
    var schema = String(SCHEMA)
    var table = String(HEAD)
    for f in range(12):
        schema += "loot.schema.f" + String(f) + ".kind = integer\n"
    for i in range(600):
        for f in range(13):
            table += "loot.w" + String(i) + (".damage = 5\n" if f == 12 else ".f" + String(f) + " = " + String(i) + "\n")
    var ed = opened(schema, table)
    var t0 = perf_counter_ns()
    for i in range(100):
        run_line[Standard](ed, "table_add loot n" + String(i) + " w" + String(i))
    var add = Float64(perf_counter_ns() - t0) / 1e8
    t0 = perf_counter_ns()
    for i in range(100):
        run_line[Standard](ed, "table_remove loot w" + String(i))
    var gone = Float64(perf_counter_ns() - t0) / 1e8
    c.ok(len(ed.table_view_of(0).ids) == 600 and add < 50 and gone < 50, "100 copies at " + String(add) + " ms, 100 deleted at " + String(gone) + " ms each (at most 50)")
    var full = String(HEAD)
    for i in range(99998):
        full += "loot.w" + String(i) + ".damage = 5\n"
    var most = opened(SCHEMA, full)
    c.ok("at most 100000 lines" in refused(most, "table_add loot one_more"), "a table with the most lines takes no other")


def main() raises:
    var c = Check()
    add_and_remove(c)
    refusals(c)
    empty_tables(c)
    newer_file(c)
    random_edits(c)
    merges(c)
    references(c)
    large(c)
    print("editor_table_rows:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_table_rows failed")
