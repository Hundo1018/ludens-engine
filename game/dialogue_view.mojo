"""Dialogue presentation state (ludens-engine #216): letter-by-letter reveal, a backlog of past lines, auto play and
skipping lines already read. State only: the game draws the text, the name plate and the backlog screen itself.

ludens-core's `gameplay/dialogue.mojo` decides which line comes next and which choices are open; this module decides how
much of the current line is shown and when the next one is asked for. Everything counts integer milliseconds and the
game's fixed step, so a replay shows the same letters on the same tick on native and wasm64.

`LineReveal` reveals a line one code point at a time (a CJK character and a Latin letter both count one):

    var tw = LineReveal()
    tw.start("Hello, world.", RevealConfig())   # 40 code points a second
    tw.step(80)                                  # each fixed step: 25 ms a code point here
    var shown = tw.visible_text()                # "Hel"
    tw.press()                                   # Advance.revealed: the whole line shows; a second press gives Advance.next

Spaces cost no time. After a pause character the next one waits `pause_short_ms` (`, ; :` and `、，；：`) or
`pause_long_ms` (`. ! ?`, `。！？` and `…`). `add_pause(at, ms)` and `set_speed(from_cp, percent)` add pauses and speed
changes at code point positions. A line with markup goes through `game/rich_text.mojo` first: `start_rich(rt)` (and
`DialogueView.show_rich`) takes the parsed `RichText`'s plain text and the time of each glyph (`[pause]`, `[speed]` and the
style's characters a second), so the press, auto play, skip and the backlog work the same for both kinds of line.
`rich_text.Typewriter` is the smaller reveal for text outside a dialogue box (no press, no punctuation pauses).
`chars_per_s = 0` shows every line at once.

`Backlog` keeps the last `capacity` lines (speaker key, line key, the choice picked after it or -1) as loc key ids, the
same ids the dialogue graph holds, and turns them into bytes for a save game (`encode` / `decode`).

`ReadSet` records which line keys the player has seen. `rows()` writes them as one text row of ranges
(`read 3-9 12 40-41`), `load_rows` reads it back, so the set can live in the player's profile beside the settings rather
than in one save slot.

`DialogueView` puts the three together with a play mode:

- `PlayMode.manual`: a press reveals the line, the next press asks for the next line.
- `PlayMode.auto_play`: once the line is shown, the next line is asked for after `auto_base_ms + auto_per_char_ms * code points`.
- `PlayMode.skip`: a line already in the `ReadSet` shows at once and the next is asked for after `skip_ms`; an unread line,
  or a line followed by choices, stops skipping (the mode falls back to `PlayMode.manual`).

`step` and `press` return `ViewStep.next` when the game should advance the graph; the view marks the line read and adds it
to the backlog when it is left. Standard library and game/rich_text.mojo."""
from game.rich_text import RichText


enum Advance(Equatable, ImplicitlyCopyable, Writable):
    """What a press of the advance button did to the line."""

    case none
    case revealed  # the press showed the rest of the line
    case next  # the line was already whole: go to the next one



enum PlayMode(Equatable, ImplicitlyCopyable, Writable):
    """How lines advance."""

    case manual
    case auto_play
    case skip



enum ViewStep(Equatable, ImplicitlyCopyable, Writable):
    """What the game does after `step` or `press`."""

    case none
    case next  # the game should advance the dialogue graph and call `show` with the next line


comptime NO_CHOICE = -1


@fieldwise_init
struct RevealConfig(Copyable, ImplicitlyCopyable, Movable):
    var chars_per_s: Int  # 0: every line shows at once
    var pause_short_ms: Int  # after , ; : and 、，；：
    var pause_long_ms: Int  # after . ! ? and 。！？…

    def __init__(out self):
        self.chars_per_s = 40
        self.pause_short_ms = 120
        self.pause_long_ms = 300


def _cp_at(b: Span[Byte, _], i: Int) -> Tuple[Int, Int]:
    """(code point, byte length) of the UTF-8 sequence starting at byte `i`; a broken byte reads as itself, length 1."""
    var c = Int(b[i])
    var n = 1
    var cp = c
    if c >= 0xF0:
        n = 4
        cp = c & 0x07
    elif c >= 0xE0:
        n = 3
        cp = c & 0x0F
    elif c >= 0xC0:
        n = 2
        cp = c & 0x1F
    if i + n > len(b):
        return (c, 1)
    for k in range(1, n):
        cp = (cp << 6) | (Int(b[i + k]) & 0x3F)
    return (cp, n)


def pause_class(cp: Int) -> Int:
    """0 no pause, 1 short pause, 2 long pause after the code point `cp`."""
    if cp == 0x2C or cp == 0x3B or cp == 0x3A or cp == 0x3001 or cp == 0xFF0C or cp == 0xFF1B or cp == 0xFF1A:
        return 1
    if cp == 0x2E or cp == 0x21 or cp == 0x3F or cp == 0x3002 or cp == 0xFF01 or cp == 0xFF1F or cp == 0x2026:
        return 2
    return 0


def _is_space(cp: Int) -> Bool:
    return cp == 0x20 or cp == 0x09 or cp == 0x0A or cp == 0x3000


struct LineReveal(Copyable, Movable):
    var text: String
    var ends: List[Int]  # byte offset after each code point
    var due_us: List[Int]  # the time from the line's start at which each code point shows
    var extra_us: List[Int]  # pauses added with add_pause, per code point
    var speed: List[Int]  # percent of chars_per_s from each code point on
    var config: RevealConfig
    var elapsed_us: Int
    var shown: Int  # code points visible
    var whole: Bool  # every code point is visible
    var fixed: Bool  # the times came from a RichText (`start_rich`): add_pause and set_speed do nothing

    def __init__(out self):
        self.fixed = False
        self.text = String()
        self.ends = List[Int]()
        self.due_us = List[Int]()
        self.extra_us = List[Int]()
        self.speed = List[Int]()
        self.config = RevealConfig()
        self.elapsed_us = 0
        self.shown = 0
        self.whole = True

    def start(mut self, text: String, config: RevealConfig):
        """Begin revealing `text` from its first code point."""
        self.fixed = False
        self.text = text
        self.config = config
        self.ends = List[Int]()
        self.extra_us = List[Int]()
        self.speed = List[Int]()
        var b = text.as_bytes()
        var i = 0
        while i < len(b):
            var r = _cp_at(b, i)
            i += r[1]
            self.ends.append(i)
            self.extra_us.append(0)
            self.speed.append(100)
        self.elapsed_us = 0
        self.shown = 0
        self.whole = len(self.ends) == 0
        self._schedule()
        self._update()

    def start_rich(mut self, rt: RichText):
        """Begin revealing a parsed markup line: its plain text, each code point at its glyph's `reveal_ms` (rounded to
        the microsecond). The punctuation pauses of `RevealConfig` are not added: the markup's times are used as they are."""
        self.text = rt.plain
        self.ends = List[Int]()
        self.extra_us = List[Int]()
        self.speed = List[Int]()
        self.due_us = List[Int]()
        var b = self.text.as_bytes()
        var i = 0
        var k = 0
        while i < len(b):
            var r = _cp_at(b, i)
            i += r[1]
            self.ends.append(i)
            self.extra_us.append(0)
            self.speed.append(100)
            var ms = rt.glyphs[k].reveal_ms if k < len(rt.glyphs) else rt.end_ms
            self.due_us.append(Int(ms * 1000 + 0.5))
            k += 1
        self.fixed = True
        self.elapsed_us = 0
        self.shown = 0
        self.whole = len(self.ends) == 0
        self._update()

    def add_pause(mut self, at: Int, ms: Int):
        """Wait `ms` more before code point `at` shows (a markup pause). Out-of-range positions are ignored."""
        if self.fixed:
            return
        if at < 0 or at >= len(self.extra_us) or ms <= 0:
            return
        self.extra_us[at] += ms * 1000
        self._schedule()
        self._update()

    def set_speed(mut self, from_cp: Int, percent: Int):
        """Reveal from code point `from_cp` on at `percent` of the line's speed (10 .. 1000)."""
        if self.fixed or from_cp < 0 or from_cp >= len(self.speed):
            return
        var p = max(10, min(1000, percent))
        for k in range(from_cp, len(self.speed)):
            self.speed[k] = p
        self._schedule()
        self._update()

    def _schedule(mut self):
        self.due_us = List[Int]()
        var b = self.text.as_bytes()
        var t = 0
        var prev_pause = 0
        var start_byte = 0
        for k in range(len(self.ends)):
            var cp = _cp_at(b, start_byte)[0]
            start_byte = self.ends[k]
            if self.config.chars_per_s > 0:
                if prev_pause == 1:
                    t += self.config.pause_short_ms * 1000
                elif prev_pause == 2:
                    t += self.config.pause_long_ms * 1000
                t += self.extra_us[k]
                if not _is_space(cp):
                    t += 100_000_000 // (self.config.chars_per_s * self.speed[k])
            self.due_us.append(t)
            prev_pause = pause_class(cp)

    def _update(mut self):
        while self.shown < len(self.due_us) and self.due_us[self.shown] <= self.elapsed_us:
            self.shown += 1
        self.whole = self.shown >= len(self.due_us)

    def step(mut self, dt_ms: Int):
        """Advance the reveal by one fixed step of `dt_ms`."""
        if self.whole:
            return
        self.elapsed_us += dt_ms * 1000
        self._update()

    def reveal_all(mut self):
        self.shown = len(self.ends)
        self.whole = True

    def press(mut self) -> Advance:
        """The advance button: Advance.revealed when the line was still being revealed (it is now whole), else Advance.next."""
        if self.whole:
            return .next
        self.reveal_all()
        return .revealed

    def count(self) -> Int:
        """Code points in the line."""
        return len(self.ends)

    def visible(self) -> Int:
        """Code points shown."""
        return self.shown

    def visible_bytes(self) -> Int:
        """Bytes of `text` shown: `text[:visible_bytes()]` is always whole UTF-8."""
        return 0 if self.shown == 0 else self.ends[self.shown - 1]

    def visible_text(self) -> String:
        return String(StringSpan(unsafe_from_utf8=self.text.as_bytes()[: self.visible_bytes()]))

    def total_ms(self) -> Int:
        """Time from the line's start until the last code point shows, rounded up."""
        if len(self.due_us) == 0:
            return 0
        return (self.due_us[len(self.due_us) - 1] + 999) // 1000


@fieldwise_init
struct BacklogEntry(Copyable, ImplicitlyCopyable, Movable):
    var speaker: Int  # loc key id, -1 for none
    var line: Int  # loc key id
    var choice: Int  # loc key id of the choice picked after the line, NO_CHOICE for none


def _put32(mut out: List[Byte], v: Int):
    var u = v & 0xFFFFFFFF
    for k in range(4):
        out.append(Byte((u >> (8 * k)) & 0xFF))


def _get32(b: Span[Byte, _], at: Int) -> Int:
    var u = 0
    for k in range(4):
        u |= Int(b[at + k]) << (8 * k)
    return u - (1 << 32) if u >= (1 << 31) else u


struct Backlog(Copyable, Movable, Sized):
    """The last `capacity` lines, oldest first."""

    var entries: List[BacklogEntry]
    var capacity: Int
    var head: Int  # index of the oldest entry once the ring is full

    def __init__(out self, capacity: Int = 200):
        self.entries = List[BacklogEntry]()
        self.capacity = max(1, capacity)
        self.head = 0

    def push(mut self, e: BacklogEntry):
        if len(self.entries) < self.capacity:
            self.entries.append(e)
        else:
            self.entries[self.head] = e
            self.head = (self.head + 1) % self.capacity

    def set_choice(mut self, choice: Int):
        """Record the choice picked after the newest line."""
        if len(self.entries) == 0:
            return
        var i = (self.head + len(self.entries) - 1) % len(self.entries)
        self.entries[i].choice = choice

    def __len__(self) -> Int:
        return len(self.entries)

    def get(self, i: Int) -> BacklogEntry:
        """Entry `i`, 0 the oldest."""
        return self.entries[(self.head + i) % len(self.entries)]

    def clear(mut self):
        self.entries = List[BacklogEntry]()
        self.head = 0

    def encode(self) -> List[Byte]:
        """`LSBL`, version 1, count, then 12 bytes per entry, oldest first, little-endian."""
        var out = List[Byte]()
        for c in "LSBL".as_bytes():
            out.append(c)
        _put32(out, 1)
        _put32(out, len(self.entries))
        for i in range(len(self.entries)):
            var e = self.get(i)
            _put32(out, e.speaker)
            _put32(out, e.line)
            _put32(out, e.choice)
        return out^

    def decode(mut self, b: Span[Byte, _]) -> Bool:
        """Replace the entries with those in `b`; False (and no change) when `b` is not a version 1 backlog. Past
        `capacity`, the oldest entries are dropped."""
        if len(b) < 12 or b[0] != 0x4C or b[1] != 0x53 or b[2] != 0x42 or b[3] != 0x4C or _get32(b, 4) != 1:
            return False
        var n = _get32(b, 8)
        if n < 0 or len(b) != 12 + 12 * n:
            return False
        self.clear()
        for i in range(n):
            var at = 12 + 12 * i
            self.push(BacklogEntry(_get32(b, at), _get32(b, at + 4), _get32(b, at + 8)))
        return True


struct ReadSet(Copyable, Movable, Sized):
    """Line keys the player has seen, kept sorted."""

    var ids: List[Int]

    def __init__(out self):
        self.ids = List[Int]()

    def _find(self, id: Int) -> Int:
        var lo = 0
        var hi = len(self.ids)
        while lo < hi:
            var mid = (lo + hi) // 2
            if self.ids[mid] < id:
                lo = mid + 1
            else:
                hi = mid
        return lo

    def contains(self, id: Int) -> Bool:
        var i = self._find(id)
        return i < len(self.ids) and self.ids[i] == id

    def mark(mut self, id: Int):
        if id < 0:
            return
        var i = self._find(id)
        if i < len(self.ids) and self.ids[i] == id:
            return
        self.ids.append(0)
        var k = len(self.ids) - 1
        while k > i:
            self.ids[k] = self.ids[k - 1]
            k -= 1
        self.ids[i] = id

    def __len__(self) -> Int:
        return len(self.ids)

    def rows(self) -> String:
        """`read 3-9 12 40-41\\n`, or nothing for an empty set."""
        if len(self.ids) == 0:
            return String()
        var s = String("read")
        var i = 0
        while i < len(self.ids):
            var j = i
            while j + 1 < len(self.ids) and self.ids[j + 1] == self.ids[j] + 1:
                j += 1
            s += " " + String(self.ids[i])
            if j > i:
                s += "-" + String(self.ids[j])
            i = j + 1
        return s + "\n"

    def load_rows(mut self, text: String) -> Int:
        """Add the ids of every `read` row of `text` (other rows are left alone); returns the number of fields that
        were not a number or range."""
        var bad = 0
        for line in text.split("\n"):
            var ln = String(String(line).strip())
            var parts = List(ln.split(" "))
            if len(parts) == 0 or String(parts[0]) != "read":
                continue
            for k in range(1, len(parts)):
                var f = String(parts[k])
                if f == "":
                    continue
                try:
                    var dash = f.find("-").or_else(0)
                    if dash > 0:
                        var a = Int(f[byte=:dash])
                        var z = Int(f[byte=dash + 1 :])
                        if a < 0 or z < a or z - a > 1_000_000:
                            bad += 1
                            continue
                        for v in range(a, z + 1):
                            self.mark(v)
                    else:
                        var v = Int(f)
                        if v < 0:
                            bad += 1
                            continue
                        self.mark(v)
                except:
                    bad += 1
        return bad


struct DialogueView(Copyable, Movable):
    var reveal: LineReveal
    var backlog: Backlog
    var read: ReadSet
    var config: RevealConfig
    var mode: PlayMode
    var auto_base_ms: Int
    var auto_per_char_ms: Int
    var skip_ms: Int
    var speaker: Int
    var line: Int
    var has_choices: Bool
    var active: Bool
    var wait_ms: Int  # time since the line became whole (auto and skip)

    def __init__(out self, backlog_capacity: Int = 200):
        self.reveal = LineReveal()
        self.backlog = Backlog(backlog_capacity)
        self.read = ReadSet()
        self.config = RevealConfig()
        self.mode = .manual
        self.auto_base_ms = 1000
        self.auto_per_char_ms = 50
        self.skip_ms = 50
        self.speaker = -1
        self.line = -1
        self.has_choices = False
        self.active = False
        self.wait_ms = 0

    def show(mut self, speaker: Int, line: Int, text: String, has_choices: Bool = False):
        """Start showing a line: `speaker` and `line` are loc key ids, `text` the looked-up string, `has_choices` whether
        choices follow it (auto and skip stop there)."""
        self._enter(speaker, line, has_choices)
        self.reveal.start(text, self.config)
        self._skip_check()

    def show_rich(mut self, speaker: Int, line: Int, rt: RichText, has_choices: Bool = False):
        """`show` for a line with markup, parsed by `game.rich_text.parse`: the reveal follows the glyphs' times; draw
        `reveal.visible()` glyphs of `rt` (with `rich_text.layout`)."""
        self._enter(speaker, line, has_choices)
        self.reveal.start_rich(rt)
        self._skip_check()

    def _enter(mut self, speaker: Int, line: Int, has_choices: Bool):
        if self.active:
            self._leave()
        self.speaker = speaker
        self.line = line
        self.has_choices = has_choices
        self.active = True
        self.wait_ms = 0

    def _skip_check(mut self):
        if self.mode == .skip:
            if self.read.contains(self.line) and not self.has_choices:
                self.reveal.reveal_all()
            else:
                self.mode = .manual

    def _leave(mut self):
        self.read.mark(self.line)
        self.backlog.push(BacklogEntry(self.speaker, self.line, NO_CHOICE))
        self.active = False

    def pick(mut self, choice: Int):
        """The player picked `choice` (its loc key id) after the current line: the line goes to the backlog with it."""
        if self.active:
            self._leave()
        self.backlog.set_choice(choice)

    def end(mut self):
        """The conversation is over: the current line goes to the backlog."""
        if self.active:
            self._leave()

    def set_mode(mut self, mode: PlayMode):
        self.mode = mode
        self.wait_ms = 0
        if mode == .skip and self.active:
            if self.read.contains(self.line) and not self.has_choices:
                self.reveal.reveal_all()
            else:
                self.mode = .manual

    def hold_ms(self) -> Int:
        """How long auto play keeps the current line once it is whole."""
        return self.auto_base_ms + self.auto_per_char_ms * self.reveal.count()

    def step(mut self, dt_ms: Int) -> ViewStep:
        """One fixed step. ViewStep.next when auto play or skipping asks for the next line."""
        if not self.active:
            return .none
        if not self.reveal.whole:
            self.reveal.step(dt_ms)
            return .none
        if self.has_choices or self.mode == .manual:
            return .none
        self.wait_ms += dt_ms
        var limit = self.skip_ms if self.mode == .skip else self.hold_ms()
        if self.wait_ms >= limit:
            self._leave()
            return .next
        return .none

    def press(mut self) -> ViewStep:
        """The advance button. A press while auto or skip runs stops it (back to manual). ViewStep.next when the line was
        already whole and no choices follow it."""
        if not self.active:
            return .none
        if self.mode != .manual:
            self.mode = .manual
            self.wait_ms = 0
            if self.reveal.whole:
                return .none
        var r = self.reveal.press()
        if r == .next and not self.has_choices:
            self._leave()
            return .next
        return .none
