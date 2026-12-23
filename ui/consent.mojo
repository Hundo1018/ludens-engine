"""The telemetry consent screen (ludens-engine #147, docs/telemetry.md): asks the player once whether to send play data and
crash reports, and lets them change the answer later (withdraw, or opt in again).

The shell opens it by itself the first time a build that has a collector starts with no answer saved, and on the
`privacy` action afterwards. It shows what is sent (numbered gameplay events, crash reports with the last log lines and
the input recording of the last seconds, a random install id; no name, e-mail or other text the player typed), what
the current choice is, and two buttons: "Send" and "Don't send". "Not now" (Escape, B) closes it without an answer, so
the question comes back on the next launch and nothing is sent meanwhile.

Every action works without a pointer, as on the licenses screen (ui/licenses.mojo): Left / Right (or the d-pad, the
shoulder buttons) move the focus between the two buttons, Enter / Space / A presses the focused one, Escape / B closes.
The pointer (a mouse, or a finger: the shells send a tap as a click at the finger) presses a button directly.

The screen only reports the choice (`choice`, CHOICE_*): the shell applies it (`Telemetry.grant` / `withdraw`, the
consent record, the crash reporter). Standard library and ui/ only."""
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.immediate import Theme, Ui
from ui.sdf_font import FontMetrics
from ui.text import GlyphMetrics, Line, break_lines, is_wide


enum ConsentNav(Equatable, ImplicitlyCopyable, Writable):
    """One navigation step of the consent screen."""

    case left
    case right
    case press
    case close


enum ConsentChoice(Equatable, ImplicitlyCopyable, Writable):
    """The player's answer; `None` in a frame without one. `not_now` closes without an answer (Escape, B, "Not now")."""

    case send
    case dont_send
    case not_now


enum ConsentState(Equatable, ImplicitlyCopyable, Writable):
    """What the consent screen shows as the current setting."""

    case unset
    case sending
    case not_sending


comptime MAX_COLUMN_EM = 34
comptime LINE_GAP = 1.4


@fieldwise_init
struct _Mono(GlyphMetrics, ImplicitlyCopyable):
    """Advances when no font is loaded: 0.55 em, 1 em for wide (CJK) characters."""

    def advance(self, cp: Int) -> Float32:
        return Float32(1.0) if is_wide(cp) else Float32(0.55)

    def advance_after(self, prev: Int, cp: Int, flags: Int) -> Float32:
        return self.advance(cp)


def consent_body(state: ConsentState, collector: String) -> List[String]:
    """The screen's paragraphs for the current `state` and the collector's host (shown as is, cut to 80 bytes)."""
    var out = List[String]()
    out.append(
        "This game can send play data and crash reports to its developers, to find bugs and see which parts are too"
        " hard. Nothing is sent unless you choose Send. You can change this at any time with the O key or the (i)"
        " button."
    )
    out.append(
        "Play data: numbered events such as a level started or ended, a death, a purchase, a setting changed, with the"
        " game tick and position. Crash reports: what the game was doing when it stopped (its last log lines, the"
        " inputs of the last seconds), the build and the place in the code."
    )
    out.append(
        "Both carry a random install id made on this device, so the developers can tell two reports came from one"
        " install. No name, e-mail, account or text you typed is sent. Choosing Don't send deletes the id and anything"
        " not yet sent."
    )
    var host = collector if collector.byte_length() <= 80 else String(collector[byte=0:80])
    if host.byte_length() > 0:
        out.append("Sent to: " + host)
    if state == ConsentState.sending:
        out.append("Now: sending.")
    elif state == ConsentState.not_sending:
        out.append("Now: not sending.")
    else:
        out.append("Now: not sending (no answer yet).")
    return out^


struct ConsentView(Movable):
    var is_open: Bool
    var state: ConsentState  # what the shell says the current choice is (shown, and where the focus starts)
    var collector: String  # where reports go, as the host named it (shown to the player)
    var focus: Int  # 0 = Send, 1 = Don't send
    var choice: Optional[ConsentChoice]  # of the last frame
    var opened: Int  # times opened (counted for the checks)
    var last_glyphs: Int  # bytes of text drawn in the last frame
    var send_rect: Rect  # where the last frame drew the Send button (a shell's check taps it); zero before the first
    var ui: Ui

    def __init__(out self):
        self.is_open = False
        self.state = ConsentState.unset
        self.collector = String()
        self.focus = 0
        self.choice = None
        self.opened = 0
        self.last_glyphs = 0
        self.send_rect = Rect(0, 0, 0, 0)
        self.ui = Ui(Theme.dark())

    def open(mut self, state: ConsentState):
        """Show the screen for the current `state`; the focus starts on the button that changes it (Send when not sending)."""
        self.is_open = True
        self.state = state
        self.focus = 1 if state == ConsentState.sending else 0
        self.choice = None
        self.opened += 1

    def close(mut self):
        self.is_open = False

    def frame(
        mut self, area: Rect, size_px: Float32, metrics: Optional[FontMetrics], mx: Float32, my: Float32, down: Bool,
        nav: Optional[ConsentNav], dt_ms: Float32,
    ) -> DrawList:
        """One frame inside `area` (the safe area) with body text of `size_px` px. Sets `choice`; the screen closes on any
        choice other than CHOICE_NONE."""
        self.choice = None
        if not self.is_open:
            return DrawList()
        if self.navigate(nav) is not None:
            return DrawList()
        # the text shrinks until it fits the area's height (a phone held sideways is about 390 dp high)
        var size = max(size_px, Float32(8))
        var paras = consent_body(self.state, self.collector)
        var col_w = Float32(0)
        var lines = List[String]()
        var lh = Float32(0)
        var btn_h = Float32(0)
        var head = Float32(0)
        for _ in range(12):
            var pad = size
            col_w = max(min(area.w - 2 * pad, size * MAX_COLUMN_EM), size * 4)
            lh = size * LINE_GAP
            btn_h = max(size * 2.6, Float32(48))
            head = size * 1.4 * LINE_GAP
            lines = List[String]()
            for i in range(len(paras)):
                if i > 0:
                    lines.append(String())
                for ln in self._wrap(paras[i], size, col_w, metrics):
                    lines.append(String(StringSpan(unsafe_from_utf8=paras[i].as_bytes()[ln.start:ln.end])))
            var need = head + lh * Float32(len(lines)) + btn_h + size * 3
            if need <= area.h or size <= 8:
                break
            size = max(size * 0.88, Float32(8))
        var total = head + lh * Float32(len(lines)) + size + btn_h
        var x = area.x + max((area.w - col_w) / 2, Float32(0))
        var y = area.y + max((area.h - total) / 2, Float32(0))
        self.ui.dt_ms = Float64(dt_ms)
        self.ui.theme.font_size = size
        self.ui.begin_frame_input(mx, my, down, None, List[Int](), 0)
        var list = DrawList()
        list.fill(area, Color(0.05, 0.06, 0.08, 0.96))
        var glyphs = 0
        var title = String("Send play data and crash reports?")
        self.ui.list.text(Rect(x, y, col_w, head), title, Color(1.0, 0.85, 0.45, 1), size * 1.4)
        glyphs += title.byte_length()
        y += head
        for l in lines:
            if l.byte_length() > 0:
                self.ui.list.text(Rect(x, y, col_w, lh), l, Color(0.90, 0.91, 0.93, 1), size)
                glyphs += l.byte_length()
            y += lh
        y += size
        var gap = size
        var bw = (col_w - 2 * gap) / 3
        var send_r = Rect(x, y, bw, btn_h)
        var dont_r = Rect(x + bw + gap, y, bw, btn_h)
        var later_r = Rect(x + 2 * (bw + gap), y, bw, btn_h)
        self.send_rect = send_r
        # the focused button gets a ring, so a keyboard or gamepad player sees which one Enter / A presses
        var ring = send_r if self.focus == 0 else dont_r
        self.ui.list.fill(Rect(ring.x - 3, ring.y - 3, ring.w + 6, ring.h + 6), Color(1.0, 0.85, 0.45, 1))
        var picked: Optional[ConsentChoice] = None
        if self.ui.button(send_r, "Send"):
            picked = ConsentChoice.send
        if self.ui.button(dont_r, "Don't send"):
            picked = ConsentChoice.dont_send
        if self.ui.button(later_r, "Not now"):
            picked = ConsentChoice.not_now
        glyphs += 4 + 10 + 7
        self.ui.end_frame()
        list.extend(self.ui.list)
        self.ui.list = DrawList()
        self.last_glyphs = glyphs
        if case .some(c) = picked:
            _ = self._choose(c)
        return list^

    def navigate(mut self, nav: Optional[ConsentNav]) -> Optional[ConsentChoice]:
        """A key or gamepad step without drawing: the shell applies them in the game step, so a choice made with
        keys takes effect on a frame that is not drawn (a hidden or headless page). Returns and sets `choice`."""
        self.choice = None
        if not self.is_open:
            return None
        if nav == ConsentNav.left:
            self.focus = 0
        elif nav == ConsentNav.right:
            self.focus = 1
        elif nav == ConsentNav.press:
            _ = self._choose(ConsentChoice.send if self.focus == 0 else ConsentChoice.dont_send)
        elif nav == ConsentNav.close:
            _ = self._choose(ConsentChoice.not_now)
        return self.choice

    def _choose(mut self, c: ConsentChoice) -> DrawList:
        self.choice = c
        self.is_open = False
        return DrawList()

    def _wrap(self, text: String, size: Float32, width: Float32, metrics: Optional[FontMetrics]) -> List[Line]:
        if metrics:
            return metrics.value().wrap(text, size, width)
        return break_lines(text, _Mono(), width / size)
