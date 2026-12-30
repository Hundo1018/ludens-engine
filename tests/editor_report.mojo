"""Reports of a play in the editor (ludens-engine #10, step 5c): save, load, the error frames, damaged files.

Checked here: a report of 120 frames with a change made while playing loads and runs to the report's hash on a fresh
editor, seeks inside it give the frames the original play passed through, and `stop` gives back the scene being edited;
lines run while a report plays are not journaled; two boxes pushed into each other mark that frame with both bodies; a
change that blows a body up marks the solver's quarantine; a game's report, a cut or flipped file, changes past the end
and frames over the limit are refused with the scene unchanged; and a report over 10000 bodies.
`pixi run -e wasm test-editor`."""
from editor.builtin import body_value
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import Journal, run_line
from editor.report import MAX_REPORT_FRAMES, REPORT_SCENE, make_report, replay_load
from editor.scene_file import scene_hash
from editor.state import Editor, MarkKind
from embed.world import EmbedWorld
from game.bug_report import BugReport, decode_report
from geometry.vec import Vec3
from platform.save_store import put_uint
from std.time import perf_counter_ns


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


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def refuses(mut ed: Editor, data: List[UInt8]) -> Bool:
    try:
        replay_load(ed, data)
    except:
        return True
    return False


def bits(x: Float64) -> UInt64:
    var v = x
    return Pointer(to=v).unsafe_bitcast[UInt64]()[]


def forged(scene: String, end_frame: Int, var settings: List[UInt8], snapshot: List[UInt8]) -> List[UInt8]:
    var r = BugReport()
    r.scene = scene
    r.end_frame = end_frame
    r.snapshot = snapshot.copy()
    r.settings = settings^
    return r.encode()


def change(frame: Int, h: Int64, field: String, value: Float64) -> List[UInt8]:
    var out = List[UInt8]()
    put_uint(out, 1, 4)
    put_uint(out, UInt64(frame), 4)
    put_uint(out, UInt64(h), 8)
    out.append(UInt8(field.byte_length()))
    for b in field.as_bytes():
        out.append(b)
    put_uint(out, bits(value), 8)
    return out^


def main() raises:
    var c = Check()
    # a play of 120 frames with a change at frame 50
    var ed = demo()
    var hs = ed.world.bodies()
    var box = hs[2]
    line(ed, "play")
    line(ed, "tick 50")
    line(ed, "nudge_body friction 0.1 " + String(box))
    line(ed, "tick 70")
    var h120 = ed.world.hash()
    line(ed, "seek 80")
    var h80 = ed.world.hash()
    line(ed, "seek 120")
    var data = make_report(ed, "the top box slides")
    line(ed, "stop")
    var r = decode_report(data)
    c.ok(r.scene == REPORT_SCENE and r.end_frame == 120 and r.hash == h120 and r.note == "the top box slides", "the report: 120 frames, the hash of frame 120, the note")
    print("    report of 120 frames:", len(data), "bytes")

    var fresh = demo()
    line(fresh, "add_box 5 1 5 0.5 0.5 0.5 1")  # the scene being edited differs from the report's
    var s0 = scene_hash(fresh)
    var w0 = fresh.world.hash()
    var t0 = perf_counter_ns()
    replay_load(fresh, data)
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    c.ok(fresh.playing and fresh.replaying and fresh.play_frame == 120 and fresh.world.hash() == h120 and fresh.report_same == 1, "loaded on another scene: at frame 120 with the report's hash (" + String(ms) + " ms)")
    c.ok(abs(body_value(fresh.world, box, "friction") - 0.6) < 1e-6, "the change at frame 50 ran: friction 0.6")
    line(fresh, "seek 80")
    c.ok(fresh.world.hash() == h80, "seek 80: the hash the original play had at frame 80")
    line(fresh, "seek 120")
    c.ok(fresh.world.hash() == h120, "seek 120 again: the report's hash")
    var j = Journal()
    var lines0 = len(j.lines)
    _ = j.run[Standard](fresh, "seek 10")
    _ = j.run[Standard](fresh, "select " + String(box))
    _ = j.run[Standard](fresh, "stop")
    c.ok(len(j.lines) == lines0, "seek, select and stop while a report plays: nothing journaled")
    c.ok(not fresh.playing and not fresh.replaying and len(fresh.kept) == 0, "stop: not playing, nothing offered to keep")
    c.ok(scene_hash(fresh) == s0 and fresh.world.hash() == w0, "stop: the scene being edited back, hash as before")

    # an overlap: the box at frame 30 pushed half into its neighbour
    var ov = demo()
    var b = ov.world.bodies()
    line(ov, "play")
    line(ov, "tick 30")
    var other = ov.world.state(b[1]).pos
    line(ov, "set_body x " + String(Float64(other[0]) + 0.3) + " " + String(b[2]))
    line(ov, "set_body y " + String(Float64(other[1])) + " " + String(b[2]))
    line(ov, "set_body z " + String(Float64(other[2])) + " " + String(b[2]))
    line(ov, "tick 30")
    var od = make_report(ov)
    line(ov, "stop")
    var e2 = demo()
    replay_load(e2, od)
    var found = False
    var at = -1
    for m in e2.marks:
        if m.kind == MarkKind.overlap and ((m.a == b[1] and m.b == b[2]) or (m.a == b[2] and m.b == b[1])):
            found = True
            at = m.frame
            print("    overlap mark at frame", m.frame, "depth", m.depth)
            break
    c.ok(found and at >= 30 and at <= 32, "two boxes pushed together at frame 30: marked at frame " + String(at) + " with both bodies")
    c.ok(e2.report_same == 1, "the overlap report replays to its hash")
    line(e2, "stop")

    # a blow-up: gravity scale 3e38 from frame 10 (a forged report): times g it is past Float32, the velocity turns infinite
    # and the solver quarantines the body (1e30 only reaches about 1e32 m in 30 frames, still finite)
    var nn = demo()
    var nb = nn.world.bodies()
    var snap = nn.world.save()
    var blow = forged(REPORT_SCENE, 40, change(10, nb[3], "gravity_scale", 3e38), snap)
    var e3 = demo()
    var nan_mark = False
    var loaded = True
    try:
        replay_load(e3, blow)
    except e:
        loaded = False
        print("    blow-up refused:", String(e))
    # the first mark names the body that blew up; it keeps its gravity scale, wakes on contact and passes infinite
    # impulses to the bodies it touches, which are quarantined in later frames and get marks of their own
    var first = Int64(-2)
    var named = True
    for m in e3.marks:
        if m.kind == MarkKind.non_finite:
            nan_mark = True
            if first == -2:
                first = m.a
            named = named and m.a >= 0
            print("    quarantine mark at frame", m.frame, "body", m.a)
    c.ok(loaded and nan_mark, "gravity scale 3e38 from frame 10: the quarantine is marked")
    c.ok(first == nb[3], "the first quarantine mark names the body that blew up")
    c.ok(nan_mark and named, "every quarantine mark names a body")
    if e3.playing:
        line(e3, "stop")

    # refusals: the scene stays as it was
    var e4 = demo()
    line(e4, "add_sphere 2 3 1 0.4 1")
    var s4 = scene_hash(e4)
    var bad = List[List[UInt8]]()
    var names = List[String]()
    bad.append(forged("frontier", 60, change(1, 0, "x", 0.0), snap))
    names.append("a game's report")
    bad.append(forged(REPORT_SCENE, MAX_REPORT_FRAMES + 1, change(1, 0, "x", 0.0), snap))
    names.append("frames over the limit")
    bad.append(forged(REPORT_SCENE, 60, change(61, 0, "x", 0.0), snap))
    names.append("a change past the last frame")
    bad.append(forged(REPORT_SCENE, 60, change(5, 0, "colour", 1.0), snap))
    names.append("a change of no body field")
    bad.append(forged(REPORT_SCENE, 60, change(5, 9999, "x", 0.0), snap))
    names.append("a change of a body that does not exist")
    var cut = change(5, 0, "x", 0.0)
    _ = cut.pop()
    bad.append(forged(REPORT_SCENE, 60, cut^, snap))
    names.append("its changes cut short")
    var junk = List[UInt8]()
    for i in range(200):
        junk.append(UInt8(i * 7 % 256))
    bad.append(forged(REPORT_SCENE, 60, change(5, 0, "x", 0.0), junk))
    names.append("a world that does not load")
    var half = List[UInt8]()
    for i in range(len(data) // 2):
        half.append(data[i])
    bad.append(half^)
    names.append("the file cut in half")
    for i in range(len(bad)):
        c.ok(refuses(e4, bad[i]) and not e4.playing and scene_hash(e4) == s4, "refused, scene unchanged: " + names[i])
    var flips = 0
    var flipped_ok = 0
    for i in range(0, len(data), max(1, len(data) // 400)):
        var d = data.copy()
        d[i] = d[i] ^ 0x5A
        flips += 1
        if refuses(e4, d) and not e4.playing and scene_hash(e4) == s4:
            flipped_ok += 1
    c.ok(flipped_ok == flips, String(flips) + " single-byte flips: every one refused, scene unchanged (" + String(flipped_ok) + ")")
    line(e4, "play")
    c.ok(refuses(e4, data) and e4.playing and not e4.replaying, "loading while playing is refused")
    line(e4, "stop")

    # 10000 bodies, 60 frames
    var big = demo()
    for i in range(10000):
        line(big, "add_box " + String(Float64(i % 100) * 0.4 - 19.8) + " 0.15 " + String(Float64(i // 100) * 0.4 - 19.8) + " 0.15 0.15 0.15 1")
    line(big, "play")
    line(big, "tick 60")
    var t1 = perf_counter_ns()
    var bd = make_report(big)
    var save_ms = Float64(perf_counter_ns() - t1) / 1e6
    var bh = big.world.hash()
    line(big, "stop")
    var t2 = perf_counter_ns()
    replay_load(big, bd)
    var load_ms = Float64(perf_counter_ns() - t2) / 1e6
    print("    10006 bodies, 60 frames:", len(bd), "bytes; save", save_ms, "ms, load and run", load_ms, "ms;", len(big.marks), "marks")
    c.ok(big.world.hash() == bh and big.report_same == 1, "10006 bodies: the report replays to its hash")
    line(big, "stop")
    print("report:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_report failed")
