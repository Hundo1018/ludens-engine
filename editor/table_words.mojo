"""A number of the event sheet that comes from a data table (ludens-engine #119): the word `$<table>.<entry>.<field>`.

    when tick_mod $waves.first.every
    do spawn_sphere b 0 6 0 $enemies.slime.radius $enemies.slime.mass

`sheet_with_cells` puts the cells' numbers in, as `sheet_with_handles` puts the bodies' handles in for `@<i>`; the sheet's
parser (game/eventsheet.mojo) sees numbers only. The editor's play, `ludens run` and the 問題 page all go through
`Editor.sheet_ready`. Only integer and real cells with a legal value are numbers.

Standard library and editor/table_edit.mojo. tests/editor_live_table.mojo."""
from editor.table_edit import TableView
from game.table import FieldKind


def cell_word(word: String) -> Optional[Tuple[String, String, String]]:
    """`$weapons.sword.damage` -> (weapons, sword, damage); None for any other word."""
    if not word.startswith("$"):
        return None
    var parts = List(String(word[byte=1:]).split("."))
    if len(parts) != 3:
        return None
    for p in parts:
        if p.byte_length() == 0:
            return None
    return (String(parts[0]), String(parts[1]), String(parts[2]))


def line_code(line: String) -> String:
    """The line without its comment (`#` to the end)."""
    return String(line[byte = : line.find("#").or_else(line.byte_length())])


def _words(sheet: String) -> List[Tuple[String, String, String]]:
    """The cell words of the sheet, comments left out."""
    var out = List[Tuple[String, String, String]]()
    if "$" in sheet:
        for l in sheet.split("\n"):
            for w in line_code(String(l)).split():
                if case .some(at) = cell_word(String(w)):
                    out.append(at.copy())
    return out^


def cell_tables(sheet: String) -> List[String]:
    """The tables a sheet's cell words name, each once."""
    var out = List[String]()
    for at in _words(sheet):
        if at[0] not in out:
            out.append(at[0])
    return out^


def cell_number(views: List[TableView], at: Tuple[String, String, String]) raises -> String:
    """The number in a cell, as the table writes it."""
    var name = at[1] + "." + at[2]
    for v in views:
        if v.name != at[0]:
            continue
        guard case .some(e) = v.entry(at[1]) else:
            raise Error("table `" + at[0] + "` has no entry `" + at[1] + "`")
        guard case .some(f) = v.schema.find(at[2]) else:
            raise Error("table `" + at[0] + "` has no field `" + at[2] + "`")
        var kind = v.schema.fields[f].kind
        ref c = v.cells[e * v.fields() + f]
        if (kind != FieldKind.integer and kind != FieldKind.real) or c.text == "none" or not c.has_num:
            raise Error("`" + name + "` is not a number")
        if c.error.byte_length() > 0:
            raise Error(c.error)
        return c.text
    raise Error("no table `" + at[0] + "` is open")


def missing_cells(sheet: String, views: List[TableView]) -> Int:
    """How many cell words of the sheet have no number."""
    var n = 0
    for at in _words(sheet):
        try:
            _ = cell_number(views, at)
        except:
            n += 1
    return n


def sheet_with_cells(sheet: String, views: List[TableView], missing_ok: Bool = False) raises -> String:
    """Replace every cell word by its number. An error names the sheet line (1-based). `missing_ok`: a cell without a number
    is 1 instead (a legal value in every place a number may stand), so the rest of the sheet can be checked."""
    if "$" not in sheet:
        return sheet
    var out = String()
    var lines = List(sheet.split("\n"))
    for i in range(len(lines)):
        if i > 0:
            out += "\n"
        var line = String(lines[i])
        var code = line_code(line)
        var parts = List(code.split())
        var has = False
        for w in parts:
            has = has or Bool(cell_word(String(w)))
        if not has:
            out += line
            continue
        for k in range(len(parts)):
            var w = String(parts[k])
            if case .some(at) = cell_word(w):
                try:
                    w = cell_number(views, at)
                except e:
                    if not missing_ok:
                        raise Error("line " + String(i + 1) + ": " + w + ": " + String(e))
                    w = "1"
            out += (" " if k > 0 else "") + w
        if code.byte_length() < line.byte_length():
            out += " " + String(line[byte = code.byte_length() :])
    return out^
