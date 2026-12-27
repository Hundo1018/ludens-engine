"""What the pages say when a command is refused or a file is not taken: a few words in their language.

The commands raise in English and name the line, the command and the place, for the journal, the console and
`ludens run`. Whoever taps a button needs only what to do about it: `reason(message)` finds the message in a table of
`<English with * for a name or a number>`, `<what the page says, {0} and {1} for those>`. The table's order counts: the
first that fits is used, so the narrow ones come first. A refusal that it does not know reads `沒有成功`; a notice that
is in the pages' language already stays as it is. tests/editor_reasons.mojo runs the real commands into it.
"""

comptime UNKNOWN = "沒有成功"
comptime NOTE_FRAMES = 60  # a page keeps a reason this long before a tap elsewhere takes it away


def _table() -> List[Tuple[String, String]]:
    return [
        # the game is running
        ("refused while playing", "試玩中不能改"),
        ("set before play, not while playing", "試玩中不能改"),
        ("stop playing first", "先停止試玩"),
        ("stop first", "先停止試玩"),
        ("not playing", "沒有在試玩"),
        # values
        ("is above the maximum *", "最多 {0}"),
        ("is below the minimum *", "最少 {0}"),
        ("event id must be a whole number", "事件編號要填整數"),
        ("must be a whole number", "要填整數"),
        ("is not a whole number", "要填整數"),
        ("expected an integer", "要填整數"),
        ("must be a number", "要填數字"),
        ("is not a number", "要填數字"),
        ("is not a finite number", "要填數字"),
        ("is not finite", "數字太大"),
        ("it needs double quotes", "文字前後要加 \""),
        ("has an unescaped quote", "文字裡的 \" 要寫成 \\\""),
        ("ends in a lone backslash", "文字裡的 \\ 要寫成 \\\\"),
        ("the string has the escape", "文字裡的 \\ 要寫成 \\\\"),
        ("holds a control character", "文字裡有不能用的字元"),
        ("is not a boolean", "要填 true 或 false"),
        ("the field is a vector of *", "要填 {0} 個數字"),
        ("is not one of: *", "只能是 {0}"),
        ("is not an entry of table `*`", "資料表 {0} 沒有這一列"),
        ("already has an entry `*`", "已經有 {0} 這一列"),
        ("`schema` is reserved", "編號不能用 schema"),
        ("is not an entry id", "編號只能用英文字母、數字、_ 和 -"),
        ("still to be filled", "還沒有填"),
        ("not optional", "不可空白"),
        ("is a list: ", "清單不能在這裡改"),
        ("is not an asset reference", "要填素材的編號"),
        ("a value is at most", "文字太長"),
        ("are not the same table", "這兩個檔不是同一張表"),
        ("a scene edits at most * tables", "最多開 {0} 張表"),
        ("has no entry `*`", "沒有 {0} 這一列"),
        ("has no field `*`", "沒有 {0} 這個欄位"),
        ("it never drops", "權重是 0，不會掉落"),
        ("a weight is negative", "權重不能小於 0"),
        ("is outside 0..1", "要在 0 到 1 之間"),
        ("must be <= 1", "最多 1"),
        ("must be >= 1", "最少 1"),
        ("must be >= 0", "不能小於 0"),
        ("half length >= 0", "大小要大於 0，質量不能小於 0"),
        ("and mass >= 0", "大小要大於 0，質量不能小於 0"),
        ("must be > 0", "要大於 0"),
        # names
        ("event * is defined twice", "已經有事件 {0}"),
        ("machine * is defined twice", "已經有狀態機 {0}"),
        ("state * is defined twice", "已經有狀態 {0}"),
        ("already has a state *", "已經有狀態 {0}"),
        ("section * twice", "已經有對話 {0}"),
        ("`END` is where", "END 是結尾，不能當名稱"),
        ("bad section name", "名稱不能有空格"),
        ("one word without `#`", "名稱不能有空格或 #，也不能用 @ 開頭"),
        ("needs one name", "名稱不能有空格"),
        ("expected <line> <name>", "名稱不能有空格"),
        ("bad flag name", "變數名稱只能用英文字母、數字和 _"),
        ("is not a variable name", "變數名稱不能有空格"),
        ("may only have letters, digits", "名稱只能用英文字母、數字、_ 和 -"),
        ("a material name is", "名稱只能用英文字母、數字、_ 和 -"),
        ("only letters, digits", "名稱只能用英文字母、數字、_ 和 -"),
        ("material `*` exists", "已經有材質 {0}"),
        ("means no material", "none 不能當名稱"),
        # the event sheet
        ("no machine `*` in this sheet", "沒有狀態機 {0}"),
        ("state `*` is not a state of", "沒有狀態 {0}"),
        ("`*` is not a state of", "沒有狀態 {0}"),
        ("are the same state", "起點和終點要不同"),
        ("two different bodies", "要選兩個不同的物件"),
        ("needs a scene name", "場景名稱不能有空格"),
        ("needs <", "格式不對"),
        ("unexpected `*` after the event id", "編號後面多了 {0}"),
        # a dialogue
        ("no section '*'", "沒有對話 {0}"),
        ("a choice needs a line above it", "選項要接在台詞後面"),
        ("needs a line above it", "動作要接在台詞後面"),
        ("a choice needs text", "選項要有文字"),
        ("has either '->'", "台詞後面不能同時有選項和動作"),
        ("condition must be", "條件要寫成 gold >= 10"),
        ("effect must be", "效果要寫成 gold += 10"),
        ("text before the first", "台詞要放在對話裡"),
        # bodies, materials, the graph
        ("is not a live body", "物件已經不在了"),
        ("is not a body", "沒有這個物件"),
        ("is not in this scene", "沒有這個物件"),
        ("nothing selected", "先選取一個物件"),
        ("nothing is selected", "先選取一個物件"),
        ("the selection is empty", "先選取一個物件"),
        ("holds this body", "有關節連著這個物件"),
        ("holds body", "有關節連著這個物件"),
        ("a static body has no mass", "固定的物件沒有質量"),
        ("at most * materials", "最多 {0} 種材質"),
        ("no material `*`", "沒有材質 {0}"),
        ("nothing changes", "沒有改變"),
        ("already has these settings", "沒有改變"),
        ("that edge exists", "已經連著了"),
        ("nothing to undo", "沒有可以復原的"),
        ("nothing to redo", "沒有可以重做的"),
        # files
        ("already has these bytes", "已經匯入過這個檔"),
        ("no importer for", "不支援這種檔"),
        ("at most * sources", "最多匯入 {0} 個檔"),
        ("imported sources would be", "素材的總大小超過上限"),
        ("source is larger than", "檔案太大"),
        ("source is empty", "檔案是空的"),
        ("not loaded", "檔案還沒有載入，再選一次"),
        ("has a character other than", "檔名只能用英文字母、數字、_、- 和 ."),
        ("a path is 1 ..", "檔名太長"),
        ("over the autosave's", "場景太大，不能自動存"),
        ("draft version", "草稿的版本不同"),
        ("not a ludens draft", "不是有效的草稿檔"),
        ("not a readable draft", "不是有效的草稿檔"),
        ("the draft", "不是有效的草稿檔"),
        ("(the page takes at most *)", "列數超過 {0}"),
        ("asset_import", "檔案讀不了"),
        ("table_open", "檔案讀不了"),
        # done
        ("saved the scene", "已儲存"),
        ("reloaded the scene", "已重新載入"),
        ("reload failed", "重新載入失敗"),
    ]


def _fits(text: String, pattern: String, says: String) -> Optional[String]:
    """`says` with the names filled in, when `pattern` is in `text`: at most one `*`, which runs to what follows it, else
    to the end. The last place counts: what a person typed comes before the reason."""
    guard case .some(star) = pattern.find("*") else:
        if pattern in text:
            return says
        return None
    var head = String(pattern[byte=:star])
    var tail = String(pattern[byte = star + 1 :])
    var end = text.byte_length()
    if tail.byte_length() > 0:
        guard case .some(e) = text.rfind(tail) else:
            return None
        end = e
    var before = String(text[byte=:end])
    guard case .some(at) = before.rfind(head) else:
        return None
    return says.replace("{0}", String(before[byte = at + head.byte_length() :]).replace("`", ""))


def _pages_own(text: String) -> Bool:
    """Not one of the commands' messages, which start with a command's or a reader's name in small letters."""
    var b = text.as_bytes()
    if len(b) == 0 or b[0] < UInt8(ord("a")) or b[0] > UInt8(ord("z")):
        return True
    return ": " not in text


def _english(text: String) -> Bool:
    """Words and nothing of the pages' language: a message of a reader or a command."""
    if " " not in text:
        return False
    for b in text.as_bytes():
        if b >= 0x80:
            return False
    return True


def reason(message: String) -> String:
    """`message` as the pages say it. `<name>：<message>` keeps the name of the file or the button in front."""
    if case .some(k) = message.find("："):
        var after = k + "：".byte_length()
        var rest = String(message[byte=after:])
        var why = reason_or(rest, String())
        if why.byte_length() > 0:
            return String(message[byte=:after]) + why
        if _english(rest):
            return String(message[byte=:after]) + UNKNOWN
    return reason_or(message, message if _pages_own(message) else String(UNKNOWN))


def reason_or(message: String, other: String) -> String:
    """What the table has for `message`, else `other`."""
    for row in _table():
        if case .some(said) = _fits(message, row[0], row[1]):
            return said
    return other


def import_reason(error: String) -> String:
    """Why an importer did not take a file. What is wrong inside it (which chunk, at which byte) is for the console."""
    return reason_or(error, String("檔案壞了或格式不支援"))
