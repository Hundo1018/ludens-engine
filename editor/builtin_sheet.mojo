"""Event sheet commands (ludens-engine #24, #10): each line is one undo step and the whole sheet is checked by the sheet's own
parser first, so a line that would not parse changes nothing. Lines are numbered from 0 as `sheet_lines` counts them.

    sheet_insert <line> <text...>     put one line before line <line> (the line count appends); `event 3 once`, `when tick_mod 30`,
                                      `do add score 1`
    sheet_replace <line> <text...>    change one line
    sheet_delete <line> [count]       remove count lines (1 when none): an event with its conditions and actions is its
                                      header's `event_span`

A body is written `@<i>`, the scene's i-th body, as in the scene file."""
from editor.ext import Command
from editor.state import Editor, delete_lines, insert_line, replace_line, sheet_join, sheet_lines


def _whole(text: String, what: String) raises -> Int:
    try:
        return Int(text)
    except:
        raise Error(what + " must be a whole number, got `" + text + "`")


def _words(args: List[String], start: Int) -> String:
    var out = String()
    for i in range(start, len(args)):
        if i > start:
            out += " "
        out += args[i]
    return out^


struct SheetInsert(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "sheet_insert"

    @staticmethod
    def source() -> String:
        return "editor.builtin_sheet"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """sheet_insert <line> <text...>"""
        if len(args) < 2:
            raise Error("sheet_insert: expected <line> <text...>")
        var at = _whole(args[0], "sheet_insert: line")
        ed.sheet_commit(sheet_join(insert_line(sheet_lines(ed.sheet_text), at, _words(args, 1))), "sheet_insert")


struct SheetReplace(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "sheet_replace"

    @staticmethod
    def source() -> String:
        return "editor.builtin_sheet"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """sheet_replace <line> <text...>"""
        if len(args) < 2:
            raise Error("sheet_replace: expected <line> <text...>")
        var at = _whole(args[0], "sheet_replace: line")
        ed.sheet_commit(sheet_join(replace_line(sheet_lines(ed.sheet_text), at, _words(args, 1))), "sheet_replace")


struct SheetDelete(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "sheet_delete"

    @staticmethod
    def source() -> String:
        return "editor.builtin_sheet"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """sheet_delete <line> [count]"""
        if len(args) < 1 or len(args) > 2:
            raise Error("sheet_delete: expected <line> [count]")
        var at = _whole(args[0], "sheet_delete: line")
        var n = _whole(args[1], "sheet_delete: count") if len(args) == 2 else 1
        ed.sheet_commit(sheet_join(delete_lines(sheet_lines(ed.sheet_text), at, n)), "sheet_delete")
