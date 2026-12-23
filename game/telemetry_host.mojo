"""Telemetry and crash reports run by the shell (ludens-engine #147, docs/telemetry.md): what `app/main.mojo` does each frame
with `platform/telemetry.mojo` and `platform/crash_report.mojo`, in one place a native test can drive.

`TelemetryHost[C, T]` owns the event queue (`Telemetry`), the crash context (`CrashReporter`), the next-launch upload
(`CrashUpload`), a CloudSave `C` for the consent record and the crash slot, and the Transport `T` to the collector.

- **Start.** `start()` reads the consent record (CONSENT_SLOT). Until it arrives nothing is recorded. When it holds no
  answer (or is missing, or does not parse) and the host has a collector, `wants_prompt()` turns true once: the shell
  shows the consent screen (ui/consent.mojo). After the record, the crash slot is read (`CrashUpload.start`), so the
  two reads never take each other's results.
- **Choice.** `grant(id)` / `withdraw()` set the state, write the record, and turn the crash context on or off.
  `withdraw` empties the queue and forgets the id and the context (the shell disarms the host after it). A choice made
  before the record arrives wins: the stored record is then ignored, not applied over it.
- **Each frame.** `frame(tick, ms, frame_dt_ms, intent, events, lines)` takes the game's events and log lines
  (GameMode.telemetry, game/mode.mojo `TelemetryOut`) and the frame's input. Every `period_ms` (default 1000) it packs
  the black box and arms the crash context (`armed()` is then true for that frame: the shell passes the context's
  address to the host's crash capture), and flushes the queue to the collector.
- **Black box.** ludens-core `gameplay/blackbox` `pack(BlackBox(log, counters, snapshot, inputs, tick))`. The snapshot
  is the game's `save_state()` taken at the previous arm, the inputs are every frame since then
  (`dt_ms f64 | forward f64 | right f64 | look_dx f64 | look_dy f64 | jump_buffer_ms f64 | flags u8`, flags 1 jump,
  2 pause, 4 restart: the intent layout of game/bug_report.mojo plus the frame's dt), so the recording replays from the
  snapshot to the armed tick. The counters are COUNTER_NAMES in that order.
- **Upload.** `CrashUpload.step` runs each frame once the record is read; a report found on launch is sent when the
  player has opted in and deleted otherwise (`upload_state()`, UP_*).

Standard library, platform/ and ludens-core `gameplay/blackbox`."""
from gameplay.blackbox import BlackBox, pack
from game.intent import Intent
from platform.cloud_save import CloudSave
from platform.crash_report import UP_IDLE, UP_WAITING, CrashReporter, CrashUpload
from platform.packets import KIND_SAVE_READ, PACKET_HEADER, STATUS_OK
from platform.save_store import get_uint, put_uint
from platform.telemetry import (
    CONSENT_GRANTED,
    CONSENT_SLOT,
    CONSENT_UNSET,
    CONSENT_WITHDRAWN,
    TEL_DROPPED,
    TEL_QUEUED,
    TelEvent,
    Telemetry,
)
from platform.transport import NET_OK, Transport

comptime CONSENT_READ_ID = 118
"""The request id of the consent record's read (app/os_router.mojo sends ids 118 and 119 to the telemetry queue)."""
comptime CRASH_READ_ID = 119
comptime CONSENT_WRITE_ID = 120

comptime REC_WAITING = 0
comptime REC_READ = 1

comptime INPUT_RECORD_BYTES = 6 * 8 + 1
comptime MAX_INPUT_FRAMES = 1200
"""Frames kept between two arms at most (20 s at 60 fps): a frame loop that stalls does not grow the recording."""

comptime COUNTER_NAMES = "frames,events_queued,events_dropped,events_refused,batches_sent,flush_failures,arms,log_lines"


def _f64_bits(x: Float64) -> UInt64:
    return Pointer(to=x).unsafe_bitcast[UInt64]()[]


def put_input(mut out: List[UInt8], dt_ms: Float64, t: Intent):
    """One frame of the black box's input record."""
    put_uint(out, _f64_bits(dt_ms), 8)
    put_uint(out, _f64_bits(Float64(t.forward)), 8)
    put_uint(out, _f64_bits(Float64(t.right)), 8)
    put_uint(out, _f64_bits(Float64(t.look_dx)), 8)
    put_uint(out, _f64_bits(Float64(t.look_dy)), 8)
    put_uint(out, _f64_bits(Float64(t.jump_buffer_ms)), 8)
    out.append(UInt8((1 if t.jump else 0) | (2 if t.pause else 0) | (4 if t.restart else 0)))


struct TelemetryHost[C: CloudSave & Deinitable, T: Transport & Deinitable](Movable):
    var tel: Telemetry
    var rep: CrashReporter
    var up: CrashUpload
    var save: Self.C
    var sink: Self.T
    var has_collector: Bool
    var period_ms: Int
    var record_state: Int  # REC_*
    var record_status: Int  # the consent read's packet status (STATUS_*), -1 before it arrives
    var record_valid: Bool  # the record parsed
    var prompt_due: Bool
    var prompted: Bool
    var answered_early: Bool  # the player chose before the record arrived: that choice wins over the stored one
    var last_arm_ms: Int
    var armed_now: Bool
    var snapshot: List[UInt8]
    var inputs: List[UInt8]
    var input_frames: Int
    var input_cut: Int  # frames not recorded because MAX_INPUT_FRAMES were already kept
    var frames: Int
    var queued: Int
    var dropped: Int
    var refused: Int
    var flush_failures: Int
    var arms: Int
    var log_lines: Int
    var last_flush: Int
    var blackbox_bytes: Int
    var record_writes: Int
    var _rx: List[UInt8]

    def __init__(out self, var save: Self.C, var sink: Self.T, build_id: String, session_id: UInt64, has_collector: Bool):
        self.tel = Telemetry(build_id, session_id)
        self.rep = CrashReporter(build_id)
        self.up = CrashUpload()
        self.save = save^
        self.sink = sink^
        self.has_collector = has_collector
        self.period_ms = 1000
        self.record_state = REC_WAITING
        self.record_status = -1
        self.record_valid = False
        self.prompt_due = False
        self.prompted = False
        self.answered_early = False
        self.last_arm_ms = -1000000
        self.armed_now = False
        self.snapshot = List[UInt8]()
        self.inputs = List[UInt8]()
        self.input_frames = 0
        self.input_cut = 0
        self.frames = 0
        self.queued = 0
        self.dropped = 0
        self.refused = 0
        self.flush_failures = 0
        self.arms = 0
        self.log_lines = 0
        self.last_flush = NET_OK
        self.blackbox_bytes = 0
        self.record_writes = 0
        self._rx = List[UInt8]()

    def start(mut self):
        """Ask for the consent record; the rest waits for it."""
        self.record_state = REC_WAITING
        _ = self.save.read_request(CONSENT_READ_ID, CONSENT_SLOT)

    def state(self) -> Int:
        return self.tel.state()

    def wants_prompt(mut self) -> Bool:
        """True once, when the record says the player has not answered and there is a collector to send to."""
        if self.prompt_due and not self.prompted:
            self.prompted = True
            return True
        return False

    def upload_state(self) -> Int:
        return self.up.state

    def armed(self) -> Bool:
        """The crash context was packed again this frame (`rep.context_ptr()` moved): pass it to the host's capture."""
        return self.armed_now

    # the player's choice

    def grant(mut self, id: List[UInt8]) -> Bool:
        if not self.tel.grant(id):
            return False
        if self.record_state == REC_WAITING:
            self.answered_early = True
        self.rep.set_install_id(self.tel.install_id())
        self._write_record()
        self.last_arm_ms = -1000000  # arm on the next frame, not a period later
        return True

    def withdraw(mut self):
        if self.record_state == REC_WAITING:
            self.answered_early = True
        self.tel.withdraw()
        self.rep.clear()
        self.snapshot = List[UInt8]()
        self.inputs = List[UInt8]()
        self.input_frames = 0
        self._write_record()

    def _write_record(mut self):
        var rec = self.tel.encode_consent()
        _ = self.save.write_request(CONSENT_WRITE_ID, CONSENT_SLOT, UInt64(Int(rec.unsafe_ptr())), len(rec))
        _ = len(rec)
        self.record_writes += 1

    # each frame

    def _take_record(mut self):
        if len(self._rx) == 0:
            self._rx = List[UInt8](length=PACKET_HEADER + 4096, fill=0)
        while True:
            var n = self.save.poll(UInt64(Int(self._rx.unsafe_ptr())), len(self._rx))
            if n <= 0:
                return
            if Int(self._rx[0]) != KIND_SAVE_READ or Int(get_uint(self._rx, 1, 4)) != CONSENT_READ_ID:
                continue  # a write's acknowledgement: nothing to do
            self.record_status = Int(self._rx[5])
            if self.record_status == STATUS_OK and n > PACKET_HEADER and not self.answered_early:
                var data = List[UInt8](capacity=n - PACKET_HEADER)
                for i in range(PACKET_HEADER, n):
                    data.append(self._rx[i])
                self.record_valid = self.tel.apply_consent(data)
            if self.tel.granted():
                self.rep.set_install_id(self.tel.install_id())
            self.record_state = REC_READ
            self.prompt_due = self.has_collector and self.tel.state() == CONSENT_UNSET and not self.answered_early
            self._rx = List[UInt8]()
            _ = self.up.start(self.save, CRASH_READ_ID)
            return

    def frame(
        mut self, tick: Int, time_ms: Int, frame_dt_ms: Float64, intent: Intent, events: List[TelEvent], lines: List[String],
        state_now: List[UInt8],
    ):
        """One shell frame. `events` have kind, key and values (tick and time are this frame's); `state_now` is the
        game's save_state() bytes, used only on a frame that arms (pass an empty list on others, see `arm_due`)."""
        self.armed_now = False
        self.frames += 1
        if self.record_state == REC_WAITING:
            self._take_record()
            if self.record_state == REC_WAITING:
                return
        if self.up.state == UP_WAITING:
            _ = self.up.step(self.save, self.sink, self.tel.granted())
        if not self.tel.granted():
            self.refused += len(events)
            return
        for e in events:
            var r = self.tel.record(e.kind, tick, time_ms, e.key, e.values)
            if r == TEL_QUEUED:
                self.queued += 1
            elif r == TEL_DROPPED:
                self.dropped += 1
            else:
                self.refused += 1
        for l in lines:
            self.rep.log(l)
            self.log_lines += 1
        if self.input_frames < MAX_INPUT_FRAMES:
            put_input(self.inputs, frame_dt_ms, intent)
            self.input_frames += 1
        else:
            self.input_cut += 1
        if time_ms - self.last_arm_ms >= self.period_ms:
            self._arm(tick, time_ms, state_now)
            self.last_flush = self.tel.flush(self.sink)
            if self.last_flush != NET_OK:
                self.flush_failures += 1

    def arm_due(self, time_ms: Int) -> Bool:
        """This frame will arm (so the shell takes the game's save_state() for it)."""
        return self.tel.granted() and self.record_state == REC_READ and time_ms - self.last_arm_ms >= self.period_ms

    def _arm(mut self, tick: Int, time_ms: Int, state_now: List[UInt8]):
        var log = String()
        for l in self.rep.lines():
            log += l + "\n"
        var counters = List[Int]()
        counters.append(self.frames)
        counters.append(self.queued)
        counters.append(self.dropped)
        counters.append(self.refused)
        counters.append(self.tel.sent_batches())
        counters.append(self.flush_failures)
        counters.append(self.arms)
        counters.append(self.log_lines)
        var bb = pack(BlackBox(log, counters, self.snapshot, self.inputs, tick))
        self.blackbox_bytes = len(bb)
        _ = self.rep.set_blackbox(bb)
        _ = self.rep.arm(tick, time_ms)
        self.snapshot = state_now.copy()
        self.inputs = List[UInt8]()
        self.input_frames = 0
        self.last_arm_ms = time_ms
        self.arms += 1
        self.armed_now = True

    def info(self) -> String:
        """JSON for the shells' checks: {"state","record","recordStatus","recordValid","prompted","queued","pending","dropped",
        "refused","sentEvents","batches","flushFailures","lastFlush","arms","context","blackbox","upload","uploadReason",
        "uploadBytes","logLines","inputCut","writes"}."""
        var s = String('{"state":') + String(self.tel.state()) + ',"record":' + String(self.record_state)
        s += ',"recordStatus":' + String(self.record_status) + ',"recordValid":' + ("true" if self.record_valid else "false")
        s += ',"prompted":' + ("true" if self.prompted else "false") + ',"queued":' + String(self.queued)
        s += ',"pending":' + String(self.tel.pending()) + ',"dropped":' + String(self.tel.dropped())
        s += ',"refused":' + String(self.refused) + ',"sentEvents":' + String(self.tel.sent_events())
        s += ',"batches":' + String(self.tel.sent_batches()) + ',"flushFailures":' + String(self.flush_failures)
        s += ',"lastFlush":' + String(self.last_flush) + ',"arms":' + String(self.arms)
        s += ',"context":' + String(self.rep.context_len()) + ',"blackbox":' + String(self.blackbox_bytes)
        s += ',"upload":' + String(self.up.state) + ',"uploadReason":"' + _json_text(self.up.reason) + '"'
        s += ',"uploadBytes":' + String(self.up.report_bytes) + ',"logLines":' + String(self.log_lines)
        s += ',"inputCut":' + String(self.input_cut) + ',"writes":' + String(self.record_writes) + "}"
        return s^


def _json_text(s: String) -> String:
    var bytes = List[UInt8]()
    for b in s.as_bytes():
        if b == UInt8(ord('"')) or b == UInt8(ord("\\")):
            bytes.append(UInt8(ord("\\")))
        bytes.append(UInt8(32) if b < 0x20 else b)
    return String(StringSpan(unsafe_from_utf8=Span(bytes)))
