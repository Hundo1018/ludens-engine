"""The parts of a line that the pages edit one by one (editor/line_fields.mojo, #10): each field's text, writing it back
leaves the rest byte for byte, and optional parts of a dialogue choice come and go with their mark.
`pixi run -e wasm test-editor`."""
from editor.line_fields import LineFieldKind, line_fields, next_op, with_field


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



def main() raises:
    var c = Check()
    var lines = ["when tick_mod 30", "when var hp < 20", "when exists @3", "when below @3 -2", "when on boom", "when key Space", "when pressed KeyJ",
                 "when touching @1 @2", "when in boss angry", "do add score 1", "do set hp 30", "do velocity @1 0 5 0", "do impulse @1 1 2 3",
                 "do remove @4", "do emit boom", "do spawn_box b 0 5 0 .4 .4 .4 1", "do spawn_sphere s 1 2 3 0.2 1", "do sound 3", "do scene next",
                 "do enter boss angry", "state 憤怒", "go a b when var hp < 20", "-> END", "~ gold += 5", "* 買 ? gold >= 10 ~ gold += -10 -> bought", "老闆: 你好"]
    var counts = [1, 3, 1, 2, 1, 1, 1, 2, 2, 2, 2, 4, 4, 1, 1, 8, 6, 1, 1, 2, 1, 5, 1, 3, 4, 2]
    for i in range(len(lines)):
        var fs = line_fields(lines[i])
        c.ok(len(fs) == counts[i] and fs[0].kind != LineFieldKind.whole, "`" + lines[i] + "`: " + String(len(fs)) + " parts, want " + String(counts[i]))
        for f in fs:
            c.ok(with_field(lines[i], f, f.text(lines[i])) == lines[i], "`" + lines[i] + "`: writing back 「" + f.label + "」 changes nothing")
            var x = with_field(lines[i], f, "9劍")
            c.ok("9劍" in x and x.byte_length() == lines[i].byte_length() - f.text(lines[i]).byte_length() + String("9劍").byte_length(),
                "`" + lines[i] + "`: only 「" + f.label + "」 changes: " + x)
    c.ok(line_fields("when exists @3")[0].kind == LineFieldKind.body and line_fields("state a")[0].kind == LineFieldKind.name, "kinds: a body, a state's name")
    var go = line_fields("go a b when tick_mod 3", "boss")
    c.ok(go[0].kind == LineFieldKind.state and go[0].of == "boss" and go[1].text("go a b when tick_mod 3") == "b", "a transition's states know their machine")
    # not understood, or cut short: one field, the whole line
    for t in ["", " ", "nonsense", "when", "when var hp", "do spawn_box b", "event 0", "machine boss", "=== shop", "var gold = 3", "go a"]:
        var fs = line_fields(t)
        c.ok(len(fs) == 1 and fs[0].kind == LineFieldKind.whole and fs[0].text(t) == t, "`" + t + "`: one field, itself")
    # extra spaces stay
    c.ok(with_field("when  var   hp  <  20", line_fields("when  var   hp  <  20")[2], "7") == "when  var   hp  <  7", "extra spaces stay where they were")
    # a choice's optional parts
    var bare = "* 離開 -> END"
    var fs = line_fields(bare)
    c.ok(len(fs) == 4 and fs[1].text(bare) == "" and fs[2].text(bare) == "", "a choice without a condition or an effect: both parts empty")
    var with_c = with_field(bare, fs[1], "gold >= 10")
    c.ok(with_c == "* 離開 ? gold >= 10 -> END", "a condition added: " + with_c)
    var both = with_field(with_c, line_fields(with_c)[2], "gold += -10")
    c.ok(both == "* 離開 ? gold >= 10 ~ gold += -10 -> END", "an effect added: " + both)
    c.ok(with_field(both, line_fields(both)[1], "") == "* 離開 ~ gold += -10 -> END", "the condition emptied: its mark goes too: " + with_field(both, line_fields(both)[1], ""))
    c.ok(with_field(with_c, line_fields(with_c)[1], "") == bare, "and the bare choice is back")
    # comparisons go round
    var op = String("<")
    var seen = 0
    for _ in range(6):
        op = next_op(op)
        seen += 1
    c.ok(op == "<" and seen == 6 and next_op("?") == "==", "six taps on a comparison come back to it")

    print("editor_line_fields:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error(String(c.failed) + " checks failed")

