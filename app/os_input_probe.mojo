"""A module that calls the directory, dialog and text input imports (ludens-engine #8) and runs a `ui/` text field over them, so
a test can drive them from JS: tests/test_os_input.mjs under node, scripts/os_web_check.py in Chrome.

Kept apart from app/os_probe.mojo, which the native shells link (scripts/w2c_host.py): they do not implement these imports yet."""
from std.memory import Layout, alloc
from os import os_dir_list_request, os_file_open_dialog, os_file_save_dialog, os_text_input_end, os_text_input_rect, os_text_input_start
from os_router import OsRouter
from os_text import OsTextInput
from ui.draw import CMD_TEXT
from ui.geom import Rect
from ui.immediate import KEY_NONE, Theme, Ui


@export
def p_dir(id: Int32, pp: UInt64, pl: UInt64) abi("C") -> Int32:
    return os_dir_list_request(id, pp, pl)


@export
def p_open(id: Int32, ap: UInt64, al: UInt64) abi("C") -> Int32:
    return os_file_open_dialog(id, ap, al)


@export
def p_save(id: Int32, np: UInt64, nl: UInt64, dp: UInt64, dl: UInt64) abi("C") -> Int32:
    return os_file_save_dialog(id, np, nl, dp, dl)


@export
def p_ti_start(x: Float32, y: Float32, w: Float32, h: Float32) abi("C") -> Int32:
    return os_text_input_start(x, y, w, h)


@export
def p_ti_rect(x: Float32, y: Float32, w: Float32, h: Float32) abi("C") -> Int32:
    return os_text_input_rect(x, y, w, h)


@export
def p_ti_end() abi("C") -> Int32:
    return os_text_input_end()


struct _Field(Movable):
    """One text field on a router: what a game's settings screen with a name box does each frame."""

    var router: OsRouter
    var ti: OsTextInput
    var ui: Ui
    var text: String
    var shown: String  # the text command the field drew last frame (value with the composition at the caret)

    def __init__(out self):
        self.router = OsRouter(1024 * 1024)
        self.ti = OsTextInput()
        self.ui = Ui(Theme.dark())
        self.text = String()
        self.shown = String()


def _f(h: UInt64) -> Pointer[_Field, MutAnyOrigin]:
    return Pointer[_Field, MutAnyOrigin](unsafe_from_address=Int(h))


@export
def p_tf_new() abi("C") -> UInt64:
    var p = alloc(Layout[_Field](length=1)).unsafe_leak()
    p.unsafe_write(_Field())
    return UInt64(Int(p))


@export
def p_tf_frame(h: UInt64, mx: Float32, my: Float32, down: Int32) abi("C") -> Int32:
    """One frame: take text events, draw the field at (20, 40, 300, 32), sync the host. Returns the imports sync called."""
    ref f = _f(h)[]
    f.ti.take(f.router)
    f.ui.compose(f.ti.preedit, f.ti.preedit_cursor)
    f.ui.begin_frame_typed(mx, my, down != 0, KEY_NONE, f.ti.typed)
    f.ti.typed.clear()
    f.text = f.ui.text_field(Rect(20, 40, 300, 32), f.text)
    if mx > 400:
        f.ui.focus = -1  # a click outside the field: the screen drops focus
    for i in range(f.ui.list.count()):
        if f.ui.list.cmds[i].kind == CMD_TEXT:
            f.shown = f.ui.list.cmds[i].text
    return Int32(f.ti.sync(f.ui.wants_text(), f.ui.text_input_rect()))


def _put(s: String, buf: UInt64, cap: Int32) -> Int32:
    var b = s.as_bytes()
    if len(b) > Int(cap):
        return -1
    var p = Pointer[UInt8, MutAnyOrigin](unsafe_from_address=Int(buf))
    for i in range(len(b)):
        p[unsafe_offset=i] = b[i]
    return Int32(len(b))


@export
def p_tf_text(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    """The field's value, UTF-8."""
    return _put(_f(h)[].text, buf, cap)


@export
def p_tf_shown(h: UInt64, buf: UInt64, cap: Int32) abi("C") -> Int32:
    """What the field drew: the value with the composition at the caret."""
    return _put(_f(h)[].shown, buf, cap)


@export
def p_tf_caret_x(h: UInt64) abi("C") -> Float32:
    return _f(h)[].ui.text_input_rect().x


@export
def p_tf_active(h: UInt64) abi("C") -> Int32:
    return 1 if _f(h)[].ti.active else 0
