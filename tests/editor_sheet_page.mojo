"""The event sheet's and the dialogue's page as the web page gets it (editor/sheet_page.mojo) and the numbers that say which
line is which (editor/line_ids.mojo).

Checked here: every view says what the page the module drew said (events by their conditions and actions, machines and
sections with their note, a line's parts); a press runs the command recorded from that page and names its line by number,
so it never acts on another line; a refused command says so and leaves the page as it was; while playing only
breakpoints and watches work, and bodies keep the names they had when play began; through 6000 random steps the page
kept between frames is the one made anew; 1000 events cost a frame under 20 us once made. `pixi run -e wasm test-editor`."""
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import Journal
from editor.json_lite import JsonDoc, JsonKind, json_parse
from editor.line_ids import LineIds
from editor.lists import MAX_LIST_ROWS
from editor.scene_apply import apply_scene_text
from editor.scene_file import scene_text_of
from editor.sheet_page import LineDoc, SheetMode, SheetPage
from editor.state import Editor
from std.time import perf_counter_ns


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


struct Dice:
    """A fixed sequence of whole numbers, the same in every run."""
    var x: Int

    def __init__(out self, seed: Int):
        self.x = seed

    def to(mut self, n: Int) -> Int:
        """0 .. n - 1."""
        self.x = (self.x * 1103515245 + 12345) % 2147483648
        return (self.x >> 8) % n


def _text(lines: List[String]) -> String:
    var out = String()
    for l in lines:
        out += l + "\n"
    return out^


def ids_module(mut c: Check):
    print("a line keeps its number while lines around it come, go and change")
    var ids = LineIds()
    var changed = ids.follow("# a comment\n\nevent 0\n  when tick_mod 3\ndo add v 1\n")
    c.ok(changed and len(ids.lines) == 3 and ids.lines[1] == "when tick_mod 3" and ids.ids[0] == 1 and ids.ids[2] == 3, "numbers from 1, for the lines without blanks and comments")
    c.ok(not ids.follow("# a comment\n\nevent 0\n  when tick_mod 3\ndo add v 1\n") and ids.place(3) == 2 and ids.place(99) == -1 and ids.place(0) == -1, "the same text again changes nothing; a number nobody has is nowhere")
    # what the commands do to a text, 20000 times, against a list that is told what happened
    var d = Dice(5)
    var lines = List[String]()
    var truth = List[Int]()  # the number each line has to have; 0 = a new line, any number not seen before
    var said = 0
    var wrong = 0
    var reused = 0
    var top = 0
    _ = ids.follow("")
    for i in range(20000):
        var n = len(lines)
        var kind = d.to(6)
        var made = List[String]()
        var want = List[Int]()
        if kind == 0 or n < 4:  # `_insert`
            var at = d.to(n + 1)
            for j in range(n + 1):
                if j == at:
                    said += 1
                    made.append("do say " + String(said))
                    want.append(0)
                if j < n:
                    made.append(lines[j])
                    want.append(truth[j])
        elif kind == 1:  # `_delete`: a run of lines
            var at = d.to(n)
            var count = 1 + d.to(min(n - at, 9))
            for j in range(n):
                if j < at or j >= at + count:
                    made.append(lines[j])
                    want.append(truth[j])
        elif kind == 2:  # `_replace`: one line, whatever it says then
            var at = d.to(n)
            for j in range(n):
                said += 1
                made.append(("when now " + String(said)) if j == at else lines[j])
                want.append(truth[j])
        elif kind == 3:  # a rename, a body that got another place: some lines change, each still begins as it did
            for j in range(n):
                said += 1
                made.append((String(List(lines[j].split())[0]) + " x " + String(said)) if d.to(3) == 0 else lines[j])
                want.append(truth[j])
        elif kind == 4:  # a state and its transitions go
            for j in range(n):
                if d.to(4) > 0:
                    made.append(lines[j])
                    want.append(truth[j])
        else:  # and come back
            for j in range(n):
                if d.to(5) == 0 and n < 60:
                    said += 1
                    made.append("go back " + String(said))
                    want.append(0)
                made.append(lines[j])
                want.append(truth[j])
        _ = ids.follow(_text(made))
        for j in range(len(made)):
            if want[j] == 0:
                reused += 1 if ids.ids[j] <= top else 0
                want[j] = ids.ids[j]
            elif ids.ids[j] != want[j] or ids.place(want[j]) != j:
                wrong += 1
        for id in ids.ids:
            top = max(top, id)
        lines = made^
        truth = want^
    c.ok(wrong == 0 and reused == 0 and len(ids.ids) == len(ids.lines), "20000 random edits, " + String(top) + " lines seen: " + String(wrong) + " lost their number, " + String(reused) + " new ones got an old one")
    # another text altogether
    var old = ids.ids.copy()
    _ = ids.follow("=== a\nhello\n* Yes -> END\n")
    var kept = 0
    for id in ids.ids:
        for o in old:
            kept += 1 if o == id else 0
    c.ok(kept == 0 and len(ids.lines) == 3, "another text has other numbers")


comptime SHEET = """event 0 once
when tick_mod 1
do set hp 250
do set score 0
event 1
when touching @1 @2
when pressed fire
do add hp -12
do sound 3
event 2 once
when var score >= 10
do scene level2
do sound 7
event 3
when tick_mod 180
when in boss angry
do spawn_sphere spark 0 6 -7 0.2 1
event 4
when below @5 -4
do remove @5
do emit hero_fell
machine boss
state patrol
state angry
state phase2
state down
go patrol angry when var hp < 200
go angry phase2 when var hp < 120
go angry patrol when on calm
go phase2 down when var hp < 1
"""
comptime TALK = """var gold = 5
=== greet
merchant: 歡迎，旅人。
hero: 亮著。
* 買一把劍 ? gold >= 10 ~ gold += -10 -> bought
* 離開 -> END
=== bought
merchant: 好眼光。
-> END
=== rumour
風停了。
-> greet
=== quiet
"""


def flat(d: JsonDoc, n: Int) -> String:
    """A value of the page's JSON as one text: `[a|b|[c]]`, numbers without a fraction, `{key:value}`."""
    if n < 0:
        return "(missing)"
    match d.kind(n):
        case .array:
            var out = String("[")
            for i in range(d.length(n)):
                out += ("|" if i > 0 else "") + flat(d, d.at(n, i))
            return out + "]"
        case .object:
            var out = String("{")
            for i in range(d.length(n)):
                out += ("|" if i > 0 else "") + d.nodes[n].keys[i] + ":" + flat(d, d.nodes[n].kids[i])
            return out + "}"
        case .number:
            var x = d.nodes[n].num
            return String(Int(x)) if Float64(Int(x)) == x else String(x)
        case .string:
            return d.nodes[n].text
        case .boolean:
            return "true" if d.nodes[n].num != 0 else "false"
        case .null:
            return "null"


struct Rig(Movable):
    """The page over an editor with a scene, and what the web page would do with it."""
    var ed: Editor
    var journal: Journal
    var page: SheetPage
    var log: String  # what the last press or rail button did

    def __init__(out self, sheet: String = String(), talk: String = String()) raises:
        self.ed = demo()
        self.ed.sheet_text = sheet
        self.ed.dialogue_text = talk
        self.journal = Journal()
        self.page = SheetPage()
        self.log = String()

    def line(mut self, text: String) raises:
        """A console line, then the next frame."""
        _ = self.journal.run[Standard](self.ed, text)
        self.page.refresh(self.ed)

    def press(mut self, id: String) raises:
        self.log = self.page.press(id, self.ed, self.journal)

    def rail(mut self, i: Int) raises:
        self.log = self.page.rail(i, self.ed, self.journal)

    def text(mut self) -> String:
        self.page.refresh(self.ed)
        return self.page.json(self.ed)

    def says(mut self, path: String) raises -> String:
        """What the page's JSON has at `path`: keys and places, `list rows 0`."""
        var d = json_parse(List[UInt8](self.text().as_bytes()))
        var n = 0
        for w in path.split(" "):
            if n < 0:
                break
            n = d.at(n, Int(String(w))) if d.kind(n) == JsonKind.array else d.get(n, String(w))
        return flat(d, n)

    def ran(self) -> String:
        """The last line that ran."""
        return self.journal.lines[len(self.journal.lines) - 1] if len(self.journal.lines) > 0 else String()

    def id(mut self, line: Int) -> String:
        """The number of a line of the text that is up."""
        self.page.refresh(self.ed)
        return String(self.page.ids.ids[line])


def list_module(mut c: Check) raises:
    print("the list: events, machines and sections")
    var r = Rig(SHEET, TALK)
    r.page.open(LineDoc.sheet, r.ed)
    c.ok(r.says("view") == "list" and r.says("title") == "事件表" and r.says("list count") == "6" and r.says("list sizes") == "222220" and r.says("none") == "", "six blocks, five events of two lines and a machine: " + r.says("list sizes"))
    c.ok(r.says("list rows 0") == "[1|[遊戲開始]|[設定 hp = 250|設定 score = 0]|0]", "an event: what has to hold, what it does: " + r.says("list rows 0"))
    c.ok(r.says("list rows 1") == "[5|[方塊 1 碰到 方塊 2|按下 fire]|[hp 減 12|播放音效 3]|0]", "bodies by the names the lists show: " + r.says("list rows 1"))
    c.ok(r.says("list rows 5") == "[22|狀態機 · boss|4 狀態 4 轉換|0]", "a machine: " + r.says("list rows 5"))
    r.page.open(LineDoc.dialogue, r.ed)
    c.ok(r.says("title") == "對話" and r.says("list count") == "4" and r.says("list sizes") == "", "four sections; the variables before the first are not one")
    var rows = String()
    for i in range(4):
        rows += r.says("list rows " + String(i) + " 1") + " / " + r.says("list rows " + String(i) + " 2") + "; "
    c.ok(rows == "greet / merchant：歡迎，旅人。; bought / merchant：好眼光。; rumour / 風停了。; quiet / 沒有台詞; ", "a section with the first line someone says in it, else its first: " + rows)
    var none = Rig()
    none.page.open(LineDoc.sheet, none.ed)
    var a = none.says("none") + none.says("list count") + none.says("list rows")
    none.page.open(LineDoc.dialogue, none.ed)
    c.ok(a == "沒有事件0[]" and none.says("none") == "沒有對話", "a scene without either says so: " + a)
    # long columns, a header with everything
    var many = String("event 0 once\nevent 7 parent 0 once\n")
    for i in range(9):
        many += "when var v" + String(i) + " == 1\n"
    for i in range(6):
        many += "do sound " + String(i) + "\n"
    var long = Rig(many)
    long.page.open(LineDoc.sheet, long.ed)
    c.ok(long.says("list rows 0") == "[1|[遊戲開始]|[]|0]" and long.says("list sizes") == "15", "an event with nothing to do has no action")
    c.ok(long.says("list rows 1") == "[2|[事件 0 成立|v0 = 1|v1 = 1|v2 = 1|7]|[播放音效 0|播放音效 1|播放音效 2|播放音效 3|2]|0]", "past five the last says how many more: " + long.says("list rows 1"))
    # breakpoints
    r.page.open(LineDoc.sheet, r.ed)
    r.line("sheet_break 9")
    r.line("sheet_break 27")
    c.ok(r.says("list rows 2 3") == "1" and r.says("list rows 5 3") == "1" and r.says("list rows 1 3") == "0", "a breakpoint on the event, on a transition of the machine")
    # any part of a long list
    var big = String()
    for i in range(1000):
        big += "event " + String(i) + "\nwhen tick_mod " + String(i + 2) + "\ndo add score 1\n"
    var b = Rig(big)
    b.page.open(LineDoc.sheet, b.ed)
    c.ok(b.says("list count") == "1000" and b.says("list from") == "0" and b.says("list rows 59 1") == "[每 61 幀]" and b.says("list rows 60") == "(missing)", "a page that has not asked gets 60 rows")
    b.page.view("blocks", 700, 40)
    c.ok(b.says("list from") == "700" and b.says("list rows 0 1") == "[每 11.7 秒]" and b.says("list rows 39 1") == "[每 741 幀]" and b.says("list rows 40") == "(missing)", "then the ones it asks for")
    b.page.view("blocks", 990, 100000)
    c.ok(b.says("list from") == String(1000 - MAX_LIST_ROWS), "never more than it may have, and none past the end")


def block_module(mut c: Check) raises:
    print("an event: its lines, a line's parts")
    var r = Rig(SHEET, TALK)
    r.page.open(LineDoc.sheet, r.ed)
    var opened = r.says("enters")
    r.press("sheet_head 14")
    c.ok(r.log == "sheet open 13" and r.says("view") == "block" and r.says("enters") != opened and r.says("title") == "事件 3" and r.says("name") == "3" and r.says("id") == "14" and r.says("head") == "break" and r.says("remove") == "刪除事件", "a tap on an event opens it: " + r.log)
    c.ok(r.says("list count") == "3" and r.says("list groups") == "[[條件|2]|[動作|1]]" and r.says("list rows 1") == "[16|boss 在狀態 angry|state||0]" and r.says("list rows 2") == "[17|產生球 spark 在 (0, 6, -7)|sphere||0]", "its lines under what they are: " + r.says("list rows 2"))
    c.ok(r.says("open") == "null" and r.says("state") == "null" and r.says("board") == "null", "none is open")
    r.press("sheet_line 16")
    c.ok(r.log == "sheet open line 15" and r.says("open row") == "1" and r.says("open says") == "處於狀態" and r.says("open remove") == "刪除" and r.says("open break") == "null", "a tap on a line opens it: " + r.says("open"))
    c.ok(r.says("open parts") == "[[狀態機|1|boss|boss]|[狀態|0|angry|angry]]", "its parts: which are typed, what they are, what they say: " + r.says("open parts"))
    r.press("sheet_part 16 1")
    c.ok(r.ran() == "sheet_replace 15 when in boss phase2" and r.log == "sheet field 15 1" and r.says("open parts 1 2") == "phase2", "a state's cell takes the machine's next state: " + r.ran())
    r.press("sheet_line 17")
    c.ok(r.says("open id") == "17" and r.says("open parts") == "[[名稱|1|spark|spark]|[x|1|0|0]|[y|1|6|6]|[z|1|-7|-7]|[半徑|1|0.2|0.2]|[質量|1|1|1]]", "one line is open at a time")
    var before = len(r.journal.lines)
    r.press("sheet_text 17 3 -7")
    c.ok(r.log == "" and len(r.journal.lines) == before and r.says("open id") == "17", "the same text sends nothing")
    r.press("sheet_text 17 3 ")
    c.ok(r.log == "" and len(r.journal.lines) == before, "nor does an empty one for a part that has to be there")
    r.press("sheet_text 17 3 -8")
    c.ok(r.ran() == "sheet_replace 16 do spawn_sphere spark 0 6 -8 0.2 1" and r.says("open parts 3 2") == "-8" and r.says("note") == "", "another one does, and the line stays open: " + r.ran())
    r.press("sheet_text 17 3 left")
    c.ok(r.says("note") == "要填數字" and r.says("open parts 3 2") == "-8" and r.says("open id") == "17", "a refused one says why and changes nothing: " + r.says("note"))
    r.press("sheet_line 17")
    c.ok(r.log == "sheet close 16" and r.says("open") == "null" and r.says("note") != "", "a second tap closes it; why the last command was refused stays: a tap that leaves a field comes right after it")
    for _ in range(61):
        r.page.refresh(r.ed)
    r.press("sheet_line 17")
    c.ok(r.says("note") == "", "a later tap takes it away")
    r.press("sheet_line 17")
    # a comparison and a body
    r.rail(0)
    c.ok(r.log == "" and r.says("view") == "list" and r.says("list at") == "3" and r.says("list show") != "0", "back to the list, at the event one comes from")
    r.press("sheet_head 10")
    r.press("sheet_line 11")
    r.press("sheet_part 11 1")
    c.ok(r.ran() == "sheet_replace 10 when var score > 10" and r.says("open parts 1") == "[比較|0|>|>]" and r.says("note") == "", "a comparison takes the next one: " + r.ran())
    r.rail(0)
    r.press("sheet_head 5")
    r.press("sheet_line 6")
    c.ok(r.says("open parts") == "[[物件|0|@1|方塊 1]|[碰到|0|@2|方塊 2]]", "bodies by name: " + r.says("open parts"))
    before = len(r.journal.lines)
    r.press("sheet_part 6 0")
    c.ok(r.page.take_toast() == "先選取一個物件" and r.page.take_toast() == "" and len(r.journal.lines) == before, "a body's cell takes the selected body; without one the module says so")
    r.line("select " + String(r.ed.world.bodies()[5]))
    r.press("sheet_part 6 0")
    c.ok(r.ran() == "sheet_replace 5 when touching @5 @2" and r.says("open parts 0 3") == "球 5" and r.page.take_toast() == "", "the selected one: " + r.ran())
    # the header
    r.press("sheet_title 5 event 1")
    before = len(r.journal.lines)
    r.press("sheet_title 5 ")
    c.ok(r.log == "" and len(r.journal.lines) == before, "a title left as it was sends nothing")
    r.press("sheet_title 5 event 1 parent 0")
    c.ok(r.ran() == "sheet_replace 4 event 1 parent 0" and r.log == "sheet text 4" and r.says("title") == "事件 1（事件 0 成立時）" and r.says("name") == "1" and r.says("id") == "5", "the title is the event's first line: " + r.says("title"))
    r.press("sheet_title 5 7")
    c.ok(r.ran() == "sheet_replace 4 event 7 parent 0" and r.says("name") == "7", "a number typed as the title is the event's, and what else its line says stays: " + r.ran())
    r.press("sheet_title 5 1")
    before = len(r.journal.lines)
    r.press("sheet_title 5 1")
    c.ok(len(r.journal.lines) == before, "the number it has sends nothing")
    r.press("sheet_title 5 x")
    c.ok(r.says("note") == "事件編號要填整數" and r.says("name") == "1", "what is wrong with it, in the page's language: " + r.says("note"))
    r.press("sheet_quiet")
    c.ok(r.says("note") == "", "and it goes")
    r.press("sheet_break 5")
    c.ok(r.ran() == "sheet_break 4" and r.says("on") == "true" and r.log == "sheet break 4", "its breakpoint")
    # adding, deleting
    r.rail(1)
    c.ok(r.says("view") == "add" and r.says("title") == "新增條件" and r.says("adds 0") == "[tick_mod 30|計時|clock|]" and r.says("adds 7 1") == "物件碰撞", "what can be added: " + r.says("adds 0"))
    r.press("sheet_add var score >= 1")
    c.ok(r.ran() == "sheet_insert 9 when var score >= 1" and r.log == "sheet add var score >= 1" and r.says("view") == "block" and r.says("list count") == "5" and r.says("list at") == "4", "it goes to the end, and the page there: " + r.ran())
    r.rail(2)
    c.ok(r.says("title") == "新增動作" and r.says("adds 6") == "[spawn_box b 0 5 0 .4 .4 .4 1|產生方塊|box|]", "an action")
    r.rail(0)
    c.ok(r.log == "sheet back" and r.says("view") == "block", "or none")
    var last = r.id(9)
    r.press("sheet_line " + last)
    r.press("sheet_delete " + last)
    c.ok(r.ran() == "sheet_delete 9" and r.log == "sheet line delete" and r.says("list count") == "4" and r.says("open") == "null", "a line goes: " + r.ran())
    before = len(r.journal.lines)
    r.press("sheet_delete " + last)
    r.press("sheet_line " + last)
    r.press("sheet_text " + last + " 0 9")
    r.press("sheet_part " + last + " 0")
    r.press("sheet_break " + last)
    c.ok(r.log == "" and len(r.journal.lines) == before, "a tap on a line that went away does nothing")
    r.press("sheet_remove 5")
    c.ok(r.ran() == "sheet_delete 4 5" and r.log == "sheet delete block" and r.says("view") == "list" and r.says("list count") == "5", "the whole event: " + r.ran())
    r.line("undo")
    c.ok(r.says("list count") == "6" and r.says("list rows 1 0") != "5", "it comes back as another one")
    # a new event
    r.rail(1)
    c.ok(r.ran() == "sheet_insert 30 event 5" and r.log == "sheet add head" and r.says("view") == "block" and r.says("title") == "事件 5" and r.says("none") == "沒有內容" and r.says("list count") == "0", "a new event opens at once: " + r.ran())
    r.line("undo")
    c.ok(r.says("view") == "list", "undone, the page goes back to the list")
    # a dialogue
    r.page.open(LineDoc.dialogue, r.ed)
    var greet = r.id(1)
    r.press("sheet_head " + greet)
    c.ok(r.log == "dialogue open 1" and r.says("title") == "對話 · greet" and r.says("name") == "greet" and r.says("head") == "step" and r.says("remove") == "刪除對話" and r.says("list groups") == "[]", "a section: " + r.says("title"))
    c.ok(r.says("list rows 1 1") == "hero：亮著。" and r.says("list rows 1 2") == "" and r.says("list rows 2 1") == "買一把劍" and r.says("list rows 2 2") == "list" and r.says("list rows 2 3") == "→ bought　需 gold ≧ 10　gold 減 10", "what is said, what one can choose: " + r.says("list rows 2"))
    r.press("sheet_line " + r.id(5))
    c.ok(r.says("open parts") == "[[選項|1|離開|離開]|[條件|1||不限]|[效果|1||沒有]|[前往|1|END|END]]", "parts that may be empty say what that means: " + r.says("open parts"))
    r.press("sheet_text " + r.id(5) + " 1 gold > 3")
    c.ok(r.ran() == "dialogue_replace 5 * 離開 ? gold > 3 -> END", "filled: " + r.ran())
    r.press("sheet_text " + r.id(5) + " 1 ")
    c.ok(r.ran() == "dialogue_replace 5 * 離開 -> END" and r.says("open parts 1 3") == "不限", "emptied: " + r.ran())
    r.press("sheet_step")
    c.ok(r.says("title") == "新增動作" and r.says("adds") == "[[-> END|對話結束|arrow|]|[~ met = 1|設定 met = 1|comment|]]", "its steps: " + r.says("adds"))
    r.press("sheet_add ~ met = 1")
    c.ok(r.says("note") == "台詞後面不能同時有選項和動作" and r.says("view") == "block" and r.says("list count") == "4", "one that cannot follow a choice is refused, on the section's page: " + r.says("note"))
    r.rail(1)
    c.ok(r.says("title") == "新增台詞" and r.says("adds 2") == "[hero: Where am I?|hero：Where am I?|comment|]", "a line: " + r.says("adds 2"))
    r.press("sheet_add hero: Where am I?")
    r.press("sheet_step")
    r.press("sheet_add ~ met = 1")
    c.ok(r.ran() == "dialogue_insert 7 ~ met = 1" and r.says("note") == "" and r.says("list count") == "6" and r.says("list at") == "5", "after a line it is added as it is: " + r.ran())
    r.press("sheet_remove " + greet)
    c.ok(r.ran() == "dialogue_section_delete 1" and r.says("view") == "list" and r.says("note") == "" and r.says("list count") == "3" and "風停了。\n-> END\n" in r.ed.dialogue_text, "a section another one leads to goes: " + r.ran() + " " + r.says("note"))
    r.rail(1)
    c.ok(r.ran() == "dialogue_insert 8 === s1" and r.says("title") == "對話 · s1" and r.says("note") == "", "a new one: " + r.ran())


def machine_module(mut c: Check) raises:
    print("a state machine: its states as a board")
    var r = Rig(SHEET, TALK)
    r.page.open(LineDoc.sheet, r.ed)
    r.press("sheet_head 22")
    c.ok(r.says("title") == "狀態機 · boss" and r.says("head") == "" and r.says("remove") == "刪除狀態機" and r.says("board states") == "[[23|patrol]|[24|angry]|[25|phase2]|[26|down]]", "its states: " + r.says("board states"))
    c.ok(r.says("board links") == "[[0|1|0]|[1|2|0]|[1|0|1]|[2|3|0]]", "a line for every transition, the way back of an earlier one marked: " + r.says("board links"))
    c.ok(r.says("list groups") == "[[轉換|4]]" and r.says("list rows 0") == "[27|patrol → angry||hp < 200|0]" and r.says("list rows 2 3") == "收到訊號 calm", "and a row: " + r.says("list rows 0"))
    r.press("sheet_line 24")
    c.ok(r.log == "sheet open line 23" and r.says("board chosen") == "1" and r.says("state row") == "1" and r.says("state parts") == "[[名稱|1|angry|angry]]" and r.says("state remove") == "刪除狀態" and r.says("open") == "null", "a tap on a state chooses it: " + r.says("state"))
    r.press("sheet_line 28")
    c.ok(r.says("open row") == "1" and r.says("open break") == "false" and r.says("open says") == "轉換" and r.says("board chosen") == "1", "a transition opens beside it")
    c.ok(r.says("open parts") == "[[從|0|angry|angry]|[到|0|phase2|phase2]|[變數|1|hp|hp]|[比較|0|<|<]|[數值|1|120|120]]", "its parts: " + r.says("open parts"))
    r.press("sheet_line 24")
    c.ok(r.says("open") == "null" and r.says("board chosen") == "1", "a tap on the chosen state closes it")
    r.press("sheet_line 24")
    c.ok(r.log == "sheet close 23" and r.says("board chosen") == "-1" and r.says("state") == "null", "a second one leaves the state")
    r.press("sheet_line 25")
    r.press("sheet_text 25 0 rage")
    c.ok(r.ran() == "sheet_state_rename 24 rage" and r.says("board states 2 1") == "rage" and r.says("list rows 1 1") == "angry → rage" and r.says("board chosen") == "2" and r.says("list rows 1 0") == "28", "a new name reaches its transitions, which stay the same lines: " + r.ran())
    r.press("sheet_text 25 0 down")
    c.ok(r.says("note") == "已經有狀態 down" and r.says("state parts 0 2") == "rage", "a name twice is refused: " + r.says("note"))
    r.press("sheet_delete 25")
    c.ok(r.ran() == "sheet_state_delete 24" and r.log == "sheet state delete" and r.says("board chosen") == "-1" and r.says("list count") == "2" and r.says("board links") == "[[0|1|0]|[1|0|1]]", "a state goes with its transitions, and none is chosen: " + r.ran())
    r.press("sheet_line 27")
    r.press("sheet_break 27")
    c.ok(r.ran() == "sheet_break 25" and r.says("list rows 0 4") == "1" and r.says("open") == "null", "a transition's breakpoint: " + r.ran())
    r.press("sheet_line 27")
    c.ok(r.says("open break") == "true", "which shows as set")
    r.rail(1)
    c.ok(r.ran() == "sheet_insert 25 state 狀態4" and r.says("board states 3 1") == "狀態4" and r.says("view") == "block", "a new state goes after the others: " + r.ran())
    r.rail(2)
    c.ok(r.says("view") == "pick" and r.says("title") == "新增轉換 · 從" and r.says("names") == "[patrol|angry|down|狀態4]", "a new transition: from where")
    r.press("sheet_pick nobody")
    c.ok(r.says("title") == "新增轉換 · 從" and r.log == "", "a state that is not there is none")
    r.press("sheet_pick down")
    c.ok(r.says("title") == "新增轉換 · down →" and r.says("names") == "[patrol|angry|狀態4]" and r.log == "sheet pick down", "to where")
    r.press("sheet_pick 狀態4")
    c.ok(r.says("view") == "add" and r.says("title") == "新增轉換 · down → 狀態4" and r.says("adds 0 0") == "tick_mod 30", "when")
    r.press("sheet_add on go")
    c.ok(r.ran() == "sheet_insert 28 go down 狀態4 when on go" and r.says("view") == "block" and r.says("list at") == "2" and r.says("list rows 2 1") == "down → 狀態4", "there it is: " + r.ran())
    r.rail(2)
    r.press("sheet_pick patrol")
    r.rail(0)
    r.rail(2)
    c.ok(r.says("title") == "新增轉換 · 從", "going back forgets the half of one")
    r.rail(0)
    r.rail(0)
    r.rail(2)
    c.ok(r.ran() == "sheet_insert 29 machine 狀態機1" and r.log == "sheet add machine" and r.says("none") == "沒有狀態" and r.says("board states") == "[]" and r.says("list count") == "0", "a new machine: " + r.ran())
    # one it cannot do without
    r.rail(0)
    r.press("sheet_head 22")
    r.press("sheet_line 24")
    r.press("sheet_delete 24")
    c.ok(r.says("note") == "正被 事件 3 使用" and r.says("board chosen") == "1", "a state an event asks for stays: " + r.says("note"))


def numbers_module(mut c: Check) raises:
    print("the same line stays open while others come and go")
    var r = Rig(SHEET, TALK)
    r.page.open(LineDoc.sheet, r.ed)
    r.press("sheet_head 14")
    r.press("sheet_line 17")
    r.line("sheet_delete 4 5")
    c.ok(r.says("title") == "事件 3" and r.says("open id") == "17" and r.says("open row") == "2" and r.page.at == 8, "an event above goes: line " + String(r.page.at))
    r.press("sheet_text 17 4 0.5")
    c.ok(r.ran() == "sheet_replace 11 do spawn_sphere spark 0 6 -7 0.5 1", "the command names the line's place now: " + r.ran())
    r.line("undo")
    r.line("undo")
    c.ok(r.page.at == 13 and r.says("open id") == "17" and r.says("open parts 4 2") == "0.2", "and back")
    r.line("sheet_insert 14 when exists @0")
    c.ok(r.says("open row") == "3" and r.says("list count") == "4", "a line before it in the same event")
    r.line("sheet_delete 17")
    c.ok(r.says("open") == "null" and r.says("view") == "block", "it goes itself")
    r.line("delete " + String(r.ed.world.bodies()[0]))
    r.line("sheet_delete 13 4")
    c.ok(r.says("view") == "list", "the event goes")


def play_module(mut c: Check) raises:
    print("while playing")
    var r = Rig(SHEET, TALK)
    r.ed.sheet_text = String("event 0 once\ndo set hp 270\nevent 1\nwhen tick_mod 10\ndo add hp -20\nevent 2 once\nwhen tick_mod 15\ndo remove @1\nevent 3\nwhen below @2 -90\ndo remove @2\nmachine boss\nstate patrol\nstate angry\nstate down\ngo patrol angry when var hp < 200\ngo angry down when var hp < 100\ngo down patrol when on never\n")
    r.page.open(LineDoc.sheet, r.ed)
    c.ok(r.says("now") == "null", "nothing moves in it before")
    r.line("play")
    r.page.play_began(r.ed)
    c.ok(r.says("list count") == "6" and r.says("list rows 5") == "[hp|變數 hp]" and r.says("now vars") == "[[0|0]]", "a row for every variable: " + r.says("now"))
    r.line("tick 12")
    c.ok(r.says("now vars 0 0") == "230" and r.says("now states") == "[[12|目前 patrol]]", "its value, the state a machine is in: " + r.says("now"))
    var made = r.says("v")
    r.press("sheet_watch hp")
    c.ok(r.ran() == "sheet_watch hp" and r.log == "sheet watch hp" and r.says("now vars 0 1") == "1", "a tap watches it")
    var name = r.says("list rows 3 1")
    r.line("tick 10")
    c.ok(len(r.ed.world.bodies()) == 6 and r.says("list rows 3 1") == name and name == "[方塊 2 低於高度 -90]", "a body removed by an event does not shift the names of the others: " + r.says("list rows 3 1"))
    r.page.view("blocks", 0, 50)
    c.ok(r.says("list rows 3 1") == name and r.says("list rows 2 2") == "[移除 方塊 1]", "also when the rows are worded again")
    r.page.view("blocks", 0, 60)
    _ = r.says("v")
    made = r.says("v")
    r.line("tick 1")
    c.ok(r.says("v") == made, "what play changes is apart from the rest, which is not made again")
    r.press("sheet_head 12")
    c.ok(r.says("now") == "{state:0|went:-1}", "a machine's page: " + r.says("now"))
    r.line("tick 10")
    c.ok(r.says("now") == "{state:1|went:0}" and r.page.now_rows(r.ed) == (13, 15), "the state it is in, the transition it took: " + r.says("now"))
    r.line("tick 30")
    c.ok(r.says("now state") == "1" and r.says("now went") == "-1", "for half a second")
    var before = len(r.journal.lines)
    r.press("sheet_line 13")
    r.press("sheet_title 12 machine x")
    r.press("sheet_remove 12")
    r.press("sheet_delete 16")
    r.press("sheet_text 13 0 x")
    r.press("sheet_part 16 0")
    r.rail(1)
    r.rail(2)
    c.ok(len(r.journal.lines) == before and r.journal.refused == 0 and r.says("view") == "block" and r.says("board chosen") == "-1", "no edits")
    r.press("sheet_line 17")
    c.ok(r.says("open parts") == "[]" and r.says("open remove") == "" and r.says("open break") == "false", "a transition opens for its breakpoint: " + r.says("open"))
    r.press("sheet_break 17")
    c.ok(r.ran() == "sheet_break 16" and r.says("list rows 1 4") == "1", "which can be set")
    r.line("tick 60")
    c.ok(r.ed.break_line == 16, "play stops on it")
    r.rail(0)
    r.page.show_line(r.ed.break_line, r.ed)
    c.ok(r.says("view") == "block" and r.says("title") == "狀態機 · boss" and r.says("list at") == "1", "and the page goes there")
    r.line("stop")
    c.ok(r.says("now") == "null" and r.says("list count") == "3" and r.says("list rows 0 0") == "16", "after it the page is as before")
    r.rail(0)
    c.ok(r.says("list count") == "5", "without the variables")
    # a line that was open stays so, but cannot be touched
    r.press("sheet_head 3")
    r.press("sheet_line 5")
    r.line("play")
    r.page.play_began(r.ed)
    c.ok(r.says("open") == "null", "an open line is shut while playing")
    r.line("stop")
    c.ok(r.says("open id") == "5", "and open again after it")


def kept_module(mut c: Check) raises:
    print("the page kept between frames is the one made anew")
    var r = Rig(SHEET, TALK)
    r.page.open(LineDoc.sheet, r.ed)
    var d = Dice(11)
    var wrong = String()
    var views = [0, 0, 0, 0]
    var ran = 0
    for i in range(6000):
        var kind = d.to(24)
        var n = len(r.page.ids.ids)
        var id = String(r.page.ids.ids[d.to(n)]) if n > 0 else String("0")
        if kind < 5:
            r.press("sheet_line " + id)
        elif kind < 8:
            r.press("sheet_head " + id)
        elif kind < 9:
            r.press("sheet_part " + id + " " + String(d.to(5)))
        elif kind < 11:
            r.press("sheet_text " + id + " " + String(d.to(5)) + " " + ["7", "x", "", "hp", "a b"][d.to(5)])
        elif kind < 12:
            r.press("sheet_delete " + id if d.to(3) == 0 else "sheet_break " + id)
        elif kind < 14:
            r.rail(d.to(3))
        elif kind < 15:
            var names = json_parse(List[UInt8](r.text().as_bytes()))
            var ns = names.get(0, "names")
            var ts = names.get(0, "adds")
            if names.length(ns) > 0:
                r.press("sheet_pick " + names.nodes[names.at(ns, d.to(names.length(ns)))].text)
            elif names.length(ts) > 0:
                r.press("sheet_add " + names.nodes[names.at(names.at(ts, d.to(names.length(ts))), 0)].text)
        elif kind < 16:
            r.line("undo" if d.to(2) == 0 else "redo")
        elif kind < 17:
            if d.to(3) == 0:
                r.line("stop" if r.ed.playing else "play")
                if r.ed.playing:
                    r.page.play_began(r.ed)
        elif kind < 19:
            r.line("tick " + String(1 + d.to(8)))
        elif kind < 20:
            var hs = r.ed.world.bodies()
            r.line("add sphere 0 9 0 0.3" if len(hs) < 5 else "delete " + String(hs[d.to(len(hs))]))
        elif kind < 21:
            r.page.view("blocks" if d.to(2) == 0 else "lines", d.to(9) - 2, 1 + d.to(6) * 10)
        elif kind < 22:
            r.press("sheet_remove " + id if d.to(4) == 0 else "sheet_step")
        elif kind < 23:
            r.line("sheet_watch hp")
        elif d.to(6) == 0:
            r.page.open(LineDoc.dialogue if d.to(2) == 0 else LineDoc.sheet, r.ed)
        if n < 6 and not r.ed.playing:
            r.ed.sheet_text = String(SHEET)
            r.ed.dialogue_text = String(TALK)
        var kept = r.text()
        var v = r.says("v")
        r.page.stale = True
        var anew = r.text().replace('{"v":' + r.says("v") + ",", '{"v":' + v + ",")
        if kept != anew and wrong.byte_length() == 0:
            wrong = "step " + String(i) + " kind " + String(kind) + ": " + kept + " / " + anew
        views[r.page.mode.code()] += 1
        ran = len(r.journal.lines)
        _ = r.page.take_toast()
    c.ok(wrong.byte_length() == 0, "6000 random steps, " + String(ran) + " commands ran " + wrong)
    c.ok(min(min(views[0], views[1]), min(views[2], views[3])) > 100, "in every view: " + String(views[0]) + " " + String(views[1]) + " " + String(views[2]) + " " + String(views[3]))


def cost_module(mut c: Check) raises:
    print("what a frame costs")
    var big = String()
    for i in range(1000):
        big += "event " + String(i) + "\nwhen tick_mod " + String(i + 2) + "\nwhen below @1 -9\ndo add score 1\n"
    var r = Rig(big)
    r.page.open(LineDoc.sheet, r.ed)
    _ = r.text()
    var size = 0
    var least = 1.0e9
    for _ in range(20):
        var t = perf_counter_ns()
        for _ in range(50):
            r.page.refresh(r.ed)
            size += r.page.json(r.ed).byte_length()
        least = min(least, Float64(perf_counter_ns() - t) / 50.0e3)
    c.ok(least < 20.0, "1000 events, nothing changed: " + String(least) + " us, " + String(size // 1000) + " bytes")
    least = 1.0e9
    for i in range(40):
        r.ed.sheet_text += "do add score 2\n"
        var t = perf_counter_ns()
        r.page.refresh(r.ed)
        size += r.page.json(r.ed).byte_length()
        least = min(least, Float64(perf_counter_ns() - t) / 1.0e3)
    c.ok(least < 2000.0, "after an edit: " + String(least) + " us")


def names_module(mut c: Check) raises:
    print("a machine or a section that others name, renamed and deleted from its page; the spaces of what is typed")
    var r = Rig(SHEET, TALK)
    r.page.open(LineDoc.sheet, r.ed)
    var head = r.id(21)
    r.press("sheet_head " + head)
    r.press("sheet_title " + head + " machine rex")
    c.ok(r.ran() == "sheet_machine_rename 21 rex" and r.says("title") == "狀態機 · rex" and "when in rex angry" in r.ed.sheet_text and "boss" not in r.ed.sheet_text, "a machine's new name reaches the events: " + r.ran() + " " + r.says("note"))
    r.line("undo")
    c.ok(r.ed.sheet_text == SHEET, "one step back")
    var before = len(r.journal.lines)
    r.press("sheet_remove " + head)
    c.ok(len(r.journal.lines) == before and r.says("view") == "block" and r.says("title") == "狀態機 · boss" and r.says("note") == "正被 事件 3 使用", "a machine an event asks for stays, on its page, and the page says which event: " + r.says("note"))
    r.line("sheet_replace 15 when tick_mod 9")
    r.press("sheet_remove " + head)
    c.ok(r.ran() == "sheet_delete 21 9" and r.says("view") == "list" and r.says("note") == "", "without that line it goes: " + r.ran())
    r.page.open(LineDoc.dialogue, r.ed)
    head = r.id(6)
    r.press("sheet_head " + head)
    r.press("sheet_title " + head + " === sold")
    c.ok(r.ran() == "dialogue_section_rename 6 sold" and r.says("title") == "對話 · sold" and "gold += -10 -> sold\n" in r.ed.dialogue_text and "bought" not in r.ed.dialogue_text, "a section's new name reaches the choices: " + r.ran() + " " + r.says("note"))
    r.press("sheet_title " + head + " === greet")
    c.ok(r.says("note") == "已經有對話 greet" and r.says("title") == "對話 · sold", "a name there is already is refused: " + r.says("note"))
    r.press("sheet_remove " + head)
    c.ok(r.ran() == "dialogue_section_delete 6" and r.says("view") == "list" and "gold += -10 -> END\n" in r.ed.dialogue_text and "sold" not in r.ed.dialogue_text, "deleted, what led to it ends the talk: " + r.ran() + " " + r.says("note"))
    r.line("undo")
    r.line("undo")
    c.ok(r.ed.dialogue_text == TALK, "a step back each")
    # spaces
    r.line("dialogue_replace 2 merchant: a  b   c")
    c.ok("merchant: a  b   c\n" in r.ed.dialogue_text, "two spaces stay two")
    r.line("dialogue_insert 3   hero:  x  y  ")
    c.ok("\nhero:  x  y\n" in r.ed.dialogue_text, "around the text they go")
    r.line("sheet_replace 5  when   touching @1  @2")
    c.ok(r.journal.refused == 1 and "when   touching @1  @2\n" in r.ed.sheet_text, "an event's line takes them as well")
    var again = demo()
    apply_scene_text(again, scene_text_of(r.ed))
    c.ok(again.sheet_text == r.ed.sheet_text and again.dialogue_text == r.ed.dialogue_text, "and the scene file gives both texts back as they are")


def main() raises:
    var c = Check()
    ids_module(c)
    list_module(c)
    block_module(c)
    machine_module(c)
    numbers_module(c)
    play_module(c)
    kept_module(c)
    cost_module(c)
    names_module(c)
    print("editor_sheet_page:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_sheet_page failed")
