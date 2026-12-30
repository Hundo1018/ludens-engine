"""資料表 as the page draws it (editor/web/table.mjs): the game's data tables (docs/data-tables.md), without a drag anywhere.
The model: editor/table_edit.mojo; the commands: editor/builtin_table.mojo. 模擬掉落, reached from a cell: editor/drop_page.mojo.

`TablePage.json` is what the page gets:

- `v`: goes up when anything changed; `view`: `list` (the open tables), `grid` (one of them), `cell` (one value of it), `sim` (模擬掉落
  for it) or `seq` (one simulated run); `title`, `note` under it, and `warn`
  when that says why something is refused; `opens`: goes up when the view starts at its top again;
- the list: `tables` of `[name, problems and edits, chosen]`; `lacks`, the `.schema` a picked `.table` still needs, or "";
  `can`: files can be picked;
- the grid: `fields` of `[name, right, sorted]`, the columns in view (`right`: numbers, at the right edge; `sorted`: 0, 1
  up, 2 down), `less` and `more`, whether there are others beside them; `bad`, the number of cells with a problem, and
  `only`, whether only rows with one are listed; `whole`: it can be exported; `list`: the rows near what is on screen
  (`RowWindow`), each `[id, bad, [text, tone], ...]`, the tone 1 for a problem and 2 for an edited cell;
- a cell: `cell`: its `entry`, `field`, `text`, `error`, whether it is `typed` and `edited`, `steps` (- and + stand at its
  ends), `values` (`[words, chosen]`), `fix` (the nearest value that is allowed, or ""), `share` (null, or whether the
  column shows each number's share of its sum) and `sim`, whether it can be simulated; `slides`, for a number with both bounds
  in the schema one slider and for such a vector one a component, `[place 0 to 1, number]`, and `range`, the two bounds;
- `sim` and `drops`: editor/drop_page.mojo.

A press names the entry and the field, never a place in the list, so it means the same cell whatever was sorted, undone or
edited since the page drew it, and nothing once that is gone. It runs its command at once: what the page reads after it is
the result."""
from editor.checks import table_reason
from editor.reasons import NOTE_FRAMES, reason, reason_or
from editor.command import Standard
from editor.drop_page import DropPage, SIM_FRAME_DRAWS
from editor.journal import Journal
from editor.json_out import json_bool, json_text
from editor.lists import RowWindow
from editor.state import Editor
from editor.table_edit import TableView, entry_name, number_text, percent, slid_step, slid_text, slide_at, slide_range, table_order, table_view
from editor.tables import MAX_ENTRY_ID
from game.table import Field, FieldKind, real_text


enum TableMode(Equatable, ImplicitlyCopyable, Writable):
    """The view of the 資料表 page."""

    case list  # the open tables
    case grid  # one table: search, sort, as many columns as fit
    case cell  # one cell: its value, its error
    case row  # one entry: copy it, delete it; none: a new row
    case sim  # a cell's column as drop weights: how many kills the cell's entry takes (step 14b, T37)
    case seq  # one simulated run, drop by drop

    def word(self) -> String:
        """What the page calls it."""
        match self:
            case .list:
                return "list"
            case .grid:
                return "grid"
            case .cell:
                return "cell"
            case .row:
                return "row"
            case .sim:
                return "sim"
            case .seq:
                return "seq"

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .list:
                return 0
            case .grid:
                return 1
            case .cell:
                return 2
            case .sim:
                return 3
            case .seq:
                return 4
            case .row:
                return 5


@fieldwise_init
struct CellValue(Copyable, Movable):
    """A value the page offers for a cell."""
    var label: String  # what its button says; `-` and `+` are at the field's ends
    var text: String  # what `table_set` gets


def _unquoted(text: String) -> String:
    """A quoted string of a table without its quotes, for showing."""
    if text.byte_length() >= 2 and text.startswith('"') and text.endswith('"'):
        return String(text[byte = 1 : text.byte_length() - 1])
    return text


comptime SLIDE_KEYS = 3_000_000  # above the keys of the other drags (`EditorMode.grip_key`)


@fieldwise_init
struct Slide(Copyable, Movable):
    """A finger, or a key held down, on a slider of the open cell."""

    var key: Int  # names the drag for the journal
    var entry: String
    var field: Int
    var was: String  # the cell's text before it
    var playing: Bool
    var edits: Int  # `Editor.edits` after its last line, `undos` too: other numbers are somebody else's change, which ends it
    var undos: Int


def _is_number(kind: Optional[FieldKind]) -> Bool:
    return kind == FieldKind.integer or kind == FieldKind.real


def _stepped(fd: Field, num: Float64, up: Bool) -> String:
    """`num` one step up or down; a value out of range steps back into it."""
    var step = 1.0 if fd.kind == FieldKind.integer or abs(num) >= 10 else 0.1
    var to = num + (step if up else -step)
    if case .some(least) = fd.min:
        to = max(to, least)
    if case .some(most) = fd.max:
        to = min(to, most)
    return number_text(fd, to)


def _numbers(text: String) -> List[String]:
    """The numbers of a cell; none when one of its words is not a number."""
    var out = List[String]()
    for w in text.split():
        try:
            _ = Float64(w)
        except:
            return List[String]()
        out.append(String(w))
    return out^


def _words(text: String, n: Int) -> List[String]:
    """The first `n` words of `text`, then the rest as it stands."""
    var out = List[String]()
    var end = text.byte_length()
    var at = 0
    for _ in range(n):
        var space = text.find(" ", at).or_else(end)
        out.append(String(text[byte=at:space]))
        at = min(space + 1, end)
    out.append(String(text[byte=at:]))
    return out^


struct TablePage(Movable):
    """Which table is up, which view of it, and what of it is listed."""
    var mode: TableMode
    var name: String  # the table that is shown, "" none
    var sel: Int  # its index in ed.tables, -1 none
    var query: String  # the search text (view state: not a command)
    var bad_only: Bool  # only the entries with a cell `ludens check` refuses
    var sort: Int  # the field the rows are sorted by, -1 the file's order
    var desc: Bool
    var col: Int  # the first of the columns in view
    var cols: Int  # how many of them fit
    var entry: String  # the cell; of `row` the entry, "" for a new row
    var field: Int
    var share: Int  # 顯示 %: this column's numbers are also shown as a share of the column's sum, -1 none
    var view: TableView  # the parse of the table, for `key`
    var key: String
    var error: String  # the table's files are not loaded, or did not parse
    var order: List[Int]  # the entries listed, for `_order_key`
    var picked: String  # a picked table's path and SHA-256 (`data/<name>.table <sha>`), until its schema comes
    var picking: Bool  # the host's file dialog is open
    var note: String  # why the last command was refused
    var note_age: Int  # for how many frames it is up
    var opens: Int
    var rows: RowWindow
    var drops: DropPage  # 模擬掉落, for the cell
    var slide: Optional[Slide]
    var slides: Int  # so many drags so far
    var stale: Bool  # `_made` is not what the page should get
    var _order_key: String
    var _toast: String
    var _playing: Bool
    var _listed: String  # what the list was made of
    var _version: Int
    var _made: String

    def __init__(out self):
        self.mode = TableMode.list
        self.name = String()
        self.sel = -1
        self.query = String()
        self.bad_only = False
        self.sort = -1
        self.desc = False
        self.col = 0
        self.cols = 2
        self.entry = String()
        self.field = 0
        self.share = -1
        self.view = TableView(String())
        self.key = String()
        self.error = String()
        self.order = List[Int]()
        self.picked = String()
        self.picking = False
        self.note = String()
        self.note_age = 0
        self.opens = 0
        self.rows = RowWindow()
        self.drops = DropPage()
        self.slide = None
        self.slides = 0
        self.stale = True
        self._order_key = String()
        self._toast = String()
        self._playing = False
        self._listed = String()
        self._version = 0
        self._made = String()

    # ---- what is up

    def open(mut self, ed: Editor):
        """The table that was up last, from its top; without one the list."""
        self.note = String()
        if self.mode != TableMode.list:
            self.mode = TableMode.grid
        self._top()
        self.refresh(ed)

    def _top(mut self):
        self.opens += 1
        self.rows.first = 0
        self.stale = True

    def _show(mut self, mode: TableMode):
        """Another view. The grid keeps its place under a cell."""
        self.mode = mode
        self.note = String()
        self.stale = True

    def _enter(mut self, name: String):
        """Opens the grid of table `name`, in the file's order."""
        self.name = name
        self.sort = -1
        self.desc = False
        self.col = 0
        self.query = String()
        self.bad_only = False
        self.share = -1
        self._show(TableMode.grid)
        self._top()

    def show_cell(mut self, table: String, entry: String, field: String, ed: Editor):
        """Opens one cell; its table when that has no such cell."""
        if self.name != table or self.mode == TableMode.list:
            self._enter(table)
        self._show(TableMode.grid)
        self.refresh(ed)
        if case .some(f) = self.view.schema.find(field):
            if self.view.entry(entry):
                self.entry = entry
                self.field = f
                self.mode = TableMode.cell

    def _forget(mut self, now: Bool):
        """A tap: the reason goes when it has been up long enough to be read, or `now`. The tap that leaves a field comes right
        after what the field said."""
        if self.note.byte_length() > 0 and (now or self.note_age > NOTE_FRAMES):
            self.note = String()
            self.stale = True

    def refresh(mut self, ed: Editor):
        """Every frame while the page is up: the parse and the listed order, made again only when the table, the search or the
        sort changed (600 entries x 14 fields parse in about 17 ms), and a view whose table or cell went away gives way."""
        self.note_age += 1
        self.sel = -1
        for i in range(len(ed.tables)):
            if ed.tables[i].name == self.name:
                self.sel = i
        var key = String()
        if self.sel < 0:
            self.name = String()
            self.order.clear()
            if self.mode != TableMode.list:
                self._show(TableMode.list)
        else:
            ref t = ed.tables[self.sel]
            key = t.name + "/" + t.table_sha + "/" + t.schema_sha + "/" + String(len(ed.shelf.blobs))
            for i in range(len(t.keys)):
                key += "/" + t.keys[i] + " " + t.values[i]
            for id in t.gone:
                key += "/-" + id
        if key != self.key:
            self.key = key
            self._order_key = String()
            self.error = String()
            self.stale = True
            self.view = TableView(self.name)
            if self.sel >= 0:
                try:
                    self.view = ed.table_view_of(self.sel)
                except e:
                    self.error = reason_or(String(e), String("表的檔案有錯，讀不了"))
        if ed.playing != self._playing:
            self._playing = ed.playing
            self.stale = True
        if self.mode == TableMode.list:
            var listed = String()
            for t in ed.tables:
                listed += t.name + " " + t.table_sha + " " + t.schema_sha
                for i in range(len(t.keys)):
                    listed += " " + t.keys[i] + " " + t.values[i]
                for id in t.gone:
                    listed += " -" + id
                listed += "/"
            if listed != self._listed:
                self._listed = listed^
                self.stale = True
            return
        if self.mode == TableMode.row:
            if self.entry.byte_length() > 0 and self.view.entry(self.entry) is None:
                self._show(TableMode.grid)
        elif self.mode != TableMode.grid and (self.view.entry(self.entry) is None or self.field >= self.view.fields()):
            self._show(TableMode.grid)
        var order_key = self.query + "/" + String(self.sort) + "/" + String(self.desc) + "/" + String(self.bad_only)
        if order_key != self._order_key:
            self._order_key = order_key
            self.order = table_order(self.view, self.query, self.sort, self.desc, self.bad_only)
            self.stale = True
        if (self.mode == TableMode.sim or self.mode == TableMode.seq) and not self.drops.keep(self._drop_key()):
            self._show(TableMode.sim)  # a run drop by drop goes with the numbers it is one of

    def _drop_key(self) -> String:
        return self.key + "/" + String(self.field) + "/" + self.entry

    def frame(mut self):
        """Once a frame while the page is up: a simulation goes on, a frame's share of it."""
        if self.mode == TableMode.sim and self.drops.running():
            self.drops.sim.step(SIM_FRAME_DRAWS)
            self.stale = True

    def fit(mut self, cols: Int):
        """So many columns fit; at least two are shown."""
        var n = max(min(cols, self.view.fields()), 2)
        var first = max(min(self.col, self.view.fields() - n), 0)
        if n != self.cols or first != self.col:
            self.cols = n
            self.col = first
            self.stale = True

    def search(mut self, text: String):
        """The rows are the entries with `text` in their id or a cell; a change goes to the top."""
        if text != self.query:
            self.query = text
            self._top()

    def scrolled(mut self, first: Int, rows: Int):
        """The page needs `rows` rows from `first`."""
        self.rows.view(first, rows)
        self.stale = True

    def drops_scrolled(mut self, first: Int, rows: Int):
        self.drops.rows.view(first, rows)
        self.stale = True

    # ---- what a tap does

    def take_toast(mut self) -> String:
        """What the editor should say over the scene about the last tap, once."""
        var out = self._toast
        self._toast = String()
        return out^

    def run(mut self, line: String, mut ed: Editor, mut journal: Journal) raises -> Bool:
        """Runs a command; False when it was refused, and `note` says why."""
        return self._ran(journal.run[Standard](ed, line), ed)

    def _ran(mut self, ok: Bool, ed: Editor) raises -> Bool:
        """A command ran, or was refused: then `note` says why."""
        self.note_age = 0
        self.note = String() if ok else reason(ed.messages[len(ed.messages) - 1])
        self.stale = True
        self.refresh(ed)
        return ok

    def schema_name(self) -> String:
        """The `.schema` the picked `.table` needs: `data/weapons.table <sha>` -> `weapons.schema`; "" when none is picked."""
        if self.picked.byte_length() == 0:
            return String()
        var path = String(self.picked[byte = 5 : self.picked.find(" ").or_else(self.picked.byte_length())])
        return String(path.removesuffix(".table")) + ".schema"

    def take_schema(mut self, path: String, sha: String, mut ed: Editor, mut journal: Journal) raises:
        """The `.schema` for the picked `.table` came: opens the pair, one undo step."""
        var line = "table_open " + path + " " + sha + " " + self.picked
        self.picked = String()
        var before = len(ed.tables)
        if self.run(line, ed, journal) and len(ed.tables) > before:  # else it replaced the files of a table that is open
            self._enter(ed.tables[len(ed.tables) - 1].name)
            self.refresh(ed)

    def back(mut self) -> Bool:
        """A view up; False from the list, which has none."""
        match self.mode:
            case .list:
                return False
            case .grid:
                self._show(TableMode.list)
                self._top()
            case .cell | .row:
                self._show(TableMode.grid)
            case .sim:
                self._show(TableMode.cell)
            case .seq:
                self._show(TableMode.sim)
        return True

    def _has(self, entry: String, field: String) -> Optional[Tuple[Int, Int]]:
        """The place of a cell of the table that is up."""
        guard case .some(f) = self.view.schema.find(field) else:
            return None
        guard case .some(e) = self.view.entry(entry) else:
            return None
        return (e, f)

    def press(mut self, id: String, mut ed: Editor, mut journal: Journal) raises -> String:
        """A tap on something of the page: `table_<what> [<name> ...]`. Gives what it did, for the log of taps; nothing when it
        did nothing: the cell went away, the view is another one, or play does not allow it."""
        self.refresh(ed)
        self._forget(id == "table_quiet")
        var w = _words(id, 1)
        var what = w[0].copy()
        var of = w[1].copy()
        if what == "table_let":  # whatever is up by now
            return self._let(of.endswith(" drop"), ed, journal)
        if self.mode == TableMode.list:
            if what == "table_pick":
                for t in ed.tables:
                    if t.name == of:
                        self._enter(of)
                        self.refresh(ed)
                        return "table " + of
            elif what == "table_close" and not ed.playing and of == self.name and self.sel >= 0:
                _ = self.run("table_close " + of, ed, journal)
                return "table close"
            return String()
        if self.mode == TableMode.grid:
            return self._press_grid(what, of)
        if self.mode == TableMode.row:
            return self._press_row(what, of, ed, journal)
        if self.mode != TableMode.cell:
            return self._press_drops(what, of)
        var c = _words(of, 2)
        guard case .some(at) = self._has(c[0], c[1]) else:
            return String()
        if c[0] != self.entry or at[1] != self.field:
            return String()
        if what == "table_share":
            self.share = -1 if self.share == self.field else self.field
            self.stale = True
            return "table quick 顯示 %"
        if what == "table_sim" and self.view.schema.fields[self.field].kind == FieldKind.integer:
            self._show(TableMode.sim)
            return "table quick 模擬掉落"
        if ed.replaying:
            return String()
        var cell = self.view.cell(at[0], at[1])
        if what == "table_grab":
            self.slides += 1
            self.slide = Slide(SLIDE_KEYS + self.slides, self.entry, self.field, cell.text, ed.playing, ed.edits, ed.undos)
            return String()
        if what == "table_slide":
            self._slide_to(c[2], cell.text, ed, journal)
            return String()
        var line = "table_set " + self.name + " " + c[0] + " " + c[1] + " "
        if what == "table_text":
            var text = String(c[2].strip())
            if text.byte_length() == 0 or text == cell.text:
                return String()
            _ = self.run(line + text, ed, journal)
            return "table text " + c[1]
        if what == "table_value":
            for v in self.values() + self.fixes():
                if v.label == c[2]:
                    if v.text != cell.text:
                        _ = self.run(line + v.text, ed, journal)
                    return "table quick " + v.label
        elif what == "table_reset" and cell.edited and not ed.tables[self.sel].added(self.entry):
            var txt = ed.table_texts(self.sel)
            var file = table_view(self.name, txt[0], txt[1], List[String](), List[String](), List[String]())
            var says = String()  # what the file has, when that is legal
            if case .some(e) = file.entry(self.entry):
                if file.cell(e, self.field).error.byte_length() == 0:
                    says = file.cell(e, self.field).text
            if says.byte_length() > 0:
                _ = self.run(line + says, ed, journal)
            else:
                self._toast = "重設：檔案裡的值不合法"
            return "table restore"
        return String()

    def _slides(self, ed: Editor) -> Bool:
        """The drag still goes on: nobody undid, edited, started or stopped the play under it."""
        guard case .some(s) = self.slide else:
            return False
        return not ed.replaying and s.entry == self.entry and s.field == self.field and s.playing == ed.playing and s.edits == ed.edits and s.undos == ed.undos

    def _slide_to(mut self, to: String, text: String, mut ed: Editor, mut journal: Journal) raises:
        """`to`: `<component> <0 to 1>`, or `+` or `-` for a step. `text`: what the cell has."""
        if not self._slides(ed):
            return
        ref fd = self.view.schema.fields[self.field]
        var w = _words(to, 1)
        var parts = _numbers(text)
        var k: Int
        var next: String
        try:
            k = Int(w[0])
            if slide_range(fd) is None or k < 0 or k >= len(parts):
                return
            if w[1] == "+" or w[1] == "-":
                next = slid_step(fd, Float64(parts[k]), w[1] == "+")
            else:
                var at = Float64(w[1])
                if not (at >= 0 and at <= 1):
                    return
                next = slid_text(fd, at)
        except:
            return
        if next == parts[k]:
            return
        parts[k] = next^
        for i in range(len(parts)):  # a component out of range would have the command refused: it goes to the end its knob is at
            try:
                var num = Float64(parts[i])
                if (fd.min is not None and num < fd.min.value()) or (fd.max is not None and num > fd.max.value()):
                    parts[i] = slid_text(fd, slide_at(fd, num))
            except:
                pass
        self._put(String(" ").join(parts), ed, journal)

    def _put(mut self, text: String, mut ed: Editor, mut journal: Journal) raises:
        """The cell is `text` in the drag that goes on: its one undo step, or while playing a change for the next frame."""
        var s = self.slide.value().copy()
        var line = "table_set " + self.name + " " + s.entry + " " + self.view.schema.fields[s.field].name + " " + text
        if s.playing:
            _ = self._ran(journal.run[Standard](ed, line, s.key), ed)
        else:
            _ = self._ran(journal.run_whole[Standard](ed, String() if text == s.was else line, s.key), ed)
        s.edits = ed.edits
        s.undos = ed.undos
        self.slide = s^

    def _let(mut self, drop: Bool, mut ed: Editor, mut journal: Journal) raises -> String:
        """The finger left the slider; `drop`: the cell is what it was before."""
        if self.slide is None:
            return String()
        var s = self.slide.value().copy()
        if drop and self._slides(ed):
            var e = self.view.entry(s.entry)
            if e is not None and self.view.cell(e.value(), s.field).text != s.was:
                self._put(s.was, ed, journal)
        self.slide = None
        return "table slide"

    def _press_drops(mut self, what: String, of: String) raises -> String:
        """A tap on 模擬掉落: the count, 執行, the 99 %."""
        if self.mode != TableMode.sim:
            return String()
        var e = self.view.entry(self.entry).value()  # `refresh` left the page if it is gone
        self.stale = True
        if what == "table_runs" and self.drops.choose(of):
            _ = self.drops.keep(self._drop_key())
            return "table sim runs " + of
        if what == "table_run" and self.drops.start(self.view, e, self.field, self._drop_key()):
            return "table sim run"
        if what == "table_worst" and self.drops.show_worst(self.view, self.field):
            self._show(TableMode.seq)
            return "table sim worst"
        return String()

    def _press_row(mut self, what: String, of: String, mut ed: Editor, mut journal: Journal) raises -> String:
        """A tap on the page of an entry, `table_copy <entry> <id>` or `table_remove <entry>`, or of a new row, `table_add <id>`."""
        if ed.playing:
            return String()
        var w = _words(of, 1)
        if what == "table_remove" and of == self.entry and of.byte_length() > 0:
            _ = self.run("table_remove " + self.name + " " + of, ed, journal)
            return "table remove " + of
        var copies = what == "table_copy" and w[0] == self.entry and self.entry.byte_length() > 0
        if not copies and (what != "table_add" or self.entry.byte_length() > 0):
            return String()
        var id = w[1].copy() if copies else of.copy()
        if " " in id:  # the command would take the second word for the entry to copy
            self.note = reason("is not an entry id")
            self.note_age = 0
            self.stale = True
        elif self.run("table_add " + self.name + " " + id + (" " + self.entry if copies else String()), ed, journal):
            self._reveal(id, ed)
        return ("table copy " if copies else "table add ") + id

    def _reveal(mut self, entry: String, ed: Editor):
        """The grid, scrolled to `entry`; a search that would hide it goes."""
        self.entry = entry
        self._show(TableMode.grid)
        for _ in range(2):
            self.refresh(ed)
            for i in range(len(self.order)):
                if self.view.ids[self.order[i]] == entry:
                    self.rows.go(i)
                    self.stale = True
                    return
            self.query = String()
            self.bad_only = False

    def next_id(self) -> String:
        """An id that is free, counted on from the entry's, for a new row from the last one's: `w005` -> `w600` in a table of w000 .. w599, `sword` -> `sword2`."""
        var taken = Dict[String, Bool]()
        for id in self.view.ids:
            taken[id] = True
        var stem = self.entry.copy()
        if stem.byte_length() == 0:
            stem = self.view.ids[len(self.view.ids) - 1].copy() if len(self.view.ids) > 0 else String("row0")
        var end = stem.byte_length()
        while end > 0 and stem.as_bytes()[end - 1] >= 48 and stem.as_bytes()[end - 1] <= 57 and stem.byte_length() - end < 9:
            end -= 1
        var digits = stem.byte_length() - end
        var n = 1
        if digits > 0:
            n = 0
            for b in stem.as_bytes()[end:]:
                n = n * 10 + Int(b) - 48
        while True:
            n += 1
            var number = String(n)
            var tail = String("0") * max(digits - number.byte_length(), 0) + number
            var out = String(stem[byte = : min(end, MAX_ENTRY_ID - tail.byte_length())]) + tail
            if out not in taken:
                return out^

    def _press_grid(mut self, what: String, of: String) -> String:
        self.stale = True
        if what == "table_cell":
            var c = _words(of, 1)
            guard case .some(at) = self._has(c[0], c[1]) else:
                return String()
            self.entry = c[0].copy()
            self.field = at[1]
            self._show(TableMode.cell)
            return "table cell " + c[0] + "." + c[1]
        if what == "table_row":
            if self.error.byte_length() > 0 or (of.byte_length() > 0 and self.view.entry(of) is None):
                return String()
            self.entry = of.copy()
            self._show(TableMode.row)
            return "table row " + of
        if what == "table_sort":
            guard case .some(f) = self.view.schema.find(of) else:
                return String()
            if self.sort != f:
                self.sort = f
                self.desc = False
            elif not self.desc:
                self.desc = True
            else:
                self.sort = -1
                self.desc = False
            self._top()
            return "table sort " + of
        if what == "table_less":
            self.col = max(self.col - self.cols, 0)
            return "table columns <"
        if what == "table_more":
            self.col = max(min(self.col + self.cols, self.view.fields() - self.cols), 0)
            return "table columns >"
        if what == "table_bad":
            self.bad_only = not self.bad_only
            self._top()
            return "table 問題 " + String(self.view.bad_cells)
        return String()

    def _steps(self) -> Bool:
        """- and + stand at the ends of the cell's field."""
        return _is_number(self.view.schema.fields[self.field].kind) and self.view.cell(self.view.entry(self.entry).value(), self.field).has_num

    def values(self) -> List[CellValue]:
        """What the open cell can be with a tap: - and + for a number, the words of an enumeration, true and false, 空白."""
        var out = List[CellValue]()
        ref fd = self.view.schema.fields[self.field]
        if fd.kind == FieldKind.enumeration:
            for w in fd.values:
                out.append(CellValue(w, w))
        elif fd.kind == FieldKind.boolean:
            out.append(CellValue("true", "true"))
            out.append(CellValue("false", "false"))
        elif self._steps():
            var num = self.view.cell(self.view.entry(self.entry).value(), self.field).num
            out.append(CellValue("-", _stepped(fd, num, False)))
            out.append(CellValue("+", _stepped(fd, num, True)))
        if fd.optional:
            out.append(CellValue("none" if "空白" in fd.values else "空白", "none"))
        return out^

    def fixes(self) -> List[CellValue]:
        """The nearest value that is allowed, for a number out of its range."""
        var out = List[CellValue]()
        ref fd = self.view.schema.fields[self.field]
        if self._steps():
            var num = self.view.cell(self.view.entry(self.entry).value(), self.field).num
            var near = num
            if case .some(least) = fd.min:
                if num < least:
                    near = least
            if case .some(most) = fd.max:
                if num > most:
                    near = most
            if near < num or near > num:  # not `!=`: a number that is not a number has no nearest value
                out.append(CellValue("改成 " + real_text(near), String(Int(near)) if fd.kind == FieldKind.integer else real_text(near)))
        return out^

    # ---- what the page gets

    def title(self) -> String:
        """What the panel's top row says."""
        match self.mode:
            case .list:
                return "資料表"
            case .grid:
                return self.name
            case .cell:
                return self._who() + " · " + self.view.schema.fields[self.field].name
            case .row:
                return self.entry if self.entry.byte_length() > 0 else self.name
            case .sim:
                return "模擬掉落 · " + self._who()
            case .seq:
                return self._who() + " · " + String(len(self.drops.seq)) + " 次"

    def _who(self) -> String:
        return entry_name(self.view, self.view.entry(self.entry).value())

    def json(mut self, ed: Editor) raises -> String:
        """The page. Call `refresh` first."""
        if self.stale:
            self._version += 1
            self._made = self._make(ed)
            self.stale = False
        return self._made

    def _make(self, ed: Editor) raises -> String:
        var note = self.note.copy()
        if ed.replaying or ed.playing and (self.mode == TableMode.list or self.mode == TableMode.row):  # a cell can be set while playing
            note = "試玩中"
        elif self.mode != TableMode.list and self.error.byte_length() > 0:
            note = self.error
        var warn = note.byte_length() > 0
        if not warn and self.mode == TableMode.grid:
            var all = len(self.view.ids)
            note = (String(len(self.order)) + " / " if len(self.order) != all else String()) + String(all) + " 列"
        if not warn and self.mode == TableMode.sim:
            note = self.view.schema.fields[self.field].name
        var out = '{"v":' + String(self._version) + ',"view":"' + self.mode.word() + '","title":' + json_text(self.title()) + ',"note":' + json_text(note) + ',"warn":' + json_bool(warn)
        out += ',"opens":' + String(self.opens)
        match self.mode:
            case .list:
                out += self._list(ed)
            case .grid:
                out += self._grid()
            case .cell:
                out += self._cell(ed.tables[self.sel].added(self.entry), ed.replaying)
            case .row:
                out += ',"row":{"entry":' + json_text(self.entry) + ',"next":' + json_text(self.next_id()) + "}"
            case .sim:
                out += ',"sim":' + self.drops.sim_json(self.view, self.view.entry(self.entry).value(), self.field)
            case .seq:
                out += ',"drops":' + self.drops.seq_json(self.view, self.view.entry(self.entry).value())
        return out + "}"

    def _list(self, ed: Editor) -> String:
        var out = ',"lacks":' + json_text(self.schema_name()) + ',"can":' + json_bool(not self.picking and not ed.playing) + ',"tables":['
        for i in range(len(ed.tables)):
            ref t = ed.tables[i]
            var says = String()
            if ed.shelf.blob_index(t.table_sha) < 0 or ed.shelf.blob_index(t.schema_sha) < 0:
                says = "沒有載入"
            elif i == self.sel and self.error.byte_length() == 0 and self.view.bad_cells > 0:
                says = "問題 " + String(self.view.bad_cells)
            var changes = t.changes()
            if changes > 0:
                says += ("　" if says.byte_length() > 0 else "") + "已改 " + String(changes)
            out += ("," if i > 0 else "") + "[" + json_text(t.name) + "," + json_text(says) + (",1]" if i == self.sel else ",0]")
        return out + "]"

    def _grid(self) -> String:
        var nf = self.view.fields()
        var stop = min(self.col + self.cols, nf)
        var out = ',"query":' + json_text(self.query) + ',"less":' + json_bool(self.col > 0) + ',"more":' + json_bool(stop < nf)
        out += ',"bad":' + String(self.view.bad_cells) + ',"only":' + json_bool(self.bad_only) + ',"whole":' + json_bool(self.error.byte_length() == 0)
        out += ',"fields":['
        for f in range(self.col, stop):
            ref fd = self.view.schema.fields[f]
            out += ("," if f > self.col else "") + "[" + json_text(fd.name) + (",1," if _is_number(fd.kind) else ",0,")
            out += ("0" if self.sort != f else ("2" if self.desc else "1")) + "]"
        var sum = 0.0  # of every entry, not only the listed ones
        if self.share >= self.col and self.share < stop:
            for e in range(len(self.view.ids)):
                ref c = self.view.cells[e * nf + self.share]
                if c.has_num and c.error.byte_length() == 0:
                    sum += c.num
        var start = self.rows.start(len(self.order))
        out += '],"list":{' + self.rows.json(len(self.order)) + ',"rows":['
        for i in range(start, min(start + self.rows.rows, len(self.order))):
            var e = self.order[i]
            var bad = False
            for f in range(nf):
                bad = bad or self.view.cells[e * nf + f].error.byte_length() > 0
            out += ("," if i > start else "") + "[" + json_text(self.view.ids[e]) + (",1" if bad else ",0")
            for f in range(self.col, stop):
                ref c = self.view.cells[e * nf + f]
                var text = _unquoted(c.text)
                if f == self.share and c.has_num and c.error.byte_length() == 0 and sum > 0:
                    text += " · " + percent(c.num / sum)
                out += ",[" + json_text(text) + (",1]" if c.error.byte_length() > 0 else (",2]" if c.edited else ",0]"))
            out += "]"
        return out + "]}"

    def _cell(self, added: Bool, still: Bool) -> String:
        """`added`: the entry is not the file's, so 重設 has nothing to go back to. `still`: a report plays, nothing can be set."""
        ref fd = self.view.schema.fields[self.field]
        var c = self.view.cell(self.view.entry(self.entry).value(), self.field)
        var out = ',"cell":{"entry":' + json_text(self.entry) + ',"field":' + json_text(fd.name) + ',"text":' + json_text(c.text)
        out += ',"error":' + json_text(table_reason(c.error) if c.error.byte_length() > 0 else String())
        out += ',"typed":' + json_bool(fd.kind != FieldKind.list) + ',"edited":' + json_bool(c.edited and not added) + ',"steps":' + json_bool(self._steps()) + ',"values":['
        var first = True
        for v in self.values():
            if not self._steps() or v.label != "-" and v.label != "+":
                out += ("" if first else ",") + "[" + json_text(v.label) + (",1]" if v.text == c.text else ",0]")
                first = False
        var fix = self.fixes()
        out += '],"fix":' + json_text(fix[0].label if len(fix) > 0 else String())
        out += ',"slides":['
        if case .some(ends) = slide_range(fd):
            var parts = _numbers(c.text)
            for k in range(len(parts)):
                var at = 0.0
                try:
                    at = slide_at(fd, Float64(parts[k]))
                except:
                    pass
                out += ("," if k > 0 else "") + "[" + String(round(at * 10000) / 10000) + "," + json_text(parts[k]) + "]"
            out += '],"range":[' + json_text(number_text(fd, ends[0])) + "," + json_text(number_text(fd, ends[1])) + "]"
        else:
            out += '],"range":["",""]'
        out += ',"share":' + (json_bool(self.share == self.field) if _is_number(fd.kind) else String("null"))
        return out + ',"still":' + json_bool(still) + ',"sim":' + json_bool(fd.kind == FieldKind.integer) + "}"
