"""The third-party licenses screen (ludens-engine #370): `THIRD_PARTY_NOTICES.txt` (scripts/third_party.py) shown as one
scrolling document inside the game, on every platform the game runs on.

Google asks an app that uses Play services to show the open-source notices to the user from inside the app; a file in
the APK alone does not do that (docs/third-party.md). The layout follows what Android's own Settings > Legal
information > Third-party licenses shows: one long document, each component under its own heading. A list of names
that opens one text at a time (Google's oss-licenses activity, Flutter's license page) needs a tap at the finger's
place, which the touch pads of the shells do not send (a finger on the screen turns the camera), so here every action
works with a drag, the wheel, keys or a gamepad, and the pointer buttons are extra.

    var lic = LicensesView()
    lic.add_file("THIRD_PARTY_NOTICES.txt", bytes)    # the host loads the file(s); a file with no sections is one section
    lic.open()
    # each frame while lic.is_open:
    var dl = lic.frame(area, size_px, metrics, mx, my, down, wheel_notches, nav, dt_ms)

- `parse_notices` reads the format `third_party.py` writes: a rule of 100 `=`, the header lines (the component's name,
  `License:`, `Source:`, `Used for:`), the same rule, then the text up to the next rule. Inside that text a line between
  two rules of 100 `-` starts a section of its own (the about 88 notices the Android libraries carry, which
  `third_party.py` puts in its one Maven section), so they can be stepped through one by one. Text before the first rule is a
  section named after the file; CRLF line ends and bytes that are not UTF-8 are taken as they come (`decode_utf8` makes
  U+FFFD of them when the lines are wrapped).
- Only what is on screen is drawn: the wrapped lines are laid out once per width and text size, and each frame emits the
  lines that intersect the view (binary search on their y). A line's text is cut to `MAX_LINE_BYTES`. The text column
  is at most `MAX_COLUMN_EM` em wide (about 80 characters of Latin text, the common upper bound of a readable measure),
  so a wide window does not draw more glyphs per line.
- `nav` (one of NAV_*) is how the host passes keys and gamepad buttons: line, page, start and end, previous and next
  section, close. A drag scrolls (with inertia), the wheel scrolls 40 px a notch, and the bar has Close, previous and
  next buttons for a pointer.

Standard library and `ui` only.
"""
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.immediate import Theme, Ui
from ui.scroll import ScrollState
from ui.sdf_font import FontMetrics
from ui.text import GlyphMetrics, Line, break_lines, is_wide

comptime NOTICE_RULE_LEN = 100  # third_party.py's RULE: "=" * 100
comptime MAX_LINE_BYTES = 4096  # a wrapped line longer than this (no break opportunity) is cut
comptime MAX_COLUMN_EM = Float32(40)  # the text column's widest measure, in em (about 80 Latin characters)
comptime LINE_GAP = Float32(1.4)  # line height / text size
comptime MAX_VIEW_LINES = Float32(90)  # the text size is at least the area's height / this (see `frame`)


enum NoticeNav(Equatable, ImplicitlyCopyable, Writable):
    """One navigation step of the licenses screen."""

    case line_up
    case line_down
    case page_up
    case page_down
    case home
    case end
    case prev_section
    case next_section
    case close


enum _RowKind(Equatable, ImplicitlyCopyable, Writable):
    """What a line of the licenses screen is."""

    case heading  # a component's name
    case meta  # License:, Source:, Used for:
    case body  # the license text
    case rule  # the thin line between sections


struct NoticeSection(Copyable, Movable):
    var title: String  # the component, as the first header line names it
    var meta: List[String]  # the other header lines
    var body: String

    def __init__(out self, title: String, var meta: List[String], body: String):
        self.title = title
        self.meta = meta^
        self.body = body


def _is_rule(line: String, ch: String = "=") -> Bool:
    if line.byte_length() != NOTICE_RULE_LEN:
        return False
    var b = line.as_bytes()
    var c = ch.as_bytes()[0]
    for i in range(NOTICE_RULE_LEN):
        if b[i] != c:
            return False
    return True


def _add_section(mut out: List[NoticeSection], title: String, var meta: List[String], lines: List[String], a: Int, b: Int):
    """Lines a..b-1 as the text of `title`; a part between two rules of 100 `-` inside it (the notices bundled in the
    Android libraries, third_party.py `maven_text`) becomes a section of its own, its heading the line between the rules
    and its meta line naming `title`."""
    var subs = List[Int]()
    var i = a
    while i + 2 < b:
        if _is_rule(lines[i], "-") and _is_rule(lines[i + 2], "-"):
            subs.append(i)
            i += 3
        else:
            i += 1
    var first = subs[0] if len(subs) > 0 else b
    out.append(NoticeSection(title, meta^, _join(lines, a, first)))
    for k in range(len(subs)):
        var at = subs[k]
        var end = subs[k + 1] if k + 1 < len(subs) else b
        var m = List[String]()
        m.append(String("in: ") + title)
        out.append(NoticeSection(String(lines[at + 1].strip()), m^, _join(lines, at + 3, end)))


def _lines_of(text: String) -> List[String]:
    """The lines of `text` without their `\\n` or `\\r\\n`."""
    var out = List[String]()
    var b = text.as_bytes()
    var n = len(b)
    var start = 0
    for i in range(n + 1):
        if i == n or b[i] == UInt8(10):
            var end = i
            if end > start and b[end - 1] == UInt8(13):
                end -= 1
            if i < n or end > start:
                out.append(String(StringSpan(unsafe_from_utf8=b[start:end])))
            start = i + 1
    return out^


def _join(lines: List[String], a: Int, b: Int) -> String:
    """Lines a..b-1 joined with `\\n`, blank lines at both ends dropped."""
    var lo = a
    var hi = b
    while lo < hi and lines[lo].strip().byte_length() == 0:
        lo += 1
    while hi > lo and lines[hi - 1].strip().byte_length() == 0:
        hi -= 1
    var out = String()
    for i in range(lo, hi):
        if i > lo:
            out += "\n"
        out += lines[i]
    return out^


def parse_notices(text: String, name: String) -> List[NoticeSection]:
    """The sections of a notices file (module docstring). A rule with no closing rule makes its header lines body
    text of the section named by their first line; a file without any rule is one section called `name`."""
    var lines = _lines_of(text)
    var rules = List[Int]()
    for i in range(len(lines)):
        if _is_rule(lines[i]):
            rules.append(i)
    var out = List[NoticeSection]()
    var first = rules[0] if len(rules) > 0 else len(lines)
    var pre = _join(lines, 0, first)
    if pre.byte_length() > 0:
        out.append(NoticeSection(name, List[String](), pre))
    var k = 0
    while k < len(rules):
        var open_at = rules[k]
        if k + 1 >= len(rules):
            # a header with no closing rule: what follows is text, titled by its first line
            var rest = _join(lines, open_at + 1, len(lines))
            if rest.byte_length() > 0:
                out.append(NoticeSection(name + " (unterminated section)", List[String](), rest))
            break
        var close_at = rules[k + 1]
        var head = List[String]()
        for i in range(open_at + 1, close_at):
            if lines[i].strip().byte_length() > 0:
                head.append(lines[i])
        var body_end = rules[k + 2] if k + 2 < len(rules) else len(lines)
        var title = head[0] if len(head) > 0 else String("(untitled)")
        var meta = List[String]()
        for i in range(1, len(head)):
            meta.append(head[i])
        _add_section(out, title, meta^, lines, close_at + 1, body_end)
        k += 2
    return out^


@fieldwise_init
struct _Mono(GlyphMetrics, ImplicitlyCopyable):
    """Advances when no font is loaded: 0.55 em, 1 em for wide (CJK) characters."""

    def advance(self, cp: Int) -> Float32:
        return Float32(1.0) if is_wide(cp) else Float32(0.55)

    def advance_after(self, prev: Int, cp: Int, flags: Int) -> Float32:
        return self.advance(cp)


def _cut_line(text: String, ln: Line, mut cut: Int) -> String:
    """The bytes of wrapped line `ln`, at most MAX_LINE_BYTES (cut before a UTF-8 sequence; `cut` counts the cut ones)."""
    var b = text.as_bytes()
    var end = ln.end
    if end - ln.start > MAX_LINE_BYTES:
        end = ln.start + MAX_LINE_BYTES
        while end > ln.start and (b[end] & 0xC0) == 0x80:
            end -= 1
        cut += 1
    return String(StringSpan(unsafe_from_utf8=b[ln.start:end]))


@fieldwise_init
struct _Row(Copyable, Movable):
    var kind: _RowKind
    var section: Int
    var y: Float32  # top, in content pixels
    var text: String


struct LicensesView(Movable):
    var sections: List[NoticeSection]
    var files: Int
    var is_open: Bool
    var scroll: ScrollState
    var rows: List[_Row]
    var section_y: List[Float32]  # each section's heading, in content pixels
    var content_h: Float32
    var laid_w: Float32  # the column width and text size `rows` were laid out for (-1 = not yet)
    var laid_size: Float32
    var layouts: Int  # times the text was wrapped (a new width or size), for tests and the frame budget
    var last_lines: Int  # body lines drawn in the last frame
    var last_glyphs: Int  # bytes of text drawn in the last frame: an upper bound of its glyphs
    var ui: Ui
    var cut_lines: Int  # lines cut to MAX_LINE_BYTES

    def __init__(out self):
        self.sections = List[NoticeSection]()
        self.files = 0
        self.is_open = False
        self.scroll = ScrollState()
        self.scroll.friction = 0.995
        self.rows = List[_Row]()
        self.section_y = List[Float32]()
        self.content_h = 0
        self.laid_w = -1
        self.laid_size = -1
        self.layouts = 0
        self.last_lines = 0
        self.last_glyphs = 0
        self.ui = Ui(Theme.dark())
        self.cut_lines = 0

    def add_file(mut self, name: String, data: List[UInt8]) -> Int:
        """Add one file's sections; returns how many. Its bytes are taken as UTF-8 (invalid bytes are shown as U+FFFD)."""
        var text = String(StringSpan(unsafe_from_utf8=Span(data)))
        var parsed = parse_notices(text, name)
        var n = len(parsed)
        for i in range(n):
            self.sections.append(parsed[i].copy())
        self.files += 1
        self.laid_w = -1
        return n

    def clear(mut self):
        self.sections = List[NoticeSection]()
        self.files = 0
        self.rows = List[_Row]()
        self.laid_w = -1

    def open(mut self):
        self.is_open = True
        self.scroll.pos = 0
        self.scroll.vel = 0
        self.scroll.settling = False

    def close(mut self):
        self.is_open = False

    def section_at(self, y: Float32) -> Int:
        """The section whose part of the document is at content y (-1 when there are none)."""
        var at = -1
        for i in range(len(self.section_y)):
            if self.section_y[i] <= y + 0.5:
                at = i
        return at

    def _wrap(self, text: String, size: Float32, width: Float32, metrics: Optional[FontMetrics]) -> List[Line]:
        if metrics:
            return metrics.value().wrap(text, size, width)
        var lines = break_lines(text, _Mono(), width / size)
        return lines^

    def layout(mut self, width: Float32, size: Float32, metrics: Optional[FontMetrics]):
        """Wrap every section to a column `width` pixels wide at `size` px; the document's rows and their y."""
        var rows = List[_Row]()
        var heads = List[Float32]()
        var cut = 0
        var lh = size * LINE_GAP
        var hs = size * 1.25
        var y = Float32(0)
        for s in range(len(self.sections)):
            var title = self.sections[s].title
            var meta = self.sections[s].meta.copy()
            if s > 0:
                rows.append(_Row(_RowKind.rule, s, y + lh * 0.5, String()))
                y += lh
            heads.append(y)
            for ln in self._wrap(title, hs, width, metrics):
                rows.append(_Row(_RowKind.heading, s, y, _cut_line(title, ln, cut)))
                y += hs * LINE_GAP
            for m in meta:
                for ln in self._wrap(m, size * 0.9, width, metrics):
                    rows.append(_Row(_RowKind.meta, s, y, _cut_line(m, ln, cut)))
                    y += size * 0.9 * LINE_GAP
            y += lh * 0.5
            ref body = self.sections[s].body
            for ln in self._wrap(body, size, width, metrics):
                rows.append(_Row(_RowKind.body, s, y, _cut_line(body, ln, cut)))
                y += lh
        self.rows = rows^
        self.section_y = heads^
        self.cut_lines = cut
        self.content_h = y + lh
        self.laid_w = width
        self.laid_size = size
        self.layouts += 1

    def _first_row(self, y: Float32) -> Int:
        """The first row whose bottom is below content y."""
        var lo = 0
        var hi = len(self.rows)
        var lh = self.laid_size * LINE_GAP * 1.25
        while lo < hi:
            var mid = (lo + hi) // 2
            if self.rows[mid].y + lh < y:
                lo = mid + 1
            else:
                hi = mid
        return lo

    def frame(
        mut self, area: Rect, size_px: Float32, metrics: Optional[FontMetrics], mx: Float32, my: Float32, down: Bool,
        wheel: Float32, nav: Optional[NoticeNav], dt_ms: Float32,
    ) -> DrawList:
        """One frame of the screen inside `area` (the safe area) with body text of `size_px` px (raised to area.h / 90). Returns its draw list;
        `is_open` is False after a close (NAV_CLOSE, or the Close button)."""
        if not self.is_open:
            return DrawList()
        # at most about 64 body lines in view: with the 40 em column that keeps a frame's glyphs under the HUD's 8192
        var size = max(size_px, area.h / MAX_VIEW_LINES)
        var bar_h = max(size * 3.0, Float32(48))  # the buttons keep a 48 px target at least
        var pad = size
        var col_w = min(area.w - 2 * pad, size * MAX_COLUMN_EM)
        col_w = max(col_w, size * 4)
        if col_w != self.laid_w or size != self.laid_size:
            self.layout(col_w, size, metrics)
        var view = Rect(area.x, area.y + bar_h, area.w, max(area.h - bar_h, Float32(1)))
        var page = max(view.h - size * LINE_GAP * 2, size * LINE_GAP)
        var cur = self.section_at(self.scroll.pos)
        self.scroll.set_extent(self.content_h, view.h)
        if nav == NoticeNav.line_up:
            self._jump(self.scroll.pos - size * LINE_GAP * 3)
        elif nav == NoticeNav.line_down:
            self._jump(self.scroll.pos + size * LINE_GAP * 3)
        elif nav == NoticeNav.page_up:
            self._jump(self.scroll.pos - page)
        elif nav == NoticeNav.page_down:
            self._jump(self.scroll.pos + page)
        elif nav == NoticeNav.home:
            self._jump(0)
        elif nav == NoticeNav.end:
            self._jump(self.content_h)
        elif nav == NoticeNav.prev_section and cur >= 0:
            # back to this section's heading, or to the one before when already there
            self._section(cur - 1 if self.scroll.pos <= self.section_y[cur] + 0.5 else cur)
        elif nav == NoticeNav.next_section:
            self._section(cur + 1)
        elif nav == NoticeNav.close:
            self.is_open = False
            return DrawList()
        self.ui.dt_ms = Float64(dt_ms)
        self.ui.theme.font_size = size
        # the wheel scrolls the document wherever the pointer is (the screen is the whole area; a pointer over the bar or
        # one that never moved, as in a headless page, still scrolls it)
        if wheel != 0:
            self.scroll.settling = False
            self.scroll.wheel(wheel * 40)
        self.ui.begin_frame_input(mx, my, down, None, List[Int](), 0)
        var list = DrawList()
        list.fill(area, Color(0.06, 0.07, 0.09, 0.97))
        # the bar: title and position, previous / next section, close
        var bw = bar_h * 1.6
        var close_r = Rect(area.x + area.w - pad * 0.5 - bw, area.y + (bar_h - bar_h * 0.8) / 2, bw, bar_h * 0.8)
        var next_r = Rect(close_r.x - pad * 0.5 - bar_h, close_r.y, bar_h, close_r.h)
        var prev_r = Rect(next_r.x - pad * 0.25 - bar_h, close_r.y, bar_h, close_r.h)
        if self.ui.button(prev_r, "<", cur > 0):
            self._section(cur - 1)
        if self.ui.button(next_r, ">", cur + 1 < len(self.sections)):
            self._section(cur + 1)
        if self.ui.button(close_r, "Close"):
            self.is_open = False
        var top = self.ui.begin_scroll(view, self.scroll, self.content_h)
        var x = area.x + max(pad, (area.w - col_w) / 2)
        var first = self._first_row(view.y - top)
        var lines = 0
        var glyphs = 0
        var i = first
        while i < len(self.rows):
            ref r = self.rows[i]
            var y = top + r.y
            if y > view.y + view.h:
                break
            if r.kind == _RowKind.rule:
                self.ui.list.fill(Rect(x, y, col_w, 1), Color(0.35, 0.38, 0.44, 1))
            elif r.kind == _RowKind.heading:
                self.ui.list.text(Rect(x, y, col_w, size * 1.25 * LINE_GAP), r.text, Color(1.0, 0.85, 0.45, 1), size * 1.25)
                glyphs += r.text.byte_length()
            elif r.kind == _RowKind.meta:
                self.ui.list.text(Rect(x, y, col_w, size * 0.9 * LINE_GAP), r.text, Color(0.62, 0.68, 0.76, 1), size * 0.9)
                glyphs += r.text.byte_length()
            else:
                self.ui.list.text(Rect(x, y, col_w, size * LINE_GAP), r.text, Color(0.90, 0.91, 0.93, 1), size)
                glyphs += r.text.byte_length()
                lines += 1
            i += 1
        self.ui.end_scroll()
        cur = self.section_at(self.scroll.pos)
        var head = String("Third-party licenses")
        if cur >= 0:
            head += "  " + String(cur + 1) + " / " + String(len(self.sections)) + "  " + self.sections[cur].title
        self.ui.list.text(Rect(area.x + pad, area.y, max(prev_r.x - area.x - 2 * pad, Float32(0)), bar_h), head, Color(0.92, 0.93, 0.95, 1), size)
        glyphs += head.byte_length()
        self.ui.end_frame()
        list.extend(self.ui.list)
        self.ui.list = DrawList()
        self.last_lines = lines
        self.last_glyphs = glyphs
        return list^

    def _jump(mut self, pos: Float32):
        self.scroll.vel = 0
        self.scroll.settling = False  # a fling or a return to an edge in progress is replaced by the jump
        self.scroll.pos = max(self.scroll.lo, min(pos, self.scroll.hi))

    def _section(mut self, s: Int):
        if s < 0 or s >= len(self.section_y):
            return
        self._jump(self.section_y[s])
