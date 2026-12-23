"""Raw touches from the shell to the game, one event per finger change (step 2 of the A2 editor plan, #10).

A shell that is told the game wants raw touches (`GameMode.touch_input`, the `app_touch_input` export) sends every
finger through `app_touch(app, id, action, x, y, t_ms)` instead of driving the virtual pad: the web shell from pointer
events, Android from `MotionEvent`, the native hosts from a script. `TouchQueue` keeps them until the next frame, which
hands them to the game in order as `GameInput.touches` (ui/gesture.mojo `TouchEvent`), each with its time on the game's
own clock: the frame's start plus `t_ms` (ms into the frame's window, as `app_input_at`; below 0 = not known = the
start). A gesture is then the same on every shell that sends the same events, whatever the shell's frame rate.

Limits, each counted rather than raised: at most `MAX_QUEUED` events wait for one frame (the newest are dropped,
`dropped`); a phase other than up, down, move or cancel, or a position that is not finite, is refused (`refused`).
`release_all` (the page or app lost focus) queues a cancel for every finger still down, since their lifts will not
arrive.
"""

from std.math import isfinite

from ui.gesture import MAX_FINGERS, TouchPhase, TouchEvent

comptime MAX_QUEUED = 512  # events kept for one frame: 10 fingers moving at 240 Hz for 0.2 s


struct TouchQueue(Movable):
    var events: List[TouchEvent]
    var held: List[Int]  # ids down as the shell sent them (for `release_all`)
    var dropped: Int
    var refused: Int
    var total: Int  # events accepted since the start
    var clock: Float64  # the game clock the events are timed on, ms: the sum of the frames' dt (`frame`)

    def __init__(out self):
        self.events = List[TouchEvent]()
        self.held = List[Int]()
        self.dropped = 0
        self.refused = 0
        self.total = 0
        self.clock = 0.0

    def record(mut self, id: Int, code: Int, x: Float64, y: Float64, t_ms: Float64):
        """`record` with the host's number for the phase; a number no host sends is refused."""
        guard case .some(phase) = TouchPhase.from_code(code) else:
            self.refused += 1
            return
        self.record(id, phase, x, y, t_ms)

    def record(mut self, id: Int, phase: TouchPhase, x: Float64, y: Float64, t_ms: Float64):
        """One finger change from the shell, `t_ms` into the coming frame's window (-1: not known)."""
        if not isfinite(x) or not isfinite(y) or not isfinite(t_ms):
            self.refused += 1
            return
        if len(self.events) >= MAX_QUEUED:
            self.dropped += 1
            return
        var at = Int(t_ms + 0.5) if t_ms > 0 else 0
        self.events.append(TouchEvent(id, phase, Float32(x), Float32(y), min(at, 1000)))
        self.total += 1
        var i = -1
        for k in range(len(self.held)):
            if self.held[k] == id:
                i = k
        if phase == TouchPhase.down and i < 0 and len(self.held) < MAX_FINGERS * 4:
            self.held.append(id)
        elif (phase == TouchPhase.up or phase == TouchPhase.cancel) and i >= 0:
            _ = self.held.pop(i)

    def copy_counts(self) -> Tuple[Int, Int, Int]:
        """(accepted, dropped, refused) since the start."""
        return (self.total, self.dropped, self.refused)

    def release_all(mut self, t_ms: Float64 = -1.0):
        """Focus lost: a cancel for every finger still down."""
        var ids = self.held.copy()
        for id in ids:
            self.record(id, TouchPhase.cancel, 0, 0, t_ms)

    def now_ms(self) -> Int:
        """The game clock in whole ms (the end of the last frame)."""
        return Int(self.clock + 0.5)

    def frame(mut self, dt_ms: Float64) -> List[TouchEvent]:
        """One frame of `dt_ms`: its events on the game clock, and the clock moved to the frame's end (`now_ms`)."""
        var start = self.now_ms()
        self.clock += max(dt_ms, 0.0)
        return self.take(start, self.now_ms() - start)

    def take(mut self, start_ms: Int, span_ms: Int) -> List[TouchEvent]:
        """The frame's events, in order, with their times moved onto the game clock: `start_ms` plus the offset, held
        inside the frame (`span_ms`) and never before the event ahead of it."""
        var out = List[TouchEvent]()
        var t = start_ms
        for e in self.events:
            t = max(t, start_ms + min(e.t_ms, max(span_ms, 0)))
            out.append(TouchEvent(e.id, e.phase, e.x, e.y, t))
        self.events.clear()
        return out^


@fieldwise_init
struct ScriptedTouch(Copyable, ImplicitlyCopyable, Movable):
    """One line of a touch script: in frame `frame` (from 0), send `app_touch(id, phase, x, y, t_ms)`."""

    var frame: Int
    var id: Int
    var phase: Int
    var x: Float64
    var y: Float64
    var t_ms: Float64


def parse_touch_script(text: String) raises -> List[ScriptedTouch]:
    """`frame id phase x y t_ms` per line, `#` comments and blank lines skipped (tests/data/touch/*.txt; the web, node and
    native drivers read the same files). A 7th field `raw` marks an event no touch screen sends (a driver that goes
    through a platform's touch events leaves it out); it is sent here like the others. Frames must not go backwards."""
    var out = List[ScriptedTouch]()
    var n = 0
    for raw in text.split("\n"):
        n += 1
        var line = String(raw.strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        var w = List[String]()
        for part in line.split(" "):
            if String(part).byte_length() > 0:
                w.append(String(part))
        if len(w) == 7 and w[6] == "raw":
            _ = w.pop()
        if len(w) != 6:
            raise Error("touch script line " + String(n) + ": want 6 fields (and `raw`), got " + String(len(w)))
        var t = ScriptedTouch(Int(w[0]), Int(w[1]), Int(w[2]), Float64(w[3]), Float64(w[4]), Float64(w[5]))
        if len(out) > 0 and t.frame < out[len(out) - 1].frame:
            raise Error("touch script line " + String(n) + ": frame " + String(t.frame) + " goes backwards")
        out.append(t)
    return out^
