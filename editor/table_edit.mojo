"""A data table as the editor's 資料表 page sees it (ludens-engine #10, editor step 14a; the file format is
`docs/data-tables.md`, `game/table.mojo`).

A table is two files, `<name>.schema` and `<name>.table`, as `ludens check` reads them. The editor never rewrites the
table file while you edit: each edited cell is one override `<entry>.<field> = <text>`, applied over the file's rows by
`apply_overrides` (a row that exists is rewritten in place, every other byte of the file stays, a new row goes after the
entry's last row; a deleted entry's rows are left out, an added one's go to the end), and the result is parsed again with `schema_from_text` / `table_from_text`. So the page shows exactly
what `ludens check` would say of the exported file, errors included.

`TableView` is that parse, laid out for a grid: one cell per (entry, field) with the text the file says (the row, else
the schema default, else `none`), and the error `table_from_text` gave for it. An out-of-range value in the file is still
shown, with its error, so it can be found and fixed (T35); `table_set` refuses a new value that is out of range.

`table_order` is the rows the page lists: the entries whose id or any cell contains the search text (ASCII letters
compared without case), sorted by one field (numbers as numbers, the rest as text; ties keep the file's order) or in
file order; an enumeration sorts in the order its schema lists the words. Standard library only; nothing here reads a file."""
from std.math import ceil, floor, log10

from game.table import (
    FieldKind, Field, Schema, Table, TABLE_HEADER, parse_field_value,
    real_text, schema_from_text, table_from_text, value_text,
)
from game.tuning import slider_range

comptime MAX_TABLE_ROWS = 100000  # rows of one table file the page takes (a 600 x 14 table has 8400)


struct TableCell(Copyable, Movable):
    var text: String  # what the file says (row, default or `none`); a list: its element count
    var error: String  # table_from_text's message for this cell, empty when it is fine
    var edited: Bool  # an override sets it
    var num: Float64  # the number for sorting (integer, real, boolean; the first component of a vector)
    var has_num: Bool

    def __init__(out self):
        self.text = String()
        self.error = String()
        self.edited = False
        self.num = 0
        self.has_num = False


@fieldwise_init
struct TableRef(Copyable, Movable):
    """A `ref` value, a list's included: the cell it is in and the entry it names."""

    var entry: Int
    var field: Int
    var to: String


struct TableView(Copyable, Movable):
    var name: String
    var schema: Schema
    var ids: List[String]  # entries in file order
    var cells: List[TableCell]  # len(ids) x len(schema.fields), row-major
    var errors: List[String]  # every message, as `ludens check` prints them
    var loose: List[String]  # messages that name no cell (header, schema, malformed rows)
    var bad_cells: Int
    var refs: List[TableRef]

    def __init__(out self, name: String):
        self.name = name
        self.schema = Schema()
        self.ids = List[String]()
        self.cells = List[TableCell]()
        self.errors = List[String]()
        self.loose = List[String]()
        self.bad_cells = 0
        self.refs = List[TableRef]()

    def fields(self) -> Int:
        return len(self.schema.fields)

    def cell(self, e: Int, f: Int) -> TableCell:
        return self.cells[e * len(self.schema.fields) + f].copy()

    def entry(self, id: String) -> Optional[Int]:
        """The index of entry `id`."""
        for i in range(len(self.ids)):
            if self.ids[i] == id:
                return i
        return None


def entry_name(view: TableView, e: Int) -> String:
    """What a list calls entry `e`: its text field `name` when the table has one, else its id."""
    for f in range(len(view.schema.fields)):
        if view.schema.fields[f].name == "name":
            var t = String(view.cells[e * len(view.schema.fields) + f].text.strip("\""))
            if t.byte_length() > 0 and t != "none":
                return t^
    return view.ids[e]


def percent(x: Float64) -> String:
    """A share as a percentage with one decimal (0.0275 -> `2.8 %`), with up to four where it would read 0 or 100 and is not
    (0.0004 -> `0.04 %`), and `< 0.0001 %` below that."""
    var ten = 10.0
    for _ in range(4):
        var n = Int(x * 100 * ten + 0.5)
        if (n > 0 or x <= 0) and (n < Int(100 * ten) or x >= 1):
            return real_text(Float64(n) / ten) + " %"
        ten *= 10
    return "< 0.0001 %" if x < 0.5 else "> 99.9999 %"


def override_key(entry: String, field: String) -> String:
    return entry + "." + field


def _row_key(line: String) -> String:
    """The key of a `key = value` row, or "" for a comment, a blank line, the header or a line without `=`."""
    var t = String(line.strip())
    if t.byte_length() == 0 or t.startswith("#") or t.startswith(TABLE_HEADER):
        return String()
    guard case .some(eq) = t.find("=") else:
        return String()
    return String(t[byte=:eq].strip())


def apply_overrides(text: String, table: String, gone: List[String], keys: List[String], values: List[String]) raises -> String:
    """`text` (a table file) without the rows of the entries `gone`, and with each `keys[i]` (`<entry>.<field>`, or `<entry>`
    for an entry added here) set to `values[i]`. An existing row keeps its place and its line; a missing row goes after the
    last row of its entry, and a new entry, its rows together, after the last row of the file. Every other line is kept
    byte for byte."""
    var lines = List[String]()
    for l in text.split("\n"):
        lines.append(String(l))
    if len(lines) > MAX_TABLE_ROWS:
        raise Error("the table has " + String(len(lines)) + " lines (the page takes at most " + String(MAX_TABLE_ROWS) + ")")
    var dropped = Dict[String, Bool]()
    for id in gone:
        dropped[id] = True
    var at = Dict[String, Int]()  # full key -> line
    var last = Dict[String, Int]()  # entry id -> its last row's line
    var end = -1  # the last row; without one the header or a comment
    var rows = False
    var skip = List[Bool](length=len(lines), fill=False)
    var prefix = table + "."
    for i in range(len(lines)):
        var k = _row_key(lines[i])
        if k.byte_length() == 0:
            if not rows and lines[i].strip().byte_length() > 0:
                end = i
            continue
        if k.startswith(prefix):
            var rest = String(k[byte = prefix.byte_length() :])
            var id = _entry_of(rest)
            if id in dropped:
                skip[i] = True
                continue
            last[id] = i
        at[k] = i
        end = i
        rows = True
    var more = Dict[Int, List[Int]]()  # line -> the keys that go after it
    var fresh = Dict[String, List[Int]]()  # new entry -> its keys
    var ids = List[String]()  # the new entries, in the order they were added
    for j in range(len(keys)):
        var full = prefix + keys[j]
        var id = _entry_of(keys[j])
        if full in at:
            lines[at[full]] = full + " = " + values[j]
        elif id in last:
            if id == keys[j]:
                continue  # added here, and a newer file has it too
            if last[id] not in more:
                more[last[id]] = List[Int]()
            more[last[id]].append(j)
        else:
            if id not in fresh:
                fresh[id] = List[Int]()
                ids.append(id)
            fresh[id].append(j)
    var out = List[String](capacity=len(lines) + len(keys))
    for i in range(-1, len(lines)):
        if i >= 0 and not skip[i]:
            out.append(lines[i])
        if i in more:
            for j in more[i]:
                out.append(prefix + keys[j] + " = " + values[j])
        if i == end:
            for id in ids:
                for j in fresh[id]:
                    out.append(prefix + keys[j] + " = " + values[j])
    return String("\n").join(out)


def _entry_of(key: String) -> String:
    """`w005.damage` -> `w005`."""
    return String(key[byte = : key.find(".").or_else(key.byte_length())])


def entry_rows(text: String, table: String, entry: String) -> List[Tuple[String, String]]:
    """The rows of an entry of a table file, as (what follows the entry's id, value): (`.damage`, `5`), (`.tags.1`, `"a"`),
    (``, `+`). None: the file has no such entry. A key that a damaged file has twice comes once, with the last value, the
    one the grid shows."""
    var out = List[Tuple[String, String]]()
    var at = Dict[String, Int]()
    if "." in entry:
        return out^  # it would name rows of an entry
    var prefix = table + "." + entry
    for l in text.split("\n"):
        var line = String(l.strip())
        if not line.startswith(prefix):
            continue
        var k = _row_key(line)
        if k == prefix or k.startswith(prefix + "."):
            var row = (String(k[byte = prefix.byte_length() :]), String(line[byte = line.find("=").value() + 1 :].strip()))
            if case .some(i) = at.get(k):
                out[i] = row^
            else:
                at[k] = len(out)
                out.append(row^)
    return out^


def _cell_of(msg: String, table: String, view: TableView) -> Optional[Tuple[Int, Int]]:
    """The (entry, field) a `file:line: table.entry.field...: message` names; None when it names no cell of the view."""
    guard case .some(p) = msg.find(" " + table + ".") else:
        return None
    var rest = String(msg[byte = p + 1 + table.byte_length() + 1 :])
    guard case .some(colon) = rest.find(":") else:
        return None
    var key = String(rest[byte=:colon])
    guard case .some(dot) = key.find(".") else:
        return None
    guard case .some(e) = view.entry(String(key[byte=:dot])) else:
        return None
    var fname = String(key[byte = dot + 1 :])
    var fdot = fname.find(".").or_else(0)
    var base = String(fname[byte=:fdot]) if fdot > 0 else fname  # a list element: the list's cell
    guard case .some(f) = view.schema.find(base) else:
        return None
    return (e, f)


def table_view(name: String, schema_text: String, table_text: String, gone: List[String], keys: List[String], values: List[String]) raises -> TableView:
    """Parse the schema and the table with the overrides applied, into one cell per (entry, field)."""
    var view = TableView(name)
    var errors = List[String]()
    var schema = schema_from_text(schema_text, name + ".schema", errors)
    var text = apply_overrides(table_text, schema.table if schema.table.byte_length() > 0 else name, gone, keys, values)
    var raw = Dict[String, String]()
    var tname = schema.table if schema.table.byte_length() > 0 else name
    for l in text.split("\n"):
        var t = String(String(l).strip())
        var k = _row_key(t)
        if k.byte_length() > 0:
            raw[k] = String(t[byte = t.find("=").value() + 1 :].strip())  # `_row_key` found one
    var tbl = table_from_text(schema^, text, name + ".table", errors)
    view.schema = tbl.schema.copy()
    var nf = len(view.schema.fields)
    for e in range(len(tbl.entries)):
        view.ids.append(tbl.entries[e].id)
    var edited = Dict[String, Bool]()
    for k in keys:
        edited[k] = True
        var parts = List(k.split("."))
        if len(parts) > 2:  # an element of a list: its cell
            edited[String(parts[0]) + "." + String(parts[1])] = True
    for e in range(len(tbl.entries)):
        for f in range(nf):
            ref fld = view.schema.fields[f]
            var c = TableCell()
            var key = tname + "." + tbl.entries[e].id + "." + fld.name
            var v = tbl.entries[e].values[f].copy()
            if fld.kind == FieldKind.list:
                c.text = String(len(v.idx)) + " 項"
            elif key in raw:
                c.text = raw[key]
            elif v.is_none or (len(v.nums) == 0 and len(v.strs) == 0):
                c.text = "none"
            else:
                c.text = value_text(fld, v)
            if fld.elem_kind() == FieldKind.ref_ and not v.is_none:
                for s in v.strs:
                    view.refs.append(TableRef(e, f, String(s)))
            if fld.kind != FieldKind.list and not v.is_none and len(v.nums) > 0:
                c.num = v.nums[0]
                c.has_num = True
            elif fld.kind == FieldKind.enumeration:
                for w in range(len(fld.values)):
                    if fld.values[w] == c.text:
                        c.num = Float64(w)  # sorted in the schema's order of the words (common, rare, epic)
                        c.has_num = True
            elif fld.kind == FieldKind.integer or fld.kind == FieldKind.real:
                try:
                    c.num = Float64(c.text)  # an out-of-range number is not in the value: sort it by its text
                    c.has_num = True
                except:
                    pass
            c.edited = override_key(tbl.entries[e].id, fld.name) in edited
            view.cells.append(c^)
    for m in errors:
        view.errors.append(m)
        if case .some(at) = _cell_of(m, tname, view):
            var i = at[0] * nf + at[1]
            if view.cells[i].error.byte_length() == 0:
                view.bad_cells += 1
                view.cells[i].error = m
        else:
            view.loose.append(m)
    return view^


def check_cell_value(view: TableView, entry: String, field: String, text: String) raises:
    """Raise unless `text` is a legal value of the cell (the entry exists, the field is not a list, kind and range)."""
    if view.entry(entry) is None:
        raise Error("table `" + view.name + "` has no entry `" + entry + "`")
    guard case .some(f) = view.schema.find(field) else:
        raise Error("table `" + view.name + "` has no field `" + field + "`")
    if view.schema.fields[f].kind == FieldKind.list:
        raise Error("`" + field + "` is a list: the page does not edit lists yet")
    _ = parse_field_value(view.schema.fields[f], text)


def slide_range(f: Field) -> Optional[Tuple[Float64, Float64]]:
    """The ends of a slider for a number or for one component of a vector: `slider_range` (game/tuning.mojo), for an integer
    the whole numbers in it. None when nothing is between them."""
    guard case .some(ends) = slider_range(f) else:
        return None
    var lo = ends[0]
    var hi = ends[1]
    if f.kind == FieldKind.integer:
        lo = ceil(lo)
        hi = floor(hi)
    if not (lo < hi) or not (hi - lo < (9007199254740992.0 if f.kind == FieldKind.integer else 1e300)):  # 2^53: past it not every whole number has a place
        return None
    return (lo, hi)


def slide_at(f: Field, num: Float64) -> Float64:
    """Where on its slider a number stands, 0 to 1; one out of range at the end."""
    guard case .some(ends) = slide_range(f) else:
        return 0
    return min(max((num - ends[0]) / (ends[1] - ends[0]), 0.0), 1.0)


def number_text(f: Field, num: Float64) -> String:
    """A number of the field as the file has it. The shortest text of a real may lie just beyond `min` or `max`: then all its digits."""
    if f.kind == FieldKind.integer:
        return String(Int(num))
    var out = real_text(num)
    try:
        var read = Float64(out)
        if (f.min is not None and read < f.min.value()) or (f.max is not None and read > f.max.value()):
            return String(num)
    except:
        return String(num)
    return out^


def slid_text(f: Field, at: Float64) -> String:
    """The number under a finger at `at` (0 to 1) of the field's slider: a whole one, or a real with no more decimals than
    a hundredth of the range needs. The ends are the bounds themselves."""
    guard case .some(ends) = slide_range(f) else:
        return String()
    if at <= 0:
        return number_text(f, ends[0])
    if at >= 1:
        return number_text(f, ends[1])
    var num = ends[0] + at * (ends[1] - ends[0])
    if f.kind == FieldKind.integer:
        num = round(num)
    else:
        num = _rounded(num, _places(ends))
    return number_text(f, min(max(num, ends[0]), ends[1]))


def _places(ends: Tuple[Float64, Float64]) -> Float64:
    """Decimals a hundredth of the range needs; negative for tens, hundreds, ..."""
    return -floor(log10((ends[1] - ends[0]) / 100) + 1e-9)


def _rounded(num: Float64, places: Float64) -> Float64:
    var unit = 10.0 ** abs(places)
    return round(num * unit) / unit if places > 0 else round(num / unit) * unit


def slid_step(f: Field, num: Float64, up: Bool) -> String:
    """`num` one key press along the slider: a whole number, or for a real the last decimal `slid_text` gives. Digits beyond
    that stay as they are."""
    guard case .some(ends) = slide_range(f) else:
        return String()
    var step = 1.0
    if f.kind != FieldKind.integer:
        var places = _places(ends)
        step = 1.0 / 10.0**places if places > 0 else 10.0**-places
    return number_text(f, min(max(num + (step if up else -step), ends[0]), ends[1]))


def _lower(s: String) -> String:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        var c = b[i]
        out.append(c + 32 if c >= 65 and c <= 90 else c)
    return String(unsafe_from_utf8=out)


def table_order(view: TableView, query: String, field: Int, desc: Bool, bad_only: Bool) -> List[Int]:
    """The entries to list: those matching `query` (empty: all) and, with `bad_only`, having an error cell; sorted by
    `field` (-1: file order), stable."""
    var q = _lower(String(query.strip()))
    var nf = view.fields()
    var keep = List[Int]()
    for e in range(len(view.ids)):
        if bad_only:
            var bad = False
            for f in range(nf):
                if view.cells[e * nf + f].error.byte_length() > 0:
                    bad = True
            if not bad:
                continue
        if q.byte_length() > 0:
            var hit = q in _lower(view.ids[e])
            for f in range(nf):
                if not hit and q in _lower(view.cells[e * nf + f].text):
                    hit = True
            if not hit:
                continue
        keep.append(e)
    if field < 0 or field >= nf:
        return keep^
    # merge sort: stable, n log n for 600 x 14 and for 100 000 rows
    var a = keep^
    var tmp = List[Int](length=len(a), fill=0)
    var width = 1
    while width < len(a):
        var lo = 0
        while lo < len(a):
            var mid = min(lo + width, len(a))
            var hi = min(lo + 2 * width, len(a))
            var i = lo
            var j = mid
            var k = lo
            while i < mid and j < hi:
                if _before(view, a[j], a[i], field, desc):
                    tmp[k] = a[j]
                    j += 1
                else:
                    tmp[k] = a[i]
                    i += 1
                k += 1
            while i < mid:
                tmp[k] = a[i]
                i += 1
                k += 1
            while j < hi:
                tmp[k] = a[j]
                j += 1
                k += 1
            lo += 2 * width
        for x in range(len(a)):
            a[x] = tmp[x]
        width *= 2
    return a^


def _before(view: TableView, x: Int, y: Int, f: Int, desc: Bool) -> Bool:
    """Strictly before (ties: False, so the merge keeps file order). Cells without a number go last either way."""
    var nf = view.fields()
    ref cx = view.cells[x * nf + f]
    ref cy = view.cells[y * nf + f]
    if cx.has_num != cy.has_num:
        return cx.has_num
    if cx.has_num:
        return cx.num > cy.num if desc else cx.num < cy.num
    return cx.text > cy.text if desc else cx.text < cy.text
