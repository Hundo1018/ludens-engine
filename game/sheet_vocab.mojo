"""The words of an event sheet, each defined once: its argument list, what the parser says when it is wrong, and how the
editor names, words, draws and edits it (#485).

`game/eventsheet.mojo` parses by these rows, `editor/sheet_words.mojo` says a line with them, `editor/line_fields.mojo`
cuts a line into its fields and `editor/sheet_edit.mojo` offers their `example`s. A new condition is a case of `CondWord`
and one row of `CONDITIONS` here; the compiler then asks for the parser's branch (its `match` covers every case).

Standard library only: the editor pages that word a line do not need the engine. tests/sheet_vocab.mojo."""


enum CondWord(Equatable, ImplicitlyCopyable):
    """What follows `when`."""

    case tick_mod
    case compare
    case exists
    case below
    case on
    case key
    case pressed
    case touching
    case in_state


enum ActWord(Equatable, ImplicitlyCopyable):
    """What follows `do`."""

    case add
    case assign
    case velocity
    case impulse
    case remove
    case emit
    case spawn_box
    case spawn_sphere
    case sound
    case scene
    case enter


@fieldwise_init
struct Word[K: Equatable & ImplicitlyCopyable & Deinitable](Copyable, ImplicitlyCopyable, Movable):
    var kind: Self.K
    var word: StaticString  # as it is written in a sheet
    var needs: StaticString  # its arguments, for the error `<word> needs <needs>`
    var fields: StaticString  # one `label` or `label:kind` per argument, split by `|`; kind: op, body, state (default: typed)
    var says: StaticString  # the line as a sentence: {1} is the first argument, {1:how} worded as editor/sheet_words.mojo does
    var name: StaticString  # what it does, in the lists that add one
    var icon: StaticString  # by its name in editor/web/icons.mjs
    var example: StaticString  # the line those lists add; empty: not offered

    def args(self) -> Int:
        """How many arguments it takes."""
        var n = 1
        for b in self.fields.as_bytes():
            if b == 124:
                n += 1
        return n


comptime CONDITIONS: Array[Word[CondWord], 9] = [
    Word[CondWord](.tick_mod, "tick_mod", "one number", "每幾幀", "{1:ticks}", "計時", "clock", "tick_mod 30"),
    Word[CondWord](.compare, "var", "<name> <op> <number>", "變數|比較:op|數值", "{1} {2:op} {3}", "比較變數", "sliders", "var score >= 1"),
    Word[CondWord](.exists, "exists", "a body handle", "物件:body", "{1} 還在", "物件存在", "eye", "exists @0"),
    Word[CondWord](.below, "below", "<handle> <y>", "物件:body|高度", "{1} 低於高度 {2}", "高度低於", "download", "below @0 -2"),
    Word[CondWord](.on, "on", "a signal name", "訊號", "收到訊號 {1}", "收到訊號", "event", "on go"),
    Word[CondWord](.key, "key", "an input name", "按鍵", "按住 {1}", "按住按鍵", "keyboard", "key fire"),
    Word[CondWord](.pressed, "pressed", "an input name", "按鍵", "按下 {1}", "按下按鍵", "keyboard", "pressed fire"),
    Word[CondWord](.touching, "touching", "two body handles", "物件:body|碰到:body", "{1} 碰到 {2}", "物件碰撞", "trigger", "touching @0 @1"),
    Word[CondWord](.in_state, "in", "<machine> <state>", "狀態機|狀態:state", "{1} 在狀態 {2}", "處於狀態", "state", ""),
]

comptime ACTIONS: Array[Word[ActWord], 11] = [
    Word[ActWord](.add, "add", "<name> <number>", "變數|數值", "{1} {2:change}", "變數加減", "sliders", "add score 1"),
    Word[ActWord](.assign, "set", "<name> <number>", "變數|數值", "設定 {1} = {2}", "設定變數", "sliders", "set score 0"),
    Word[ActWord](.velocity, "velocity", "<handle> <x> <y> <z>", "物件:body|x|y|z", "設定 {1} 的速度 {2:point}", "設定速度", "move", "velocity @0 0 5 0"),
    Word[ActWord](.impulse, "impulse", "<handle> <x> <y> <z>", "物件:body|x|y|z", "推 {1} {2:point}", "施加衝量", "move", "impulse @0 0 5 0"),
    Word[ActWord](.remove, "remove", "a body handle", "物件:body", "移除 {1}", "移除物件", "delete", "remove @0"),
    Word[ActWord](.emit, "emit", "a signal name", "訊號", "送出訊號 {1}", "送出訊號", "event", "emit go"),
    Word[ActWord](.spawn_box, "spawn_box", "<var> <x> <y> <z> <hx> <hy> <hz> <mass>", "名稱|x|y|z|半寬 x|半高 y|半深 z|質量", "產生方塊 {1} 在 {2:point}", "產生方塊", "box", "spawn_box b 0 5 0 .4 .4 .4 1"),
    Word[ActWord](.spawn_sphere, "spawn_sphere", "<var> <x> <y> <z> <radius> <mass>", "名稱|x|y|z|半徑|質量", "產生球 {1} 在 {2:point}", "產生球", "sphere", "spawn_sphere b 0 5 0 .3 1"),
    Word[ActWord](.sound, "sound", "a cue number", "音效", "播放音效 {1}", "播放音效", "sound", "sound 0"),
    Word[ActWord](.scene, "scene", "a scene name", "場景", "換到場景 {1}", "切換場景", "map", "scene level2"),
    Word[ActWord](.enter, "enter", "<machine> <state>", "狀態機|狀態:state", "{1} 切到狀態 {2}", "切換狀態", "state", ""),
]


def find_word[K: Equatable & ImplicitlyCopyable & Deinitable, N: Int](table: Array[Word[K], N], word: String) -> Optional[Word[K]]:
    for w in table:
        if word == w.word:
            return w
    return None


def condition(word: String) -> Optional[Word[CondWord]]:
    return find_word(materialize[CONDITIONS](), word)


def action(word: String) -> Optional[Word[ActWord]]:
    return find_word(materialize[ACTIONS](), word)


def word_list[K: Equatable & ImplicitlyCopyable & Deinitable, N: Int](table: Array[Word[K], N]) -> String:
    """`tick_mod, var, exists, ...`: what an error offers in place of a word it does not know."""
    var out = String()
    for w in table:
        out += (", " if out.byte_length() > 0 else "") + String(w.word)
    return out^


def examples[K: Equatable & ImplicitlyCopyable & Deinitable, N: Int](table: Array[Word[K], N]) -> List[String]:
    """The lines the editor offers to add, in the table's order."""
    var out = List[String]()
    for w in table:
        if w.example.byte_length() > 0:
            out.append(String(w.example))
    return out^
