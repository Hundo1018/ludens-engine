"""The shell's telemetry (game/telemetry_host.mojo, #147) over a MemoryCloudSave and a MemoryTransport: the consent record
read before anything else (missing, damaged, granted, withdrawn), the prompt only with a collector, events queued only
after opt-in and dropped and counted past the queue's 1024, batches on the period, the black box (snapshot + every frame's
input since the previous arm) and its cap, a crash report found on launch sent with consent and deleted without, a
damaged report, a refused send, and a withdrawal that empties everything. `python3 scripts/test_native.py telemetry_host`."""
from gameplay.blackbox import unpack
from game.intent import Intent
from game.telemetry_host import CONSENT_READ_ID, INPUT_RECORD_BYTES, MAX_INPUT_FRAMES, TelemetryHost
from platform.cloud_save import CloudSave, MemoryCloudSave
from platform.crash_report import CRASH_SLOT, UP_CORRUPT, UP_DISCARDED, UP_NONE, UP_SENT, CrashFrame, decode_crash, encode_crash
from platform.packets import KIND_SAVE_READ, PACKET_HEADER, STATUS_OK
from platform.save_store import get_uint
from platform.telemetry import (
    CONSENT_GRANTED,
    CONSENT_SLOT,
    CONSENT_UNSET,
    CONSENT_WITHDRAWN,
    EV_DEATH,
    EV_GAME_FIRST,
    EV_LEVEL_START,
    EV_PURCHASE,
    TEL_MAGIC,
    TelEvent,
    Telemetry,
    install_id_from,
)
from platform.transport import NET_NO_PEER, poll_bytes
from platform.transport_memory import MemoryPipe, MemoryTransport

comptime Host = TelemetryHost[MemoryCloudSave, MemoryTransport]

struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def put_slot(mut save: MemoryCloudSave, slot: String, data: List[UInt8]):
    _ = save.write_request(900, slot, UInt64(Int(data.unsafe_ptr())), len(data))
    var buf = List[UInt8](length=64, fill=0)
    while save.poll(UInt64(Int(buf.unsafe_ptr())), len(buf)) > 0:
        pass


def get_slot(mut save: MemoryCloudSave, slot: String) -> List[UInt8]:
    """The slot's bytes (empty when missing); other packets in the queue are dropped."""
    _ = save.read_request(901, slot)
    var buf = List[UInt8](length=PACKET_HEADER + (9 << 20), fill=0)
    while True:
        var n = save.poll(UInt64(Int(buf.unsafe_ptr())), len(buf))
        if n <= 0:
            return List[UInt8]()
        if Int(buf[0]) == KIND_SAVE_READ and Int(get_uint(buf, 1, 4)) == 901:
            var out = List[UInt8]()
            if Int(buf[5]) == STATUS_OK:
                for i in range(PACKET_HEADER, n):
                    out.append(buf[i])
            return out^


def run(mut h: Host, frames: Int, start_tick: Int, events_per_frame: Int = 0, dt: Float64 = 1000.0 / 60.0) raises:
    for f in range(frames):
        var ev = List[TelEvent]()
        for k in range(events_per_frame):
            ev.append(TelEvent(EV_DEATH, 0, 0, k, [1, f, 2, 3]))
        var tick = start_tick + f
        var ms = Int(Float64(tick) * dt)
        var snap = List[UInt8]()
        if h.arm_due(ms):
            snap = [UInt8(tick & 0xFF), UInt8(7)]
        h.frame(tick, ms, dt, Intent(1, 0, 0.5, 0, f % 30 == 0, False, False), ev, List[String](), snap)


def batches(mut rx: MemoryTransport) -> List[List[UInt8]]:
    var out = List[List[UInt8]]()
    var buf = List[UInt8](length=1 << 24, fill=0)
    while True:
        var n = poll_bytes(rx, buf)
        if n <= 0:
            return out^
        var b = List[UInt8]()
        for i in range(n):
            b.append(buf[i])
        out.append(b^)


def main() raises:
    print("telemetry_host")
    var c = Check()
    var id = install_id_from(0xAAAA5555, 0x12345678)

    # 1. no record, a collector: the prompt once; nothing queued before the answer
    var pipe = MemoryPipe()
    var h = Host(MemoryCloudSave(), pipe.end(0), "build-1", 77, True)
    var rx = pipe.end(1)
    h.start()
    run(h, 3, 0, 5)
    c.ok(h.record_state == 1 and h.state() == CONSENT_UNSET, "no record: read, state unset")
    c.ok(h.wants_prompt() and not h.wants_prompt(), "the prompt is asked for once")
    c.ok(h.queued == 0 and h.refused == 15 and h.tel.pending() == 0, "15 events before the answer: refused, none queued")
    c.ok(len(batches(rx)) == 0, "nothing sent before the answer")
    c.ok(h.upload_state() == UP_NONE, "no crash report: upload none")

    # 2. opt in: the record is written, events go out each second, the queue caps at 1024 and counts the rest
    c.ok(h.grant(id), "grant")
    var rec = get_slot(h.save, CONSENT_SLOT)
    var t2 = Telemetry("x", 1)
    c.ok(len(rec) == 31 and t2.apply_consent(rec) and t2.state() == CONSENT_GRANTED, "record written: 31 bytes, granted")
    run(h, 1, 3, 2000)  # 2000 events in one frame into a queue of 1024
    c.ok(h.queued == 1024 and h.dropped == 976, "2000 in one frame: 1024 queued, 976 dropped (" + String(h.queued) + ", " + String(h.dropped) + ")")
    var bs = batches(rx)
    var first_dropped = -1
    var magic_ok = len(bs) > 0
    for b in bs:
        magic_ok = magic_ok and get_uint(b, 0, 4) == UInt64(TEL_MAGIC)
        if first_dropped < 0:
            first_dropped = Int(get_uint(b, 4 + 2 + 2 + 16 + 8 + 4, 4))
    c.ok(magic_ok, "every batch starts with LTEL")
    c.ok(h.tel.sent_events() == 1024 and h.tel.pending() == 0, "the 1024 sent in " + String(len(bs)) + " batches")
    c.ok(first_dropped == 976, "the first batch header says 976 dropped (" + String(first_dropped) + ")")
    c.ok(h.arms == 1 and h.rep.context_len() > 0, "armed once, context " + String(h.rep.context_len()) + " bytes")

    # 3. the black box: snapshot of the previous arm and every frame since, unpacked
    run(h, 60, 4)  # 1 s at 60 fps: the next arm at tick 63 or 64
    c.ok(h.arms == 2, "a second arm a period later (" + String(h.arms) + ")")
    var ctx = h.rep.context()
    var report = encode_crash(ctx, "test", List[CrashFrame]())
    var cr = decode_crash(report)
    var bb = unpack(cr.blackbox)
    c.ok(len(bb.snapshot) == 2 and Int(bb.snapshot[1]) == 7, "black box snapshot = the state of the previous arm")
    var nframes = len(bb.inputs) // INPUT_RECORD_BYTES
    c.ok(len(bb.inputs) % INPUT_RECORD_BYTES == 0 and nframes >= 59 and nframes <= 61, "black box inputs: " + String(nframes) + " frames of 49 bytes")
    c.ok(bb.counters[0] == h.frames - 0 and len(bb.counters) == 8, "8 counters, frames " + String(bb.counters[0]))

    # 4. a stalled loop: at most MAX_INPUT_FRAMES frames between arms
    h.period_ms = 1 << 40
    run(h, MAX_INPUT_FRAMES + 300, 100, 0, 0.0)
    c.ok(h.input_frames == MAX_INPUT_FRAMES and h.input_cut == 300, "inputs capped at 1200 frames, 300 cut")
    h.period_ms = 1000

    # 5. a refused send keeps the events (NET_NO_PEER), a later flush sends them
    rx.close()
    var before = h.tel.sent_events()
    var ev = List[TelEvent]()
    for k in range(10):
        ev.append(TelEvent(EV_PURCHASE, 0, 0, k, [199, 978]))
    h.last_arm_ms = -1000000
    h.frame(5000, 900000, 16.0, Intent.idle(), ev, List[String](), List[UInt8]())
    c.ok(h.tel.pending() == 10 and h.tel.sent_events() == before and h.flush_failures >= 1, "peer gone: 10 kept, flush failed")

    # 6. withdraw: queue, id, context and black box gone; the record says withdrawn; later events refused
    h.withdraw()
    rec = get_slot(h.save, CONSENT_SLOT)
    var t3 = Telemetry("x", 1)
    c.ok(t3.apply_consent(rec) and t3.state() == CONSENT_WITHDRAWN, "record: withdrawn")
    c.ok(h.tel.pending() == 0 and h.rep.context_len() == 0 and not h.rep.enabled(), "withdraw empties queue and context")
    var r0 = h.refused
    h.frame(5001, 901000, 16.0, Intent.idle(), ev, List[String](), List[UInt8]())
    c.ok(h.refused == r0 + 10, "after withdrawal: 10 more refused")

    # 7. next launch, granted, with a crash report in the slot: no prompt, the report sent, the slot emptied
    var save = MemoryCloudSave()
    var granted = Telemetry("x", 1)
    _ = granted.grant(id)
    put_slot(save, CONSENT_SLOT, granted.encode_consent())
    var lines = List[String]()
    var rep_frames = List[CrashFrame]()
    rep_frames.append(CrashFrame(22, 0x476D, 0, 0, String(), String("w2c_app_f22")))
    put_slot(save, CRASH_SLOT, encode_crash(ctx, "wasm trap: out of bounds memory access", rep_frames))
    var pipe2 = MemoryPipe()
    var h2 = Host(save^, pipe2.end(0), "build-1", 78, True)
    var rx2 = pipe2.end(1)
    h2.start()
    run(h2, 3, 0)
    c.ok(h2.state() == CONSENT_GRANTED and not h2.wants_prompt(), "granted record: no prompt")
    c.ok(h2.upload_state() == UP_SENT, "crash report sent on launch (state " + String(h2.upload_state()) + ")")
    var got = batches(rx2)
    var crash_seen = False
    for b in got:
        if get_uint(b, 0, 4) == 0x5352434C:
            var d = decode_crash(b)
            crash_seen = d.reason.startswith("wasm trap") and len(d.frames) == 1 and d.frames[0].name == "w2c_app_f22"
    c.ok(crash_seen, "the collector got the LCRS report with its frame")
    c.ok(len(get_slot(h2.save, CRASH_SLOT)) == 0, "slot emptied after sending")

    # 8. next launch withdrawn: the report deleted unsent; a damaged report: corrupt; a damaged record: prompt again
    var save3 = MemoryCloudSave()
    put_slot(save3, CONSENT_SLOT, rec)
    put_slot(save3, CRASH_SLOT, encode_crash(ctx, "x", List[CrashFrame]()))
    var pipe3 = MemoryPipe()
    var h3 = Host(save3^, pipe3.end(0), "b", 1, True)
    var rx3 = pipe3.end(1)
    h3.start()
    run(h3, 2, 0)
    c.ok(h3.upload_state() == UP_DISCARDED and len(batches(rx3)) == 0 and len(get_slot(h3.save, CRASH_SLOT)) == 0, "withdrawn: report deleted, nothing sent")
    var save4 = MemoryCloudSave()
    var bad = granted.encode_consent()
    bad[10] ^= 0xFF
    put_slot(save4, CONSENT_SLOT, bad)
    var damaged = encode_crash(ctx, "x", List[CrashFrame]())
    damaged[len(damaged) - 1] ^= 1
    put_slot(save4, CRASH_SLOT, damaged)
    var pipe4 = MemoryPipe()
    var h4 = Host(save4^, pipe4.end(0), "b", 1, True)
    h4.start()
    run(h4, 2, 0)
    c.ok(not h4.record_valid and h4.state() == CONSENT_UNSET and h4.wants_prompt(), "damaged record: unset, prompt again")
    c.ok(h4.upload_state() == UP_CORRUPT and len(get_slot(h4.save, CRASH_SLOT)) == 0, "no consent, damaged report: corrupt, deleted unsent (" + String(h4.upload_state()) + ")")

    # 9. no collector: never a prompt
    var pipe5 = MemoryPipe()
    var h5 = Host(MemoryCloudSave(), pipe5.end(0), "b", 1, False)
    h5.start()
    run(h5, 2, 0)
    c.ok(not h5.wants_prompt(), "no collector: no prompt")

    # 10. damaged report with consent: corrupt, deleted
    var save6 = MemoryCloudSave()
    put_slot(save6, CONSENT_SLOT, granted.encode_consent())
    put_slot(save6, CRASH_SLOT, damaged)
    var pipe6 = MemoryPipe()
    var h6 = Host(save6^, pipe6.end(0), "b", 1, True)
    h6.start()
    run(h6, 2, 0)
    c.ok(h6.upload_state() == UP_CORRUPT and len(get_slot(h6.save, CRASH_SLOT)) == 0, "granted + damaged report: corrupt, deleted (" + h6.up.reason + ")")

    # 11. game kinds and the 6-value limit: 7 values refused
    var pipe7 = MemoryPipe()
    var h7 = Host(MemoryCloudSave(), pipe7.end(0), "b", 1, True)
    h7.start()
    run(h7, 1, 0)
    _ = h7.grant(id)
    var e7 = List[TelEvent]()
    e7.append(TelEvent(EV_GAME_FIRST + 5, 0, 0, 1, [1, 2, 3, 4, 5, 6]))
    e7.append(TelEvent(EV_GAME_FIRST + 6, 0, 0, 1, [1, 2, 3, 4, 5, 6, 7]))
    e7.append(TelEvent(0, 0, 0, 1, List[Int]()))
    e7.append(TelEvent(EV_LEVEL_START, 0, 0, 1, List[Int]()))
    h7.frame(1, 16, 16.0, Intent.idle(), e7, List[String](), List[UInt8]())
    c.ok(h7.queued == 2 and h7.refused == 2, "6 values and a level start queued; 7 values and kind 0 refused")

    # 12. the player answers before the record arrives: that answer wins over the stored one, both ways
    var save8 = MemoryCloudSave()
    put_slot(save8, CONSENT_SLOT, rec)  # stored: withdrawn
    var pipe8 = MemoryPipe()
    var h8 = Host(save8^, pipe8.end(0), "b", 1, True)
    h8.start()
    c.ok(h8.grant(id), "grant before the record is read")
    run(h8, 2, 0, 3)
    var t8 = Telemetry("x", 1)
    c.ok(h8.state() == CONSENT_GRANTED and not h8.wants_prompt() and h8.queued == 6, "stored withdrawn, granted early: granted, 6 of 6 queued, no prompt (" + String(h8.state()) + ", " + String(h8.queued) + ")")
    c.ok(t8.apply_consent(get_slot(h8.save, CONSENT_SLOT)) and t8.state() == CONSENT_GRANTED, "the record now says granted")
    var save9 = MemoryCloudSave()
    put_slot(save9, CONSENT_SLOT, granted.encode_consent())
    var pipe9 = MemoryPipe()
    var h9 = Host(save9^, pipe9.end(0), "b", 1, True)
    var rx9 = pipe9.end(1)
    h9.start()
    h9.withdraw()
    run(h9, 70, 0, 2)
    c.ok(h9.state() == CONSENT_WITHDRAWN and h9.refused == 140 and len(batches(rx9)) == 0, "stored granted, withdrawn early: 140 events refused, nothing sent")

    print("telemetry_host:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("telemetry_host: failures")
