"""Touch gestures from raw touch points (ludens-engine #17): tap, long press, drag and pinch.

Standard library only. The host calls `feed` once per frame with the touches that are down and the time in
milliseconds; `feed` returns the gestures recognized in that frame. Recognition is a small state machine, so it can
be driven by synthetic events in tests and by any platform's touch API:

- tap: one finger down and up within `tap_ms`, never further than `slop` from where it went down;
- double tap (off unless `double_tap_ms` > 0): a second tap whose finger goes down within `double_tap_ms` of the first
  lift-off and within 3 `slop` of it gives one `double_tap` and no `tap`. With it on, a single tap is reported only once the
  window has passed (that is the price of telling the two apart), so it is off by default;
- long press: one finger held for `long_ms` without leaving `slop`; reported once, and the lift-off is then not a tap;
- drag: one finger that has left `slop`: `drag_start` once, `drag` with the movement since the last frame, `drag_end`
  on lift-off;
- cancel: `cancel(now_ms)` when the platform takes the touch away (`pointercancel`, a system gesture): a drag or pinch
  ends with `drag_end` or `pinch_end`, nothing becomes a tap, and a pending single tap is dropped.

The thresholds are a `GestureConfig`: `GestureConfig()` is 250 ms, 500 ms, 10 px and no double tap (the constants below);
`GestureConfig.from_dp(...)` takes the slop in density-independent pixels and multiplies it by the screen density
(`UiEnv`'s scale).
- pinch: a second finger cancels any one-finger gesture; `pinch_start`, then `pinch` with `scale` (distance now over
  distance at the start) and the movement of the midpoint since the last frame, only when the fingers moved, `pinch_end`
  when either finger lifts.
  The remaining finger does not start a drag until it is lifted and put down again.

Per finger (`touch`, the shells' raw touches, step 2 of the A2 editor plan): a `TouchEvent` names its finger by `id` and
says down, move, up or cancel, with its time. The recognizer keeps the fingers that are down in the order they went down
(at most `MAX_FINGERS`) and runs `feed` on them after each event, so a finger that goes down and up inside one frame is
still a tap, and the gestures do not depend on how a shell batched its events into frames. `tick(now_ms)` once a frame
reports what only time decides (a long press, a pending single tap). An event that does not fit is refused and counted
(`refused`): a down for an id that is down, an 11th finger, a move or up for an id that is not down. A cancel takes its
finger away and ends the gesture like `cancel`; the fingers still down then start nothing until all are lifted.
"""

from std.math import sqrt


enum GestureKind(Equatable, ImplicitlyCopyable, Writable):
    """What `GestureRecognizer` reports."""

    case tap
    case long_press
    case drag_start
    case drag
    case drag_end
    case pinch_start
    case pinch
    case pinch_end
    case double_tap

    def code(self) -> Int:
        """The number a hash or a log uses for it."""
        match self:
            case .tap:
                return 0
            case .long_press:
                return 1
            case .drag_start:
                return 2
            case .drag:
                return 3
            case .drag_end:
                return 4
            case .pinch_start:
                return 5
            case .pinch:
                return 6
            case .pinch_end:
                return 7
            case .double_tap:
                return 8


enum TouchPhase(Equatable, ImplicitlyCopyable, Writable):
    """What happened to one finger. The hosts send `code()` (shell/web/keys.ts)."""

    case up
    case down
    case move
    case cancel  # the platform took the finger away (pointercancel, ACTION_CANCEL): not a lift the player made

    def code(self) -> Int:
        match self:
            case .up:
                return 0
            case .down:
                return 1
            case .move:
                return 2
            case .cancel:
                return 3

    @staticmethod
    def from_code(code: Int) -> Optional[TouchPhase]:
        """`None` for a number no host sends."""
        for p in [TouchPhase.up, TouchPhase.down, TouchPhase.move, TouchPhase.cancel]:
            if p.code() == code:
                return p
        return None


comptime MAX_FINGERS = 10

comptime TAP_MS = 250
comptime LONG_MS = 500
comptime SLOP: Float32 = 10


@fieldwise_init
struct GestureConfig(Copyable, ImplicitlyCopyable, Movable):
    var tap_ms: Int  # longest press that is a tap
    var long_ms: Int  # shortest press that is a long press
    var slop: Float32  # pixels a finger may wander and still tap or long-press
    var double_tap_ms: Int  # longest gap from the first lift-off to the second touch; 0 = no double tap

    def __init__(out self):
        self.tap_ms = TAP_MS
        self.long_ms = LONG_MS
        self.slop = SLOP
        self.double_tap_ms = 0

    @staticmethod
    def from_dp(tap_ms: Int, long_ms: Int, slop_dp: Float32, double_tap_ms: Int, density: Float32) -> GestureConfig:
        """Thresholds with the slop in density-independent pixels: `slop_dp * density` screen pixels."""
        return GestureConfig(tap_ms, long_ms, slop_dp * (density if density > 0 else Float32(1)), double_tap_ms)


enum _State(Equatable, ImplicitlyCopyable, Writable):
    """Where a gesture stands."""

    case idle
    case down  # one finger, undecided
    case long  # long press reported
    case dragging
    case pinching
    case wait_up  # a pinch ended; ignore the remaining finger until all fingers are up


@fieldwise_init
struct Touch(Copyable, ImplicitlyCopyable, Movable):
    var x: Float32
    var y: Float32


@fieldwise_init
struct TouchEvent(Copyable, ImplicitlyCopyable, Movable):
    """One finger's change: `id` as the platform numbers it (reused after the finger lifts), a TOUCH_* phase, the
    position in canvas pixels and the time in ms."""

    var id: Int
    var phase: TouchPhase
    var x: Float32
    var y: Float32
    var t_ms: Int


@fieldwise_init
struct GestureEvent(Copyable, ImplicitlyCopyable, Movable):
    var kind: GestureKind
    var x: Float32  # position (the midpoint for a pinch)
    var y: Float32
    var dx: Float32  # movement since the last frame (GestureKind.drag, GestureKind.pinch)
    var dy: Float32
    var scale: Float32  # GestureKind.pinch: distance now / distance at the start


def _dist(a: Touch, b: Touch) -> Float32:
    var dx = a.x - b.x
    var dy = a.y - b.y
    return sqrt(dx * dx + dy * dy)


struct GestureRecognizer(Movable):
    var state: _State
    var t0: Int
    var start: Touch
    var last: Touch
    var d0: Float32
    var d_last: Float32  # the pinch's distance at its last GestureKind.pinch
    var mid: Touch
    var config: GestureConfig
    var pending: Bool  # a tap waiting to see whether a second one makes it a double tap
    var pending_at: Touch
    var pending_ms: Int  # when its finger lifted
    var second: Bool  # the finger now down is a candidate second tap
    var ids: List[Int]  # `touch`: the fingers that are down, in the order they went down
    var at: List[Touch]
    var refused: Int  # `touch` events that did not fit (see the module docstring)
    var cancelled: Bool  # a cancel ended the gesture: the fingers still down start nothing until all are up

    def __init__(out self):
        self = Self(GestureConfig())

    def __init__(out self, config: GestureConfig):
        self.state = _State.idle
        self.t0 = 0
        self.start = Touch(0, 0)
        self.last = Touch(0, 0)
        self.d0 = 1
        self.d_last = 1
        self.mid = Touch(0, 0)
        self.config = config
        self.pending = False
        self.pending_at = Touch(0, 0)
        self.pending_ms = 0
        self.second = False
        self.ids = List[Int]()
        self.at = List[Touch]()
        self.refused = 0
        self.cancelled = False

    def fingers(self) -> Int:
        """How many fingers `touch` has down."""
        return len(self.ids)

    def _find(self, id: Int) -> Int:
        for i in range(len(self.ids)):
            if self.ids[i] == id:
                return i
        return -1

    def _down(self) -> List[Touch]:
        if self.cancelled:
            return List[Touch]()
        return self.at.copy()

    def touch(mut self, e: TouchEvent) -> List[GestureEvent]:
        """One finger's event, in the order the platform gave them; the gestures it completes."""
        var i = self._find(e.id)
        var p = Touch(e.x, e.y)
        if e.phase == TouchPhase.down:
            if i >= 0 or len(self.ids) >= MAX_FINGERS:
                self.refused += 1
                return List[GestureEvent]()
            self.ids.append(e.id)
            self.at.append(p)
        elif e.phase == TouchPhase.move:
            if i < 0:
                self.refused += 1
                return List[GestureEvent]()
            if self.at[i].x == p.x and self.at[i].y == p.y:
                return self.tick(e.t_ms)
            self.at[i] = p
        elif e.phase == TouchPhase.up or e.phase == TouchPhase.cancel:
            if i < 0:
                self.refused += 1
                return List[GestureEvent]()
            var out = List[GestureEvent]()
            if e.phase == TouchPhase.up and (self.at[i].x != p.x or self.at[i].y != p.y):
                self.at[i] = p  # where it lifted is its last move: a drag reports it, a tap is placed there
                out = self.feed(self._down(), e.t_ms)
            _ = self.ids.pop(i)
            _ = self.at.pop(i)
            if e.phase == TouchPhase.cancel:
                out += self.cancel(e.t_ms)
                self.cancelled = len(self.ids) > 0
                return out^
            if self.cancelled:
                self.cancelled = len(self.ids) > 0
                return out^
            out += self.feed(self._down(), e.t_ms)
            return out^
        return self.feed(self._down(), e.t_ms)

    def tick(mut self, now_ms: Int) -> List[GestureEvent]:
        """No new event: what time alone decides by `now_ms` (a long press, a single tap whose double-tap window passed)."""
        return self.feed(self._down(), now_ms)

    def cancel(mut self, now_ms: Int) -> List[GestureEvent]:
        """The platform took the touches away: end a drag or pinch, make no tap, drop a pending tap."""
        var out = List[GestureEvent]()
        if self.state == _State.dragging:
            out.append(GestureEvent(GestureKind.drag_end, self.last.x, self.last.y, 0, 0, 1))
        elif self.state == _State.pinching:
            out.append(GestureEvent(GestureKind.pinch_end, self.mid.x, self.mid.y, 0, 0, 1))
        self.state = _State.idle
        self.pending = False
        self.second = False
        return out^

    def _tap(mut self, mut out: List[GestureEvent], now_ms: Int):
        """A finger lifted as a tap: a `tap` now, or with double tap on, the first or second half of one."""
        if self.config.double_tap_ms <= 0:
            out.append(GestureEvent(GestureKind.tap, self.last.x, self.last.y, 0, 0, 1))
            return
        if self.second:
            self.second = False
            self.pending = False
            out.append(GestureEvent(GestureKind.double_tap, self.last.x, self.last.y, 0, 0, 1))
            return
        self.pending = True
        self.pending_at = self.last
        self.pending_ms = now_ms

    def _flush(mut self, mut out: List[GestureEvent], now_ms: Int):
        """A pending tap whose window has passed is a single `tap`."""
        if self.pending and not self.second and now_ms - self.pending_ms > self.config.double_tap_ms:
            self.pending = False
            out.append(GestureEvent(GestureKind.tap, self.pending_at.x, self.pending_at.y, 0, 0, 1))

    def feed(mut self, touches: List[Touch], now_ms: Int) -> List[GestureEvent]:
        var out = List[GestureEvent]()
        var n = len(touches)
        self._flush(out, now_ms)
        if n == 0:
            if self.state == _State.down:
                if now_ms - self.t0 <= self.config.tap_ms:
                    self._tap(out, now_ms)
                elif self.second:
                    self.second = False
                    self.pending = False
                    out.append(GestureEvent(GestureKind.tap, self.pending_at.x, self.pending_at.y, 0, 0, 1))  # the first tap stands alone
            elif self.state == _State.dragging:
                out.append(GestureEvent(GestureKind.drag_end, self.last.x, self.last.y, 0, 0, 1))
            elif self.state == _State.pinching:
                out.append(GestureEvent(GestureKind.pinch_end, self.mid.x, self.mid.y, 0, 0, 1))
            if self.second and self.state != _State.down:
                self.second = False  # the second touch became a drag or long press: the first tap stands alone
                self.pending = False
                out.append(GestureEvent(GestureKind.tap, self.pending_at.x, self.pending_at.y, 0, 0, 1))
            self.state = _State.idle
            return out^
        if n >= 2:
            var a = touches[0]
            var b = touches[1]
            var m = Touch((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
            if self.state == _State.pinching:
                var d = _dist(a, b)
                if d != self.d_last or m.x != self.mid.x or m.y != self.mid.y:  # the fingers stood still: nothing
                    out.append(GestureEvent(GestureKind.pinch, m.x, m.y, m.x - self.mid.x, m.y - self.mid.y, d / self.d0 if self.d0 > 0 else Float32(1)))
                self.mid = m
                self.d_last = d
            elif self.state != _State.wait_up:
                if self.state == _State.dragging:
                    out.append(GestureEvent(GestureKind.drag_end, self.last.x, self.last.y, 0, 0, 1))
                self.state = _State.pinching
                self.d0 = _dist(a, b)
                self.d_last = self.d0
                self.mid = m
                out.append(GestureEvent(GestureKind.pinch_start, m.x, m.y, 0, 0, 1))
            return out^
        # exactly one finger
        var p = touches[0]
        if self.state == _State.pinching:
            out.append(GestureEvent(GestureKind.pinch_end, self.mid.x, self.mid.y, 0, 0, 1))
            self.state = _State.wait_up
            return out^
        if self.state == _State.wait_up:
            return out^
        if self.state == _State.idle:
            self.state = _State.down
            self.t0 = now_ms
            self.start = p
            self.last = p
            if self.pending and _dist(p, self.pending_at) <= self.config.slop * 3:
                self.second = True  # within the window (else _flush has sent the GestureKind.tap) and near the first tap
            elif self.pending:
                self.pending = False
                out.append(GestureEvent(GestureKind.tap, self.pending_at.x, self.pending_at.y, 0, 0, 1))
            return out^
        var moved = _dist(p, self.start)
        if self.state == _State.down:
            if moved > self.config.slop:
                self.state = _State.dragging
                out.append(GestureEvent(GestureKind.drag_start, self.start.x, self.start.y, 0, 0, 1))
                out.append(GestureEvent(GestureKind.drag, p.x, p.y, p.x - self.start.x, p.y - self.start.y, 1))
            elif now_ms - self.t0 >= self.config.long_ms:
                self.state = _State.long
                out.append(GestureEvent(GestureKind.long_press, p.x, p.y, 0, 0, 1))
        elif self.state == _State.dragging:
            if p.x != self.last.x or p.y != self.last.y:
                out.append(GestureEvent(GestureKind.drag, p.x, p.y, p.x - self.last.x, p.y - self.last.y, 1))
        self.last = p
        return out^
