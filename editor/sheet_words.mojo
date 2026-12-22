"""Event sheet and dialogue lines as sentences for the editor's pages (#10): `when var hp < 200` reads 「hp < 200」 and
`do spawn_sphere spark 0 6 -7 0.2 1` reads 「產生球 spark 在 (0, 6, -7)」.

The stored text stays what game/eventsheet.mojo and game/dialogue_text.mojo parse; these functions only say it. The caller
replaces body references (`@3`) by names first. A line that is not understood is returned as it is, never hidden.
Standard library only; tests/editor_sheet_words.mojo checks every condition and action of the two formats."""
from editor.icon_lines import (
    IC_ARROW, IC_BOX, IC_DOWNLOAD, IC_CLOCK, IC_COMMENT, IC_CURVE, IC_DELETE, IC_DUP, IC_EVENT, IC_EYE, IC_KEYBOARD, IC_MAP,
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
    """Every n-th tick, with the seconds where they are a round tenth."""
    if n == "1":
        return "每一幀"
    var out = "每 " + n + " 幀"
    try:
        var t = Int(n)
        if t >= TICKS_PER_SECOND // 10 and t * 10 % TICKS_PER_SECOND == 0:
            var tenths = t * 10 // TICKS_PER_SECOND
            out += "（" + String(tenths // 10) + ("." + String(tenths % 10) if tenths % 10 != 0 else String()) + " 秒）"
    except:
        pass
    return out^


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


def when_words(text: String) -> String:
    """A condition with its 當; every tick is not a condition, so it reads without one."""
    var c = condition_words(text)
    return c if text.strip() == "tick_mod 1" else "當 " + c


def line_words(line: String) -> String:
    """A line inside an event or a machine: 「當 …」, 「產生球 …」, a state's name, 「a → b：當 …」."""
    var w = _words(line)
    if len(w) == 0:
        return line
    if w[0] == "when":
        return when_words(_from(w, 1))
    if w[0] == "do":
        return action_words(_from(w, 1))
    if w[0] == "state" and len(w) == 2:
        return w[1]
    if w[0] == "go" and len(w) > 4 and w[3] == "when":
        return w[1] + " → " + w[2] + "：" + when_words(_from(w, 4))
    if w[0] == "event":
        return event_name(line)
    if w[0] == "machine":
        return "狀態機 · " + _from(w, 1)
    return line


def go_when(line: String) -> String:
    """「當 …」 of a `go` line."""
    var w = _words(line)
    return when_words(_from(w, 4)) if len(w) > 4 else String()


def event_name(line: String) -> String:
    var w = _words(line)
    var out = "事件 " + (w[1] if len(w) > 1 else String("?"))
    for i in range(2, len(w)):
        if w[i] == "once":
            out += "（只執行一次）"
        elif w[i] == "parent" and i + 1 < len(w):
            out += "（事件 " + w[i + 1] + " 成立時）"
    return out^


def _once(block: List[String]) -> Bool:
    var w = _words(block[0]) if len(block) > 0 else List[String]()
    for i in range(2, len(w)):
        if w[i] == "once":
            return True
    return False


def event_title(block: List[String]) -> String:
    """An event as one sentence, 「當 A，而且 B」; `block` is its header and the lines after it. An event that runs once on
    the first tick is the start of the game."""
    var out = String()
    var each = False
    for i in range(1, len(block)):
        if block[i].startswith("when "):
            var c = String(block[i][byte=5:].strip())
            if c == "tick_mod 1":  # true on every tick: it adds nothing to another condition
                each = True
                continue
            out += ("當 " if out.byte_length() == 0 else "，而且 ") + condition_words(c)
    if out.byte_length() == 0:
        return String("當 遊戲開始" if _once(block) else "每一幀")
    return out^


def event_note(block: List[String]) -> String:
    """What an event does: 「A、B」, and whether it runs once or under another event."""
    var out = String()
    var starts = event_title(block) == "當 遊戲開始"
    for i in range(1, len(block)):
        if block[i].startswith("do "):
            out += ("" if out.byte_length() == 0 else "、") + action_words(String(block[i][byte=3:]))
    if out.byte_length() == 0:
        out = "還沒有動作"
    var w = _words(block[0]) if len(block) > 0 else List[String]()
    for i in range(2, len(w)):
        if w[i] == "once" and not starts:
            out = "只做一次：" + out
        elif w[i] == "parent" and i + 1 < len(w):
            out = "事件 " + w[i + 1] + " 成立時：" + out
    return out^


def template_words(text: String) -> Tuple[String, String]:
    """A line that 加條件 or 加動作 offers, as (the kind of line, what it says as it will be written)."""
    var w = _words(text)
    if len(w) < 2:
        return (text, String())
    var k = w[1]
    var says = condition_words(_from(w, 1)) if w[0] == "when" else action_words(_from(w, 1))
    var names = [
        "tick_mod", "每隔一段時間", "var", "變數達到某個值", "exists", "物體還在", "below", "物體掉到某個高度以下", "on", "收到訊號",
        "key", "按住按鍵", "pressed", "按下按鍵", "touching", "兩個物體碰到", "in", "狀態機在某個狀態", "add", "變數加減",
        "set", "設定變數", "velocity", "設定物體的速度", "impulse", "推物體一下", "remove", "移除物體", "emit", "送出訊號",
        "spawn_box", "產生方塊", "spawn_sphere", "產生球", "sound", "播放音效", "scene", "換到別的場景", "enter", "切換狀態",
    ]
    for i in range(0, len(names), 2):
        if names[i] == k:
            return (String(names[i + 1]), "例：" + says)
    return (says, String())


def _after(text: String, mark: String) -> String:
    var at = text.find(mark)
    return String(text[byte = at + mark.byte_length() :].strip()) if at >= 0 else String()


def _before(text: String, mark: String) -> String:
    var at = text.find(mark)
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
    """A dialogue line as (what is said, what it leads to): 「選項：買一把劍」 and 「→ bought　gold ≧ 10 才有　gold 減 10」."""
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
            note += "　要有 " + condition_words("var " + cond)
        if effect.byte_length() > 0:
            note += "　選了 " + _effect_words(effect)
        return ("選項：" + body, note)
    if line.startswith("->"):
        var t = String(line[byte=2:].strip())
        return ("對話結束" if t == "END" else "接到 " + t, String())
    if line.startswith("~"):
        return (_effect_words(String(line[byte=1:].strip())), String())
    if line.startswith("==="):
        return (String(line[byte=3:].strip()), String())
    if line.startswith("var "):
        var w = _words(line)
        if len(w) == 4:
            return (w[1] + " 一開始是 " + w[3], String())
    var at = line.find(":")
    if at > 0:
        return (String(line[byte=:at].strip()) + "：" + String(line[byte = at + 1 :].strip()), String())
    return (line, String())
