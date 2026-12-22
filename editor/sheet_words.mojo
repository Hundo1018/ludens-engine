"""Event sheet and dialogue lines as sentences for the editor's pages (#10): `when var hp < 200` reads 「hp < 200」 and
`do spawn_sphere spark 0 6 -7 0.2 1` reads 「產生球 spark 在 (0, 6, -7)」.

The stored text stays what game/eventsheet.mojo and game/dialogue_text.mojo parse; these functions only say it. The caller
replaces body references (`@3`) by names first. A line that is not understood is returned as it is, never hidden.
Standard library only; tests/editor_sheet_words.mojo checks every condition and action of the two formats."""
from editor.icon_lines import (
    IC_ARROW, IC_BOX, IC_DOWNLOAD, IC_CLOCK, IC_COMMENT, IC_DELETE, IC_EVENT, IC_EYE, IC_KEYBOARD, IC_MAP,
    IC_MOVE, IC_SLIDERS, IC_SOUND, IC_SPHERE, IC_STATE, IC_TRIGGER,
)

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


def condition_words(text: String) -> String:
    """What a condition says; `text` is the line without `when`."""
    var w = _words(text)
    var n = len(w)
    if n == 2 and w[0] == "tick_mod":
        return _ticks(w[1])
    if n == 4 and w[0] == "var":
        return w[1] + " " + op_text(w[2]) + " " + w[3]
    if n == 2 and w[0] == "exists":
        return w[1] + " 還在"
    if n == 3 and w[0] == "below":
        return w[1] + " 低於高度 " + w[2]
    if n == 2 and w[0] == "on":
        return "收到訊號 " + w[1]
    if n == 2 and w[0] == "key":
        return "按住 " + w[1]
    if n == 2 and w[0] == "pressed":
        return "按下 " + w[1]
    if n == 3 and w[0] == "touching":
        return w[1] + " 碰到 " + w[2]
    if n == 3 and w[0] == "in":
        return w[1] + " 在狀態 " + w[2]
    return text


def action_words(text: String) -> String:
    """What an action does; `text` is the line without `do`."""
    var w = _words(text)
    var n = len(w)
    if n == 3 and w[0] == "add":
        if w[2].startswith("-") and w[2].byte_length() > 1:
            return w[1] + " 減 " + String(w[2][byte=1:])
        return w[1] + " 加 " + w[2]
    if n == 3 and w[0] == "set":
        return "設定 " + w[1] + " = " + w[2]
    if n == 5 and w[0] == "velocity":
        return "設定 " + w[1] + " 的速度 " + _point(w, 2)
    if n == 5 and w[0] == "impulse":
        return "推 " + w[1] + " " + _point(w, 2)
    if n == 2 and w[0] == "remove":
        return "移除 " + w[1]
    if n == 2 and w[0] == "emit":
        return "送出訊號 " + w[1]
    if n == 9 and w[0] == "spawn_box":
        return "產生方塊 " + w[1] + " 在 " + _point(w, 2)
    if n == 7 and w[0] == "spawn_sphere":
        return "產生球 " + w[1] + " 在 " + _point(w, 2)
    if n == 2 and w[0] == "sound":
        return "播放音效 " + w[1]
    if n == 2 and w[0] == "scene":
        return "換到場景 " + w[1]
    if n == 3 and w[0] == "enter":
        return w[1] + " 切到狀態 " + w[2]
    return text


def line_icon(line: String) -> Int:
    """The icon of a condition or an action line, with or without its `when` / `do`."""
    var w = _words(line)
    if len(w) > 1 and (w[0] == "when" or w[0] == "do"):
        w = _words(_from(w, 1))
    var k = w[0] if len(w) > 0 else String()
    if k == "tick_mod":
        return IC_CLOCK
    if k == "var" or k == "add" or k == "set":
        return IC_SLIDERS
    if k == "exists":
        return IC_EYE
    if k == "below":
        return IC_DOWNLOAD
    if k == "on" or k == "emit":
        return IC_EVENT
    if k == "key" or k == "pressed":
        return IC_KEYBOARD
    if k == "touching":
        return IC_TRIGGER
    if k == "in" or k == "enter" or k == "state":
        return IC_STATE
    if k == "velocity" or k == "impulse":
        return IC_MOVE
    if k == "remove":
        return IC_DELETE
    if k == "spawn_box":
        return IC_BOX
    if k == "spawn_sphere":
        return IC_SPHERE
    if k == "sound":
        return IC_SOUND
    if k == "scene":
        return IC_MAP
    if k == "->" or k == "go":
        return IC_ARROW
    return IC_COMMENT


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
    var names = [
        "tick_mod", "計時", "var", "比較變數", "exists", "物件存在", "below", "高度低於", "on", "收到訊號", "key", "按住按鍵",
        "pressed", "按下按鍵", "touching", "物件碰撞", "in", "處於狀態", "add", "變數加減", "set", "設定變數", "velocity", "設定速度",
        "impulse", "施加衝量", "remove", "移除物件", "emit", "送出訊號", "spawn_box", "產生方塊", "spawn_sphere", "產生球",
        "sound", "播放音效", "scene", "切換場景", "enter", "切換狀態",
    ]
    var w = _words(text)
    for i in range(0, len(names), 2):
        if len(w) > 0 and names[i] == w[0]:
            return String(names[i + 1])
    return text


def _after(text: String, mark: String) -> String:
    var at = text.find(mark).or_else(-1)
    return String(text[byte = at + mark.byte_length() :].strip()) if at >= 0 else String()


def _before(text: String, mark: String) -> String:
    var at = text.find(mark).or_else(-1)
    return String((text[byte=:at] if at >= 0 else text[byte=:]).strip())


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
    var at = line.find(":").or_else(-1)
    if at > 0:
        return (String(line[byte=:at].strip()) + "：" + String(line[byte = at + 1 :].strip()), String())
    return (line, String())
