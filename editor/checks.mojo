"""The scene's problems, as the editor shows them on save and as `ludens check` prints them (editor step 14c, T38).

`scene_issues(ed)` looks at what the editor holds and returns one `SceneIssue` per problem, errors first:

| where | what | jump | fix |
|---|---|---|---|
| the event sheet | a word `@<i>` naming a body the scene does not have (`@-1`: the body was deleted; a delete rewrites the other words, #451) | the sheet line | `sheet_delete <line>` |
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
from editor.scene_text import scene_asset_rows, sheet_with_handles
from editor.state import Editor, sheet_lines
from editor.table_edit import TableView
from game.dialogue_check import ISSUE_NO_END, ISSUE_STUCK, ISSUE_UNKNOWN_VAR, check_dialogue
from game.dialogue_text import parse as parse_dialogue
from gameplay.flow import Flags

comptime CHECK_ERROR = 0
comptime CHECK_WARNING = 1

comptime GO_NONE = 0
comptime GO_BODY = 1  # `handle` (no check gives it yet; kept for the entity checks of step 11)
comptime GO_SHEET = 2  # `line`, 0-based as `sheet_lines` counts
comptime GO_DIALOGUE = 3  # `line`, 1-based as the dialogue text's own messages count
comptime GO_GRAPH = 4
comptime GO_TABLE = 5  # `table` (index into `Editor.tables`), `entry`, `field`
comptime GO_ASSET = 6  # `entry` = the asset row's path


@fieldwise_init
struct SceneIssue(Copyable, Movable):
    var severity: Int  # CHECK_ERROR or CHECK_WARNING
    var go: Int  # GO_*: what a tap opens
    var text: String  # one line, Traditional Chinese, names the thing
    var handle: Int64
    var line: Int
    var table: Int
    var entry: String
    var field: String
    var fix: String  # a command line that repairs it; empty when there is none
    var fix_label: String  # what the fix does, on its button

    @staticmethod
    def at(severity: Int, go: Int, text: String) -> Self:
        return Self(severity, go, text, -1, -1, -1, String(), String(), String(), String())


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
            var s = SceneIssue.at(CHECK_ERROR, GO_SHEET, "事件表第 " + String(i + 1) + " 行：" + why)
            s.line = i
            s.fix = "sheet_delete " + String(i)
            s.fix_label = "刪除"
            out.append(s^)
            break


def _dialogue_issues(ed: Editor, mut out: List[SceneIssue]):
    if ed.dialogue_text.byte_length() == 0:
        return
    var flags = Flags()
    try:
        var script = parse_dialogue(ed.dialogue_text, "dlg", flags)
        var starts = List[Int]()
        for s in script.section_node:
            if s >= 0:
                starts.append(s)
        var issues = check_dialogue(script.graph, flags, starts, List[Int](), List[String](), script.vars)
        for d in issues:
            var sev: Int
            var what: String
            if d.kind == ISSUE_NO_END:
                sev = CHECK_ERROR
                what = "走不到對話結束"
            elif d.kind == ISSUE_STUCK:
                sev = CHECK_ERROR
                what = "選項全都有條件，玩家可能卡住"
            elif d.kind == ISSUE_UNKNOWN_VAR:
                sev = CHECK_WARNING
                var parts = d.detail.split("`")  # choice 0 tests `gold`, which nothing sets
                what = "變數 " + String(parts[1]) + " 沒有設定過" if len(parts) > 2 else d.detail.copy()
            else:
                continue
            var line = script.lines[d.node].line_no if d.node >= 0 and d.node < len(script.lines) else -1
            var s = SceneIssue.at(sev, GO_DIALOGUE, "對話第 " + String(line) + " 行：" + what)
            s.line = line
            out.append(s^)
    except e:
        var s = SceneIssue.at(CHECK_ERROR, GO_DIALOGUE, "對話無法解析：" + String(e))
        out.append(s^)


def _graph_issues(ed: Editor, mut out: List[SceneIssue]):
    if len(ed.graph.nodes) == 0 and ed.graph.type_name.byte_length() == 0:
        return
    try:
        for msg in StandardGraphs.problems(ed.graph):
            out.append(SceneIssue.at(CHECK_ERROR, GO_GRAPH, "節點圖 " + ed.graph.name + "：" + problem_words(ed.graph, msg)))
    except e:
        out.append(SceneIssue.at(CHECK_ERROR, GO_GRAPH, "節點圖 " + ed.graph.name + "：" + String(e)))


def table_reason(msg: String) -> String:
    """`ludens check`'s message as the pages say it: without its `file:line: table.entry.field: ` prefix (the row already
    names the cell) and in the pages' language. A message this does not know stays as it is."""
    var at = msg.rfind(": ").or_else(-1)
    if "is not one of: " in msg:  # the list of names follows a colon of its own
        at = String(msg[byte = : msg.find("is not one of: ").or_else(-1)]).rfind(": ").or_else(-1)
    var m = String(msg[byte = at + 2 :]) if at >= 0 else msg
    var ends = [" is above the maximum ", " is below the minimum ", " is not one of: "]
    var says = [" 超過上限 ", " 低於下限 ", " 不在可選的值裡："]
    for i in range(3):
        var k = m.find(ends[i]).or_else(-1)
        if k >= 0:
            return String(m[byte=:k]).replace("`", "") + says[i] + String(m[byte = k + ends[i].byte_length() :])
    var tails = [" is not a whole number", " is not a number", " is not a boolean (true or false)", " is not a string: it needs double quotes"]
    var tail_says = [" 不是整數", " 不是數字", " 不是 true 或 false", " 不是文字，要加雙引號"]
    for i in range(4):
        var k = m.find(tails[i]).or_else(-1)
        if k >= 0:
            return String(m[byte=:k]).replace("`", "") + tail_says[i]
    var k = m.find(" is not an entry of table ").or_else(-1)
    if k >= 0:
        var rest = String(m[byte = k + 26 :])
        var end = rest.find(" (").or_else(-1)
        return "資料表 " + String(rest[byte = : end if end >= 0 else rest.byte_length()]).replace("`", "") + " 沒有 " + String(m[byte=:k]).replace("`", "")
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
                var s = SceneIssue.at(CHECK_ERROR, GO_TABLE, "資料表 " + v.name + " " + v.ids[e] + "." + v.schema.fields[f].name + "：" + table_reason(c.error))
                s.table = t
                s.entry = v.ids[e]
                s.field = v.schema.fields[f].name
                out.append(s^)
        for m in v.loose:
            var s = SceneIssue.at(CHECK_ERROR, GO_TABLE, "資料表 " + v.name + "：" + m)
            s.table = t
            out.append(s^)


def _asset_issues(ed: Editor, mut out: List[SceneIssue]):
    if ed.asset_text.byte_length() == 0:
        return
    try:
        for r in scene_asset_rows(ed.asset_text):
            var path = r.text
            var what = String()
            var sev = CHECK_ERROR
            if ed.shelf.find(path) < 0:
                what = "沒有載入 " + path
                sev = CHECK_WARNING
            else:
                var e = ed.shelf.entry(path)
                if e >= 0 and ed.shelf.db.entries[e].artifact_hash.byte_length() == 0:
                    what = path + " 匯入失敗：" + ed.shelf.db.entries[e].error
            if what.byte_length() > 0:
                var s = SceneIssue.at(sev, GO_ASSET, r.path + "：" + what)
                s.entry = path
                out.append(s^)
    except e:
        out.append(SceneIssue.at(CHECK_ERROR, GO_ASSET, "素材列無法解析：" + String(e)))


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
    _dialogue_issues(ed, all)
    _graph_issues(ed, all)
    _table_issues(ed, views, all)
    _asset_issues(ed, all)
    var out = List[SceneIssue]()
    for s in all:
        if s.severity == CHECK_ERROR:
            out.append(s.copy())
    for s in all:
        if s.severity != CHECK_ERROR:
            out.append(s.copy())
    return out^


def error_count(issues: List[SceneIssue]) -> Int:
    var n = 0
    for s in issues:
        if s.severity == CHECK_ERROR:
            n += 1
    return n


def group_issues(issues: List[SceneIssue]) -> List[SceneIssue]:
    """The page's rows: the cells of one table column with the same kind of problem are one row with their count, which
    opens the first of them. `ludens check` lists every cell."""
    var out = List[SceneIssue]()
    var counts = List[Int]()
    for s in issues:
        var at = -1
        if s.go == GO_TABLE and s.field.byte_length() > 0:
            for i in range(len(out)):
                if out[i].go == GO_TABLE and out[i].table == s.table and out[i].field == s.field and _problem(out[i].text) == _problem(s.text):
                    at = i
                    break
        if at >= 0:
            counts[at] += 1
        else:
            out.append(s.copy())
            counts.append(1)
    for i in range(len(out)):
        if counts[i] > 1:
            var t = out[i].text
            var cell = String(t[byte = : t.find("." + out[i].field)])
            var name = String(cell[byte = : cell.rfind(" ").or_else(-1)])
            var p = _problem(t)
            out[i].text = String(name) + " 的 " + out[i].field + " 有 " + String(counts[i]) + " 格" + String(p.strip())
    return out^


def _problem(text: String) -> String:
    """「超過上限 100」 of 「資料表 weapons w001.damage：250 超過上限 100」: the reason without the value."""
    var r = String(text[byte = text.find("：").or_else(-1) + 3 :]) if "：" in text else text
    var at = r.find(" ").or_else(-1)
    return String(r[byte=at:]) if at >= 0 else r
