"""Event sheet commands (ludens-engine #24, #10): lines in, one undo step each, a line the sheet's parser refuses changes
nothing, the sheet in the scene file is what the commands left. Native only, no GPU. `pixi run -e wasm test-editor`."""
from editor.builtin import MoveBody
from editor.builtin_sheet import SheetDelete, SheetInsert, SheetReplace
from editor.entry import cli_run
from editor.scene_file import scene_text_of
from editor.scene_text import sheet_with_handles
from editor.sheet_edit import event_id, event_span, is_header, next_event_id, sheet_lines, sheet_templates
from game.eventsheet import Sheet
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


def cmd(mut ed: Editor, *words: String) raises:
    var argv = List[String]()
    for w in words:
        argv.append(w)
    cli_run[MoveBody, SheetInsert, SheetReplace, SheetDelete](ed, argv)


def fails(mut ed: Editor, *words: String) -> String:
    var argv = List[String]()
    for w in words:
        argv.append(w)
    try:
        cli_run[MoveBody, SheetInsert, SheetReplace, SheetDelete](ed, argv)
    except e:
        return String(e)
    return String()


def main() raises:
    var c = Check()
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_sphere(Vec3(0.0, 2.0, 0.0, 0.0), 0.3, 1.0, False)
    _ = w.add_sphere(Vec3(1.0, 2.0, 0.0, 0.0), 0.3, 1.0, False)
    var ed = Editor(w^)
    print("lines")
    var ls = sheet_lines("# a comment\n\nevent 1 once\n  when tick_mod 30  \n  do add score 1\nevent 4 parent 1\n")
    c.ok(len(ls) == 4 and ls[1] == "when tick_mod 30" and is_header(ls[0]) and not is_header(ls[1]), "comments and blanks go, lines are stripped")
    c.ok(event_id(ls[0]) == 1 and event_id(ls[3]) == 4 and event_id(ls[1]) == -1 and next_event_id(ls) == 5, "ids: 1 and 4, the next is 5")
    c.ok(event_span(ls, 0) == 3 and event_span(ls, 3) == 1, "an event spans its header and the lines after it (3 and 1)")
    print("commands")
    cmd(ed, "sheet_insert", "0", "event", "1", "once")
    cmd(ed, "sheet_insert", "1", "when", "tick_mod", "30")
    cmd(ed, "sheet_insert", "2", "do", "add", "score", "1")
    c.ok(ed.sheet_text == "event 1 once\nwhen tick_mod 30\ndo add score 1\n", "three inserts built an event")
    c.ok(len(ed.order) == 3, "one undo step each (" + String(len(ed.order)) + ")")
    cmd(ed, "sheet_insert", "3", "event", "2", "parent", "1")
    cmd(ed, "sheet_insert", "4", "when", "exists", "@1")
    c.ok(ed.sheet_text.find("when exists @1") >= 0, "a body is written @<i>")
    cmd(ed, "sheet_replace", "1", "when", "tick_mod", "60")
    c.ok(sheet_lines(ed.sheet_text)[1] == "when tick_mod 60", "replace changes one line")
    var steps = len(ed.order)
    var before = ed.sheet_text.copy()
    print("refusals change nothing")
    var m = fails(ed, "sheet_insert", "1", "when", "nonsense", "1")
    c.ok(m.byte_length() > 0 and ed.sheet_text == before and len(ed.order) == steps, "an unknown condition: refused (" + m + ")")
    m = fails(ed, "sheet_insert", "0", "when", "tick_mod", "30")
    c.ok(m.byte_length() > 0 and ed.sheet_text == before, "a `when` before any event: refused (" + m + ")")
    m = fails(ed, "sheet_insert", "0", "event", "1")
    c.ok(m.find("twice") >= 0 and ed.sheet_text == before, "a second event 1: refused (" + m + ")")
    m = fails(ed, "sheet_insert", "5", "when", "exists", "@9")
    c.ok(m.find("not a body") >= 0 and ed.sheet_text == before, "@9 with two bodies: refused (" + m + ")")
    m = fails(ed, "sheet_insert", "99", "do", "emit", "go")
    c.ok(m.byte_length() > 0 and ed.sheet_text == before, "a line past the end: refused")
    m = fails(ed, "sheet_replace", "1", "when", "tick_mod", "60")
    c.ok(m.find("nothing changes") >= 0, "the same text: refused as no change")
    m = fails(ed, "sheet_delete", "3", "9")
    c.ok(m.byte_length() > 0 and ed.sheet_text == before, "deleting past the end: refused")
    m = fails(ed, "sheet_insert", "x", "do", "emit", "go")
    c.ok(m.find("whole number") >= 0, "a line that is not a number: refused")
    c.ok(len(ed.order) == steps, "no refusal made a step")
    print("delete, undo, redo")
    m = fails(ed, "sheet_delete", "0", "3")
    c.ok(m.find("parent 1") >= 0 and ed.sheet_text == before, "deleting event 1 while event 2 has it as parent: refused (" + m + ")")
    cmd(ed, "sheet_delete", "3", "2")
    c.ok(ed.sheet_text == "event 1 once\nwhen tick_mod 60\ndo add score 1\n" and len(ed.order) == steps + 1, "event 2 (2 lines) deleted in one step")
    cmd(ed, "sheet_delete", "0", "3")
    c.ok(ed.sheet_text.byte_length() == 0, "then event 1: an empty sheet is allowed")
    _ = ed.undo()
    c.ok(sheet_lines(ed.sheet_text)[0] == "event 1 once" and len(sheet_lines(ed.sheet_text)) == 3, "undo brings event 1 back")
    _ = ed.undo()
    c.ok(ed.sheet_text == before, "undo again: event 2 is back, byte for byte")
    _ = ed.redo()
    _ = ed.redo()
    c.ok(ed.sheet_text.byte_length() == 0, "two redos: empty again")
    cmd(ed, "sheet_insert", "0", "event", "7")
    c.ok(not ed.can_redo() and ed.undo_name() == "sheet", "a new edit drops the redo steps; the step is named sheet")
    print("templates")
    var good = 0
    var all = 0
    for cond in range(2):
        for t in sheet_templates(cond == 0):
            all += 1
            try:
                _ = Sheet.parse(sheet_with_handles("event 0\n" + ("when " if cond == 0 else "do ") + t + "\n", ed.world.bodies()))
                good += 1
            except e:
                print("    refused:", t, "->", String(e))
    c.ok(all == 18 and good == all, "every line the page offers parses on its own (" + String(good) + " of " + String(all) + ")")
    print("the scene file")
    var text = scene_text_of(ed)
    c.ok(text.find("sheet.1 = event 7") >= 0, "the scene file has the row sheet.1 = event 7")
    ed.playing = True
    m = fails(ed, "sheet_insert", "1", "do", "emit", "go")
    c.ok(m.find("playing") >= 0, "refused while playing (" + m + ")")
    print("editor_sheet:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_sheet failed")
