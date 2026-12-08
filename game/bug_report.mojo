"""One-key bug reports a developer can replay to the same tick and hash (ludens-engine #156).

`BugRecorder` runs beside any `GameMode`. The host calls `before_step(game, intent, tick)` before each step: every
`snapshot_every` ticks it keeps the game's `save_state()` bytes, and it keeps every intent. Old snapshots and intents
fall out once they are more than `window` ticks behind (the black-box window); `window = 0` keeps the whole session.

`report(game, tick, ...)` makes a `BugReport`: the oldest snapshot still kept, the intents from it to now, the game's
hash now, and what the tester adds: a screenshot (PNG bytes from the host), settings (the game's options bytes),
the last log lines and a note. `encode` / `decode_report` write and read it as one file (format below);
`reproduce(game, report)` loads the snapshot into a fresh game, steps the intents and returns the hash, which equals
`report.hash` when the game is deterministic: the developer is then at the same tick with the same state.

File format (all integers little-endian):

    magic u32 "LBUG" | format u16 | build_id str | seed u64 | scene str | start_tick i64 | end_tick i64 | hash u64
    | snapshot bytes | intent_count u32 | intents (forward f64, right f64, look_dx f64, look_dy f64, buffer_ms f64,
      flags u8: 1 jump, 2 pause, 4 restart) * intent_count
    | screenshot bytes | settings bytes | log str | note str | checksum u64

`str` and `bytes` are a u32 length then the bytes. `checksum` is FNV-1a 64 over every byte before it.

Standard library, game/mode.mojo and platform/save_store.mojo."""
from game.intent import Intent
from game.mode import GameMode
from geometry.vec import Real
from platform.save_store import FNV_BASIS, fnv1a64, get_uint, put_uint

comptime BUG_MAGIC = 0x4755424C  # "LBUG"
comptime BUG_FORMAT = 1


def _f64_bits(x: Float64) -> UInt64:
    var v = x
    return Pointer(to=v).unsafe_bitcast[UInt64]()[]


def _bits_f64(b: UInt64) -> Float64:
    var v = b
    return Pointer(to=v).unsafe_bitcast[Float64]()[]


def _put_bytes(mut out: List[UInt8], b: List[UInt8]):
    put_uint(out, UInt64(len(b)), 4)
    for x in b:
        out.append(x)


def _put_str(mut out: List[UInt8], s: String):
    put_uint(out, UInt64(s.byte_length()), 4)
    for x in s.as_bytes():
        out.append(x)


struct _Reader:
    var d: List[UInt8]
    var at: Int
    var end: Int

    def __init__(out self, d: List[UInt8], end: Int):
        self.d = d.copy()
        self.at = 0
        self.end = end

    def u(mut self, n: Int) raises -> UInt64:
        if self.at + n > self.end:
            raise Error("bug report: truncated at byte " + String(self.at))
        var v = get_uint(self.d, self.at, n)
        self.at += n
        return v

    def bytes(mut self) raises -> List[UInt8]:
        var n = Int(self.u(4))
        if self.at + n > self.end:
            raise Error("bug report: a field of " + String(n) + " bytes runs past the end")
        var b = List[UInt8](capacity=n)
        for i in range(n):
            b.append(self.d[self.at + i])
        self.at += n
        return b^

    def str(mut self) raises -> String:
        var b = self.bytes()
        return String(from_utf8_lossy=Span(b))


struct BugReport(Copyable, Movable):
    var build_id: String
    var seed: UInt64
    var scene: String
    var start_tick: Int
    var end_tick: Int
    var hash: UInt64  # the game's hash at end_tick
    var snapshot: List[UInt8]  # save_state() at start_tick
    var intents: List[Intent]  # one per tick from start_tick to end_tick
    var screenshot: List[UInt8]  # PNG from the host, may be empty
    var settings: List[UInt8]
    var log: String
    var note: String

    def __init__(out self):
        self.build_id = String()
        self.seed = 0
        self.scene = String()
        self.start_tick = 0
        self.end_tick = 0
        self.hash = 0
        self.snapshot = List[UInt8]()
        self.intents = List[Intent]()
        self.screenshot = List[UInt8]()
        self.settings = List[UInt8]()
        self.log = String()
        self.note = String()

    def encode(self) -> List[UInt8]:
        var b = List[UInt8]()
        put_uint(b, UInt64(BUG_MAGIC), 4)
        put_uint(b, UInt64(BUG_FORMAT), 2)
        _put_str(b, self.build_id)
        put_uint(b, self.seed, 8)
        _put_str(b, self.scene)
        put_uint(b, UInt64(self.start_tick), 8)
        put_uint(b, UInt64(self.end_tick), 8)
        put_uint(b, self.hash, 8)
        _put_bytes(b, self.snapshot)
        put_uint(b, UInt64(len(self.intents)), 4)
        for i in range(len(self.intents)):
            ref t = self.intents[i]
            put_uint(b, _f64_bits(Float64(t.forward)), 8)
            put_uint(b, _f64_bits(Float64(t.right)), 8)
            put_uint(b, _f64_bits(Float64(t.look_dx)), 8)
            put_uint(b, _f64_bits(Float64(t.look_dy)), 8)
            put_uint(b, _f64_bits(Float64(t.jump_buffer_ms)), 8)
            var f = (1 if t.jump else 0) | (2 if t.pause else 0) | (4 if t.restart else 0)
            b.append(UInt8(f))
        _put_bytes(b, self.screenshot)
        _put_bytes(b, self.settings)
        _put_str(b, self.log)
        _put_str(b, self.note)
        put_uint(b, fnv1a64(b, 0, len(b), FNV_BASIS), 8)
        return b^


def decode_report(data: List[UInt8]) raises -> BugReport:
    """Raises on a bad magic, an unknown format, a truncation or a checksum mismatch."""
    if len(data) < 14:
        raise Error("bug report: too short")
    var end = len(data) - 8
    if get_uint(data, end, 8) != fnv1a64(data, 0, end, FNV_BASIS):
        raise Error("bug report: checksum mismatch")
    var r = _Reader(data, end)
    if r.u(4) != UInt64(BUG_MAGIC):
        raise Error("bug report: not a bug report (magic)")
    var fmt = r.u(2)
    if fmt != UInt64(BUG_FORMAT):
        raise Error("bug report: format " + String(fmt) + " is not 1")
    var out = BugReport()
    out.build_id = r.str()
    out.seed = r.u(8)
    out.scene = r.str()
    out.start_tick = Int(r.u(8))
    out.end_tick = Int(r.u(8))
    out.hash = r.u(8)
    out.snapshot = r.bytes()
    var n = Int(r.u(4))
    for _ in range(n):
        var fw = _bits_f64(r.u(8))
        var rt = _bits_f64(r.u(8))
        var lx = _bits_f64(r.u(8))
        var ly = _bits_f64(r.u(8))
        var bm = _bits_f64(r.u(8))
        var f = Int(r.u(1))
        out.intents.append(Intent(Real(fw), Real(rt), Real(lx), Real(ly), (f & 1) != 0, (f & 2) != 0, (f & 4) != 0, Real(bm)))
    out.screenshot = r.bytes()
    out.settings = r.bytes()
    out.log = r.str()
    out.note = r.str()
    if r.at != end:
        raise Error("bug report: " + String(end - r.at) + " bytes left over")
    return out^


struct BugRecorder(Movable):
    var window: Int  # ticks kept behind now, 0 = the whole session
    var snapshot_every: Int
    var snap_ticks: List[Int]
    var snaps: List[List[UInt8]]
    var first_tick: Int  # tick of intents[0]
    var intents: List[Intent]

    def __init__(out self, window: Int = 0, snapshot_every: Int = 600) raises:
        if snapshot_every <= 0 or window < 0:
            raise Error("BugRecorder: snapshot_every must be > 0 and window >= 0")
        self.window = window
        self.snapshot_every = snapshot_every
        self.snap_ticks = List[Int]()
        self.snaps = List[List[UInt8]]()
        self.first_tick = 0
        self.intents = List[Intent]()

    def before_step[M: GameMode](mut self, game: M, intent: Intent, tick: Int) raises:
        """Call before `game.step(intent, ...)` for tick `tick` (0, 1, 2, ...)."""
        if len(self.snaps) == 0 or tick % self.snapshot_every == 0:
            if len(self.snaps) == 0:
                self.first_tick = tick
            self.snap_ticks.append(tick)
            self.snaps.append(game.save_state())
        self.intents.append(intent)
        if self.window > 0:
            # drop snapshots older than the window, keeping one at or before its start
            var k = 0
            while k + 1 < len(self.snap_ticks) and self.snap_ticks[k + 1] <= tick - self.window:
                k += 1
            if k > 0:
                var ticks = List[Int]()
                var snaps = List[List[UInt8]]()
                for i in range(k, len(self.snap_ticks)):
                    ticks.append(self.snap_ticks[i])
                    snaps.append(self.snaps[i].copy())
                self.snap_ticks = ticks^
                self.snaps = snaps^
                var drop = self.snap_ticks[0] - self.first_tick
                var kept = List[Intent]()
                for i in range(drop, len(self.intents)):
                    kept.append(self.intents[i])
                self.intents = kept^
                self.first_tick = self.snap_ticks[0]

    def kept_ticks(self) -> Int:
        return len(self.intents)

    def report[M: GameMode](
        self, game: M, tick: Int, build_id: String, seed: UInt64, scene: String, var screenshot: List[UInt8],
        var settings: List[UInt8], log: String, note: String,
    ) raises -> BugReport:
        """The report at `tick`: after the step of tick `tick - 1`, before `before_step` of `tick`."""
        if len(self.snaps) == 0:
            raise Error("BugRecorder.report: nothing recorded")
        var r = BugReport()
        r.build_id = build_id
        r.seed = seed
        r.scene = scene
        r.start_tick = self.snap_ticks[0]
        r.end_tick = tick
        r.hash = game.hash()
        r.snapshot = self.snaps[0].copy()
        var n = tick - self.first_tick
        for i in range(min(n, len(self.intents))):
            r.intents.append(self.intents[i])
        r.screenshot = screenshot^
        r.settings = settings^
        r.log = log
        r.note = note
        return r^


def reproduce[M: GameMode](mut game: M, report: BugReport, frame_dt: Float64) raises -> UInt64:
    """Put `game` (fresh from `M.create()`) at the report's tick: reset to its seed and scene, load the snapshot, step the
    intents. Returns the hash; equal to `report.hash` when the run reproduced."""
    _ = game.reset(report.seed, report.scene)
    if not game.load_state(report.snapshot):
        raise Error("reproduce: the game refused the snapshot")
    for i in range(len(report.intents)):
        game.step(report.intents[i], frame_dt)
    return game.hash()
