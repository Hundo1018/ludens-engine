"""事件表, 狀態機 and 對話 as the page draws them (editor/web/sheet.mjs): a text of lines, said in words, without a drag
anywhere. The event sheet (game/eventsheet.mojo) is events of `when` / `do` lines and state machines; the dialogue
(game/dialogue_text.mojo) is `=== sections` of lines, `*` choices and `->` / `~` steps. The words: editor/sheet_words.mojo;
the lines: editor/sheet_edit.mojo; the commands: editor/builtin_sheet.mojo, editor/builtin_dialogue.mojo.

`SheetPage.json` is what the page gets:

- `view`: `list` (every event, machine or section), `block` (one of them: `id`, `raw` its first line), `pick` (the states
  a new transition can go from or to: `names`) or `add` (the lines it can add: `adds`, `[line, words, icon, note]`);
- `list`: the rows near what is on screen (`RowWindow`). In the list a row is `[id, conditions, actions, dot]` for an
  event (the last of more than EVENT_LINES is how many more there are), `[id, name, note, dot]` for a machine or a section,
  and `[name, words]` for a variable while playing; `sizes` has a digit for each event, how many lines it takes, 0 for the
  others. In a block it is `[id, words, icon, note, dot]` for a line, under `groups`;
- `open`: the line whose parts show, `parts` of `[label, typed, text, shown]`; `state`: the same for the state chosen on
  the `board` of a machine, whose `links` are `[from, to, back]`;
- `now`: what changes while playing, the values of the variables, the state a machine is in, the transition it took;
- `v`: goes up when anything but `now` changed; `opens`, `enters`: when the list, or a block, starts at its top again.

A line is named by its number (editor/line_ids.mojo), never by its place: `press sheet_line 17` means the same line
whatever was added above it since, and nothing once it is gone. `press` runs its command at once, so what the page
reads after it is the result."""
from editor.command import Standard
from editor.journal import Journal
from editor.json_out import json_bool, json_text
from editor.line_fields import LineFieldKind, line_fields, next_op, with_field
from editor.line_ids import LineIds
from editor.lists import RowWindow, body_kind, body_name
from editor.reasons import NOTE_FRAMES, reason
from editor.sheet_edit import (
    dialogue_templates, event_span, is_header, is_machine, is_section, machine_name, machine_states, machine_user, next_event_id, next_machine_name,
    next_section_name, next_state_name, section_name, section_span, sheet_templates, state_insert_at, state_name,
)
from editor.sheet_words import (
    dialogue_words, event_actions, event_conditions, event_name, event_rows, go_when, line_icon, line_kind, line_words, op_text, template_name,
)
from editor.state import Editor
from embed.scene_io import BodyKind
from embed.world import EmbedWorld

comptime EVENT_LINES = 5  # the most conditions, or actions, of an event the list shows
comptime FLASH_FRAMES = 30  # how long the transition a machine took stays lit, in play frames
comptime GAP = "\x01"  # the space of a name inside a line: the line's words can still be told apart


enum LineDoc(Equatable, ImplicitlyCopyable, Writable):
    """Which text the page edits."""

    case sheet  # the event sheet (`sheet_*` commands)
    case dialogue  # the dialogue (`dialogue_*` commands)

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .sheet:
                return 0
            case .dialogue:
                return 1


enum SheetMode(Equatable, ImplicitlyCopyable, Writable):
    """The page's view."""

    case list  # every event, machine or section, a row each
    case event  # one of them, its lines
    case add  # which line to add to it
    case pick  # a new transition of a state machine: its from state, then its to state

    def code(self) -> Int:
        """The number `state()` prints (scripts/editor_web_check.mjs reads it)."""
        match self:
            case .list:
                return 0
            case .event:
                return 1
            case .add:
                return 2
            case .pick:
                return 3

    def word(self) -> String:
        """What the page calls it."""
        match self:
            case .list:
                return "list"
            case .event:
                return "block"
            case .add:
                return "add"
            case .pick:
                return "pick"


def short_name(name: String) -> String:
    """A name in a line of a sheet: one of more than 12 characters keeps its start and its end, where the numbers are, so that
    the rest of the line stays in sight."""
    var cs = List[Codepoint]()
    for c in name.codepoints():
        cs.append(c)
    if len(cs) <= 12:
        return name
    var out = String()
    for i in range(8):
        out += String(cs[i])
    out += "…"
    for i in range(len(cs) - 3, len(cs)):
        out += String(cs[i])
    return out^


def _cut(text: String, n: Int) -> List[String]:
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


def _whole(text: String) -> Int:
    try:
        return Int(text)
    except:
        return -1


def _texts(words: List[String]) -> String:
    """At most EVENT_LINES of them; past that the last is the number of those left out."""
    var n = len(words)
    var shown = n if n <= EVENT_LINES else EVENT_LINES - 1
    var out = String("[")
    for i in range(shown):
        out += ("," if i > 0 else "") + json_text(words[i].replace(GAP, " "))
    if shown < n:
        out += "," + String(n - shown)
    return out + "]"


def _title_name(line: String) -> String:
    """What a block's title is when it is typed in: the machine's or the section's name, the event's number."""
    if is_machine(line):
        return machine_name(line)
    if is_section(line):
        return section_name(line)
    return _cut(_cut(line, 1)[1], 1)[0]


def _title_line(line: String, typed: String) -> String:
    """The command for `typed` as the title of the block that begins with `line`, `#` for the line's number; nothing when it
    changes nothing. A name, or the whole line for who knows the text's grammar (`event 9 once`): only so can an event's `once`
    or `parent` be changed, else they stay."""
    var new = String(typed.strip())
    if new.byte_length() == 0 or new == line or new == _title_name(line):
        return String()
    if is_machine(line):
        return "sheet_machine_rename # " + (machine_name(new) if new.startswith("machine ") and new == "machine " + machine_name(new) else new)
    if is_section(line):
        return "dialogue_section_rename # " + (section_name(new) if is_section(new) else new)
    if new.startswith("event "):
        return "sheet_replace # " + new
    var rest = _cut(_cut(line, 1)[1], 1)[1]
    return "sheet_replace # event " + new + (" " + rest if rest.byte_length() > 0 and " " not in new else String())


struct SheetPage(Movable):
    """Which text is up, which view of it, and what of it is open."""
    var doc: LineDoc
    var mode: SheetMode
    var ids: LineIds
    var head: Int  # the number of the open block's first line, 0 in the list
    var at: Int  # and that line's place
    var line: Int  # the number of the line whose parts show, 0 none
    var chosen: Int  # and of the state chosen on a machine's board
    var adds: Int  # what SheetMode.add lists: 0 conditions / lines, 1 actions / choices, 2 steps (dialogue), 3 a transition's condition
    var go_from: String  # a new transition: the states picked so far
    var go_to: String
    var note: String  # why the last command was refused
    var note_age: Int  # for how many frames it is up
    var opens: Int
    var enters: Int
    var blocks: RowWindow  # the list
    var rows: RowWindow  # an open block's lines
    var stale: Bool  # `made` is not what the page should get
    var _toast: String
    var _heads: List[Int]  # the place of every block's first line
    var _sizes: String
    var _bodies: List[Int64]  # what `@<i>` means, and each one's shape
    var _kinds: List[BodyKind]
    var _own: Dict[Int64, String]  # the names that were given, as of `Editor.names_seen`
    var _names_seen: Int
    var _edits: Int  # `ed.edits` when they were read, -1: read them again
    var _breaks: List[String]
    var _playing: Bool
    var _version: Int
    var _made: String  # the JSON up to `now`

    def __init__(out self):
        self.doc = LineDoc.sheet
        self.mode = SheetMode.list
        self.ids = LineIds()
        self.head = 0
        self.at = -1
        self.line = 0
        self.chosen = 0
        self.adds = 0
        self.go_from = String()
        self.go_to = String()
        self.note = String()
        self.note_age = 0
        self.opens = 0
        self.enters = 0
        self.blocks = RowWindow()
        self.rows = RowWindow()
        self.stale = True
        self._toast = String()
        self._heads = List[Int]()
        self._sizes = String()
        self._bodies = List[Int64]()
        self._kinds = List[BodyKind]()
        self._own = Dict[Int64, String]()
        self._names_seen = -1
        self._edits = -1
        self._breaks = List[String]()
        self._playing = False
        self._version = 0
        self._made = String()

    # ---- what is up

    def open(mut self, doc: LineDoc, ed: Editor):
        """The list of `doc`, from its top."""
        self.doc = doc
        self._show(SheetMode.list)
        self.note = String()
        self.opens += 1
        self.blocks.first = 0
        self._edits = -1
        self.refresh(ed)

    def _show(mut self, mode: SheetMode):
        self.mode = mode
        self.stale = True
        if mode == SheetMode.list:
            self.head = 0
            self.at = -1
        if mode == SheetMode.list or mode == SheetMode.event:
            self.line = 0
            self.go_from = String()
            self.go_to = String()

    def _forget(mut self, now: Bool):
        """A tap: the reason goes when it has been up long enough to be read, or `now`. The tap that leaves a field comes right
        after what the field said."""
        if self.note.byte_length() > 0 and (now or self.note_age > NOTE_FRAMES):
            self.note = String()
            self.stale = True

    def refresh(mut self, ed: Editor):
        """Every frame while the page is up: follows the text, and what else its words depend on."""
        self.note_age += 1
        var dlg = self.doc == LineDoc.dialogue
        if self.ids.follow(ed.dialogue_text if dlg else ed.sheet_text):
            self.stale = True
            self._find_blocks()
            if self.mode != SheetMode.list:
                self.at = self.ids.place(self.head)
                if self.at < 0 or not self._is_head(self.at):
                    self._show(SheetMode.list)
            if self.line > 0 and self.ids.place(self.line) < 0:
                self.line = 0
            var state = self.ids.place(self.chosen) if self.chosen > 0 else -1
            if state < 0 or state_name(self.ids.lines[state]).byte_length() == 0:
                self.chosen = 0
        if ed.playing != self._playing:
            self._playing = ed.playing
            self.stale = True
            if not ed.playing:
                self._edits = -1
        if not ed.playing and ed.edits != self._edits:
            self._edits = ed.edits
            if not dlg and "@" in self.ids.text and self._take_bodies(ed):
                self.stale = True
        if ed.breaks != self._breaks:
            self._breaks = ed.breaks.copy()
            self.stale = True

    def _is_head(self, at: Int) -> Bool:
        return is_section(self.ids.lines[at]) if self.doc == LineDoc.dialogue else is_header(self.ids.lines[at])

    def _span_of(self, at: Int) -> Int:
        """How many lines the block at `at` has, its first one counted."""
        return section_span(self.ids.lines, at) if self.doc == LineDoc.dialogue else event_span(self.ids.lines, at)

    def _find_blocks(mut self):
        self._heads = List[Int]()
        self._sizes = String()
        for i in range(len(self.ids.lines)):
            if self._is_head(i):
                self._heads.append(i)
                if self.doc == LineDoc.sheet:
                    self._sizes += "0" if is_machine(self.ids.lines[i]) else String(min(event_rows(self.ids.lines, i, self._span_of(i)), EVENT_LINES))

    def on_machine(self) -> Bool:
        """A state machine's page is up, or one that adds to it."""
        return self.mode != SheetMode.list and self.doc == LineDoc.sheet and is_machine(self.ids.lines[self.at])

    def has_button(self) -> Bool:
        """The page has a button beside 關閉: 中斷點 of an event, 動作 of a dialogue."""
        return self.mode == SheetMode.event and not self.on_machine()

    def title(self) -> String:
        var dlg = self.doc == LineDoc.dialogue
        match self.mode:
            case .list:
                return "對話" if dlg else "事件表"
            case .event:
                if dlg:
                    return "對話 · " + section_name(self.ids.lines[self.at])
                return line_words(self.ids.lines[self.at]) if self.on_machine() else event_name(self.ids.lines[self.at])
            case .pick:
                return "新增轉換 · " + ("從" if self.go_from.byte_length() == 0 else self.go_from + " →")
            case .add:
                if self.adds == 3:
                    return "新增轉換 · " + self.go_from + " → " + self.go_to
                if dlg:
                    return "新增台詞" if self.adds == 0 else ("新增選項" if self.adds == 1 else "新增動作")
                return "新增條件" if self.adds == 0 else "新增動作"

    def cmd(self) -> String:
        """What this text's commands begin with."""
        return "dialogue" if self.doc == LineDoc.dialogue else "sheet"

    # ---- bodies by name

    def _take_bodies(mut self, ed: Editor) -> Bool:
        """Reads what `@<i>` means now; False when it means what it did."""
        var hs = ed.world.bodies()
        var kinds = List[BodyKind](capacity=len(hs))
        var same = len(hs) == len(self._bodies) and self._names_seen == ed.names_seen
        for i in range(len(hs)):
            kinds.append(body_kind(ed.world, hs[i]))
            same = same and hs[i] == self._bodies[i] and kinds[i] == self._kinds[i]
        if not same:
            self._own = ed.names.names.copy()
            self._names_seen = ed.names_seen
        self._bodies = hs^
        self._kinds = kinds^
        return not same

    def play_began(mut self, ed: Editor):
        """Call when play starts, before its first tick: until it stops `@<i>` is the body that is i-th now, as it is for the
        events themselves, also after one of them removed or made bodies."""
        _ = self._take_bodies(ed)

    def named(self, line: String) -> String:
        """`line` with its body references (`@3`, the fourth body) as the names the lists show, their space a GAP."""
        if "@" not in line:
            return line
        var out = String()
        for w in line.split(" "):
            if out.byte_length() > 0:
                out += " "
            var i = _whole(String(w[byte=1:])) if w.startswith("@") and w != "@-1" else -1
            if i >= 0 and i < len(self._bodies):
                var own = self._own.get(self._bodies[i])
                out += (short_name(own.value()) if own else body_name(self._kinds[i], self._bodies[i])).replace(" ", GAP)
            elif i >= 0 or w == "@-1":
                out += "已刪除"
            else:
                out += w
        return out^

    def said(self, line: String) -> String:
        """A line of the event sheet as people read it, bodies by their names."""
        return line_words(self.named(line)).replace(GAP, " ")

    # ---- what a tap does

    def take_toast(mut self) -> String:
        """What the editor should say over the scene about the last tap, once."""
        var out = self._toast
        self._toast = String()
        return out^

    def view(mut self, which: String, first: Int, rows: Int) raises:
        """The page needs `rows` rows from `first` of the list (`blocks`) or of the open block (`lines`)."""
        if which == "blocks":
            self.blocks.view(first, rows)
        elif which == "lines":
            self.rows.view(first, rows)
        else:
            raise Error("view: no list `" + which + "`")
        self.stale = True

    def _ask(mut self, line: String, mut ed: Editor, mut journal: Journal, keep: Bool = False) raises -> Bool:
        """Runs a command; False when it was refused, and `note` says why. The open line shuts, but for `keep`."""
        if not keep:
            self.line = 0
        var ok = journal.run[Standard](ed, line)
        self.note_age = 0
        self.note = String() if ok else reason(ed.messages[len(ed.messages) - 1])
        self.refresh(ed)
        return ok

    def _enter(mut self, at: Int):
        """Opens the block whose first line is at `at`, from its top."""
        self._show(SheetMode.event)
        self.head = self.ids.ids[at]
        self.at = at
        self.chosen = 0
        self.enters += 1
        self.rows.first = 0

    def _leave(mut self):
        """Back to the list, where the block one comes from is in sight."""
        for i in range(len(self._heads)):
            if self._heads[i] == self.at:
                self.blocks.go(i)
        self._show(SheetMode.list)

    def show_line(mut self, line: Int, ed: Editor):
        """Opens the block that line `line` of the text is in, with the line in sight."""
        self.refresh(ed)
        var at = line
        while at >= 0 and at < len(self.ids.lines) and not self._is_head(at):
            at -= 1
        if at < 0 or at >= len(self.ids.lines):
            return
        if self.mode != SheetMode.event or self.at != at:
            self._enter(at)
        var rows = self._line_rows()
        for i in range(len(rows)):
            if rows[i] == line:
                self.rows.go(i)
        self.stale = True

    def _line_at(self, id: String) -> Int:
        """The place of the open block's line with this number, -1 when there is none (any more)."""
        if self.mode != SheetMode.event:
            return -1
        var at = self.ids.place(_whole(id))
        return at if at >= self.at and at < self.at + self._span_of(self.at) else -1

    def _machine(self) -> String:
        return machine_name(self.ids.lines[self.at]) if self.doc == LineDoc.sheet else String()

    def press(mut self, id: String, mut ed: Editor, mut journal: Journal) raises -> String:
        """A tap on something of the page: `sheet_<what> [<number or name> [...]]`. Gives what it did, for the log of taps;
        nothing when it did nothing: the line went away, the view is another one, or play does not allow it."""
        self.refresh(ed)
        self.stale = True
        self._forget(id == "sheet_quiet")
        var w = _cut(id, 2)
        var rest = _cut(id, 1)[1]
        var cmd = self.cmd()
        if w[0] == "sheet_head":
            var at = self.ids.place(_whole(w[1]))
            if self.mode != SheetMode.list or at < 0 or not self._is_head(at):
                return String()
            self._enter(at)
            return cmd + " open " + String(at)
        if w[0] == "sheet_watch":
            if self.mode != SheetMode.list or not ed.playing:
                return String()
            _ = self._ask("sheet_watch " + rest, ed, journal)
            return "sheet watch " + rest
        if w[0] == "sheet_pick":
            return self._pick(rest)
        if w[0] == "sheet_add":
            return self._add(rest, ed, journal)
        if w[0] == "sheet_step":
            if self.mode == SheetMode.event and self.doc == LineDoc.dialogue and not ed.playing:
                self.adds = 2
                self._show(SheetMode.add)
            return String()
        var at = self._line_at(w[1])
        if at < 0:
            return String()
        var line = self.ids.lines[at].copy()
        if w[0] == "sheet_break" and self.doc == LineDoc.sheet and (at == self.at or line.startswith("go ")):
            _ = self._ask("sheet_break " + String(at), ed, journal)
            return "sheet break " + String(at)
        if w[0] == "sheet_line" and at != self.at:
            return self._toggle(at, ed.playing)
        if ed.playing:
            return String()
        if w[0] == "sheet_part" and at != self.at:
            return self._part(at, _whole(w[2]), ed, journal)
        if w[0] == "sheet_text" and at != self.at:
            var part = _cut(w[2], 1)
            return self._set(at, _whole(part[0]), part[1], ed, journal)
        if w[0] == "sheet_title" and at == self.at:
            var ask = _title_line(line, w[2])
            if ask.byte_length() == 0:
                return String()
            var parts = _cut(ask, 2)
            _ = self._ask(parts[0] + " " + String(at) + " " + parts[2], ed, journal)
            return cmd + " text " + String(at)
        if w[0] == "sheet_delete" and at != self.at:
            var state = line.startswith("state ")
            if state and self._in_use(at):
                return String()
            _ = self._ask(("sheet_state_delete " if state else cmd + "_delete ") + String(at), ed, journal)
            return cmd + (" state delete" if state else " line delete")
        if w[0] == "sheet_remove" and at == self.at:
            if self.on_machine() and self._in_use(at):
                return String()
            var span = " " + String(self._span_of(at))
            self._leave()
            _ = self._ask(("dialogue_section_delete " + String(at)) if is_section(line) else "sheet_delete " + String(at) + span, ed, journal)
            return cmd + " delete block"
        return String()

    def _in_use(mut self, at: Int) -> Bool:
        """A line elsewhere names the machine or state at `at`, so it cannot go; `note` says which block that line is in."""
        guard case .some(user) = machine_user(self.ids.lines, at) else:
            return False
        var head = user
        while head > 0 and not self._is_head(head):
            head -= 1
        self.note_age = 0
        self.note = "正被 " + (line_words(self.ids.lines[head]) if is_machine(self.ids.lines[head]) else event_name(self.ids.lines[head])) + " 使用"
        return True

    def _toggle(mut self, at: Int, playing: Bool) -> String:
        """A tap on a line opens it, another shuts it. A state is chosen beside an open transition, which the tap shuts."""
        var id = self.ids.ids[at]
        var was: Bool
        if self.ids.lines[at].startswith("state "):
            if playing:
                return String()
            was = self.chosen == id and self.line == 0
            self.chosen = 0 if was else id
            self.line = 0
        else:
            if playing and not self.ids.lines[at].startswith("go "):
                return String()
            was = self.line == id
            self.line = 0 if was else id
        return self.cmd() + (" close " if was else " open line ") + String(at)

    def _set(mut self, at: Int, j: Int, text: String, mut ed: Editor, mut journal: Journal) raises -> String:
        """One part of a line, as one command. The line stays open: its other parts are often next."""
        ref line = self.ids.lines[at]
        var fs = line_fields(line, self._machine())
        if j < 0 or j >= len(fs) or (text.byte_length() == 0 and fs[j].mark.byte_length() == 0):
            return String()
        var new = with_field(line, fs[j], text)
        if new == line:
            return String()
        var ask = self.cmd() + "_replace " + String(at) + " " + new
        if fs[j].kind == LineFieldKind.name:
            ask = "sheet_state_rename " + String(at) + " " + text  # its transitions follow the name
        _ = self._ask(ask, ed, journal, keep=True)
        return self.cmd() + " field " + String(at) + " " + String(j)

    def _part(mut self, at: Int, j: Int, mut ed: Editor, mut journal: Journal) raises -> String:
        """A tap on a part that is not typed: a comparison and a state take the next one, a body the selected one."""
        var fs = line_fields(self.ids.lines[at], self._machine())
        if j < 0 or j >= len(fs):
            return String()
        var now = fs[j].text(self.ids.lines[at])
        match fs[j].kind:
            case .op:
                return self._set(at, j, next_op(now), ed, journal)
            case .state:
                for h in self._heads:
                    if is_machine(self.ids.lines[h]) and machine_name(self.ids.lines[h]) == fs[j].of:
                        var names = machine_states(self.ids.lines, h)
                        for i in range(len(names)):
                            if names[i] == now:
                                return self._set(at, j, names[(i + 1) % len(names)], ed, journal)
                return String()
            case .body:
                if len(ed.selection) == 1:
                    var hs = ed.world.bodies()
                    for i in range(len(hs)):
                        if hs[i] == ed.selection[0]:
                            return self._set(at, j, "@" + String(i), ed, journal)
                self._toast = "先選取一個物件"
                return String()
            case _:
                return String()

    def _pick(mut self, name: String) -> String:
        if self.mode != SheetMode.pick or name not in self._names():
            return String()
        if self.go_from.byte_length() == 0:
            self.go_from = name
        else:
            self.go_to = name
            self.adds = 3
            self._show(SheetMode.add)
        return "sheet pick " + name

    def _templates(self) -> List[String]:
        return dialogue_templates(self.adds) if self.doc == LineDoc.dialogue else sheet_templates(self.adds != 1)

    def _add(mut self, line: String, mut ed: Editor, mut journal: Journal) raises -> String:
        """One of the lines offered goes to the end of the block, and the page there."""
        if self.mode != SheetMode.add or line not in self._templates():
            return String()
        var text = line
        if self.adds == 3:
            text = "go " + self.go_from + " " + self.go_to + " when " + line
        elif self.doc == LineDoc.sheet:
            text = ("when " if self.adds == 0 else "do ") + line
        var ask = self.cmd() + "_insert " + String(self.at + self._span_of(self.at)) + " " + text
        self._show(SheetMode.event)
        if self._ask(ask, ed, journal):
            self.rows.go(len(self._line_rows()) - 1)
        return self.cmd() + " add " + line

    def back(mut self) -> Bool:
        """A view up; False from the list, where the page shuts."""
        if self.mode == SheetMode.list:
            return False
        self.stale = True
        if self.mode == SheetMode.event:
            self._leave()
        else:
            self._show(SheetMode.event)
        return True

    def rail(mut self, i: Int, mut ed: Editor, mut journal: Journal) raises -> String:
        """One of the page's tools at the left edge: 0 goes back a view (from the list the caller shuts the page), 1 and 2
        add what the view has: an event or a machine, a line, a state or a transition."""
        self.refresh(ed)
        self.stale = True
        if i == 0:
            var inner = self.mode != SheetMode.event
            return self.cmd() + " back" if self.back() and inner else String()
        if ed.playing:
            return String()
        ref lines = self.ids.lines
        if self.mode == SheetMode.list:
            var at = len(lines)
            var line = "=== " + next_section_name(lines) if self.doc == LineDoc.dialogue else "event " + String(next_event_id(lines))
            if i == 2:
                line = "machine " + next_machine_name(lines)
            if self._ask(self.cmd() + "_insert " + String(at) + " " + line, ed, journal):
                self._enter(at)
            return self.cmd() + (" add head" if i == 1 else " add machine")
        if self.mode == SheetMode.event and self.on_machine():
            if i == 1:
                _ = self._ask("sheet_insert " + String(state_insert_at(lines, self.at)) + " state " + next_state_name(lines, self.at), ed, journal)
            else:
                self._show(SheetMode.pick)
        elif self.mode == SheetMode.event:
            self.adds = i - 1
            self._show(SheetMode.add)
        return String()

    # ---- what the page gets

    def _line_rows(self) -> List[Int]:
        """The places of the open block's lines that are rows: all but its first and, in a machine, its states."""
        var out = List[Int]()
        var machine = self.on_machine()
        for i in range(self.at + 1, self.at + self._span_of(self.at)):
            if not machine or not self.ids.lines[i].startswith("state "):
                out.append(i)
        return out^

    def _names(self) -> List[String]:
        """The states a new transition can go from; or to: the others."""
        var out = List[String]()
        for n in machine_states(self.ids.lines, self.at):
            if n != self.go_from:
                out.append(n)
        return out^

    def _vars(self, ed: Editor) -> Int:
        """How many variables the list shows under the events: all of them while playing."""
        return len(ed.play_sheet.var_names) if ed.playing and ed.play_sheet_on and self.doc == LineDoc.sheet else 0

    def json(mut self, ed: Editor) -> String:
        """The page. Call `refresh` first."""
        if self.stale:
            self._version += 1
            self._made = self._make(ed)
            self.stale = False
        return '{"v":' + String(self._version) + self._made + ',"now":' + self._now(ed) + "}"

    def _make(self, ed: Editor) -> String:
        var block = self.mode == SheetMode.event
        var machine = self.on_machine()
        var dlg = self.doc == LineDoc.dialogue
        var out = ',"doc":"' + self.cmd() + '","view":"' + self.mode.word() + '","opens":' + String(self.opens) + ',"enters":' + String(self.enters)
        out += ',"title":' + json_text(self.title()) + ',"name":' + (json_text(_title_name(self.ids.lines[self.at])) if block else String("null"))
        out += ',"id":' + String(self.head) + ',"note":' + json_text(self.note)
        out += ',"head":"' + (("step" if dlg else "break") if self.has_button() else "") + '","on":' + json_bool(block and self.ids.lines[self.at] in ed.breaks)
        var none = String()
        var remove = String()
        if self.mode == SheetMode.list and len(self._heads) + self._vars(ed) == 0:
            none = "沒有對話" if dlg else "沒有事件"
        elif block:
            remove = "刪除狀態機" if machine else ("刪除對話" if dlg else "刪除事件")
            if machine and len(machine_states(self.ids.lines, self.at)) == 0:
                none = "沒有狀態"
            elif self._span_of(self.at) == 1:
                none = "沒有內容"
        out += ',"none":"' + none + '","remove":"' + remove + '","list":'
        if self.mode == SheetMode.list:
            out += self._list(ed)
        elif block:
            out += self._block(ed)
        else:
            out += "null"
        if not block:
            out += ',"open":null,"state":null,"board":null'
        out += ',"names":'
        if self.mode == SheetMode.pick:
            var names = self._names()
            for i in range(len(names)):
                out += ("," if i > 0 else "[") + json_text(names[i])
            out += "]" if len(names) > 0 else "[]"
        else:
            out += "null"
        out += ',"adds":'
        if self.mode == SheetMode.add:
            var ts = self._templates()
            for i in range(len(ts)):
                var words = dialogue_words(ts[i]) if dlg else (template_name(ts[i]), String())
                out += ("," if i > 0 else "[") + "[" + json_text(ts[i]) + "," + json_text(words[0])
                out += ',"' + ("list" if dlg and self.adds == 1 else line_icon(ts[i])) + '",' + json_text(words[1]) + "]"
            out += "]"
        else:
            out += "null"
        return out^

    def _list(self, ed: Editor) -> String:
        """Every event, machine or section, then while playing the variables."""
        var n = len(self._heads)
        var count = n + self._vars(ed)
        var start = self.blocks.start(count)
        var out = "{" + self.blocks.json(count) + ',"sizes":"' + self._sizes + '","groups":[],"rows":['
        for i in range(start, min(start + self.blocks.rows, count)):
            if i > start:
                out += ","
            if i < n:
                out += self._block_row(ed, self._heads[i])
            else:
                var name = ed.play_sheet.var_names[i - n]
                out += "[" + json_text(name) + "," + json_text("變數 " + name) + "]"
        return out + "]}"

    def _block_row(self, ed: Editor, at: Int) -> String:
        ref lines = self.ids.lines
        var n = self._span_of(at)
        var dot = False
        for i in range(at, at + n):
            dot = dot or lines[i] in ed.breaks
        var out = "[" + String(self.ids.ids[at]) + ","
        if self.doc == LineDoc.dialogue:
            var note = String()
            for i in range(at + 1, at + n):  # the first line someone says, else the first line
                if not lines[i].startswith("*") and lines[i].find(":").or_else(0) > 0:
                    note = dialogue_words(lines[i])[0]
                    break
            if note.byte_length() == 0:
                note = dialogue_words(lines[at + 1])[0] if n > 1 else String("沒有台詞")
            out += json_text(section_name(lines[at])) + "," + json_text(note)
        elif is_machine(lines[at]):
            var states = len(machine_states(lines, at))
            out += json_text(line_words(lines[at])) + "," + json_text(String(states) + " 狀態 " + String(n - 1 - states) + " 轉換")
        else:
            var block = List[String]()
            for i in range(at, at + n):
                block.append(self.named(lines[i]))
            out += _texts(event_conditions(block)) + "," + _texts(event_actions(block))
        return out + (",1]" if dot else ",0]")

    def _block(self, ed: Editor) -> String:
        """One event, machine or section: its lines, then `open`, `state` and `board`."""
        ref lines = self.ids.lines
        var machine = self.on_machine()
        var dlg = self.doc == LineDoc.dialogue
        var rows = self._line_rows()
        var count = len(rows)
        var start = self.rows.start(count)
        var out = "{" + self.rows.json(count) + ',"sizes":"","groups":['
        if machine and count > 0:
            out += '["轉換",' + String(count) + "]"
        elif not dlg:
            var from_ = 0
            for i in range(1, count + 1):
                if i == count or lines[rows[i]].startswith("do ") != lines[rows[from_]].startswith("do "):
                    out += ("," if from_ > 0 else "") + '["' + ("動作" if lines[rows[from_]].startswith("do ") else "條件") + '",' + String(i - from_) + "]"
                    from_ = i
        out += '],"rows":['
        for i in range(start, min(start + self.rows.rows, count)):
            ref line = lines[rows[i]]
            var words: String
            var icon = String()
            var note = String()
            if dlg:
                var w = dialogue_words(line)
                words = w[0]
                note = w[1]
                icon = "list" if line.startswith("*") else ""
            elif machine:
                var w = List(line.split())
                words = String(w[1]) + " → " + String(w[2]) if len(w) > 2 else line
                note = go_when(self.named(line)).replace(GAP, " ")
            else:
                words = self.said(line)
                icon = line_icon(line)
            out += ("," if i > start else "") + "[" + String(self.ids.ids[rows[i]]) + "," + json_text(words) + ',"' + icon + '",' + json_text(note)
            out += ",1]" if line.startswith("go ") and line in ed.breaks else ",0]"
        out += ']},"open":'
        var open = String("null")
        if self.line > 0:
            var at = self.ids.place(self.line)
            for i in range(count):
                if rows[i] == at and (not ed.playing or lines[at].startswith("go ")):
                    open = self._line(ed, at, i)
        out += open + ',"state":'
        if not machine:
            return out + 'null,"board":null'
        var names = machine_states(lines, self.at)
        var place = Dict[String, Int]()
        var chosen = -1
        var state = String("null")
        var board = String()
        var n = 0
        for i in range(self.at + 1, self.at + self._span_of(self.at)):
            if lines[i].startswith("state "):
                if self.ids.ids[i] == self.chosen:
                    chosen = n
                    if not ed.playing:
                        state = self._line(ed, i, n)
                board += ("," if n > 0 else "") + "[" + String(self.ids.ids[i]) + "," + json_text(names[n]) + "]"
                place[names[n]] = n
                n += 1
        out += state + ',"board":{"chosen":' + String(chosen) + ',"states":[' + board + '],"links":['
        var seen = List[Bool](length=n * n, fill=False)
        for i in range(count):
            var w = List(lines[rows[i]].split())
            var a = place.get(String(w[1]), -1) if len(w) > 2 else -1
            var b = place.get(String(w[2]), -1) if len(w) > 2 else -1
            var back = a >= 0 and b >= 0 and seen[b * n + a]
            if a >= 0 and b >= 0:
                seen[a * n + b] = True
            out += ("," if i > 0 else "") + "[" + String(a) + "," + String(b) + (",1]" if back else ",0]")
        return out + "]}"

    def _line(self, ed: Editor, at: Int, row: Int) -> String:
        """An open line, or a chosen state: its parts and its buttons. While playing only its breakpoint is left."""
        ref line = self.ids.lines[at]
        var out = '{"id":' + String(self.ids.ids[at]) + ',"row":' + String(row) + ',"says":' + json_text(line_kind(line)) + ',"parts":['
        if not ed.playing:
            var fs = line_fields(line, self._machine())
            for j in range(len(fs)):
                var text = fs[j].text(line)
                var typed = True
                var shown = text
                match fs[j].kind:
                    case .op:
                        typed = False
                        shown = op_text(text)
                    case .state:
                        typed = False
                    case .body:
                        typed = False
                        shown = self.named(text).replace(GAP, " ")
                    case _:
                        if self.doc == LineDoc.sheet:
                            shown = self.named(text).replace(GAP, " ")
                if text.byte_length() == 0:
                    shown = "不限" if j == 1 else "沒有"
                out += ("," if j > 0 else "") + "[" + json_text(fs[j].label) + (",1," if typed else ",0,") + json_text(text) + "," + json_text(shown) + "]"
        out += '],"break":' + (json_bool(line in ed.breaks) if line.startswith("go ") else String("null"))
        return out + ',"remove":"' + ("" if ed.playing else ("刪除狀態" if line.startswith("state ") else "刪除")) + '"}'

    def now_rows(self, ed: Editor) -> Tuple[Int, Int]:
        """On a machine's page while playing: the places of the state it is in and of the transition it took in the last
        FLASH_FRAMES frames; -1 without."""
        var state = -1
        var went = -1
        if self.mode == SheetMode.event and ed.playing and ed.play_sheet_on and self.on_machine():
            if case .some(mi) = ed.play_sheet.machine(self._machine()):
                ref m = ed.play_sheet.machines[mi]
                var name = m.state()
                var rows = self._line_rows()
                for i in range(self.at + 1, self.at + self._span_of(self.at)):
                    if state_name(self.ids.lines[i]) == name:
                        state = i
                if m.changed_tick >= 0 and ed.play_sheet.tick - 1 - m.changed_tick < FLASH_FRAMES:
                    if case .some(g) = m.last_go:
                        if g < len(rows):
                            went = rows[g]
        return (state, went)

    def _now(self, ed: Editor) -> String:
        """What changes while playing without an edit."""
        if not ed.playing or not ed.play_sheet_on or self.doc == LineDoc.dialogue:
            return "null"
        if self.mode == SheetMode.event and self.on_machine():
            var at = self.now_rows(ed)
            var state = -1
            var went = -1
            var n = 0  # states so far
            for i in range(self.at + 1, self.at + self._span_of(self.at)):
                var is_state = self.ids.lines[i].startswith("state ")
                if i == at[0]:
                    state = n
                if i == at[1]:
                    went = i - self.at - 1 - n
                n += 1 if is_state else 0
            return '{"state":' + String(state) + ',"went":' + String(went) + "}"
        if self.mode != SheetMode.list:
            return "null"
        var n = len(self._heads)
        var count = n + self._vars(ed)
        var start = self.blocks.start(count)
        var vars = String()
        var states = String()
        for i in range(start, min(start + self.blocks.rows, count)):
            if i >= n:
                ref name = ed.play_sheet.var_names[i - n]
                vars += ("," if vars.byte_length() > 0 else "") + "[" + json_text(String(ed.play_sheet.var_values[i - n])) + (",1]" if name in ed.watches else ",0]")
            elif is_machine(self.ids.lines[self._heads[i]]):
                if case .some(mi) = ed.play_sheet.machine(machine_name(self.ids.lines[self._heads[i]])):
                    states += ("," if states.byte_length() > 0 else "") + "[" + String(self.ids.ids[self._heads[i]]) + "," + json_text("目前 " + ed.play_sheet.machines[mi].state()) + "]"
        return '{"vars":[' + vars + '],"states":[' + states + "]}"
