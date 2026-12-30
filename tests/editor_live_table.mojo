"""Tuning a data table while the game plays in the editor (ludens-engine #119): the event sheet takes numbers from table
cells (`$waves.first.every`), `table_set` changes one between two frames of play, `stop` offers it for keeping, and a seek,
a bug report and the exported file all give the same world as playing with that number from the start."""
from std.time import perf_counter_ns
from std.os import makedirs
from std.random import random_ui64, seed

from editor.checks import SceneIssue, scene_issues, table_views
from editor.command import Standard
from editor.journal import run_line
from editor.report import make_report, replay_load
from editor.state import Editor
from editor.table_words import cell_word, sheet_with_cells
from editor.core_main import load, run_scene, scene_sheet
from editor.scene_file import scene_text_of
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


comptime SCHEMA = (
    "ludens-schema 1\nwaves.schema.version = 1\n"
    + "waves.schema.every.kind = integer\nwaves.schema.every.default = 10\nwaves.schema.every.min = 0\nwaves.schema.every.max = 600\n"
    + "waves.schema.radius.kind = real\nwaves.schema.radius.default = 0.3\nwaves.schema.radius.min = 0.05\nwaves.schema.radius.max = 2\n"
    + "waves.schema.label.kind = string\nwaves.schema.label.default = \"x\"\n"
)
comptime TABLE = "ludens-table 1 schema 1\n# the first wave\nwaves.first.every = 10\nwaves.first.radius = 0.3\nwaves.last.every = 40\n"
comptime SHEET = (
    "event 0 once\n  do set hp 100\nevent 1\n  when tick_mod $waves.first.every\n"
    + "  do spawn_sphere b 0 6 0 $waves.first.radius 1\n  do add hp -1\n"
    + "machine boss\n  state calm\n  state angry\n  go calm angry when var hp < 95\n"
)


def scene(table: String = TABLE, sheet: String = SHEET) raises -> Editor:
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -0.5, 0.0, 0.0), Vec3(20.0, 0.5, 20.0, 0.0), 0.0, True)
    for i in range(40):
        _ = w.add_sphere(Vec3(Real(i % 8), 2.0 + Real(i // 8), 0.0, 0.0), 0.3, 1.0, False)
    var ed = Editor(w^)
    var t = ed.shelf.put_blob(List[UInt8](table.as_bytes()))
    var s = ed.shelf.put_blob(List[UInt8](String(SCHEMA).as_bytes()))
    run_line[Standard](ed, "table_open data/waves.schema " + s + " data/waves.table " + t)
    ed.sheet_text = sheet.copy()
    return ed^


def put(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def refused(mut ed: Editor, line: String) -> String:
    try:
        run_line[Standard](ed, line)
    except e:
        return String(e)
    return String()


def cell(ed: Editor, entry: String, field: String) raises -> String:
    var v = ed.table_view_of(0)
    return v.cell(v.entry(entry).value(), v.schema.find(field).value()).text


def issues_of(ed: Editor) raises -> List[SceneIssue]:
    return scene_issues(ed, table_views(ed))


def ticks(mut ed: Editor, n: Int) raises:
    for _ in range(n):
        run_line[Standard](ed, "tick 1")


def hash_with(every: String, radius: String, n: Int) raises -> UInt64:
    """The world after `n` ticks of play that began with these numbers in the file."""
    var ed = scene(String(TABLE).replace("every = 10", "every = " + every).replace("radius = 0.3", "radius = " + radius))
    run_line[Standard](ed, "play")
    ticks(ed, n)
    return ed.world.hash()


def main() raises:
    var c = Check()

    print("the sheet reads the table")
    c.ok(Bool(cell_word("$a.b.c")) and not cell_word("$a.b") and not cell_word("$a..c") and not cell_word("a.b.c") and not cell_word("$a.b.c.d"),
        "a cell word is $<table>.<entry>.<field>, nothing else")
    var plain = String("event 0\n  when tick_mod 10\n  do add  hp 1 # $ 5\n")
    var ed = scene()
    c.ok(sheet_with_cells(plain, ed.cell_views(plain)) == plain, "a sheet without such words is left as it is, byte for byte")
    run_line[Standard](ed, "play")
    c.ok(ed.play_sheet_on and "tick_mod 10" in ed.play_sheet_text and "0.3 1" in ed.play_sheet_text, "play puts the numbers in")
    ticks(ed, 100)
    var literal = scene(TABLE, String(SHEET).replace("$waves.first.every", "10").replace("$waves.first.radius", "0.3"))
    run_line[Standard](literal, "play")
    ticks(literal, 100)
    c.ok(ed.world.hash() == literal.world.hash(), "100 ticks are the ticks of the same sheet with the numbers typed in")
    var run = scene()
    c.ok(len(scene_sheet(run).events) == 2, "`ludens run` parses the same sheet")

    print("a cell changed while playing")
    ed = scene()
    var before = ed.world.hash()
    var undos = len(ed.order)
    run_line[Standard](ed, "play")
    run_line[Standard](ed, "table_set waves first every 7")
    ticks(ed, 120)
    c.ok(ed.world.hash() == hash_with("7", "0.3", 120), "at frame 0: the world of a play that began with 7 in the file")
    run_line[Standard](ed, "stop")
    ed = scene()
    run_line[Standard](ed, "play")
    ticks(ed, 65)
    var hp_was = ed.play_sheet.var_values[0]
    run_line[Standard](ed, "table_set waves first every 7")
    c.ok(ed.play_sheet.var_values[0] == hp_was and hp_was > 80, "variables go on: hp " + String(hp_was))
    var state = ed.play_sheet.machines[0].state()
    c.ok(state == "angry", "and so does the machine's state: " + state)
    var spawned = len(ed.world.bodies())
    ticks(ed, 6)
    c.ok(len(ed.world.bodies()) == spawned + 1, "tick 70 spawns: 70 is a multiple of 7, and of 10")
    ticks(ed, 7)
    c.ok(len(ed.world.bodies()) == spawned + 2, "and tick 77, which only 7 has")
    var hp = ed.play_sheet.var_values[0]
    c.ok(hp > 80, "`once` did not run again: hp " + String(hp))
    c.ok(cell(ed, "first", "every") == "7" and len(ed.order) == undos, "the table shows 7; no undo step while playing")

    print("refusals change nothing")
    var h = ed.world.hash()
    var texts = [String("table_set waves first every 0"), String("table_set waves first every 900"), String("table_set waves first every x"),
        String("table_set waves none every 5"), String("table_set none first every 5"), String("table_set waves first every 7"),
        String("table_set waves first radius 0.01"), String("table_add waves more"), String("table_remove waves first"), String("table_close waves")]
    var same = True
    for t in texts:
        var why = refused(ed, t)
        if why.byte_length() == 0 or ed.world.hash() != h or cell(ed, "first", "every") != "7" or len(ed.play_cells) != 1:
            same = False
            print("    ", t, "->", why)
    c.ok(same, "0 for tick_mod, out of range, not a number, no such cell, the same value, rows and tables: all refused")
    ticks(ed, 7)
    c.ok(len(ed.world.bodies()) > spawned + 2, "and the play goes on")

    print("seek")
    ed = scene()
    run_line[Standard](ed, "play")
    var hashes = List[UInt64]()
    for f in range(200):
        if f == 65:
            run_line[Standard](ed, "table_set waves first every 7")
        if f == 65:
            run_line[Standard](ed, "table_set waves first radius 0.5")
        if f == 130:
            run_line[Standard](ed, "table_set waves first every 3")
        hashes.append(ed.world.hash())
        ticks(ed, 1)
    var good = True
    var frames = [Int(199), 0, 64, 65, 66, 129, 130, 131, 60, 120, 1, 180]
    for f in frames:
        run_line[Standard](ed, "seek " + String(f))
        var want = "10" if f < 65 else ("7" if f < 130 else "3")
        if ed.world.hash() != hashes[f] or cell(ed, "first", "every") != want:
            good = False
            print("     frame", f, "every", cell(ed, "first", "every"), "want", want, ed.world.hash() == hashes[f])
    c.ok(good, "12 seeks back and forth: the world and the table of each frame as they were")
    run_line[Standard](ed, "seek 100")
    run_line[Standard](ed, "table_set waves first every 5")
    c.ok(ed.play_len == 100 and len(ed.play_cells) == 3, "a change at frame 100 drops what was after it: " + String(len(ed.play_cells)) + " changes")

    print("stop, keep, undo")
    run_line[Standard](ed, "stop")
    c.ok(ed.world.hash() == before and cell(ed, "first", "every") == "10" and cell(ed, "first", "radius") == "0.3", "stop puts the scene and the table back")
    c.ok(len(ed.kept_cells) == 2 and len(ed.kept) == 0, "and offers 2 cells")
    run_line[Standard](ed, "keep_tuned")
    c.ok(cell(ed, "first", "every") == "5" and cell(ed, "first", "radius") == "0.5" and len(ed.order) == undos + 1, "keep_tuned: both, one undo step")
    c.ok(refused(ed, "keep_tuned").byte_length() > 0, "only once")
    var file = ed.table_file(0)
    c.ok("waves.first.every = 5\n" in file and "waves.first.radius = 0.5\n" in file and "# the first wave" in file and "waves.last.every = 40" in file, "the exported file has them, and the rest as it was")
    run_line[Standard](ed, "play")
    ticks(ed, 150)
    var again = scene(file)
    run_line[Standard](again, "play")
    ticks(again, 150)
    c.ok(ed.world.hash() == again.world.hash() and again.world.hash() == hash_with("5", "0.5", 150), "the file opened again plays the same 150 ticks (#119)")
    run_line[Standard](ed, "stop")
    run_line[Standard](ed, "undo")
    c.ok(cell(ed, "first", "every") == "10" and cell(ed, "first", "radius") == "0.3", "undo takes both back")
    run_line[Standard](ed, "redo")
    c.ok(cell(ed, "first", "every") == "5" and cell(ed, "first", "radius") == "0.5", "redo")

    print("cells and bodies in one step")
    ed = scene()
    before = ed.world.hash()
    var steps = len(ed.order)
    run_line[Standard](ed, "play")
    ticks(ed, 3)
    run_line[Standard](ed, "select 5")
    run_line[Standard](ed, "set_body y 4")
    run_line[Standard](ed, "table_set waves first every 7")
    run_line[Standard](ed, "table_set waves last every 41")
    ticks(ed, 3)
    run_line[Standard](ed, "table_set waves last every 40")  # back to the file's
    run_line[Standard](ed, "stop")
    c.ok(len(ed.kept) == 1 and len(ed.kept_cells) == 1, "1 field and 1 cell; one back at its first value is not offered")
    run_line[Standard](ed, "keep_tuned")
    var kept = ed.world.hash()
    c.ok(kept != before and cell(ed, "first", "every") == "7", "both kept")
    run_line[Standard](ed, "undo")
    c.ok(ed.world.hash() == before and cell(ed, "first", "every") == "10" and len(ed.order) == steps, "one undo takes both back")
    run_line[Standard](ed, "redo")
    c.ok(ed.world.hash() == kept and cell(ed, "first", "every") == "7" and not ed.can_redo(), "one redo")

    print("a bug report")
    ed = scene()
    run_line[Standard](ed, "play")
    run_line[Standard](ed, "table_set waves first every 9")
    ticks(ed, 65)
    run_line[Standard](ed, "table_set waves first every 7")
    run_line[Standard](ed, "table_set waves first radius 0.5")
    ticks(ed, 40)
    run_line[Standard](ed, "table_set waves first every 3")
    ticks(ed, 40)
    h = ed.world.hash()
    var bytes = make_report(ed)
    var other = scene(String(TABLE).replace("every = 10", "every = 99"))
    replay_load(other, bytes)
    while other.play_frame < 145:
        run_line[Standard](other, "tick 1")
    c.ok(other.world.hash() == h, "played in a scene whose table says 99: the same world after 145 frames, 3 changes")
    c.ok(cell(other, "first", "every") == "99", "that scene's table stays")
    c.ok("refused while playing" in refused(other, "table_set waves first every 5"), "and cannot be set while a report plays")
    run_line[Standard](other, "seek 70")
    run_line[Standard](other, "seek 145")
    c.ok(other.world.hash() == h, "seek in the report")
    run_line[Standard](other, "stop")
    c.ok(len(other.kept_cells) == 0 and cell(other, "first", "every") == "99", "stop offers nothing")
    seed(119)
    var raised = 0
    for _ in range(400):
        var bad = bytes.copy()
        if random_ui64(0, 1) == 0:
            bad.resize(Int(random_ui64(0, UInt64(len(bad) - 1))), 0)
        else:
            for _ in range(3):
                bad[len(bad) - 1 - Int(random_ui64(0, UInt64(min(len(bad) - 1, 900))))] = UInt8(random_ui64(0, 255))
        var fresh = scene()
        try:
            replay_load(fresh, bad)
            ticks(fresh, 5)
        except:
            raised += 1
    c.ok(raised > 200, "400 damaged reports: " + String(raised) + " refused, none stops the program")

    print("what the 問題 page says")
    ed = scene(TABLE, String(SHEET).replace("$waves.first.every", "$waves.gone.every"))
    var issues = issues_of(ed)
    var said = 0
    for i in issues:
        if "waves.gone.every" in i.text and "第 4 行" in i.text:
            said += 1
    c.ok(said == 1, "an entry that is not there is named with its line")
    run_line[Standard](ed, "play")
    c.ok(not ed.play_sheet_on, "and that sheet does not run")
    run_line[Standard](ed, "stop")
    ed = scene(TABLE, String(SHEET).replace("$waves.first.radius", "$waves.first.label"))
    c.ok(len(issues_of(ed)) == 1, "a text cell is not a number")
    ed = scene(String(TABLE).replace("every = 10", "every = 0"))
    issues = issues_of(ed)
    c.ok(len(issues) == 1 and "第 4 行" in issues[0].text, "tick_mod 0 from a table is found: " + (issues[0].text if len(issues) > 0 else String()))
    ed = scene()
    c.ok(len(issues_of(ed)) == 0, "a sheet whose cells are all numbers has no problem")
    c.ok(refused(ed, "sheet_insert 5 do add hp $waves.none.every").byte_length() > 0, "a line with a cell that is not there is refused")
    run_line[Standard](ed, "sheet_insert 5 do add hp $waves.last.every")
    c.ok("$waves.last.every" in ed.sheet_text, "one that is there is taken, and stays a word")

    print("the table file changed on disk")
    var dir = String("/tmp/editor_live_table")
    makedirs(dir + "/data", exist_ok=True)
    put(dir + "/data/waves.schema", SCHEMA)
    put(dir + "/data/waves.table", TABLE)
    put(dir + "/a.scene", scene_text_of(scene()))
    ed = load(dir + "/a.scene")
    _ = run_scene(ed, dir + "/a.scene", 20)
    var bodies = len(ed.world.bodies())
    c.ok(bodies == 43, "`ludens run` reads the cells: 2 spheres in 20 ticks: " + String(bodies))
    put(dir + "/data/waves.table", String(TABLE).replace("every = 10", "every = 5"))
    ed = load(dir + "/a.scene")
    c.ok(len(ed.tables) == 1 and "$waves.first.every" in ed.sheet_text, "the scene still loads")
    issues = issues_of(ed)
    said = 0
    for i in issues:
        if "waves" in i.text and "沒有載入" in i.text:
            said += 1
    c.ok(said >= 2, "`ludens check` lists the lines: " + String(said))
    var why_run = String()
    try:
        _ = run_scene(ed, dir + "/a.scene", 20)
    except e:
        why_run = String(e)
    c.ok("data/waves.table" in why_run and "is open" not in why_run, "`ludens run` says which file: " + why_run)

    print("a sheet that could not start")
    ed = scene(String(TABLE).replace("every = 10", "every = 0"))
    run_line[Standard](ed, "play")
    c.ok(not ed.play_sheet_on, "0 for tick_mod: it does not run")
    run_line[Standard](ed, "table_set waves first every 7")
    ticks(ed, 100)
    c.ok(ed.play_sheet_on and ed.world.hash() == hash_with("7", "0.3", 100), "a good number at frame 0 starts it")
    h = ed.world.hash()
    run_line[Standard](ed, "seek 0")
    run_line[Standard](ed, "seek 100")
    c.ok(ed.world.hash() == h, "and a seek runs it again")
    run_line[Standard](ed, "stop")
    c.ok(refused(ed, "sheet_insert 5 do add hp 2").byte_length() == 0, "while the table has the 0, another line can be edited")
    c.ok(refused(ed, "sheet_insert 5 do nothing_like_it 2").byte_length() > 0, "but not to a line no sheet takes")
    ed = scene()
    c.ok(refused(ed, "sheet_insert 5 do add hp x y z").byte_length() > 0, "nor in a sheet without problems")

    print("comments")
    var noted = String(SHEET).replace("  do add hp -1\n", "  do add hp -1 # was  $waves.none.every\n# $nothing.at.all\n")
    ed = scene(TABLE, noted)
    c.ok(len(issues_of(ed)) == 0, "a word after `#` is no cell")
    c.ok("# was  $waves.none.every" in sheet_with_cells(noted, ed.cell_views(noted)), "and stays as written")
    run_line[Standard](ed, "play")
    c.ok(ed.play_sheet_on, "the sheet runs")

    print("the same number written another way")
    run_line[Standard](ed, "table_set waves first radius 0.5")
    run_line[Standard](ed, "table_set waves last every 41")
    ticks(ed, 1)
    run_line[Standard](ed, "table_set waves first radius 0.30")
    c.ok("table_value" not in scene_text_of(ed), "the scene written while playing has the authored table")
    run_line[Standard](ed, "stop")
    c.ok(len(ed.kept_cells) == 1 and ed.kept_cells[0].entry == "last", "0.30 for 0.3 is not a change to keep")

    print("a report that changes more than numbers")
    ed = scene()
    run_line[Standard](ed, "play")
    ticks(ed, 5)
    run_line[Standard](ed, "table_set waves first radius 0.5")
    ticks(ed, 5)
    ed.play_cells[0].sheet = String(ed.play_cells[0].sheet).replace("do add hp", "do set hp")
    bytes = make_report(ed)
    other = scene()
    var why_report = String()
    try:
        replay_load(other, bytes)
    except e:
        why_report = String(e)
    c.ok("more than numbers" in why_report, "`add` turned into `set` is refused: " + why_report)

    print("how long it takes")
    var schema = String("ludens-schema 1\nbig.schema.version = 1\n")
    for f in range(14):
        schema += "big.schema.f" + String(f) + ".kind = integer\nbig.schema.f" + String(f) + ".default = 1\n"
    var rows = String("ludens-table 1 schema 1\n")
    for i in range(600):
        for f in range(14):
            rows += "big.w" + String(1000 + i) + ".f" + String(f) + " = " + String(i + f + 1) + "\n"
    ed = scene(TABLE, String(SHEET) + "event 7\n  when tick_mod $big.w1300.f3\n  do add hp 1\n")
    var t = ed.shelf.put_blob(List[UInt8](rows.as_bytes()))
    var s = ed.shelf.put_blob(List[UInt8](schema.as_bytes()))
    run_line[Standard](ed, "table_open data/big.schema " + s + " data/big.table " + t)
    run_line[Standard](ed, "play")
    var worst = 0.0
    for i in range(20):
        ticks(ed, 1)
        var t0 = perf_counter_ns()
        run_line[Standard](ed, "table_set big w1300 f3 " + String(1000 + i))
        worst = max(worst, Float64(perf_counter_ns() - t0) / 1e6)
    c.ok(worst <= 50.0, "one change in a table of 600 x 14: at most " + String(worst) + " ms (<= 50)")

    print("editor_live_table:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_live_table: " + String(c.failed) + " failed")
