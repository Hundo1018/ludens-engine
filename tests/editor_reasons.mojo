"""The reasons that the editor's pages show (editor/reasons.mojo): real commands are refused, and each reads in the
pages' language, without the command, a line number or a `<...>`.
"""
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import Journal
from editor.reasons import UNKNOWN, import_reason, reason


struct Check:
    var n: Int
    var bad: Int

    def __init__(out self):
        self.n = 0
        self.bad = 0

    def same(mut self, got: String, want: String, what: String):
        self.n += 1
        if got != want:
            self.bad += 1
            print("  [FAIL]", what, "->", got, "| want", want)


def main() raises:
    var c = Check()
    var ed = demo()
    var j = Journal()
    for line in [
        "add_box 0 1 0 0.5 0.5 0.5 1", "sheet_insert 0 event 1", "sheet_insert 1 when tick_mod 60", "sheet_insert 2 do add score 1",
        "sheet_insert 3 event 2", "sheet_insert 4 machine boss", "sheet_insert 5 state calm", "sheet_insert 6 state rage",
        "dialogue_insert 0 === greet", "dialogue_insert 1 merchant: hello", "dialogue_insert 2 === bye",
    ]:
        if not j.run[Standard](ed, line):
            c.same(ed.messages[len(ed.messages) - 1], "", "set up: " + line)
    var cases: List[Tuple[String, String]] = [
        ("sheet_replace 2 do add score abc", "要填整數"),
        ("sheet_replace 3 event 1", "已經有事件 1"),
        ("sheet_replace 3 event x", "事件編號要填整數"),
        ("sheet_replace 1 when tick_mod 0", "最少 1"),
        ("sheet_replace 1 when in nobody calm", "沒有狀態機 nobody"),
        ("sheet_replace 1 when in boss sleepy", "沒有狀態 sleepy"),
        ("sheet_state_rename 5 rage", "已經有狀態 rage"),
        ("sheet_state_rename 5 two words", "名稱不能有空格"),
        ("sheet_machine_rename 4 @boss", "名稱不能有空格或 #，也不能用 @ 開頭"),
        ("sheet_insert 7 go calm calm when tick_mod 5", "起點和終點要不同"),
        ("sheet_replace 2 do scene level 3", "場景名稱不能有空格"),
        ("dialogue_section_rename 0 bye", "已經有對話 bye"),
        ("dialogue_insert 2 -> nowhere", "沒有對話 nowhere"),
        ("dialogue_insert 3 * Yes -> END", "選項要接在台詞後面"),
        ("dialogue_replace 1 merchant: 已經 is above the maximum 3 -> x", "沒有成功"),
        ("select 99", "物件已經不在了"),
        ("material_new a/b", "名稱只能用英文字母、數字、_ 和 -"),
        ("material_new none", "none 不能當名稱"),
        ("asset_import assets/x.glb " + "0" * 64, "檔案還沒有載入，再選一次"),
        ("add_box 0 1 0 0 0 0 1", "大小要大於 0，質量不能小於 0"),
        ("redo", "沒有可以重做的"),
        ("no_such_command", UNKNOWN),
    ]
    for one in cases:
        if j.run[Standard](ed, one[0]):
            if "above the maximum" not in one[0]:
                c.same("it ran", one[1], one[0])
            continue
        c.same(reason(ed.messages[len(ed.messages) - 1]), one[1], one[0] + " (" + ed.messages[len(ed.messages) - 1] + ")")
    # what is in the pages' language already, and a name in front
    c.same(reason("先選取一個物件"), "先選取一個物件", "a page's own notice")
    c.same(reason("132 幀 · 12 個錯誤"), "132 幀 · 12 個錯誤", "a page's own notice with a number first")
    c.same(reason("已匯出 a.ludensdraft"), "已匯出 a.ludensdraft", "an export")
    c.same(reason("x.ludensdraft：not a ludens draft"), "x.ludensdraft：不是有效的草稿檔", "a name in front")
    c.same(reason("x.png：匯入: `x y` has a character other than letters, digits"), "x.png：檔名只能用英文字母、數字、_、- 和 .", "a file's name")
    c.same(reason("table_set loot.w005.damage: 900 is above the maximum 100"), "最多 100", "the end of the message is the number")
    c.same(reason("x.schema：line 3 has no equals sign"), "x.schema：沒有成功", "a reader's message that is not known")
    c.same(reason("x.ludensbug：不是有效的 bug 回報檔"), "x.ludensbug：不是有效的 bug 回報檔", "said already")
    c.same(reason(""), "", "nothing")
    c.same(import_reason("chunk at byte 20 runs past the end"), "檔案壞了或格式不支援", "a damaged file")
    c.same(import_reason("source is empty"), "檔案是空的", "an empty file")
    print("editor_reasons:", c.n - c.bad, "passed,", c.bad, "failed")
    if c.bad > 0:
        raise Error("editor_reasons failed")
