"""Event sheet and dialogue lines as sentences (editor/sheet_words.mojo, #10): every condition and action of
game/eventsheet.mojo, the dialogue lines, and lines nobody understands, which come back as they are.
`pixi run -e wasm test-editor`."""
from editor.icon_lines import IC_COMMENT
from editor.sheet_words import action_words, condition_words, dialogue_words, event_note, event_title, line_icon, line_words, op_text, template_words


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)



def pairs(mut c: Check, what: String, got: List[String], want: List[String]):
    c.ok(len(got) == len(want), what + ": as many as expected")
    for i in range(min(len(got), len(want))):
        c.ok(got[i] == want[i], what + ": got 「" + got[i] + "」, want 「" + want[i] + "」")


def main() raises:
    var c = Check()
    var conds = ["tick_mod 1", "tick_mod 30", "tick_mod 300", "tick_mod 7", "var hp <= 20", "exists @3", "below @3 -2", "on boom", "key Space",
                 "pressed KeyJ", "touching @1 @2", "in boss angry"]
    var says = List[String]()
    for t in conds:
        says.append(condition_words(t))
        c.ok(line_icon("when " + t) != IC_COMMENT, "an icon for `when " + t + "`")
        c.ok(template_words("when " + t)[0] != condition_words(t), "a name for the kind of `when " + t + "`")
    pairs(c, "conditions", says, ["每一幀", "每 30 幀（0.5 秒）", "每 300 幀（5 秒）", "每 7 幀", "hp ≦ 20", "@3 還在", "@3 低於高度 -2", "收到訊號 boom",
                                  "按住 Space", "按下 KeyJ", "@1 碰到 @2", "boss 在狀態 angry"])
    var acts = ["add score 1", "add hp -5", "set hp 30", "velocity @1 0 5 0", "impulse @1 1 2 3", "remove @4", "emit boom",
                "spawn_box b 0 5 0 .4 .4 .4 1", "spawn_sphere s 1 2 3 0.2 1", "sound 3", "scene next", "enter boss angry"]
    says = List[String]()
    for t in acts:
        says.append(action_words(t))
        c.ok(line_icon("do " + t) != IC_COMMENT, "an icon for `do " + t + "`")
    pairs(c, "actions", says, ["score 加 1", "hp 減 5", "設定 hp = 30", "設定 @1 的速度 (0, 5, 0)", "推 @1 (1, 2, 3)", "移除 @4", "送出訊號 boom",
                               "產生方塊 b 在 (0, 5, 0)", "產生球 s 在 (1, 2, 3)", "播放音效 3", "換到場景 next", "boss 切到狀態 angry"])
    # not understood: never hidden
    for t in ["", "nonsense", "var hp", "tick_mod", "spawn_box b 0", "touching @1", "劍 盾 甲"]:
        c.ok(condition_words(t) == t and action_words(t) == t and line_words(t) == t, "`" + t + "` comes back as it is")
    c.ok(condition_words("tick_mod 99999999999999999999") == "每 99999999999999999999 幀", "a number too large for Int is still said")
    c.ok(op_text("==") == "=" and op_text("!=") == "≠" and op_text(">=") == "≧" and op_text("<") == "<", "comparisons")
    c.ok(line_words("go a b when var hp < 20") == "a → b：當 hp < 20" and line_words("state 憤怒") == "憤怒", "a transition and a state")
    # an event as one sentence
    c.ok(event_title(["event 0 once", "do set hp 30"]) == "當 遊戲開始" and event_note(["event 0 once", "do set hp 30"]) == "設定 hp = 30", "once with no condition: the start of the game")
    c.ok(event_title(["event 1"]) == "每一幀" and event_note(["event 1"]) == "還沒有動作", "an empty event")
    c.ok(event_title(["event 1", "when tick_mod 1", "when key Space", "when var hp > 0"]) == "當 按住 Space，而且 hp > 0", "every tick adds nothing to other conditions")
    c.ok(event_note(["event 2 parent 1 once", "when key Space", "do sound 1", "do sound 2"]).startswith("只做一次：") or
         event_note(["event 2 parent 1 once", "when key Space", "do sound 1", "do sound 2"]).startswith("事件 1 成立時："), "once and parent are said")
    # dialogue
    var d = dialogue_words("* 買一把劍 ? gold >= 10 ~ gold += -10 -> bought")
    c.ok(d[0] == "選項：買一把劍" and d[1] == "→ bought　要有 gold ≧ 10　選了 gold 減 10", "a choice: " + d[0] + " / " + d[1])
    d = dialogue_words("* 離開 -> END")
    c.ok(d[0] == "選項：離開" and d[1] == "→ 結束", "a choice that ends it")
    c.ok(dialogue_words("老闆: 時間: 三點")[0] == "老闆：時間: 三點", "only the first colon parts who speaks")
    c.ok(dialogue_words("-> END")[0] == "對話結束" and dialogue_words("=== shop")[0] == "shop", "a jump and a section")
    c.ok(dialogue_words("")[0] == "" and dialogue_words("什麼都不是")[0] == "什麼都不是", "not understood: as it is")

    print("editor_sheet_words:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error(String(c.failed) + " checks failed")

