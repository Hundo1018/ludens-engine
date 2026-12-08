"""Text input and IME for a `ui/` text field over the os_text_input_* imports (ludens-engine #8, #17).

The host opens text input (on the web a hidden <textarea> at the caret, so the IME's candidate window opens there; on a
phone the on-screen keyboard) and reports what the user types as kind 6 packets through `os_poll`:

    status 0  commit       payload: the committed UTF-8
    status 1  composition  payload: [cursor u32 LE, in code points][the composition UTF-8]
    status 2  cancel       no payload: the composition was dropped

Each frame, before the UI:

    ti.take(router)                                     # drain kind 6 packets
    ui.compose(ti.preedit, ti.preedit_cursor)
    ui.begin_frame_typed(mx, my, down, key, ti.typed)    # committed text = typed code points
    ti.typed.clear()
    ... the text fields ...
    _ = ti.sync(ui.wants_text(), ui.text_input_rect())  # open, move or close the host's text input

`sync` calls the imports only when something changed, so a frame with a steady caret makes no call."""
from os import os_text_input_end, os_text_input_rect, os_text_input_start
from os_router import OsRouter
from ui.geom import Rect
from ui.text import decode_utf8

comptime TEXT_COMMIT = 0
comptime TEXT_COMPOSE = 1
comptime TEXT_CANCEL = 2
comptime _HEADER = 6
comptime _CAP = 64 * 1024


struct OsTextInput(Movable):
    var active: Bool  # the host's text input is open
    var rect: Rect  # the caret rectangle last given to the host
    var typed: List[Int]  # committed code points not yet given to the UI
    var preedit: String  # the current composition
    var preedit_cursor: Int
    var calls: Int  # os_text_input_* calls made (a test counts them)
    var events: Int  # kind 6 packets taken
    var _buf: List[UInt8]

    def __init__(out self):
        self.active = False
        self.rect = Rect(0, 0, 0, 0)
        self.typed = List[Int]()
        self.preedit = String()
        self.preedit_cursor = 0
        self.calls = 0
        self.events = 0
        self._buf = List[UInt8](length=_CAP, fill=0)

    def take(mut self, router: OsRouter):
        """Apply every queued text input event: commits append to `typed`, compositions replace `preedit`."""
        while True:
            var n = router.take_text(UInt64(Int(self._buf.unsafe_ptr())), len(self._buf))
            if n == 0:
                return
            if n < _HEADER:
                continue  # -1: larger than 64 KiB, dropped by the queue
            self.events += 1
            var status = Int(self._buf[5])
            if status == TEXT_COMMIT:
                var t = String(unsafe_from_utf8=Span(self._buf)[_HEADER:n])
                for cp in decode_utf8(t):
                    self.typed.append(cp.value)
                self.preedit = String()
                self.preedit_cursor = 0
            elif status == TEXT_COMPOSE and n >= _HEADER + 4:
                self.preedit_cursor = Int(self._buf[6]) | (Int(self._buf[7]) << 8) | (Int(self._buf[8]) << 16) | (Int(self._buf[9]) << 24)
                self.preedit = String(unsafe_from_utf8=Span(self._buf)[_HEADER + 4 : n])
            elif status == TEXT_CANCEL:
                self.preedit = String()
                self.preedit_cursor = 0

    def sync(mut self, wants: Bool, r: Rect) -> Int:
        """Open, move or close the host's text input to match the UI. Returns the imports called this time (0 to 1)."""
        var before = self.calls
        if wants and not self.active:
            _ = os_text_input_start(r.x, r.y, r.w, r.h)
            self.active = True
            self.rect = r
            self.calls += 1
        elif wants and (r.x != self.rect.x or r.y != self.rect.y or r.w != self.rect.w or r.h != self.rect.h):
            _ = os_text_input_rect(r.x, r.y, r.w, r.h)
            self.rect = r
            self.calls += 1
        elif not wants and self.active:
            _ = os_text_input_end()
            self.active = False
            self.preedit = String()
            self.preedit_cursor = 0
            self.calls += 1
        return self.calls - before
