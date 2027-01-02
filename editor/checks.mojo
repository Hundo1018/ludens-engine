"""The scene's problems, as the editor shows them on save and as `ludens check` prints them (editor step 14c, T38).

`scene_issues(ed)` looks at what the editor holds and returns one `SceneIssue` per problem, errors first:

| where | what | jump | fix |
|---|---|---|---|
| the event sheet | a word `@<i>` naming a body the scene does not have (`@-1`: the body was deleted; a delete rewrites the other words, #451) | the sheet line | `sheet_delete <line>` |
| the event sheet | a word `$<table>.<entry>.<field>` whose cell has no number (table not open, entry deleted, not a number), or a number its line does not take | the sheet line | none |
| the dialogue | a section with no way to the end, a line whose choices can all be closed (error); a condition on a flag nothing sets (warning) | the dialogue line | none |
| the node graph | each problem of its registered type (`editor.ext` `problems`) | the graph page | none |
| a data table | each cell `ludens check` refuses, each message that names no cell | the cell's page | none |
| an asset row | a source whose import failed (error); a path whose bytes this editor has not loaded, so it cannot tell (warning; `ludens check` looks at the disk instead) | the asset page | none |

Bodies are not checked: ludens-core refuses a pose or velocity that is not finite, and the solver isolates a body whose
numbers fail during a step (docs/ARCHITECTURE.md §2 of ludens-core), so a scene cannot hold one.

The dialogue is checked with every section as a start (the game may open any of them) and without a string table, so
unreachable lines and missing keys are not reported here; `ludens check` on the project's `.po` files covers keys.

Standard library, ludens-core and the editor's own modules."""
from editor.command import StandardGraphs
from editor.graph_view import problem_words
from editor.reasons import import_reason, reason_or
from editor.scene_text import scene_asset_rows, sheet_with_handles
from editor.table_words import cell_number, cell_word, line_code, sheet_with_cells
from editor.state import Editor, sheet_lines
from editor.table_edit import TableView
from game.dialogue_check import Issue, check_dialogue
from game.dialogue_text import parse as parse_dialogue
from game.eventsheet import Sheet
from gameplay.flow import Flags


union IssueTarget(Copyable, Movable):
    """What a tap on a problem opens, with what that page needs to find the place."""

    case none()
    case sheet(Int)  # the line, 0-based as `sheet_lines` counts
    case dialogue(Int)  # the line, 1-based as the dialogue text's own messages count; -1: the whole text
    case graph()
    case table(Int, String, String)  # index into `Editor.tables`, the entry, the field; both empty: the whole table
    case asset(String)  # the asset row's path

    def page(self) -> String:
        """The page's name, as the tests and the log write it."""
        match self:
            case .none():
                return "none"
            case .sheet(_):
                return "sheet"
            case .dialogue(_):
                return "dialogue"
            case .graph():
                return "graph"
            case .table(_, _, _):
                return "table"
            case .asset(_):
                return "asset"

    def line(self) -> Optional[Int]:
        """The line the page of lines opens at, counted as its case says; None for any other page."""
        match self:
            case .sheet(at):
                return at
            case .dialogue(at):
                return at
            case _:
                return None


enum Severity(Equatable, ImplicitlyCopyable, Writable):
    """Whether a problem stops `ludens check`."""

    case error
    case warning


@fieldwise_init
struct SceneIssue(Copyable, Movable):
    var severity: Severity
    var go: IssueTarget  # what a tap opens
    var text: String  # one line, Traditional Chinese, names the thing
    var why: String  # what the program itself said, for `ludens check`; empty when `text` has it all
    var fix: String  # a command line that repairs it; empty when there is none
    var fix_label: String  # what the fix does, on its button

    @staticmethod
    def at(severity: Severity, var go: IssueTarget, text: String, why: String = String()) -> Self:
        return Self(severity, go^, text, why, String(), String())


def _sheet_issues(ed: Editor, mut out: List[SceneIssue]):
    if ed.sheet_text.byte_length() == 0:
        return
    var n = len(ed.world.bodies())
    var lines = sheet_lines(ed.sheet_text)
    for i in range(len(lines)):
        for w in lines[i].split(" "):
            var word = String(w)
            if not word.startswith("@") or word.byte_length() < 2:
                continue
            var idx = -1
            try:
                idx = Int(String(word[byte=1:]))
            except:
                pass
            if idx >= 0 and idx < n:
                continue
            var why = "指向的物件已刪除" if word == "@-1" else "沒有物件 " + word
            var s = SceneIssue.at(Severity.error, IssueTarget.sheet(i), "事件表第 " + String(i + 1) + " 行：" + why)
            s.fix = "sheet_delete " + String(i)
            s.fix_label = "刪除"
            out.append(s^)
            break


def _cell_issues(ed: Editor, mut out: List[SceneIssue]):
    """The sheet's words for table cells: each must be a number, and one its line takes."""
    if "$" not in ed.sheet_text:
        return
    var views = ed.cell_views(ed.sheet_text)
    var lines = sheet_lines(ed.sheet_text)
    var bad = False
    for i in range(len(lines)):
        for w in line_code(lines[i]).split():
            guard case .some(at) = cell_word(String(w)) else:
                continue
            try:
                _ = cell_number(views, at)
            except e:
                var why = "沒有開資料表 " + at[0]
                for t in ed.tables:
                    if t.name == at[0]:
                        why = at[0] + "." + at[1] + "." + at[2] + " " + reason_or(String(e), "不是數字")
                        if ed.shelf.blob_index(t.table_sha) < 0 or ed.shelf.blob_index(t.schema_sha) < 0:
                            why = "資料表 " + at[0] + " 沒有載入"
                out.append(SceneIssue.at(Severity.error, IssueTarget.sheet(i), "事件表第 " + String(i + 1) + " 行：" + why, String(e)))
                bad = True
                break
    if bad:
        return
    try:  # every cell is a number: does its line take it (`tick_mod` 0, 2.5 where a whole number goes)
        _ = Sheet.parse(sheet_with_cells(sheet_with_handles(ed.sheet_text, ed.world.bodies(), True), views))
    except e:
        var msg = String(e)
        for i in range(len(lines)):
            if msg.startswith("line " + String(i + 1) + ":"):
                out.append(SceneIssue.at(Severity.error, IssueTarget.sheet(i), "事件表第 " + String(i + 1) + " 行：" + reason_or(msg, "數字不能用在這裡"), msg))


def _dialogue_issues(ed: Editor, mut out: List[SceneIssue]):
    if ed.dialogue_text.byte_length() == 0:
        return
    var flags = Flags()
    try:
        var script = parse_dialogue(ed.dialogue_text, "dlg", flags)
        var issues = check_dialogue(script.graph, flags, script.starts(), List[Int](), List[String](), script.var_names())
        for d in issues:
            var sev: Severity
            var what: String
            if d.kind == Issue.no_end:
                sev = Severity.error
                what = "走不到對話結束"
            elif d.kind == Issue.stuck:
                sev = Severity.error
                what = "選項全都有條件，玩家可能卡住"
            elif d.kind == Issue.unknown_var:
                sev = Severity.warning
                var parts = List(d.detail.split("`"))  # choice 0 tests `gold`, which nothing sets
                what = "變數 " + String(parts[1]) + " 沒有設定過" if len(parts) > 2 else d.detail.copy()
            else:
                continue
            var line = script.lines[d.node].line_no if d.node >= 0 and d.node < len(script.lines) else -1
            var s = SceneIssue.at(sev, IssueTarget.dialogue(line), "對話第 " + String(line) + " 行：" + what)
            out.append(s^)
    except e:
        var s = SceneIssue.at(Severity.error, IssueTarget.dialogue(-1), "對話無法解析：" + reason_or(String(e), "格式不對"), String(e))
        out.append(s^)


def _graph_issues(ed: Editor, mut out: List[SceneIssue]):
    if len(ed.graph.nodes) == 0 and ed.graph.type_name.byte_length() == 0:
        return
    try:
        for msg in StandardGraphs.problems(ed.graph):
            out.append(SceneIssue.at(Severity.error, IssueTarget.graph(), "節點圖 " + ed.graph.name + "：" + problem_words(ed.graph, msg)))
    except e:
        out.append(SceneIssue.at(Severity.error, IssueTarget.graph(), "節點圖 " + ed.graph.name + "：" + reason_or(String(e), "檢查失敗"), String(e)))


def table_reason(msg: String) -> String:
    """`ludens check`'s message as the pages say it: without its `file:line: table.entry.field: ` prefix (the row already
    names the cell) and in the pages' language. A message this does not know stays as it is."""
    # the list of names after `is not one of: ` follows a colon of its own
    var at = String(msg[byte = : msg.find("is not one of: ").or_else(msg.byte_length())]).rfind(": ")
    var m = String(msg[byte = at.value() + 2 :]) if at else msg
    var ends = [" is above the maximum ", " is below the minimum ", " is not one of: "]
    var says = [" 超過上限 ", " 低於下限 ", " 不在可選的值裡："]
    for i in range(3):
        if case .some(k) = m.find(ends[i]):
            return String(m[byte=:k]).replace("`", "") + says[i] + String(m[byte = k + ends[i].byte_length() :])
    var tails = [" is not a whole number", " is not a number", " is not a boolean (true or false)", " is not a string: it needs double quotes"]
    var tail_says = [" 不是整數", " 不是數字", " 不是 true 或 false", " 不是文字，要加雙引號"]
    for i in range(4):
        if case .some(k) = m.find(tails[i]):
            return String(m[byte=:k]).replace("`", "") + tail_says[i]
    if case .some(k) = m.find(" is not an entry of table "):
        var rest = String(m[byte = k + 26 :])
        return "資料表 " + String(rest[byte = : rest.find(" (").or_else(rest.byte_length())]).replace("`", "") + " 沒有 " + String(m[byte=:k]).replace("`", "")
    if "not optional" in m:
        return "不可空白"
    return m


def _table_issues(ed: Editor, views: List[TableView], mut out: List[SceneIssue]):
    for t in range(len(views)):
        ref v = views[t]
        var nf = v.fields()
        for e in range(len(v.ids)):
            for f in range(nf):
                ref c = v.cells[e * nf + f]
                if c.error.byte_length() == 0:
                    continue
                var s = SceneIssue.at(Severity.error, IssueTarget.table(t, v.ids[e], v.schema.fields[f].name), "資料表 " + v.name + " " + v.ids[e] + "." + v.schema.fields[f].name + "：" + table_reason(c.error))
                out.append(s^)
        for u in range(len(views)):  # a value that names an entry of a table that is open: `check_refs` of game/table.mojo
            if len(v.refs) == 0 or len(views[u].ids) == 0 and len(views[u].loose) > 0:
                continue  # none, or a table that could not be read
            var there = Dict[String, Bool]()
            for id in views[u].ids:
                there[id] = True
            for r in v.refs:
                ref f = v.schema.fields[r.field]
                if f.ref_table == views[u].name and r.to not in there:
                    out.append(SceneIssue.at(Severity.error, IssueTarget.table(t, v.ids[r.entry], f.name),
                        "資料表 " + v.name + " " + v.ids[r.entry] + "." + f.name + "：" + table_reason("`" + r.to + "` is not an entry of table `" + f.ref_table + "`")))
        for m in v.loose:
            var s = SceneIssue.at(Severity.error, IssueTarget.table(t, String(), String()), "資料表 " + v.name + "：" + m)
            out.append(s^)


def _asset_issues(ed: Editor, mut out: List[SceneIssue]):
    if ed.asset_text.byte_length() == 0:
        return
    try:
        for r in scene_asset_rows(ed.asset_text):
            var path = r.text
            var what = String()
            var why = String()
            var sev = Severity.error
            if ed.shelf.find(path) < 0:
                what = "沒有載入 " + path
                sev = Severity.warning
            else:
                var e = ed.shelf.entry(path)
                if e >= 0 and ed.shelf.db.entries[e].artifact_hash.byte_length() == 0:
                    why = ed.shelf.db.entries[e].error.copy()
                    what = path + " 匯入失敗：" + import_reason(why)
            if what.byte_length() > 0:
                var s = SceneIssue.at(sev, IssueTarget.asset(path), r.path + "：" + what, why)
                out.append(s^)
    except e:
        out.append(SceneIssue.at(Severity.error, IssueTarget.asset(String()), "素材列無法解析：" + reason_or(String(e), "格式不對"), String(e)))


def table_views(ed: Editor) -> List[TableView]:
    """Every table the scene edits, parsed with its edits; a table whose files are not loaded gives a view whose only
    message says so."""
    var out = List[TableView]()
    for i in range(len(ed.tables)):
        try:
            out.append(ed.table_view_of(i))
        except e:
            var v = TableView(ed.tables[i].name)
            v.loose.append(String(e))
            out.append(v^)
    return out^


def scene_issues(ed: Editor, views: List[TableView]) raises -> List[SceneIssue]:
    """Every problem of the scene, errors first, each kind in the order of the table above. `views` are the tables
    parsed (`table_views`); the editor passes the ones it keeps so a table is not parsed twice."""
    var all = List[SceneIssue]()
    _sheet_issues(ed, all)
    _cell_issues(ed, all)
    _dialogue_issues(ed, all)
    _graph_issues(ed, all)
    _table_issues(ed, views, all)
    _asset_issues(ed, all)
    var out = List[SceneIssue]()
    for s in all:
        if s.severity == Severity.error:
            out.append(s.copy())
    for s in all:
        if s.severity != Severity.error:
            out.append(s.copy())
    return out^


def error_count(issues: List[SceneIssue]) -> Int:
    var n = 0
    for s in issues:
        if s.severity == Severity.error:
            n += 1
    return n


def group_issues(issues: List[SceneIssue]) -> List[SceneIssue]:
    """The page's rows: the cells of one table column with the same kind of problem are one row with their count, which
    opens the first of them. `ludens check` lists every cell."""
    var out = List[SceneIssue]()
    var counts = List[Int]()
    for s in issues:
        var at = -1
        if case .table(t, _, field) = s.go:
            if field.byte_length() > 0:
                for i in range(len(out)):
                    if case .table(t2, _, field2) = out[i].go:
                        if t2 == t and field2 == field and _problem(out[i].text) == _problem(s.text):
                            at = i
                            break
        if at >= 0:
            counts[at] += 1
        else:
            out.append(s.copy())
            counts.append(1)
    for i in range(len(out)):
        if counts[i] > 1:
            var field = String()
            if case .table(_, _, f) = out[i].go:
                field = f.copy()
            var t = out[i].text
            var cell = String(t[byte = : t.find("." + field)])
            var name = String(cell[byte = : cell.rfind(" ").or_else(cell.byte_length())])
            var p = _problem(t)
            out[i].text = String(name) + " 的 " + field + " 有 " + String(counts[i]) + " 格" + String(p.strip())
    return out^


def _problem(text: String) -> String:
    """「超過上限 100」 of 「資料表 weapons w001.damage：250 超過上限 100」: the reason without the value."""
    var r = String(text[byte = text.find("：").value() + 3 :]) if "：" in text else text
    return String(r[byte = r.find(" ").or_else(0) :])
