"""Data table commands (ludens-engine #119, #10; editor plan step 14a, T35): the tables a scene edits, a cell at a time.
Each line is one undo step. The table file is not rewritten: an edited cell is a `table_value.` row of the scene until
the page exports the table (editor/tables.mojo).

    table_open <schema path> <sha256> <table path> <sha256>   edit this table (`data/weapons.schema`, `data/weapons.table`)
    table_set <table> <entry> <field> <value...>                one cell; checked against the schema (kind, range, word)
    table_add <table> <new entry> [<entry>]                     a new entry, empty or with the rows of another one
    table_remove <table> <entry>                                delete an entry
    table_close <table>                                         stop editing it, and drop its edited cells

The bytes are not in the line: the editor keeps them by SHA-256 (the page's file picker puts them there), and
`ludens-core script` / `cmd` / a session read `<scene directory>/<path>` first and check the SHA-256
(editor/asset_disk.mojo)."""
from editor.ext import Command
from editor.state import Editor


struct TableOpen(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "table_open"

    @staticmethod
    def source() -> String:
        return "editor.builtin_table"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.table_open` (editor/state.mojo)."""
        ed.table_open(args)


struct TableSet(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "table_set"

    @staticmethod
    def source() -> String:
        return "editor.builtin_table"

    @staticmethod
    def text_from() -> Int:
        return 4

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.table_set` (editor/state.mojo)."""
        ed.table_set(args)


struct TableAdd(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "table_add"

    @staticmethod
    def source() -> String:
        return "editor.builtin_table"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.table_add` (editor/state.mojo)."""
        ed.table_add(args)


struct TableRemove(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "table_remove"

    @staticmethod
    def source() -> String:
        return "editor.builtin_table"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.table_remove` (editor/state.mojo)."""
        ed.table_remove(args)


struct TableClose(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "table_close"

    @staticmethod
    def source() -> String:
        return "editor.builtin_table"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """See `Editor.table_close` (editor/state.mojo)."""
        ed.table_close(args)
