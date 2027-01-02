"""Reports of a play in the editor (ludens-engine #10, step 5c): save the play so far as a bug report file, load one, run it
and mark the frames where something went wrong.

A report is a `game/bug_report.mojo` file with `scene` = REPORT_SCENE:

    snapshot   the world at play frame 0 (`EmbedWorld.save`, with any change made at frame 0 in it)
    end_frame   the frames it covers (start_frame 0); no intents: the editor's play has no input
    hash       the world hash at the last frame
    settings   the changes made while playing, after frame 0: count u32, then per change frame u32, handle u64, the
               field's name (length u8, ASCII) and its value (Float64 bits, u64), in frame order; then, when the play ran
               an event sheet, its text as it was parsed at frame 0 (bodies as handles, table cells as numbers): length
               u32 and the UTF-8 bytes; then, when table cells it reads were changed after frame 0 (#119), the sheet
               lines that became other ones: count u32, then per line frame u32, line u32 (from 0), length u32 and the
               bytes, in frame order
    log        the editor's last messages; note: what the reporter wrote

`replay_load` puts the editor in play on that world (the scene being edited is kept, as `play` keeps it, and `stop` puts
it back), runs every frame once to find the error frames, and checks that the last frame gives the report's hash. An
error frame is one where two bodies overlap deeper than OVERLAP_LIMIT (the deepest point of their contact before the
solver runs) or where the solver quarantined a body for a non-finite value (`diag` counter NAN_QUARANTINED; the body is
the one the solver left asleep at the origin, since the counter does not name it). A report
from a game (another `scene`) is refused: the editor's play runs the physics and the scene's event sheet, not a game's code.

Standard library, ludens-core and game/bug_report.mojo."""
from diag.counters import NAN_QUARANTINED
from editor.state import BODY_FIELDS, Editor, MarkKind, PlayTune, ReplayMark, TableTune, with_field
from editor.tables import EdTable
from embed.scene_io import SceneBody
from embed.world import pack_body
from game.bug_report import BugReport, decode_report
from game.eventsheet import Sheet
from geometry.vec import Real
from platform.save_store import get_uint, put_uint

comptime REPORT_SCENE = "editor-play"
comptime REPORT_SUFFIX = ".ludensbug"  # letters and digits only: the hosts refuse an accept list with anything else
comptime OVERLAP_LIMIT = 0.1  # metres
comptime MAX_MARKS = 64
comptime MAX_CHANGED_SHEETS = 64 << 20  # bytes of event sheet a report's table changes may take
comptime MAX_REPORT_FRAMES = 60 * 60 * 60  # an hour of play


def _bits(x: Float64) -> UInt64:
    var v = x
    return Pointer(to=v).unsafe_bitcast[UInt64]()[]


def _float(b: UInt64) -> Float64:
    var v = b
    return Pointer(to=v).unsafe_bitcast[Float64]()[]


def make_report(ed: Editor, note: String = String()) raises -> List[UInt8]:
    """The play so far (frames 0 .. play_frame) as a report file."""
    if not ed.playing:
        raise Error("report: not playing")
    var r = BugReport()
    r.build_id = "editor"
    r.scene = REPORT_SCENE
    r.start_frame = 0
    r.end_frame = ed.play_frame
    r.hash = ed.world.hash()
    r.snapshot = ed.play_snaps[0].copy() if len(ed.play_snaps) > 0 else ed.world.save()
    var tunes = List[UInt8]()
    var n = 0
    for t in ed.play_tunes:
        if t.frame > 0 and t.frame <= ed.play_frame:
            n += 1
    put_uint(tunes, UInt64(n), 4)
    for t in ed.play_tunes:
        if t.frame <= 0 or t.frame > ed.play_frame:
            continue
        put_uint(tunes, UInt64(t.frame), 4)
        put_uint(tunes, UInt64(t.handle), 8)
        var name = t.field.as_bytes()
        tunes.append(UInt8(len(name)))
        for c in name:
            tunes.append(c)
        put_uint(tunes, _bits(t.value), 8)
    if ed.play_sheet_on:
        var text = ed.play_sheet_text.as_bytes()
        put_uint(tunes, UInt64(len(text)), 4)
        for b in text:
            tunes.append(b)
        _put_lines(tunes, ed)
    r.settings = tunes^
    var log = String()
    for m in ed.messages:
        log += m + "\n"
    r.log = log
    r.note = note
    return r.encode()


def _put_lines(mut out: List[UInt8], ed: Editor):
    """The sheet lines a table cell changed while playing gave another number (nothing when there are none)."""
    var data = List[UInt8]()
    var n = 0
    var now = List[String]()
    for l in ed.play_sheet_text.split("\n"):
        now.append(String(l))
    for t in ed.play_cells:
        if t.frame <= 0 or t.frame > ed.play_frame:
            continue
        var next = List(t.sheet.split("\n"))
        for i in range(min(len(now), len(next))):
            if now[i] == next[i]:
                continue
            put_uint(data, UInt64(t.frame), 4)
            put_uint(data, UInt64(i), 4)
            put_uint(data, UInt64(next[i].byte_length()), 4)
            for b in next[i].as_bytes():
                data.append(b)
            now[i] = String(next[i])
            n += 1
    if n > 0:
        put_uint(out, UInt64(n), 4)
        out += data^


def _cells(data: List[UInt8], mut at: Int, frames: Int, sheet: String) raises -> List[TableTune]:
    """The changed sheet lines at `at`, one `TableTune` per frame with the whole sheet from there on. Raises when a changed
    sheet differs from the first in more than numbers."""
    var out = List[TableTune]()
    if at + 4 > len(data):
        return out^
    var lines = List[String]()
    for l in sheet.split("\n"):
        lines.append(String(l))
    var first = Sheet.parse(sheet)
    var n = Int(get_uint(data, at, 4))
    at += 4
    var last = 0
    var kept_bytes = 0
    for _ in range(n):
        if at + 12 > len(data):
            raise Error("report: its table changes are cut short")
        var frame = Int(get_uint(data, at, 4))
        var line = Int(get_uint(data, at + 4, 4))
        var size = Int(get_uint(data, at + 8, 4))
        at += 12
        if at + size > len(data):
            raise Error("report: its table changes are cut short")
        if frame < 1 or frame > frames or frame < last or line >= len(lines):
            raise Error("report: a table change at frame " + String(frame) + ", sheet line " + String(line + 1))
        if frame != last:
            if len(out) > 0:
                out[len(out) - 1].sheet = _joined(lines)
            kept_bytes += sheet.byte_length()
            if kept_bytes > MAX_CHANGED_SHEETS:
                raise Error("report: too many table changes")
            out.append(TableTune(frame, String(), String(), String(), String(), String(), List[EdTable](), String()))
            last = frame
        var bytes = List[UInt8]()
        for i in range(size):
            bytes.append(data[at + i])
        var next = String(from_utf8_lossy=bytes)
        if not _only_numbers(lines[line], next):
            raise Error("report: a table change at frame " + String(frame) + " changes more than numbers in sheet line " + String(line + 1))
        lines[line] = next^
        at += size
    if len(out) > 0:
        out[len(out) - 1].sheet = _joined(lines)
    for t in out:
        var next = Sheet.parse(t.sheet)
        first.take_numbers(next)
    return out^


def _only_numbers(a: String, b: String) -> Bool:
    """Whether two sheet lines are the same words, but for numbers."""
    var x = List(a.split())
    var y = List(b.split())
    if len(x) != len(y):
        return False
    for i in range(len(x)):
        if x[i] != y[i]:
            try:
                _ = atof(String(x[i]))
                _ = atof(String(y[i]))
            except:
                return False
    return True


def _joined(lines: List[String]) -> String:
    var out = String()
    for i in range(len(lines)):
        out += ("\n" if i > 0 else "") + lines[i]
    return out^


def _field_ok(name: String) -> Bool:
    for f in String(BODY_FIELDS).split(" "):
        if String(f) == name:
            return True
    return False


def _tunes(data: List[UInt8], frames: Int, mut sheet: String, mut cells: List[TableTune]) raises -> List[PlayTune]:
    """The changes of the settings blob; `sheet` gets the event sheet after them, or stays empty when there is none, and
    `cells` what table cells changed in it."""
    if len(data) < 4:
        raise Error("report: its changes are cut short")
    var n = Int(get_uint(data, 0, 4))
    var at = 4
    var out = List[PlayTune]()
    var last = 0
    for _ in range(n):
        if at + 13 > len(data):
            raise Error("report: its changes are cut short")
        var frame = Int(get_uint(data, at, 4))
        var h = Int64(Int(get_uint(data, at + 4, 8)))
        var k = Int(data[at + 12])
        at += 13
        if at + k + 8 > len(data):
            raise Error("report: its changes are cut short")
        var name = List[UInt8]()
        for i in range(k):
            name.append(data[at + i])
        var field = String(unsafe_from_utf8=name)
        at += k
        var value = _float(get_uint(data, at, 8))
        at += 8
        if frame < 1 or frame > frames or frame < last:
            raise Error("report: a change at frame " + String(frame) + " (frames 1.." + String(frames) + ", in order)")
        if not _field_ok(field):
            raise Error("report: a change of `" + field + "`, not a body field")
        last = frame
        out.append(PlayTune(frame, h, field, value, SceneBody.empty(), True))
    if at + 4 <= len(data):
        var n_sheet = Int(get_uint(data, at, 4))
        at += 4
        if at + n_sheet > len(data):
            raise Error("report: its event sheet is cut short")
        var bytes = List[UInt8]()
        for i in range(n_sheet):
            bytes.append(data[at + i])
        sheet = String(unsafe_from_utf8=bytes)
        at += n_sheet
        if at < len(data):
            try:
                cells = _cells(data, at, frames, sheet)
            except e:
                raise Error(String(e) if String(e).startswith("report: ") else "report: its table changes do not fit its event sheet: " + String(e))
    if at != len(data):
        raise Error("report: " + String(len(data) - at) + " bytes after its changes")
    return out^


def _parked(ed: Editor) -> List[Bool]:
    """Per body slot: dynamic, asleep, at the origin with identity rotation and at rest. That is where the solver leaves
    a body it quarantined (it does not say which one)."""
    ref scene = ed.world.scene
    var out = List[Bool](capacity=len(scene.bset.bodies))
    for i in range(len(scene.bset.bodies)):
        if not scene.bset.is_dynamic(i) or not scene.bset.sleeping[i]:
            out.append(False)
            continue
        ref body = scene.bset.bodies[i]
        var p = body.position()
        var v = body.linear_velocity()
        var w = body.omega_world()
        var r = body.rotation()
        out.append(
            p[0] == 0 and p[1] == 0 and p[2] == 0 and v[0] == 0 and v[1] == 0 and v[2] == 0
            and w[0] == 0 and w[1] == 0 and w[2] == 0 and r.w == 1
        )
    return out^


def frame_errors(
    ed: Editor, frame: Int, mut open_pairs: List[Int64], mut quarantined: Int64, mut parked: List[Bool]
) -> List[ReplayMark]:
    """The errors that start at this frame: pairs overlapping deeper than OVERLAP_LIMIT that were not over it the frame
    before (`open_pairs` holds those, as a b pairs), and a rise of the NaN quarantine counter, one mark per body that
    became parked this frame (`parked` is `_parked` of the frame before; a mark with `a` = -1 when none is found)."""
    var out = List[ReplayMark]()
    ref scene = ed.world.scene
    var now = List[Int64]()
    for c in scene.cache:
        if c.m.count <= 0 or c.b < 0:
            continue
        var deepest = Float64(0)
        for k in range(c.m.count):
            deepest = max(deepest, Float64(c.m.depths[k]))
        if deepest <= OVERLAP_LIMIT:
            continue
        var a = pack_body(scene.bset.id_of(c.a))
        var b = pack_body(scene.bset.id_of(c.b))
        now.append(a)
        now.append(b)
        var was = False
        for i in range(0, len(open_pairs), 2):
            if open_pairs[i] == a and open_pairs[i + 1] == b:
                was = True
        if not was:
            out.append(ReplayMark(frame, MarkKind.overlap, a, b, deepest))
    open_pairs = now^
    var q = scene.counters.get(NAN_QUARANTINED)
    var park = _parked(ed)
    if q > quarantined:
        var named = 0
        for i in range(len(park)):
            if park[i] and (i >= len(parked) or not parked[i]):
                out.append(ReplayMark(frame, MarkKind.non_finite, pack_body(scene.bset.id_of(i)), -1, 0.0))
                named += 1
        if named == 0:
            out.append(ReplayMark(frame, MarkKind.non_finite, -1, -1, 0.0))
    quarantined = q
    parked = park^
    return out^


def replay_load(mut ed: Editor, data: List[UInt8]) raises:
    """Play the report in `data`: the world becomes its frame 0, every frame runs once (marking the error frames), and
    the editor is left playing at its last frame. Raises, with the scene and the editor as they were, on a damaged
    file, a game's report, or while playing."""
    if ed.playing:
        raise Error("report: stop playing first")
    if ed.log.depth > 0:
        raise Error("report: a transaction is open")
    var r = decode_report(data)
    if r.scene != REPORT_SCENE:
        raise Error("report: from a game (scene `" + r.scene + "`): the editor plays only the physics, not a game's code")
    var frames = r.end_frame - r.start_frame
    if r.start_frame != 0 or frames < 0 or frames > MAX_REPORT_FRAMES:
        raise Error("report: frames " + String(r.start_frame) + ".." + String(r.end_frame) + " (0..at most " + String(MAX_REPORT_FRAMES) + ")")
    var sheet_text = String()
    var cells = List[TableTune]()
    var tunes = _tunes(r.settings, frames, sheet_text, cells)
    var sheet = Sheet()
    if sheet_text.byte_length() > 0:
        try:
            sheet = Sheet.parse(sheet_text)
        except e:
            raise Error("report: its event sheet does not parse: " + String(e))
    var blob = ed.world.save()
    try:
        ed.world.load(r.snapshot)
    except e:
        ed.world.load(blob)
        raise Error("report: its world does not load: " + String(e))
    ed.play_blob = blob.copy()
    ed.playing = True
    ed.replaying = True
    ed.play_frame = 0
    ed.play_len = 0
    ed.play_snaps = List[List[UInt8]]()
    ed.play_sheet = sheet^
    ed.play_sheet_on = sheet_text.byte_length() > 0
    ed.play_sheet_text = sheet_text^
    ed.play_sheet_snaps = List[Sheet]()
    ed.break_line = -1
    ed._resolve_breaks()  # the editor's breakpoints, matched against the report's sheet
    ed.play_tunes = tunes^
    ed.play_cells = cells^
    ed.play_tables = List[EdTable]()  # the report's numbers are in its sheet: this scene's tables stay as they are
    ed.play_handled = String()
    ed.forget_kept()
    ed.marks = List[ReplayMark]()
    ed.report_frames = frames
    var open_pairs = List[Int64]()
    var quarantined = ed.world.scene.counters.get(NAN_QUARANTINED)
    var parked = _parked(ed)
    try:
        for f in range(1, frames + 1):
            ed._play_frame()
            for m in frame_errors(ed, f, open_pairs, quarantined, parked):
                if len(ed.marks) < MAX_MARKS:
                    ed.marks.append(m.copy())
    except e:
        ed.play_stop()  # the scene back
        raise Error("report: frame " + String(ed.play_frame + 1) + " does not run: " + String(e))
    ed.report_same = 1 if ed.world.hash() == r.hash else 0
