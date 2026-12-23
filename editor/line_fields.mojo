"""The parts of an event sheet or dialogue line that the pages edit one by one (#10): `spawn_box b 0 5 0 .4 .4 .4 1` is a
name, a position, three half sizes and a mass, each a cell, so that nobody types the line's own syntax on a phone.

`line_fields` gives each part's name and where it is in the line; `with_field` writes one back and leaves the rest of the
line byte for byte. An optional part of a dialogue choice (its condition, its effect) is a field of no length with the
mark that has to come before it. The parser of the format still decides whether the new line is valid. Standard library
only; tests/editor_line_fields.mojo."""



enum LineFieldKind(Equatable, ImplicitlyCopyable, Writable):
    """How a field of a sheet or dialogue line is changed."""

    case text  # typed
    case op  # a comparison: a tap takes the next one
    case state  # a state of the machine `LineField.of`: a tap takes the next one
    case body  # a body, `@<i>`: a tap takes the selected one
    case name  # a state's own name: the lines that name it follow (sheet_state_rename)
    case whole  # a line that is not understood: all of it


@fieldwise_init
struct LineField(Copyable, Movable):
    var label: String
    var kind: LineFieldKind
    var cut: Int  # where the field with its mark begins (bytes)
    var start: Int  # where its text begins
    var end: Int
    var mark: String  # what comes before the text of an optional field; empty: the field cannot be left out
    var of: String  # LineFieldKind.state: the machine

    def text(self, line: String) -> String:
        return String(line[byte = self.start : self.end])


struct _Word(Copyable, ImplicitlyCopyable, Movable):
    var a: Int
    var b: Int

    def __init__(out self, a: Int, b: Int):
        self.a = a
        self.b = b


def _spans(line: String) -> List[_Word]:
    var out = List[_Word]()
    var b = line.as_bytes()
    var i = 0
    while i < len(b):
        while i < len(b) and b[i] == 32:
            i += 1
        var a = i
        while i < len(b) and b[i] != 32:
            i += 1
        if i > a:
            out.append(_Word(a, i))
    return out^


def _add(mut out: List[LineField], label: String, kind: LineFieldKind, w: _Word, of: String = String()):
    out.append(LineField(label, kind, w.a, w.a, w.b, String(), of))


def _names(mut out: List[LineField], w: List[_Word], at: Int, labels: List[String]):
    for i in range(len(labels)):
        if at + i < len(w):
            _add(out, labels[i], LineFieldKind.text, w[at + i])


def _part_fields(line: String, w: List[_Word], at: Int, machine: String, mut out: List[LineField]) -> Bool:
    """The fields of the condition or action whose first word is w[at]. False: not one of the format's."""
    var n = len(w) - at
    if n < 1:
        return False
    var k = String(line[byte = w[at].a : w[at].b])
    if k == "tick_mod" and n == 2:
        _add(out, "每幾幀", LineFieldKind.text, w[at + 1])
    elif k == "var" and n == 4:
        _add(out, "變數", LineFieldKind.text, w[at + 1])
        _add(out, "比較", LineFieldKind.op, w[at + 2])
        _add(out, "數值", LineFieldKind.text, w[at + 3])
    elif (k == "exists" or k == "remove") and n == 2:
        _add(out, "物件", LineFieldKind.body, w[at + 1])
    elif k == "below" and n == 3:
        _add(out, "物件", LineFieldKind.body, w[at + 1])
        _add(out, "高度", LineFieldKind.text, w[at + 2])
    elif (k == "on" or k == "emit") and n == 2:
        _add(out, "訊號", LineFieldKind.text, w[at + 1])
    elif (k == "key" or k == "pressed") and n == 2:
        _add(out, "按鍵", LineFieldKind.text, w[at + 1])
    elif k == "touching" and n == 3:
        _add(out, "物件", LineFieldKind.body, w[at + 1])
        _add(out, "碰到", LineFieldKind.body, w[at + 2])
    elif (k == "in" or k == "enter") and n == 3:
        _add(out, "狀態機", LineFieldKind.text, w[at + 1])
        _add(out, "狀態", LineFieldKind.state, w[at + 2], String(line[byte = w[at + 1].a : w[at + 1].b]))
    elif k == "add" and n == 3:
        _names(out, w, at + 1, ["變數", "數值"])
    elif k == "set" and n == 3:
        _names(out, w, at + 1, ["變數", "數值"])
    elif (k == "velocity" or k == "impulse") and n == 5:
        _add(out, "物件", LineFieldKind.body, w[at + 1])
        _names(out, w, at + 2, ["x", "y", "z"])
    elif k == "spawn_box" and n == 9:
        _names(out, w, at + 1, ["名稱", "x", "y", "z", "半寬 x", "半高 y", "半深 z", "質量"])
    elif k == "spawn_sphere" and n == 7:
        _names(out, w, at + 1, ["名稱", "x", "y", "z", "半徑", "質量"])
    elif k == "sound" and n == 2:
        _add(out, "音效", LineFieldKind.text, w[at + 1])
    elif k == "scene" and n == 2:
        _add(out, "場景", LineFieldKind.text, w[at + 1])
    else:
        return False
    return True


def _trimmed(line: String, a: Int, b: Int) -> _Word:
    var s = line.as_bytes()
    var i = a
    var j = b
    while i < j and s[i] == 32:
        i += 1
    while j > i and s[j - 1] == 32:
        j -= 1
    return _Word(i, j)


def _choice_fields(line: String, mut out: List[LineField]):
    """`* text ? condition ~ effect -> target`: the condition and the effect may be absent."""
    var end = line.byte_length()
    var to = line.find("->").or_else(-1)
    var body_end = to if to >= 0 else end
    var fx = String(line[byte=:body_end]).find(" ~ ").or_else(-1)
    var cond_end = fx if fx >= 0 else body_end
    var q = String(line[byte=:cond_end]).find(" ? ").or_else(-1)
    var said = _trimmed(line, 1, q if q >= 0 else cond_end)
    _add(out, "選項", LineFieldKind.text, said)
    if q >= 0:
        var c = _trimmed(line, q + 3, cond_end)
        out.append(LineField("條件", LineFieldKind.text, q, c.a, c.b, " ? ", String()))
    else:
        out.append(LineField("條件", LineFieldKind.text, said.b, said.b, said.b, " ? ", String()))
    if fx >= 0:
        var e = _trimmed(line, fx + 3, body_end)
        out.append(LineField("效果", LineFieldKind.text, fx, e.a, e.b, " ~ ", String()))
    else:
        var at = out[1].end
        out.append(LineField("效果", LineFieldKind.text, at, at, at, " ~ ", String()))
    if to >= 0:
        _add(out, "前往", LineFieldKind.text, _trimmed(line, to + 2, end))


def line_fields(line: String, machine: String = String()) -> List[LineField]:
    """The parts of one line; `machine` is the state machine it is in. At least one: a line that is not understood is one
    field, itself."""
    var out = List[LineField]()
    var w = _spans(line)
    var n = len(w)
    var end = line.byte_length()
    var ok = False
    var k = String(line[byte = w[0].a : w[0].b]) if n > 0 else String()
    if k == "when" or k == "do":
        ok = _part_fields(line, w, 1, machine, out)
    elif k == "state" and n == 2:
        _add(out, "名稱", LineFieldKind.name, w[1])
        ok = True
    elif k == "go" and n > 4:
        _add(out, "從", LineFieldKind.state, w[1], machine)
        _add(out, "到", LineFieldKind.state, w[2], machine)
        ok = _part_fields(line, w, 4, machine, out)
    elif k == "->" and n == 2:
        _add(out, "前往", LineFieldKind.text, w[1])
        ok = True
    elif k == "~" and n == 4:
        _names(out, w, 1, ["變數"])
        _add(out, "運算", LineFieldKind.text, w[2])
        _names(out, w, 3, ["數值"])
        ok = True
    elif line.startswith("*"):
        _choice_fields(line, out)
        ok = True
    elif not line.startswith("===") and not line.startswith("var ") and k != "event" and k != "machine" and line.find(":").or_else(-1) > 0:
        var c = line.find(":").or_else(-1)
        _add(out, "角色", LineFieldKind.text, _trimmed(line, 0, c))
        _add(out, "台詞", LineFieldKind.text, _trimmed(line, c + 1, end))
        ok = True
    if not ok:
        out = List[LineField]()
        out.append(LineField("內容", LineFieldKind.whole, 0, 0, end, String(), String()))
    return out^


def with_field(line: String, f: LineField, text: String) -> String:
    """`line` with one field's text replaced. An optional field takes its mark with it when it is emptied."""
    if f.mark.byte_length() > 0:
        if text.byte_length() == 0:
            var tail = String(line[byte = f.end :])
            return String(line[byte = : f.cut]) + (tail if tail.byte_length() == 0 or tail.startswith(" ") else " " + tail)
        if f.start == f.end:
            return String(line[byte = : f.cut]) + f.mark + text + String(line[byte = f.end :])
    return String(line[byte = : f.start]) + text + String(line[byte = f.end :])


def next_op(op: String) -> String:
    """The comparison after `op`, as the cell cycles through them."""
    var ops = ["<", "<=", "==", "!=", ">=", ">"]
    for i in range(len(ops)):
        if ops[i] == op:
            return String(ops[(i + 1) % len(ops)])
    return String("==")
