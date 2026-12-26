"""Dialogue commands (ludens-engine #161, #10; editor plan step 10c-2): the scene's dialogue in the text format of
game/dialogue_text.mojo, edited a line at a time like the event sheet. Each line is one undo step and the whole text is
checked by the dialogue's own parser first, so a line that would not parse changes nothing. Lines are numbered from 0 as
`sheet_lines` counts them (blank lines and `#` comments dropped).

    dialogue_insert <line> <text...>     put one line before line <line> (the line count appends); `=== shop`,
                                         `merchant: Welcome.`, `* Buy ? gold >= 10 ~ gold += -10 -> bought`, `-> END`
    dialogue_replace <line> <text...>    change one line
    dialogue_delete <line> [count]       remove count lines (1 when none): a section with its lines is its `section_span`
    dialogue_section_rename <line> <name>  another name for the section at <line>, there and where a choice or step leads to it
    dialogue_section_delete <line>       remove that section; what led to it ends the dialogue (`-> END`)"""
from editor.ext import Command
from editor.state import Editor, delete_lines, delete_section, insert_line, rename_section, replace_line, sheet_join, sheet_lines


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


struct DialogueInsert(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "dialogue_insert"

    @staticmethod
    def source() -> String:
        return "editor.builtin_dialogue"

    @staticmethod
    def text_from() -> Int:
        return 2

    def run(self, mut ed: Editor, args: List[String]) raises:
        """dialogue_insert <line> <text...>"""
        if len(args) < 2:
            raise Error("dialogue_insert: expected <line> <text...>")
        var at = _whole(args[0], "dialogue_insert: line")
        ed.dialogue_commit(sheet_join(insert_line(sheet_lines(ed.dialogue_text), at, _words(args, 1))), "dialogue_insert")


struct DialogueReplace(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "dialogue_replace"

    @staticmethod
    def source() -> String:
        return "editor.builtin_dialogue"

    @staticmethod
    def text_from() -> Int:
        return 2

    def run(self, mut ed: Editor, args: List[String]) raises:
        """dialogue_replace <line> <text...>"""
        if len(args) < 2:
            raise Error("dialogue_replace: expected <line> <text...>")
        var at = _whole(args[0], "dialogue_replace: line")
        ed.dialogue_commit(sheet_join(replace_line(sheet_lines(ed.dialogue_text), at, _words(args, 1))), "dialogue_replace")


struct DialogueDelete(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "dialogue_delete"

    @staticmethod
    def source() -> String:
        return "editor.builtin_dialogue"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """dialogue_delete <line> [count]"""
        if len(args) < 1 or len(args) > 2:
            raise Error("dialogue_delete: expected <line> [count]")
        var at = _whole(args[0], "dialogue_delete: line")
        var n = _whole(args[1], "dialogue_delete: count") if len(args) == 2 else 1
        ed.dialogue_commit(sheet_join(delete_lines(sheet_lines(ed.dialogue_text), at, n)), "dialogue_delete")


struct DialogueSectionRename(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "dialogue_section_rename"

    @staticmethod
    def source() -> String:
        return "editor.builtin_dialogue"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """dialogue_section_rename <line> <name>"""
        if len(args) != 2:
            raise Error("dialogue_section_rename: expected <line> <name>")
        var at = _whole(args[0], "dialogue_section_rename: line")
        ed.dialogue_commit(sheet_join(rename_section(sheet_lines(ed.dialogue_text), at, args[1])), "dialogue_section_rename")


struct DialogueSectionDelete(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "dialogue_section_delete"

    @staticmethod
    def source() -> String:
        return "editor.builtin_dialogue"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """dialogue_section_delete <line>"""
        if len(args) != 1:
            raise Error("dialogue_section_delete: expected <line>")
        var at = _whole(args[0], "dialogue_section_delete: line")
        ed.dialogue_commit(sheet_join(delete_section(sheet_lines(ed.dialogue_text), at)), "dialogue_section_delete")
