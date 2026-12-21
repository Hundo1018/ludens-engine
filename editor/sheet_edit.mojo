"""Event sheet editing as text (ludens-engine #24, #10; step 10c of the editor plan).

The scene's sheet is `Editor.sheet_text`: one line per `event` header, `when` condition or `do` action (game/eventsheet.mojo).
This module reads and rewrites it as a list of lines, with blank lines and comments dropped (as `sheet_to_rows` does when the
scene is written), so a line number means the same in the page, in a command and in the scene file's `sheet.<n>` row.

An event is its header line and the `when` / `do` lines after it, up to the next header: `event_span` says how many lines that
is, so deleting an event is one command. `next_event_id` is the lowest id above every id in the sheet."""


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
    return line.startswith("event ") or line == "event"


def event_id(line: String) -> Int:
    """The id of an `event <id> ...` header, -1 when there is none or it is not a whole number."""
    var w = line.split()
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
        if is_header(l):
            n += 1
    return n


def sheet_templates(conditions: Bool) -> List[String]:
    """Lines worth adding (the page's 加條件 / 加動作 lists): each parses as it stands; the rest of the line is edited in its field."""
    var out = List[String]()
    if conditions:
        out.append("tick_mod 30")
        out.append("var score >= 1")
        out.append("exists @0")
        out.append("below @0 -2")
        out.append("on go")
        out.append("key fire")
        out.append("pressed fire")
        out.append("touching @0 @1")
    else:
        out.append("add score 1")
        out.append("set score 0")
        out.append("velocity @0 0 5 0")
        out.append("impulse @0 0 5 0")
        out.append("remove @0")
        out.append("emit go")
        out.append("spawn_box b 0 5 0 .4 .4 .4 1")
        out.append("spawn_sphere b 0 5 0 .3 1")
        out.append("sound 0")
        out.append("scene level2")
    return out^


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
