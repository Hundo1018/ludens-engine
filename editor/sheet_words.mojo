"""Event sheet and dialogue lines as sentences for the editor's pages (#10): `when var hp < 200` reads 「hp < 200」 and
`do spawn_sphere spark 0 6 -7 0.2 1` reads 「產生球 spark 在 (0, 6, -7)」.

The stored text stays what game/eventsheet.mojo and game/dialogue_text.mojo parse; these functions only say it. The caller
replaces body references (`@3`) by names first. A line that is not understood is returned as it is, never hidden.
What each word means here is its row in game/sheet_vocab.mojo. Standard library and that table only;
tests/editor_sheet_words.mojo checks every condition and action of the two formats."""
from game.sheet_vocab import Word, action, condition

comptime TICKS_PER_SECOND = 60


def _words(line: String) -> List[String]:
    var out = List[String]()
    for w in line.split():
        out.append(String(w))
    return out^


def _from(w: List[String], at: Int) -> String:
    var out = String()
    for i in range(at, len(w)):
        if i > at:
            out += " "
        out += w[i]
    return out^


def op_text(op: String) -> String:
    """A comparison as people write it."""
    if op == "==":
        return "="
    if op == "!=":
        return "≠"
    if op == "<=":
        return "≦"
    if op == ">=":
        return "≧"
    return op


def _point(w: List[String], at: Int) -> String:
    return "(" + w[at] + ", " + w[at + 1] + ", " + w[at + 2] + ")"


def _ticks(n: String) -> String:
    """Every n-th tick: in seconds where they are a round tenth, else in frames."""
    if n == "1":
        return "每一幀"
    try:
        var t = Int(n)
        if t >= TICKS_PER_SECOND // 10 and t * 10 % TICKS_PER_SECOND == 0:
            var tenths = t * 10 // TICKS_PER_SECOND
            return "每 " + String(tenths // 10) + ("." + String(tenths % 10) if tenths % 10 != 0 else String()) + " 秒"
    except:
        pass
    return "每 " + n + " 幀"


def _argument(w: List[String], at: Int, how: String) -> String:
    """Argument `at` as the sentences of game/sheet_vocab.mojo ask for it: `{2}` as written, `{2:point}` with the two after it."""
    if how == "ticks":
        return _ticks(w[at])
    if how == "op":
        return op_text(w[at])
    if how == "point":
        return _point(w, at)
    if how == "change":
        if w[at].startswith("-") and w[at].byte_length() > 1:
            return "減 " + String(w[at][byte=1:])
        return "加 " + w[at]
    return w[at]


def _say[K: Equatable & ImplicitlyCopyable & Deinitable](word: Word[K], w: List[String]) -> String:
    """The sentence of `word` with the arguments of the line `w`; `{n}` and `{n:how}` name them."""
    var out = String()
    for part in String(word.says).split("}"):
        var piece = String(part)
        guard case .some(at) = piece.find("{") else:
            out += piece
            continue
        out += String(piece[byte=:at])
        var token = String(piece[byte = at + 1 :])
        out += _argument(w, Int(token.as_bytes()[0]) - 48, String(token[byte = 2 :]) if token.byte_length() > 2 else String())
    return out^


def condition_words(text: String) -> String:
    """What a condition says; `text` is the line without `when`."""
    var w = _words(text)
    guard case .some(word) = condition(w[0] if len(w) > 0 else String()) else:
        return text
    return _say(word, w) if len(w) == word.args() + 1 else text


def action_words(text: String) -> String:
    """What an action does; `text` is the line without `do`."""
    var w = _words(text)
    guard case .some(word) = action(w[0] if len(w) > 0 else String()) else:
        return text
    return _say(word, w) if len(w) == word.args() + 1 else text


def line_icon(line: String) -> String:
    """The icon of a condition or an action line, with or without its `when` / `do`, by its name in editor/web/icons.mjs."""
    var w = _words(line)
    if len(w) > 1 and (w[0] == "when" or w[0] == "do"):
        w = _words(_from(w, 1))
    var k = w[0] if len(w) > 0 else String()
    if case .some(word) = condition(k):
        return String(word.icon)
    if case .some(word) = action(k):
        return String(word.icon)
    if k == "state":
        return "state"
    if k == "->" or k == "go":
        return "arrow"
    return "comment"


def line_words(line: String) -> String:
    """A line inside an event or a machine: 「hp < 200」, 「產生球 …」, a state's name, 「a → b：hp < 200」."""
    var w = _words(line)
    if len(w) == 0:
        return line
    if w[0] == "when":
        return condition_words(_from(w, 1))
    if w[0] == "do":
        return action_words(_from(w, 1))
    if w[0] == "state" and len(w) == 2:
        return w[1]
    if w[0] == "go" and len(w) > 4 and w[3] == "when":
        return w[1] + " → " + w[2] + "：" + condition_words(_from(w, 4))
    if w[0] == "event":
        return event_name(line)
    if w[0] == "machine":
        return "狀態機 · " + _from(w, 1)
    return line


def go_when(line: String) -> String:
    """The condition of a `go` line."""
    var w = _words(line)
    return condition_words(_from(w, 4)) if len(w) > 4 else String()


def event_name(line: String) -> String:
    var w = _words(line)
    var out = "事件 " + (w[1] if len(w) > 1 else String("?"))
    for i in range(2, len(w)):
        if w[i] == "once":
            out += "（只觸發一次）"
        elif w[i] == "parent" and i + 1 < len(w):
            out += "（事件 " + w[i + 1] + " 成立時）"
    return out^


def _once(block: List[String]) -> Bool:
    var w = _words(block[0]) if len(block) > 0 else List[String]()
    for i in range(2, len(w)):
        if w[i] == "once":
            return True
    return False


def event_conditions(block: List[String]) -> List[String]:
    """The conditions of an event, one entry each; `block` is its header and the lines after it. Every tick adds nothing
    to another condition, so it is left out beside one; an event that runs once on the first tick is the start of the
    game."""
    var out = List[String]()
    var w = _words(block[0]) if len(block) > 0 else List[String]()
    for i in range(2, len(w)):
        if w[i] == "parent" and i + 1 < len(w):
            out.append("事件 " + w[i + 1] + " 成立")
    for i in range(1, len(block)):
        if block[i].startswith("when "):
            var c = String(block[i][byte=5:].strip())
            if c != "tick_mod 1":
                out.append(condition_words(c))
    if len(out) == 0:
        out.append("遊戲開始" if _once(block) else "每一幀")
    elif _once(block):
        out.append("只觸發一次")
    return out^


def event_actions(block: List[String]) -> List[String]:
    """What an event does, one entry per action."""
    var out = List[String]()
    for i in range(1, len(block)):
        if block[i].startswith("do "):
            out.append(action_words(String(block[i][byte=3:])))
    return out^


def event_rows(lines: List[String], at: Int, n: Int) -> Int:
    """The longer of `event_conditions` and `event_actions` for the event of `n` lines at `at`, counted without wording it:
    a list of hundreds of events asks this for every one of them, every frame."""
    var ifs = 1 if " parent " in lines[at] else 0
    var dos = 0
    for i in range(at + 1, at + n):
        if lines[i].startswith("do "):
            dos += 1
        elif lines[i].startswith("when ") and String(lines[i][byte=5:].strip()) != "tick_mod 1":
            ifs += 1
    if ifs == 0 or lines[at].endswith(" once") or " once " in lines[at]:
        ifs += 1
    return max(ifs, dos)


def line_kind(line: String) -> String:
    """What kind of line this is, as the lists that add one call it: the heading of a line whose parts show below it."""
    if line.startswith("when "):
        return template_name(String(line[byte=5:]))
    if line.startswith("do "):
        return template_name(String(line[byte=3:]))
    if line.startswith("go "):
        return "轉換"
    if line.startswith("state "):
        return "狀態"
    if line.startswith("*"):
        return "選項"
    if line.startswith("->"):
        return "前往"
    if line.startswith("~") or line.startswith("var "):
        return "變數"
    return "台詞"


def template_name(text: String) -> String:
    """What a condition or an action does, by its first word: the lists that add one, the heading of an open one."""
    var w = _words(text)
    var k = w[0] if len(w) > 0 else String()
    if case .some(word) = condition(k):
        return String(word.name)
    if case .some(word) = action(k):
        return String(word.name)
    return text


def _after(text: String, mark: String) -> String:
    guard case .some(at) = text.find(mark) else:
        return String()
    return String(text[byte = at + mark.byte_length() :].strip())


def _before(text: String, mark: String) -> String:
    return String(text[byte = : text.find(mark).or_else(text.byte_length())].strip())


def _effect_words(text: String) -> String:
    var w = _words(text)
    if len(w) == 3 and w[1] == "+=":
        return action_words("add " + w[0] + " " + w[2])
    if len(w) == 3 and w[1] == "=":
        return action_words("set " + w[0] + " " + w[2])
    return text


def target_words(name: String) -> String:
    return "→ 結束" if name == "END" else "→ " + name


def dialogue_words(line: String) -> Tuple[String, String]:
    """A dialogue line as (what is said, what it leads to): 「買一把劍」 and 「→ bought　需 gold ≧ 10　gold 減 10」."""
    if line.startswith("*"):
        var body = String(line[byte=1:].strip())
        var target = _after(body, "->")
        body = _before(body, "->")
        var effect = _after(body, " ~ ")
        body = _before(body, " ~ ")
        var cond = _after(body, " ? ")
        body = _before(body, " ? ")
        var note = target_words(target)
        if cond.byte_length() > 0:
            note += "　需 " + condition_words("var " + cond)
        if effect.byte_length() > 0:
            note += "　" + _effect_words(effect)
        return (body, note)
    if line.startswith("->"):
        var t = String(line[byte=2:].strip())
        return ("對話結束" if t == "END" else "前往 " + t, String())
    if line.startswith("~"):
        return (_effect_words(String(line[byte=1:].strip())), String())
    if line.startswith("==="):
        return (String(line[byte=3:].strip()), String())
    if line.startswith("var "):
        var w = _words(line)
        if len(w) == 4:
            return ("變數 " + w[1] + " = " + w[3], String())
    var at = line.find(":").or_else(0)
    if at > 0:
        return (String(line[byte=:at].strip()) + "：" + String(line[byte = at + 1 :].strip()), String())
    return (line, String())
