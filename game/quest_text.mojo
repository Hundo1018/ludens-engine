"""A plain-text format for quests, beside the dialogue format of game/dialogue_text.mojo (ludens-engine #161). It parses into
game/quest.mojo's `QuestDef`s; titles, stages and objectives become localization keys.

```
# numbers of the game's events
event wolf_killed = 1
event talk_elder = 3
event alarm = 4
event herb_picked = 5
event spare = 6

=== hunt: The wolf hunt
-- track: Follow the tracks
* wolf_killed 3: Kill three wolves @7
- herb_picked: Gather a herb for the healer
fail on alarm
fail if reputation < 0 and guild_closed == 1
limit 3600
-- choose: Decide the pack's fate #hunt.fate
* spare: Let the last wolf go -> home
* wolf_killed: Kill the last wolf -> END
-- home: Tell the village
* talk_elder: Speak to the elder
```

- `event name = n` names an event type of the game (`QuestLog.on_event`). A game may declare its own names in the
  `EventNames` it passes instead; an undeclared name is a mistake, reported with its line.
- `=== name: title` starts a quest, `-- name: text` a stage of it. Names are lower-case letters, digits and `_`.
- `* event n: text @marker #key -> stage` is a required objective: `n` events (1 when left out), a map marker id.
  `- event ...` is an optional one. A target (a stage of this quest or `END`) makes it a branch: the first branch done
  ends the stage. In a stage with branches the other objectives are optional ones, because nothing waits for them.
- `-> stage` on its own line is where a stage without branches goes; without it the next stage follows, and the last one
  completes the quest. `-> END` completes it.
- `fail on event` (any number of lines) and `fail if flag op n and ...` (one line; every condition must hold) fail the
  quest; `limit n` is the stage's time limit in ticks. `op` is `==`, `!=`, `<`, `<=`, `>` or `>=`.
- Keys: a trailing `#key` names one; otherwise `<prefix>.<quest>`, `<prefix>.<quest>.<stage>` and
  `<prefix>.<quest>.<stage>.<n>` for the n-th objective.

`parse_quests(text, prefix, flags, events)` declares the flags it names and returns a `QuestScript`: the quests, ready for
`QuestLog.add`, and every key with its source text and a context for translators (`texts`). `write_quests(script, flags,
events)` prints the canonical text, which parses back to the same quests, keys and texts (`same_quests`).

Standard library, game/quest.mojo, game/narrative_cond.mojo, game/dialogue_text.mojo (`ScriptText`) and ludens-core's `Flags`."""
from gameplay.flow import FlagKind, Flags
from game.dialogue_text import ScriptText
from game.narrative_cond import Cmp, Cond
from game.quest import Branch, ObjDef, QuestDef, StageDef


struct EventNames(Copyable, Movable):
    """The names of the game's event types, one name per number."""

    var names: List[String]
    var ids: List[Int]

    def __init__(out self):
        self.names = List[String]()
        self.ids = List[Int]()

    def declare(mut self, name: String, id: Int) raises:
        """Name event type `id`. Raises when the name or the number is already taken by another; again is no change."""
        for i in range(len(self.names)):
            if self.names[i] == name and self.ids[i] == id:
                return
            if self.names[i] == name:
                raise Error("event " + name + " is already " + String(self.ids[i]))
            if self.ids[i] == id:
                raise Error("event number " + String(id) + " is already " + self.names[i])
        self.names.append(name)
        self.ids.append(id)

    def find(self, name: String) -> Optional[Int]:
        for i in range(len(self.names)):
            if self.names[i] == name:
                return self.ids[i]
        return None

    def name_of(self, id: Int) -> Optional[String]:
        for i in range(len(self.ids)):
            if self.ids[i] == id:
                return self.names[i]
        return None


struct QuestScript(Movable):
    var quests: List[QuestDef]
    var stage_names: List[List[String]]  # per quest
    var texts: List[ScriptText]  # every key, in order of first use
    var events: List[String]  # the names of the text's `event` lines
    var prefix: String

    def __init__(out self, prefix: String):
        self.quests = List[QuestDef]()
        self.stage_names = List[List[String]]()
        self.texts = List[ScriptText]()
        self.events = List[String]()
        self.prefix = prefix

    def text_of(self, key: String) -> String:
        """The source text of a key, "" when it is not in the script."""
        for t in self.texts:
            if t.key == key:
                return t.text
        return String()

    def _key(mut self, key: String, text: String, context: String, line_no: Int) raises:
        for t in self.texts:
            if t.key == key:
                if t.text != text:
                    raise _err(line_no, "key " + key + " already has another text")
                return
        self.texts.append(ScriptText(key, text, context))


@fieldwise_init
struct _Jump(Copyable, Movable):
    """A target to look up once the quest's stages are known."""
    var stage: Int
    var objective: Int  # -1: the stage's own `->`
    var target: String
    var line_no: Int


def _err(line_no: Int, what: String) -> Error:
    return Error("quest line " + String(line_no) + ": " + what)


def _is_name(s: String, dots: Bool = False) -> Bool:
    if s.byte_length() == 0:
        return False
    for c in s.as_bytes():
        var d = Int(c)
        if not ((d >= 97 and d <= 122) or (d >= 48 and d <= 57) or d == 95 or (dots and d == 46)):
            return False
    return True


def _number(s: String) -> Optional[Int]:
    """A decimal integer of at most 18 digits."""
    var body = String(s[byte=1:]) if s.startswith("-") else s
    if body.byte_length() == 0 or body.byte_length() > 18:
        return None
    var v = 0
    for c in body.as_bytes():
        if Int(c) < 48 or Int(c) > 57:
            return None
        v = v * 10 + Int(c) - 48
    return -v if s.startswith("-") else v


def _head(l: String, mark: String, what: String, line_no: Int) raises -> Tuple[String, String]:
    """`<mark> name: text` -> (name, text)."""
    var rest = String(l[byte=mark.byte_length():])
    guard case .some(colon) = rest.find(":") else:
        raise _err(line_no, "expected '" + mark + " name: " + what + "'")
    return (String(String(rest[byte=0:colon]).strip()), String(String(rest[byte=colon + 1:]).strip()))


def _split_key(mut text: String) -> String:
    """Take a trailing `#key` off `text`; "" when there is none."""
    var spaced = " " + text  # a key or marker alone leaves an empty text, which the caller refuses
    guard case .some(i) = spaced.rfind(" #") else:
        return String()
    var k = String(spaced[byte=i + 2:])
    if not _is_name(k, dots=True):
        return String()
    text = String(String(spaced[byte=0:i]).strip())
    return k


def _split_marker(mut text: String) -> Int:
    """Take a trailing `@n` off `text`; -1 when there is none."""
    var spaced = " " + text  # a key or marker alone leaves an empty text, which the caller refuses
    guard case .some(i) = spaced.rfind(" @") else:
        return -1
    var digits = String(spaced[byte=i + 2:])
    guard case .some(n) = _number(digits) else:
        return -1
    if digits.startswith("-"):
        return -1
    text = String(String(spaced[byte=0:i]).strip())
    return n


def _conditions(s: String, mut flags: Flags, line_no: Int) raises -> List[Cond]:
    var out = List[Cond]()
    for part in s.split(" and "):
        var w = List(String(part).split())
        if len(w) != 3:
            raise _err(line_no, "expected 'fail if flag op n', joined by 'and'")
        var op = Cmp.parse(String(w[1]))
        var v = _number(String(w[2]))
        if not op or not v or not _is_name(String(w[0]), dots=True):
            raise _err(line_no, "bad condition '" + String(String(part).strip()) + "'")
        out.append(Cond(flags.declare(String(w[0]), FlagKind.int), op.value(), v.value()))
    return out^


def _event(name: String, events: EventNames, line_no: Int) raises -> Int:
    guard case .some(id) = events.find(name) else:
        raise _err(line_no, "no event '" + name + "'")
    return id


def _finish(mut s: QuestScript, jumps: List[_Jump], stage_lines: List[Int], quest_line: Int) raises:
    """Resolve the last quest's targets and check its stages."""
    var q = len(s.quests) - 1
    ref names = s.stage_names[q]
    ref stages = s.quests[q].stages
    if len(stages) == 0:
        raise _err(quest_line, "quest " + s.quests[q].name + " has no stage")
    var jumped = List[Bool](length=len(stages), fill=False)
    for j in jumps:
        var to = -1
        if j.target != "END":
            for i in range(len(names)):
                if names[i] == j.target:
                    to = i
            if to < 0:
                raise _err(j.line_no, "no stage '" + j.target + "' in quest " + s.quests[q].name)
        if j.objective < 0:
            jumped[j.stage] = True
            stages[j.stage].next = to
        else:
            stages[j.stage].branches.append(Branch(j.objective, to))
    for i in range(len(stages)):
        ref st = stages[i]
        var required = 0
        for k in range(len(st.objectives)):
            var is_branch = False
            for b in st.branches:
                is_branch = is_branch or b.objective == k
            if not st.objectives[k].optional and not is_branch:
                required += 1
        if len(st.branches) == 0 and required == 0:
            raise _err(stage_lines[i], "stage " + names[i] + " needs a '*' objective or a branch to end")
        if len(st.branches) > 0:
            if required > 0:
                raise _err(stage_lines[i], "stage " + names[i] + " ends at its first branch; write its other objectives with '-'")
            if jumped[i]:
                raise _err(stage_lines[i], "stage " + names[i] + " has branches and a '->' of its own")
        elif not jumped[i]:
            st.next = i + 1 if i + 1 < len(stages) else -1


def parse_quests(text: String, prefix: String, mut flags: Flags, mut events: EventNames) raises -> QuestScript:
    var s = QuestScript(prefix)
    var jumps = List[_Jump]()
    var stage_lines = List[Int]()
    var quest_line = 0
    var line_no = 0
    for raw in text.split("\n"):
        line_no += 1
        var l = String(String(raw).strip())
        if l.byte_length() == 0 or l.startswith("#"):
            continue
        if l.startswith("event ") and len(s.quests) == 0:
            var eq = l.find("=").or_else(0)
            var name = String(String(l[byte=6:eq]).strip()) if eq > 6 else String()
            var id = _number(String(String(l[byte=eq + 1:]).strip()))
            if not _is_name(name) or not id:
                raise _err(line_no, "expected 'event name = n'")
            try:
                events.declare(name, id.value())
            except e:
                raise _err(line_no, String(e))
            if name not in s.events:
                s.events.append(name)
            continue
        if l.startswith("==="):
            if len(s.quests) > 0:
                _finish(s, jumps, stage_lines, quest_line)
            jumps.clear()
            stage_lines.clear()
            quest_line = line_no
            var h = _head(l, "===", "title", line_no)
            var name = h[0]
            var title = h[1]
            if not _is_name(name):
                raise _err(line_no, "bad quest name '" + name + "'")
            for q in s.quests:
                if q.name == name:
                    raise _err(line_no, "quest " + name + " twice")
            var key = _split_key(title)
            if title.byte_length() == 0:
                raise _err(line_no, "quest " + name + " needs a title")
            if key.byte_length() == 0:
                key = prefix + "." + name
            s._key(key, title, "title of quest " + name, line_no)
            s.quests.append(QuestDef(name, key))
            s.stage_names.append(List[String]())
            continue
        if len(s.quests) == 0:
            raise _err(line_no, "text before the first '=== quest: title'")
        var q = len(s.quests) - 1
        if l.startswith("--"):
            var h = _head(l, "--", "text", line_no)
            var name = h[0]
            var body = h[1]
            if not _is_name(name):
                raise _err(line_no, "bad stage name '" + name + "'")
            if name in s.stage_names[q]:
                raise _err(line_no, "stage " + name + " twice in quest " + s.quests[q].name)
            var key = _split_key(body)
            if body.byte_length() == 0:
                raise _err(line_no, "stage " + name + " needs a text")
            if key.byte_length() == 0:
                key = prefix + "." + s.quests[q].name + "." + name
            s._key(key, body, "stage " + name + " of quest " + s.quests[q].name, line_no)
            _ = s.quests[q].stage(StageDef(key))
            s.stage_names[q].append(name)
            stage_lines.append(line_no)
            continue
        var n = len(s.quests[q].stages) - 1
        if n < 0:
            raise _err(line_no, "expected '-- stage: text' first in quest " + s.quests[q].name)
        ref st = s.quests[q].stages[n]
        if l.startswith("->"):
            var target = String(String(l[byte=2:]).strip())
            for j in jumps:
                if j.stage == n and j.objective < 0:
                    raise _err(line_no, "stage " + s.stage_names[q][n] + " has two '->' lines")
            jumps.append(_Jump(n, -1, target, line_no))
        elif l.startswith("* ") or l.startswith("- "):
            var body = String(l[byte=2:])
            guard case .some(colon) = body.find(":") else:
                raise _err(line_no, "expected '* event n: text'")
            var w = List(String(body[byte=0:colon]).split())
            var count = _number(String(w[1])) if len(w) == 2 else Optional[Int](1)
            if len(w) < 1 or len(w) > 2 or not count or count.value() < 1:
                raise _err(line_no, "expected '* event n: text' with n >= 1")
            var ev = _event(String(w[0]), events, line_no)
            var txt = String(String(body[byte=colon + 1:]).strip())
            if case .some(arrow) = txt.rfind("->"):
                jumps.append(_Jump(n, len(st.objectives), String(String(txt[byte=arrow + 2:]).strip()), line_no))
                txt = String(String(txt[byte=0:arrow]).strip())
            var key = _split_key(txt)
            var marker = _split_marker(txt)
            if txt.byte_length() == 0:
                raise _err(line_no, "an objective needs text")
            if key.byte_length() == 0:
                key = prefix + "." + s.quests[q].name + "." + s.stage_names[q][n] + "." + String(len(st.objectives) + 1)
            _ = st.objective(ev, count.value(), key, l.startswith("- "), marker)
            s._key(key, txt, "objective in stage " + s.stage_names[q][n] + " of quest " + s.quests[q].name, line_no)
        elif l.startswith("fail on "):
            var ev = _event(String(String(l[byte=8:]).strip()), events, line_no)
            if ev in st.fail_events:
                raise _err(line_no, "this stage already fails on that event")
            st.fail_events.append(ev)
        elif l.startswith("fail if "):
            if len(st.fail_conds) > 0:
                raise _err(line_no, "one 'fail if' line per stage; join its conditions with 'and'")
            st.fail_conds = _conditions(String(l[byte=8:]), flags, line_no)
        elif l.startswith("limit "):
            var ticks = _number(String(String(l[byte=6:]).strip()))
            if not ticks or ticks.value() < 1 or st.time_limit != 0:
                raise _err(line_no, "expected one 'limit n' per stage, n >= 1 ticks")
            st.time_limit = ticks.value()
        else:
            raise _err(line_no, "not a line of a stage: '" + l + "'")
    if len(s.quests) > 0:
        _finish(s, jumps, stage_lines, quest_line)
    return s^


def _tail(text: String, key: String, auto: String) -> String:
    """` #key` when the key is not the automatic one, or when the text's own end would be read as a key."""
    var t = text
    return String() if key == auto and _split_key(t) == "" else " #" + key


def _same_texts(a: QuestScript, b: QuestScript) -> Bool:
    if len(a.texts) != len(b.texts):
        return False
    for i in range(len(a.texts)):  # not the context: it is a note to the translator
        if a.texts[i].key != b.texts[i].key or a.texts[i].text != b.texts[i].text:
            return False
    return True


def _name(events: EventNames, id: Int) raises -> String:
    guard case .some(n) = events.name_of(id) else:
        raise Error("write_quests: event type " + String(id) + " has no name")
    return n


def write_quests(s: QuestScript, flags: Flags, events: EventNames) raises -> String:
    """The canonical text of `s`: automatic keys, counts of 1 and jumps to the next stage are left out."""
    var out = String()
    for e in s.events:
        out += "event " + e + " = " + String(events.find(e).value()) + "\n"
    for q in range(len(s.quests)):
        ref quest = s.quests[q]
        var qkey = s.prefix + "." + quest.name
        out += "=== " + quest.name + ": " + s.text_of(quest.key) + _tail(s.text_of(quest.key), quest.key, qkey) + "\n"
        for n in range(len(quest.stages)):
            ref st = quest.stages[n]
            var skey = qkey + "." + s.stage_names[q][n]
            out += "-- " + s.stage_names[q][n] + ": " + s.text_of(st.key) + _tail(s.text_of(st.key), st.key, skey) + "\n"
            for i in range(len(st.objectives)):
                ref o = st.objectives[i]
                out += ("- " if o.optional else "* ") + _name(events, o.event_type)
                out += (" " + String(o.target) if o.target != 1 else String()) + ": " + s.text_of(o.key)
                out += (" @" + String(o.marker) if o.marker >= 0 else String()) + _tail(s.text_of(o.key), o.key, skey + "." + String(i + 1))
                for b in st.branches:
                    if b.objective == i:
                        out += " -> " + (s.stage_names[q][b.next] if b.next >= 0 else String("END"))
                out += "\n"
            for e in st.fail_events:
                out += "fail on " + _name(events, e) + "\n"
            for i in range(len(st.fail_conds)):
                var c = st.fail_conds[i]
                out += ("fail if " if i == 0 else " and ") + flags.names[c.flag] + " " + _op(c.op) + " " + String(c.value)
            if len(st.fail_conds) > 0:
                out += "\n"
            if st.time_limit > 0:
                out += "limit " + String(st.time_limit) + "\n"
            var follows = n + 1 if n + 1 < len(quest.stages) else -1
            if len(st.branches) == 0 and st.next != follows:
                out += "-> " + (s.stage_names[q][st.next] if st.next >= 0 else String("END")) + "\n"
    return out


def _op(c: Cmp) -> String:
    match c:
        case .eq:
            return "=="
        case .ne:
            return "!="
        case .lt:
            return "<"
        case .le:
            return "<="
        case .gt:
            return ">"
        case .ge:
            return ">="


def same_quests(a: QuestScript, b: QuestScript) -> Bool:
    """The same quests, stage names, keys and texts. Flags are compared by index, so parse both with the same `Flags`."""
    if len(a.quests) != len(b.quests) or a.stage_names != b.stage_names or not _same_texts(a, b) or a.events != b.events:
        return False
    for q in range(len(a.quests)):
        ref x = a.quests[q]
        ref y = b.quests[q]
        if x.name != y.name or x.key != y.key or len(x.stages) != len(y.stages):
            return False
        for i in range(len(x.stages)):
            if not _same_stage(x.stages[i], y.stages[i]):
                return False
    return True


def _same_stage(a: StageDef, b: StageDef) -> Bool:
    if a.key != b.key or a.next != b.next or a.time_limit != b.time_limit or a.fail_events != b.fail_events:
        return False
    if len(a.objectives) != len(b.objectives) or len(a.branches) != len(b.branches) or len(a.fail_conds) != len(b.fail_conds):
        return False
    for i in range(len(a.objectives)):
        ref x = a.objectives[i]
        ref y = b.objectives[i]
        if x.event_type != y.event_type or x.target != y.target or x.optional != y.optional or x.key != y.key or x.marker != y.marker:
            return False
    for i in range(len(a.branches)):
        if a.branches[i].objective != b.branches[i].objective or a.branches[i].next != b.branches[i].next:
            return False
    for i in range(len(a.fail_conds)):
        if a.fail_conds[i].flag != b.fail_conds[i].flag or a.fail_conds[i].op != b.fail_conds[i].op or a.fail_conds[i].value != b.fail_conds[i].value:
            return False
    return True
