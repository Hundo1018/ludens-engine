"""Event sheet editing as text (ludens-engine #24, #10; step 10c of the editor plan).

The scene's sheet is `Editor.sheet_text`: one line per `event` header, `when` condition or `do` action (game/eventsheet.mojo).
This module reads and rewrites it as a list of lines, with blank lines and comments dropped (as `sheet_to_rows` does when the
scene is written), so a line number means the same in the page, in a command and in the scene file's `sheet.<n>` row.

An event is its header line and the `when` / `do` lines after it, up to the next header: `event_span` says how many lines that
is, so deleting an event is one command. A state machine (`machine`, then `state` and `go` lines) is a block the same way. `next_event_id` is the lowest id above every id in the sheet."""
from game.sheet_vocab import ACTIONS, CONDITIONS, examples


def sheet_lines(text: String) -> List[String]:
    """The sheet's lines, stripped, without blanks and comments."""
    var out = List[String]()
    for l in text.split("\n"):
        var line = String(l.strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        out.append(line)
    return out^


def sheet_join(lines: List[String]) -> String:
    var out = String()
    for l in lines:
        out += l + "\n"
    return out^


def is_header(line: String) -> Bool:
    """An `event` or a `machine` line: the head of a block in the page's list."""
    return line.startswith("event ") or line == "event" or is_machine(line)


def is_event(line: String) -> Bool:
    return line.startswith("event ") or line == "event"


def is_machine(line: String) -> Bool:
    return line.startswith("machine ") or line == "machine"


def _w(line: String, i: Int) -> String:
    var w = List(line.split())
    return String(w[i]) if i < len(w) else String()


def machine_name(line: String) -> String:
    return _w(line, 1) if is_machine(line) else String()


def state_name(line: String) -> String:
    """The name of a `state <name>` line, or empty."""
    return _w(line, 1) if line.startswith("state ") else String()


def machine_states(lines: List[String], at: Int) -> List[String]:
    """The state names of the machine whose `machine` line is at `at`, in order."""
    var out = List[String]()
    for i in range(at + 1, at + event_span(lines, at)):
        var n = state_name(lines[i])
        if n.byte_length() > 0:
            out.append(n)
    return out^


def state_insert_at(lines: List[String], at: Int) -> Int:
    """Where a new `state` line of the machine at `at` goes: after its last state (states come before transitions)."""
    var pos = at + 1
    for i in range(at + 1, at + event_span(lines, at)):
        if lines[i].startswith("state "):
            pos = i + 1
    return pos


def next_machine_name(lines: List[String]) -> String:
    var n = 1
    while True:
        var name = "狀態機" + String(n)
        var used = False
        for l in lines:
            if machine_name(l) == name:
                used = True
        if not used:
            return name
        n += 1


def next_state_name(lines: List[String], at: Int) -> String:
    var have = machine_states(lines, at)
    var n = len(have) + 1
    while True:
        var name = "狀態" + String(n)
        var used = False
        for h in have:
            if h == name:
                used = True
        if not used:
            return name
        n += 1


def _ok_name(n: String) -> Bool:
    return n.byte_length() > 0 and " " not in n and "#" not in n and not n.startswith("@")


def rename_state(lines: List[String], at: Int, new: String) raises -> List[String]:
    """The sheet with the `state` line at `at` renamed to `new`, and every `go` of its machine and every `in` / `enter`
    naming it rewritten in the same text: one command, one undo step."""
    if at < 0 or at >= len(lines) or state_name(lines[at]).byte_length() == 0:
        raise Error("sheet_state_rename: line " + String(at) + " is not a `state` line")
    if not _ok_name(new):
        raise Error("sheet_state_rename: a state name is one word without `#` and not starting with `@`")
    var head = at
    while head >= 0 and not is_machine(lines[head]):
        head -= 1
    if head < 0:
        raise Error("sheet_state_rename: line " + String(at) + " is not inside a machine")
    var old = state_name(lines[at])
    var m = machine_name(lines[head])
    for n in machine_states(lines, head):
        if n == new and n != old:
            raise Error("sheet_state_rename: " + m + " already has a state " + new)
    var end = head + event_span(lines, head)
    var out = lines.copy()
    for i in range(len(lines)):
        var w = List(lines[i].split())
        var changed = False
        var parts = List[String]()
        for x in w:
            parts.append(String(x))
        if i > head and i < end:
            if i == at:
                parts[1] = new
                changed = True
            elif len(parts) >= 3 and parts[0] == "go":
                for k in range(1, 3):
                    if parts[k] == old:
                        parts[k] = new
                        changed = True
        # `when in m old`, `do enter m old`, and the same inside a `go ... when in m old`
        for k in range(len(parts) - 2):
            if (parts[k] == "in" or parts[k] == "enter") and parts[k + 1] == m and parts[k + 2] == old:
                parts[k + 2] = new
                changed = True
        if changed:
            var t = String()
            for k in range(len(parts)):
                if k > 0:
                    t += " "
                t += parts[k]
            out[i] = t
    return out^


def delete_state(lines: List[String], at: Int) raises -> List[String]:
    """The sheet without the `state` line at `at` and without every `go` of its machine from or to it."""
    if at < 0 or at >= len(lines) or state_name(lines[at]).byte_length() == 0:
        raise Error("sheet_state_delete: line " + String(at) + " is not a `state` line")
    var head = at
    while head >= 0 and not is_machine(lines[head]):
        head -= 1
    if head < 0:
        raise Error("sheet_state_delete: line " + String(at) + " is not inside a machine")
    var old = state_name(lines[at])
    var end = head + event_span(lines, head)
    var out = List[String]()
    for i in range(len(lines)):
        if i == at:
            continue
        if i > head and i < end and lines[i].startswith("go "):
            if _w(lines[i], 1) == old or _w(lines[i], 2) == old:
                continue
        out.append(lines[i])
    return out^


def _refers_at(line: String) -> Int:
    """Which word of a sheet line is a state machine's name, its state after it: `when in <m> <s>`, `do enter <m> <s>`, and in a
    `go`'s condition. -1 when none is."""
    if (line.startswith("when ") and _w(line, 1) == "in") or (line.startswith("do ") and _w(line, 1) == "enter"):
        return 2
    return 5 if line.startswith("go ") and _w(line, 4) == "in" else -1


def rename_machine(lines: List[String], at: Int, new: String) raises -> List[String]:
    """The sheet with the machine at `at` named `new`, there and in every line that asks for or sets its state."""
    if at < 0 or at >= len(lines) or not is_machine(lines[at]):
        raise Error("sheet_machine_rename: line " + String(at) + " is not a `machine` line")
    if not _ok_name(new):
        raise Error("sheet_machine_rename: a machine's name is one word without `#` and not starting with `@`")
    var old = machine_name(lines[at])
    var out = lines.copy()
    out[at] = "machine " + new
    for i in range(len(lines)):
        var k = _refers_at(lines[i])
        if k > 0 and _w(lines[i], k) == old:
            var t = String()
            var n = 0
            for w in lines[i].split():
                t += (" " if n > 0 else "") + (new if n == k else String(w))
                n += 1
            out[i] = t
    return out^


def machine_user(lines: List[String], at: Int) -> Optional[Int]:
    """The first line outside the machine that names it, or when `at` is one of its states that names this state. While there
    is one, the machine or the state cannot be deleted."""
    var head = at
    while head > 0 and not is_machine(lines[head]):
        head -= 1
    var state = state_name(lines[at])
    var end = head + event_span(lines, head)
    for i in range(len(lines)):
        var k = _refers_at(lines[i])
        if k < 0 or _w(lines[i], k) != machine_name(lines[head]):
            continue
        if state.byte_length() == 0:
            if i < head or i >= end:
                return i
        elif _w(lines[i], k + 1) == state and not (i > head and i < end and (_w(lines[i], 1) == state or _w(lines[i], 2) == state)):
            return i  # a transition of the state itself goes with it
    return None


def event_id(line: String) -> Int:
    """The id of an `event <id> ...` header, -1 when there is none or it is not a whole number."""
    var w = List(line.split())
    if len(w) < 2 or String(w[0]) != "event":
        return -1
    try:
        return Int(String(w[1]))
    except:
        return -1


def next_event_id(lines: List[String]) -> Int:
    var top = 0
    for l in lines:
        var id = event_id(l)
        if id >= top:
            top = id + 1
    return top


def event_span(lines: List[String], at: Int) -> Int:
    """Lines from the header at `at` to the next header (or the end): the header and its conditions and actions."""
    var n = 1
    while at + n < len(lines) and not is_header(lines[at + n]):
        n += 1
    return n


def insert_line(lines: List[String], at: Int, text: String) raises -> List[String]:
    if at < 0 or at > len(lines):
        raise Error("sheet_insert: line " + String(at) + " is outside 0.." + String(len(lines)))
    var out = List[String]()
    for i in range(len(lines)):
        if i == at:
            out.append(text)
        out.append(lines[i])
    if at == len(lines):
        out.append(text)
    return out^


def replace_line(lines: List[String], at: Int, text: String) raises -> List[String]:
    if at < 0 or at >= len(lines):
        raise Error("sheet_replace: line " + String(at) + " is outside 0.." + String(len(lines) - 1))
    var out = lines.copy()
    out[at] = text
    return out^


def delete_lines(lines: List[String], at: Int, count: Int) raises -> List[String]:
    if count < 1 or at < 0 or at + count > len(lines):
        raise Error("sheet_delete: lines " + String(at) + ".." + String(at + count - 1) + " are not all in the sheet (" + String(len(lines)) + " lines)")
    var out = List[String]()
    for i in range(len(lines)):
        if i < at or i >= at + count:
            out.append(lines[i])
    return out^


def sheet_event_count(text: String) -> Int:
    var n = 0
    for l in sheet_lines(text):
        if is_event(l):
            n += 1
    return n


def sheet_templates(conditions: Bool) -> List[String]:
    """Lines worth adding (the page's 新增條件 / 新增動作 lists): each parses as it stands; the rest of the line is edited in its field."""
    return examples(materialize[CONDITIONS]()) if conditions else examples(materialize[ACTIONS]())


def is_section(line: String) -> Bool:
    """A `=== name` line of the dialogue text (game/dialogue_text.mojo)."""
    return line.startswith("===")


def section_name(line: String) -> String:
    return String(String(line[byte=3:]).strip()) if is_section(line) else String()


def section_span(lines: List[String], at: Int) -> Int:
    """Lines from the `===` line at `at` to the next one (or the end): the section and its lines, choices and steps."""
    var n = 1
    while at + n < len(lines) and not is_section(lines[at + n]):
        n += 1
    return n


def _with_target(line: String, old: String, new: String) -> String:
    """A dialogue line that leads to the section `old`, leading to `new`; any other as it is."""
    if not line.startswith("*") and not line.startswith("->"):
        return line
    guard case .some(arrow) = line.rfind("->") else:
        return line
    return String(line[byte = : arrow]) + "-> " + new if String(line[byte = arrow + 2 :]).strip() == old else line


def rename_section(lines: List[String], at: Int, new: String) raises -> List[String]:
    """The dialogue with the section at `at` named `new`, there and in every choice and step that leads to it."""
    if at < 0 or at >= len(lines) or not is_section(lines[at]):
        raise Error("dialogue_section_rename: line " + String(at) + " is not a `===` line")
    if new == "END":
        raise Error("dialogue_section_rename: `END` is where a dialogue ends")
    var old = section_name(lines[at])
    var out = List[String]()
    for i in range(len(lines)):
        out.append("=== " + new if i == at else _with_target(lines[i], old, new))
    return out^


def delete_section(lines: List[String], at: Int) raises -> List[String]:
    """The dialogue without the section at `at`; what led to it ends the dialogue."""
    if at < 0 or at >= len(lines) or not is_section(lines[at]):
        raise Error("dialogue_section_delete: line " + String(at) + " is not a `===` line")
    var end = at + section_span(lines, at)
    var out = List[String]()
    for i in range(len(lines)):
        if i < at or i >= end:
            out.append(_with_target(lines[i], section_name(lines[at]), "END"))
    return out^


def next_section_name(lines: List[String]) -> String:
    """`s<k>` with the lowest k that no section has: a name the parser accepts and that is new."""
    var k = 1
    while True:
        var name = "s" + String(k)
        var used = False
        for l in lines:
            if section_name(l) == name:
                used = True
                break
        if not used:
            return name
        k += 1


def dialogue_templates(kind: Int) -> List[String]:
    """Lines the dialogue page offers (0 a line, 1 a choice, 2 a step). A choice and a step need a line above them in the
    section, so the page adds them after the section's last line."""
    var out = List[String]()
    if kind == 0:
        out.append("narrator: ...")
        out.append("merchant: Welcome, traveller.")
        out.append("hero: Where am I?")
    elif kind == 1:
        out.append("* Yes -> END")
        out.append("* No -> END")
        out.append("* Pay ? gold >= 10 ~ gold += -10 -> END")
        out.append("* Ask again ? asked == 0 ~ asked = 1 -> END")
    else:
        out.append("-> END")
        out.append("~ met = 1")
    return out^
