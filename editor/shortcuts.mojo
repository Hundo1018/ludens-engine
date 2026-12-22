"""Desktop shortcuts of the editor module (#10 step 9): the keys are actions of the module's own map (`docs/input.md`), and
each action is one line a button of the A2 screen sends too, so the journal of a key and of a tap is the same.

`EDITOR_ACTIONS` is the map (`EditorMode.actions_text`); `shortcuts_of(input)` reads one frame of it and names what was
asked, in the order the keys were listed here; `SHORTCUTS` is what the 說明 panel shows. Left Ctrl or left Cmd is the
modifier (the web shell's key table has no right-hand modifiers); Shift only changes Ctrl+Z into a redo."""
from game.game_input import GameInput
from ui.immediate import KEY_BACKSPACE, KEY_DELETE, KEY_END, KEY_ENTER, KEY_HOME, KEY_LEFT, KEY_NONE, KEY_RIGHT

comptime EDITOR_ACTIONS = """ludens-actions 1
action ctrl button
action meta button
action shift button
action tool_brush button
action tool_marquee button
action key_z button
action key_y button
action key_c button
action key_v button
action play button
action delete button
action escape button
action help button
action edit_back button
action edit_del button
action edit_left button
action edit_right button
action edit_home button
action edit_end button
action edit_enter button
bind ctrl key:ControlLeft
bind meta key:MetaLeft
bind shift key:ShiftLeft
bind tool_brush key:KeyB
bind tool_marquee key:KeyM
bind key_z key:KeyZ
bind key_y key:KeyY
bind key_c key:KeyC
bind key_v key:KeyV
bind play key:F5
bind delete key:Delete
bind delete key:Backspace
bind escape key:Escape
bind help key:KeyH
bind edit_back key:Backspace
bind edit_del key:Delete
bind edit_left key:ArrowLeft
bind edit_right key:ArrowRight
bind edit_home key:Home
bind edit_end key:End
bind edit_enter key:Enter
"""

comptime SC_NONE = 0
comptime SC_SELECT = 1
comptime SC_BRUSH = 2
comptime SC_MARQUEE = 3
comptime SC_UNDO = 4
comptime SC_REDO = 5
comptime SC_PLAY = 6
comptime SC_DELETE = 7
comptime SC_COPY = 8
comptime SC_PASTE = 9
comptime SC_ESCAPE = 10
comptime SC_HELP = 11


@fieldwise_init
struct Shortcut(Copyable, Movable):
    var keys: String
    var what: String


def shortcut_table() -> List[Shortcut]:
    """The keys and what they do, for the 說明 panel (the order is the panel's)."""
    var t = List[Shortcut]()
    t.append(Shortcut("V", "選取"))
    t.append(Shortcut("B", "畫筆"))
    t.append(Shortcut("M", "框選"))
    t.append(Shortcut("Ctrl+Z / Cmd+Z", "復原"))
    t.append(Shortcut("Ctrl+Shift+Z / Ctrl+Y", "重做"))
    t.append(Shortcut("F5", "試玩 / 停止"))
    t.append(Shortcut("Delete / Backspace", "刪除選取的物體（一步復原）"))
    t.append(Shortcut("Ctrl+C / Ctrl+V", "複製選取的第一個物體 / 貼在畫面中央"))
    t.append(Shortcut("Esc", "關閉選單，再按一次取消選取"))
    t.append(Shortcut("H", "這個說明"))
    return t^


def shortcuts_of(input: GameInput) -> List[Int]:
    """What the keys pressed this frame ask for, in a fixed order. A modifier alone asks for nothing; Ctrl or Cmd with V is
    a paste, a bare V the select tool."""
    var out = List[Int]()
    var mod = input.down("ctrl") or input.down("meta")
    if not mod:
        if input.pressed("key_v"):
            out.append(SC_SELECT)
        if input.pressed("tool_brush"):
            out.append(SC_BRUSH)
        if input.pressed("tool_marquee"):
            out.append(SC_MARQUEE)
        if input.pressed("help"):
            out.append(SC_HELP)
    else:
        if input.pressed("key_z"):
            out.append(SC_REDO if input.down("shift") else SC_UNDO)
        if input.pressed("key_y"):
            out.append(SC_REDO)
        if input.pressed("key_c"):
            out.append(SC_COPY)
        if input.pressed("key_v"):
            out.append(SC_PASTE)
    if input.pressed("play"):
        out.append(SC_PLAY)
    if input.pressed("delete"):
        out.append(SC_DELETE)
    if input.pressed("escape"):
        out.append(SC_ESCAPE)
    return out^


def text_key_of(input: GameInput) -> Int:
    """The editing key of a text field that went down this frame, as `Ui` names it (KEY_BACKSPACE ...), or KEY_NONE. The
    shortcuts above stand still while a text field has focus, so a typed `b` is a letter and not the brush."""
    if input.pressed("edit_back"):
        return KEY_BACKSPACE
    if input.pressed("edit_del"):
        return KEY_DELETE
    if input.pressed("edit_left"):
        return KEY_LEFT
    if input.pressed("edit_right"):
        return KEY_RIGHT
    if input.pressed("edit_home"):
        return KEY_HOME
    if input.pressed("edit_end"):
        return KEY_END
    if input.pressed("edit_enter"):
        return KEY_ENTER
    return KEY_NONE
