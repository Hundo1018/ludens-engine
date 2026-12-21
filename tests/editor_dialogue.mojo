"""Dialogue commands (ludens-engine #161, #10; editor plan step 10c-2): lines in, one undo step each, a line the
dialogue's parser (game/dialogue_text.mojo) refuses changes nothing, the dialogue in the scene file is what the commands
left and loads back. Native only, no GPU. `pixi run -e wasm test-editor`."""
from editor.builtin import MoveBody
from editor.builtin_dialogue import DialogueDelete, DialogueInsert, DialogueReplace
from editor.builtin_sheet import SheetInsert
from editor.entry import cli_run
from editor.scene_apply import apply_scene_text
from editor.scene_file import scene_text_of
from editor.sheet_edit import dialogue_templates, is_section, next_section_name, section_name, section_span, sheet_lines
from editor.state import Editor
from embed.world import EmbedWorld
from game.dialogue_text import parse
from gameplay.flow import Flags
from gameplay.loc_keys import loc_id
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
    cli_run[MoveBody, SheetInsert, DialogueInsert, DialogueReplace, DialogueDelete](ed, argv)


def fails(mut ed: Editor, *words: String) -> String:
    var argv = List[String]()
    for w in words:
        argv.append(w)
    try:
        cli_run[MoveBody, SheetInsert, DialogueInsert, DialogueReplace, DialogueDelete](ed, argv)
    except e:
        return String(e)
    return String()


def main() raises:
    var c = Check()
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_sphere(Vec3(0.0, 2.0, 0.0, 0.0), 0.3, 1.0, False)
    var ed = Editor(w^)
    print("sections")
    var ls = sheet_lines("# a comment\n=== greet\nmerchant: Hi.\n* Buy -> shop\n* Leave -> END\n\n=== shop\nmerchant: Here.\n")
    c.ok(len(ls) == 6 and is_section(ls[0]) and section_name(ls[0]) == "greet" and not is_section(ls[1]), "comments and blanks go; `=== greet` is a section")
    c.ok(section_span(ls, 0) == 4 and section_span(ls, 4) == 2, "a section spans its lines and choices (4 and 2)")
    c.ok(next_section_name(ls) == "s1", "the next new name is s1")
    var named = List[String]()
    named.append("=== s1")
    named.append("=== s2")
    c.ok(next_section_name(named) == "s3", "s1 and s2 taken: s3")
    print("commands")
    cmd(ed, "dialogue_insert", "0", "===", "greet")
    cmd(ed, "dialogue_insert", "1", "merchant:", "Welcome,", "traveller.")
    cmd(ed, "dialogue_insert", "2", "*", "Buy", "?", "gold", ">=", "10", "~", "gold", "+=", "-10", "->", "END")
    cmd(ed, "dialogue_insert", "3", "*", "Leave", "->", "END")
    c.ok(ed.dialogue_text == "=== greet\nmerchant: Welcome, traveller.\n* Buy ? gold >= 10 ~ gold += -10 -> END\n* Leave -> END\n", "four inserts built a section with a line and two choices")
    c.ok(len(ed.order) == 4 and ed.undo_name() == "dialogue", "one undo step each, named dialogue (" + String(len(ed.order)) + ")")
    cmd(ed, "dialogue_insert", "4", "===", "bought")
    cmd(ed, "dialogue_insert", "5", "merchant:", "A", "fine", "choice.", "#shop.bought")
    cmd(ed, "dialogue_replace", "2", "*", "Buy", "?", "gold", ">=", "10", "~", "gold", "+=", "-10", "->", "bought")
    c.ok(sheet_lines(ed.dialogue_text)[2].endswith("-> bought"), "replace points the choice at the new section")
    var flags = Flags()
    var script = parse(ed.dialogue_text, "dlg", flags)
    c.ok(script.start_of("greet") == 0 and script.start_of("bought") == 1, "the text parses: greet starts at node 0, bought at node 1")
    var steps = len(ed.order)
    var before = ed.dialogue_text.copy()
    print("refusals change nothing")
    var m = fails(ed, "dialogue_insert", "1", "*", "Yes", "->", "END")
    c.ok(m.find("choice needs a line") >= 0 and ed.dialogue_text == before, "a choice right under `=== greet`, with no line above it: refused (" + m + ")")
    m = fails(ed, "dialogue_insert", "6", "===", "greet")
    c.ok(m.find("twice") >= 0 and ed.dialogue_text == before, "a second section greet: refused (" + m + ")")
    m = fails(ed, "dialogue_replace", "2", "*", "Buy", "->", "nowhere")
    c.ok(m.find("no section") >= 0 and ed.dialogue_text == before, "a choice to a section that does not exist: refused (" + m + ")")
    m = fails(ed, "dialogue_insert", "0", "merchant:", "Before", "any", "section")
    c.ok(m.find("before the first") >= 0 and ed.dialogue_text == before, "a line before the first section: refused (" + m + ")")
    m = fails(ed, "dialogue_insert", "2", "->", "END")
    c.ok(m.find("either") >= 0 and ed.dialogue_text == before, "a step on a line that has choices: refused (" + m + ")")
    m = fails(ed, "dialogue_delete", "4", "2")
    c.ok(m.find("no section") >= 0 and ed.dialogue_text == before, "deleting section bought while a choice goes there: refused (" + m + ")")
    m = fails(ed, "dialogue_insert", "99", "-> END")
    c.ok(m.byte_length() > 0 and ed.dialogue_text == before, "a line past the end: refused")
    m = fails(ed, "dialogue_replace", "1", "merchant:", "Welcome,", "traveller.")
    c.ok(m.find("nothing changes") >= 0, "the same text: refused as no change")
    c.ok(len(ed.order) == steps, "no refusal made a step")
    print("delete, undo, redo")
    cmd(ed, "dialogue_replace", "2", "*", "Buy", "?", "gold", ">=", "10", "~", "gold", "+=", "-10", "->", "END")
    cmd(ed, "dialogue_delete", "4", "2")
    c.ok(len(sheet_lines(ed.dialogue_text)) == 4 and len(ed.order) == steps + 2, "with nothing pointing at it, section bought (2 lines) goes in one step")
    cmd(ed, "dialogue_delete", "0", "4")
    c.ok(ed.dialogue_text.byte_length() == 0, "then greet: an empty dialogue is allowed")
    _ = ed.undo()
    _ = ed.undo()
    _ = ed.undo()
    c.ok(ed.dialogue_text == before, "three undos: the dialogue is back byte for byte")
    _ = ed.redo()
    _ = ed.redo()
    _ = ed.redo()
    c.ok(ed.dialogue_text.byte_length() == 0, "three redos: empty again")
    _ = ed.undo()
    _ = ed.undo()
    _ = ed.undo()
    cmd(ed, "sheet_insert", "0", "event", "1")
    c.ok(not ed.can_redo() and ed.undo_name() == "sheet", "an edit of the sheet drops the dialogue's redo steps")
    _ = ed.undo()
    c.ok(ed.dialogue_text == before and ed.sheet_text.byte_length() == 0, "one undo takes the sheet edit; the dialogue stays")
    print("templates")
    var good = 0
    var all = 0
    for kind in range(3):
        for t in dialogue_templates(kind):
            all += 1
            var text = "=== s1\nnarrator: ...\n" + t + "\n" if kind > 0 else "=== s1\n" + t + "\n"
            try:
                var f = Flags()
                _ = parse(text, "dlg", f)
                good += 1
            except e:
                print("    refused:", t, "->", String(e))
    c.ok(all == 9 and good == all, "every line the page offers parses after a line (" + String(good) + " of " + String(all) + ")")
    print("the scene file")
    var scene = scene_text_of(ed)
    c.ok(scene.find("dialogue.1 = === greet") >= 0 and scene.find("dialogue.3 = * Buy ? gold >= 10 ~ gold += -10 -> bought") >= 0, "the scene file has dialogue.<n> rows, `=` inside a value kept")
    var w2 = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var ed2 = Editor(w2^)
    apply_scene_text(ed2, scene)
    c.ok(ed2.dialogue_text == ed.dialogue_text, "the scene text loads the same dialogue back")
    c.ok(scene.find("dialogue.6 = merchant: A fine choice. #shop.bought") >= 0 and parse(ed2.dialogue_text, "dlg", flags).text_of(loc_id("shop.bought")) == "A fine choice.", "a `#key` inside a line is kept in the row and read back as the line's key")
    ed.playing = True
    m = fails(ed, "dialogue_insert", "1", "-> END")
    c.ok(m.find("playing") >= 0, "refused while playing (" + m + ")")
    print("editor_dialogue:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_dialogue failed")
