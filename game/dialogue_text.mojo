"""A plain-text format for dialogue that writers edit and that diffs and merges line by line (ludens-engine #161).
It parses into ludens-core's `gameplay/dialogue.mojo` `DialogueGraph`; lines become localization keys.

```
# a comment
=== greet
merchant: Welcome, traveller.
merchant: Need anything? #shop.greet.ask
* Buy a sword ? gold >= 10 ~ gold += -10 -> bought
* Ask about the war ? war_known == 0 -> war
* Leave -> END
=== bought
merchant: A fine choice.
-> END
=== war
merchant: [em]Dark[/em] times.
~ war_known = 1
```

- `var name = n` before the first section gives a flag its starting value (flags are integers, 0 otherwise).
- `=== name` starts a section; its first line is where `start_of(name)` begins.
- `speaker: text` is one line (a node). `speaker` is lower-case letters, digits and `_`; a line without `name:` is
  spoken by `narrator`. Text may hold rich-text markup (game/rich_text.mojo); it is stored as the source text of the
  line's key.
- `* text [? flag op value] [~ flag = value | flag += value] -> target` is a choice of the line above. `op` is one of
  `==`, `!=`, `>=`, `<`, `>`, `<=` (the last two become `>= value + 1` and `< value + 1`); `target` is a section or
  `END`. One condition and one effect per choice, as the graph has.
- After a line without choices, the next line of the section follows it (a "continue" choice with key
  `dlg.continue`); `-> target` jumps instead, `~ flag = value` on its own line sets a flag on that step. The last line
  of a section with neither ends the conversation.
- Keys: a trailing `#key` names a line's or choice's key; otherwise it is `<prefix>.<section>.<n>` for the n-th line of the
  section and `<prefix>.<section>.<n>.c<m>` for its m-th choice. Speakers are `speaker.<name>`.

`parse(text, prefix, flags)` declares the flags it names (integers) and returns a `DialogueScript`: the graph, every key
with its source text and a context (speaker, section) for translators (`texts`), and the sections.
A mistake raises with the line number. `write(script)` prints the canonical text: `parse(write(s))` gives the same graph,
keys and texts (`same(a, b)` checks it). Importers from Ink, Yarn Spinner and Twine write this format
(`scripts/dialogue_import.py`, docs/dialogue-format.md).

Standard library and ludens-core's `gameplay/dialogue.mojo`, `gameplay/flow.mojo`, `gameplay/loc_keys.mojo`."""
from gameplay.dialogue import FlagTest, DialogueGraph, FlagWrite
from gameplay.flow import FlagKind, Flags
from gameplay.loc_keys import loc_id

comptime CONTINUE_KEY = "dlg.continue"


@fieldwise_init
struct _Choice(Copyable, Movable):
    var text: String
    var key: String
    var explicit: Bool
    var target: String  # section, "END", or "" = next line
    var cmp: FlagTest
    var cmp_flag: String
    var cmp_value: Int
    var eff: FlagWrite
    var eff_flag: String
    var eff_value: Int
    var line_no: Int
    var auto: Bool  # a "continue" step, not written as a `*` choice


struct _Line(Copyable, Movable):
    var speaker: String
    var text: String
    var key: String
    var explicit: Bool
    var section: String
    var choices: List[_Choice]
    var line_no: Int

    def __init__(out self, speaker: String, text: String, key: String, explicit: Bool, section: String, line_no: Int):
        self.speaker = speaker
        self.text = text
        self.key = key
        self.explicit = explicit
        self.section = section
        self.choices = List[_Choice]()
        self.line_no = line_no


@fieldwise_init
struct Section(Copyable, Equatable, Movable):
    var name: String
    var node: Optional[Int]  # its first line; None: a section without lines


@fieldwise_init
struct ScriptText(Copyable, Equatable, Movable):
    """A text to translate."""
    var key: String
    var text: String  # the source text
    var context: String  # for translators: "speaker merchant, section greet"


def _po_quoted(s: String) -> String:
    return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\t", "\\t") + "\""


def source_po(texts: List[ScriptText]) -> String:
    """The `en.po` of a folder for `scripts/loc.py` (docs/localization-workflow.md): each text under its key, with its context
    as the comment for translators. Takes the texts of a dialogue script or of game/quest_text.mojo's quests."""
    var out: String = "msgid \"\"\nmsgstr \"\"\n\"Language: en\\n\"\n\"MIME-Version: 1.0\\n\"\n"
    out += "\"Content-Type: text/plain; charset=UTF-8\\n\"\n\"Plural-Forms: nplurals=2; plural=(n != 1);\\n\"\n"
    for t in texts:
        out += "\n#. " + t.context + "\nmsgctxt " + _po_quoted(t.key)
        out += "\nmsgid " + _po_quoted(t.text) + "\nmsgstr " + _po_quoted(t.text) + "\n"
    return out


@fieldwise_init
struct ScriptVar(Copyable, Equatable, Movable):
    """A `var name = n` line: a flag with a starting value."""
    var name: String
    var value: Int


struct DialogueScript(Movable):
    var graph: DialogueGraph
    var sections: List[Section]
    var texts: List[ScriptText]  # every line, choice and speaker key, in order of first use
    var flag_names: List[String]  # by flag index, the names the script uses
    var lines: List[_Line]  # what `write` prints
    var vars: List[ScriptVar]

    def __init__(out self):
        self.graph = DialogueGraph()
        self.sections = List[Section]()
        self.texts = List[ScriptText]()
        self.flag_names = List[String]()
        self.lines = List[_Line]()
        self.vars = List[ScriptVar]()

    def start_of(self, section: String) -> Optional[Int]:
        """The node `section` begins at; None: no such section, or one without lines."""
        guard case .some(i) = self._section(section) else:
            return None
        return self.sections[i].node

    def _section(self, name: String) -> Optional[Int]:
        for i, s in enumerate(self.sections):
            if s.name == name:
                return i
        return None

    def starts(self) -> List[Int]:
        """The node each section begins at, in order; a section without lines has none."""
        return [s.node.value() for s in self.sections if s.node]

    def section_names(self) -> List[String]:
        return [s.name for s in self.sections]

    def var_names(self) -> List[String]:
        return [v.name for v in self.vars]

    def text_of(self, id: Int) -> String:
        """The source text of a key id (a node's `line` or a choice's `text`)."""
        for t in self.texts:
            if loc_id(t.key) == id:
                return t.text
        return String()

    def key_of(self, id: Int) -> String:
        for t in self.texts:
            if loc_id(t.key) == id:
                return t.key
        return String()

    def _key(mut self, key: String, text: String, context: String, line_no: Int) raises:
        for t in self.texts:
            if t.key == key:
                if t.text != text:
                    raise Error("dialogue line " + String(line_no) + ": key " + key + " already has another text")
                return
            if loc_id(t.key) == loc_id(key):
                raise Error("dialogue line " + String(line_no) + ": keys " + key + " and " + t.key + " hash to the same id")
        self.texts.append(ScriptText(key, text, context))


def _ident(s: String) -> Bool:
    if s.byte_length() == 0:
        return False
    for c in s.as_bytes():
        var d = Int(c)
        if not ((d >= 97 and d <= 122) or (d >= 48 and d <= 57) or d == 95 or d == 46):
            return False
    return True


def _int(s: String, line_no: Int) raises -> Int:
    var t = String(s.strip())
    var neg = t.startswith("-")
    var body = String(t[byte=1:]) if neg else t
    if body.byte_length() == 0:
        raise Error("dialogue line " + String(line_no) + ": expected an integer, got '" + s + "'")
    var v = 0
    for c in body.as_bytes():
        var d = Int(c)
        if d < 48 or d > 57:
            raise Error("dialogue line " + String(line_no) + ": expected an integer, got '" + s + "'")
        v = v * 10 + d - 48
    return -v if neg else v


def _take_key(mut text: String) -> String:
    """Split a trailing ` #key` off `text`; returns the key or ""."""
    guard case .some(i) = text.rfind(" #") else:
        return String()
    var k = String(text[byte=i + 2:])
    if not _ident(k):
        return String()
    text = String(String(text[byte=0:i]).strip())
    return k


def _effect(s: String, mut ch: _Choice, line_no: Int) raises:
    var e = String(s.strip())
    # a mark at 0 has no flag name before it, so it reads like no mark
    var add = e.find("+=").or_else(0)
    var eq = e.find("=").or_else(0)
    if add > 0:
        ch.eff = FlagWrite.add
        ch.eff_flag = String(String(e[byte=0:add]).strip())
        ch.eff_value = _int(String(e[byte=add + 2:]), line_no)
    elif eq > 0:
        ch.eff = FlagWrite.set
        ch.eff_flag = String(String(e[byte=0:eq]).strip())
        ch.eff_value = _int(String(e[byte=eq + 1:]), line_no)
    else:
        raise Error("dialogue line " + String(line_no) + ": effect must be 'flag = n' or 'flag += n'")
    if not _ident(ch.eff_flag):
        raise Error("dialogue line " + String(line_no) + ": bad flag name '" + ch.eff_flag + "'")


def _condition(s: String, mut ch: _Choice, line_no: Int) raises:
    var c = String(s.strip())
    var ops = ["==", "!=", ">=", "<=", ">", "<"]
    for o in ops:
        var i = c.find(o).or_else(0)
        if i > 0:
            ch.cmp_flag = String(String(c[byte=0:i]).strip())
            var v = _int(String(c[byte=i + o.byte_length():]), line_no)
            if o == "==":
                ch.cmp = FlagTest.eq
            elif o == "!=":
                ch.cmp = FlagTest.ne
            elif o == ">=":
                ch.cmp = FlagTest.ge
            elif o == "<":
                ch.cmp = FlagTest.lt
            elif o == ">":
                ch.cmp = FlagTest.ge
                v += 1
            else:
                ch.cmp = FlagTest.lt
                v += 1
            ch.cmp_value = v
            if not _ident(ch.cmp_flag):
                raise Error("dialogue line " + String(line_no) + ": bad flag name '" + ch.cmp_flag + "'")
            return
    raise Error("dialogue line " + String(line_no) + ": condition must be 'flag op n'")


def _choice(body: String, line_no: Int) raises -> _Choice:
    var ch = _Choice(String(), String(), False, String(), FlagTest.always, String(), 0, FlagWrite.none, String(), 0, line_no, False)
    var rest = body
    if case .some(arrow) = rest.rfind("->"):
        ch.target = String(String(rest[byte=arrow + 2:]).strip())
        rest = String(String(rest[byte=0:arrow]).strip())
    if case .some(tilde) = rest.rfind(" ~ "):
        _effect(String(rest[byte=tilde + 3:]), ch, line_no)
        rest = String(String(rest[byte=0:tilde]).strip())
    if case .some(q) = rest.rfind(" ? "):
        _condition(String(rest[byte=q + 3:]), ch, line_no)
        rest = String(String(rest[byte=0:q]).strip())
    var key = _take_key(rest)
    ch.text = rest
    if key.byte_length() > 0:
        ch.key = key
        ch.explicit = True
    if ch.text.byte_length() == 0:
        raise Error("dialogue line " + String(line_no) + ": a choice needs text")
    return ch^


def parse(text: String, prefix: String, mut flags: Flags) raises -> DialogueScript:
    var s = DialogueScript()
    var section = String()
    var counter = 0
    var line_no = 0
    for raw in text.split("\n"):
        line_no += 1
        var l = String(String(raw).strip())
        if l.byte_length() == 0 or l.startswith("#"):
            continue
        if l.startswith("var ") and section.byte_length() == 0:
            var eq = l.find("=").or_else(0)
            var name = String(String(l[byte=4:eq]).strip()) if eq > 0 else String()
            if not _ident(name):
                raise Error("dialogue line " + String(line_no) + ": expected 'var name = n'")
            var v = _int(String(l[byte=eq + 1:]), line_no)
            var fi = flags.declare(name, FlagKind.int, v)
            flags.values[fi] = v
            s.vars.append(ScriptVar(name, v))
            continue
        if l.startswith("==="):
            section = String(String(l[byte=3:]).strip())
            if not _ident(section):
                raise Error("dialogue line " + String(line_no) + ": bad section name '" + section + "'")
            if s._section(section):
                raise Error("dialogue line " + String(line_no) + ": section " + section + " twice")
            s.sections.append(Section(section, None))
            counter = 0
            continue
        if section.byte_length() == 0:
            raise Error("dialogue line " + String(line_no) + ": text before the first '=== section'")
        if l.startswith("*"):
            if len(s.lines) == 0 or s.lines[len(s.lines) - 1].section != section:
                raise Error("dialogue line " + String(line_no) + ": a choice needs a line above it in its section")
            var ch = _choice(String(String(l[byte=1:]).strip()), line_no)
            ref last = s.lines[len(s.lines) - 1]
            if len(last.choices) > 0 and last.choices[0].auto:
                raise Error("dialogue line " + String(line_no) + ": a line has either '->' / '~' steps or '*' choices")
            if not ch.explicit:
                ch.key = last.key + ".c" + String(len(last.choices) + 1)
            last.choices.append(ch^)
            continue
        if l.startswith("->") or l.startswith("~"):
            if len(s.lines) == 0 or s.lines[len(s.lines) - 1].section != section:
                raise Error("dialogue line " + String(line_no) + ": '->' or '~' needs a line above it in its section")
            ref last = s.lines[len(s.lines) - 1]
            if len(last.choices) > 0 and not last.choices[0].auto:
                raise Error("dialogue line " + String(line_no) + ": a line has either '->' / '~' steps or '*' choices")
            if len(last.choices) == 0:
                last.choices.append(_Choice(String(), CONTINUE_KEY, True, String(), FlagTest.always, String(), 0, FlagWrite.none, String(), 0, line_no, True))
            if l.startswith("->"):
                last.choices[0].target = String(String(l[byte=2:]).strip())
            else:
                _effect(String(l[byte=1:]), last.choices[0], line_no)
            continue
        var speaker = String("narrator")
        var body = l
        var colon = l.find(": ").or_else(0)
        if colon > 0 and _ident(String(l[byte=0:colon])):
            speaker = String(l[byte=0:colon])
            body = String(String(l[byte=colon + 2:]).strip())
        var key = _take_key(body)
        counter += 1
        var explicit = key.byte_length() > 0
        if not explicit:
            key = prefix + "." + section + "." + String(counter)
        if not s.sections[len(s.sections) - 1].node:
            s.sections[len(s.sections) - 1].node = len(s.lines)
        s.lines.append(_Line(speaker, body, key, explicit, section, line_no))
    # keys of lines and speakers; a line without choices that has a next line in its section continues to it
    for i in range(len(s.lines)):
        var sp = s.lines[i].speaker
        var key = s.lines[i].key
        var txt = s.lines[i].text
        var sec = s.lines[i].section
        var no = s.lines[i].line_no
        s._key("speaker." + sp, sp, "speaker name", no)
        s._key(key, txt, "speaker " + sp + ", section " + sec, no)
        if len(s.lines[i].choices) == 0 and i + 1 < len(s.lines) and s.lines[i + 1].section == sec:
            s.lines[i].choices.append(_Choice(String(), CONTINUE_KEY, True, String(), FlagTest.always, String(), 0, FlagWrite.none, String(), 0, no, True))
        for c in range(len(s.lines[i].choices)):
            var ch = s.lines[i].choices[c].copy()
            if ch.auto:
                s._key(CONTINUE_KEY, "Continue", "advance to the next line", ch.line_no)
            else:
                s._key(ch.key, ch.text, "choice, section " + sec, ch.line_no)
    # one node per line, in order, each followed by its choices (the graph stores them contiguously)
    for i in range(len(s.lines)):
        ref ln = s.lines[i]
        _ = s.graph.node(loc_id("speaker." + ln.speaker), loc_id(ln.key))
        for ch in ln.choices:
            var next = -1
            if ch.target.byte_length() == 0:
                next = i + 1 if (i + 1 < len(s.lines) and s.lines[i + 1].section == ln.section) else -1
            elif ch.target != "END":
                guard case .some(to) = s._section(ch.target) else:
                    raise Error("dialogue line " + String(ch.line_no) + ": no section '" + ch.target + "'")
                next = s.sections[to].node.or_else(-1)  # -1 ends the conversation, as the graph has it
            var cf = -1
            var ef = -1
            if ch.cmp != FlagTest.always:
                cf = flags.declare(ch.cmp_flag, FlagKind.int)
            if ch.eff != FlagWrite.none:
                ef = flags.declare(ch.eff_flag, FlagKind.int)
            s.graph.choice(i, loc_id(ch.key), next, ch.cmp, cf, ch.cmp_value, ch.eff, ef, ch.eff_value)
    for i in range(len(flags.names)):
        s.flag_names.append(flags.names[i])
    s.graph.validate(flags)
    return s^


def _cmp_text(ch: _Choice) -> String:
    var op: String
    match ch.cmp:
        case .always:
            return String()
        case .eq:
            op = "=="
        case .ne:
            op = "!="
        case .ge:
            op = ">="
        case .lt:
            op = "<"
    return " ? " + ch.cmp_flag + " " + op + " " + String(ch.cmp_value)


def _eff_text(ch: _Choice) -> String:
    return ch.eff_flag + (" += " if ch.eff == FlagWrite.add else " = ") + String(ch.eff_value)


def write(s: DialogueScript) -> String:
    """The canonical text of `s` (explicit keys kept, automatic ones left out)."""
    var out = String()
    for v in s.vars:
        out += "var " + v.name + " = " + String(v.value) + "\n"
    var section = String()
    for i in range(len(s.lines)):
        ref ln = s.lines[i]
        if ln.section != section:
            section = ln.section
            out += "=== " + section + "\n"
        out += ln.speaker + ": " + ln.text + (" #" + ln.key if ln.explicit else String()) + "\n"
        for ch in ln.choices:
            if ch.auto:
                if ch.eff != FlagWrite.none:
                    out += "~ " + _eff_text(ch) + "\n"
                if ch.target.byte_length() > 0:
                    out += "-> " + ch.target + "\n"
                continue
            out += "* " + ch.text + (" #" + ch.key if ch.explicit else String())
            if ch.cmp != FlagTest.always:
                out += _cmp_text(ch)
            if ch.eff != FlagWrite.none:
                out += " ~ " + _eff_text(ch)
            out += (" -> " + ch.target if ch.target.byte_length() > 0 else String()) + "\n"
    return out


def same(a: DialogueScript, b: DialogueScript) -> Bool:
    """The same graph, keys and texts."""
    if len(a.graph.nodes) != len(b.graph.nodes) or len(a.graph.choices) != len(b.graph.choices):
        return False
    if len(a.texts) != len(b.texts) or a.sections != b.sections or a.vars != b.vars:
        return False
    for i in range(len(a.texts)):  # not the context: it is a note to the translator
        if a.texts[i].key != b.texts[i].key or a.texts[i].text != b.texts[i].text:
            return False
    for i in range(len(a.graph.nodes)):
        var x = a.graph.nodes[i]
        var y = b.graph.nodes[i]
        if x.speaker != y.speaker or x.line != y.line or x.first != y.first or x.count != y.count:
            return False
    for i in range(len(a.graph.choices)):
        var x = a.graph.choices[i]
        var y = b.graph.choices[i]
        if x.text != y.text or x.next != y.next or x.cmp != y.cmp or x.cmp_flag != y.cmp_flag or x.cmp_value != y.cmp_value:
            return False
        if x.eff != y.eff or x.eff_flag != y.eff_flag or x.eff_value != y.eff_value:
            return False
    return True
