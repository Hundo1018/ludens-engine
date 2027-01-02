"""One-key bug reports a developer can replay to the same frame and hash (ludens-engine #156).

`BugRecorder` runs beside any `GameMode` a `FrameLoop` steps. Before each frame's step the host calls
`before_frame(game, loop, input, dt, commands)`: it keeps the whole `GameInput` the game is about to get, the frame's time
and the console lines run since the frame before; going to the background and coming back are such lines too
(`suspended`, `resumed`), since `on_suspend` / `on_resume` change a game between frames. A console variable is no part of
`save_state`, so the last value of each is kept however long ago it was typed (`vars_before` the last reset, `vars` since). Every `snapshot_every` frames it also keeps `save_state()` and the
loop's clock (`LoopClock`), at the first frame where the loop is not paused and no press waits for a tick. Snapshots and
frames that fall more than `window` frames behind are dropped (the black-box window); `window = 0` keeps the session. A
game that cannot be saved (`save_version` 0) has no snapshots: its recording starts at `restart` and is kept whole.

`report(game, ...)` makes a `BugReport`: the oldest snapshot, the frames from it to now, the game's hash now, and what the
tester adds: a screenshot (PNG bytes from the host), settings, the last log lines and a note. `encode` / `decode_report`
write and read it as one file. `reproduce(game, loop, report)` puts a fresh game at the report's frame and returns the
hash, which equals `report.hash` when the run reproduced. When the game failed (`error`), the last frame is the one that
failed and there is no hash: `reproduce` stops before it, and `last_frame` is its input.

What reaches the game another way is not in the file, so a run that depends on it may not reproduce: file dialogs, store and
ad results, typed text, a page panel's lines, the tuning panel, a save loaded by hand (`restart` after it), and the
screen's size and insets. The hash then differs, and the host says so.

File format (integers little-endian, `f64` as its bits, `str` and `bytes` a u32 length then the bytes):

    magic u32 "LBUG" | format u16 = 2 | build_id str | seed u64 | scene str | start_frame i64 | end_frame i64 | hash u64
    | snapshot bytes | clock (acc i64, scale_num i64, scale_den i64, scale_rem i64, has_reset u8)
    | map_count u32 | maps (action_count u32 | (name str, kind u8, buffer_ms f64) * action_count) * map_count
    | frame_count u32 | frames bytes | tail, vars_before, vars (each as a frame's commands)
    | error str
    | screenshot bytes | settings bytes | log str | note str | checksum u64

A frame is a u16 of FR_* bits, dt f64, then the parts whose bit is set, in this order: map u32 (else the frame before's);
commands (count u32, then cheat u8 and the line str); intent (5 f64 and a flags u8); context str; pointer (4 f64, press_ms
f64, flags u8); actions (count u32, then index u32, flags u8, x f64, y f64, press_ms f64, presses u32); audio (rate,
played, latency i64, valid u8); touches (count u32, then id i64, phase u8, x f32, y f32, t_ms i64); touch_ms i64. Context,
pointer position and audio are written when they change; the rest when it is not at rest. `checksum` is FNV-1a 64 over
every byte before it. A format 1 file (intents without frame times) is refused, unless it holds no input.

Standard library, game/mode.mojo, game/loop.mojo, game/game_input.mojo and platform/save_store.mojo."""
from game.action_map import ActionKind
from game.console import SPEC_COMMAND, ConsoleLine, split_words
from game.game_input import ActionState, GameInput, PointerState
from game.intent import Intent
from game.loop import FrameLoop, LoopClock
from game.mode import GameMode
from geometry.vec import Real
from game.rhythm import AudioClock
from platform.save_store import FNV_BASIS, fnv1a64, get_uint, put_uint
from ui.gesture import TouchEvent, TouchPhase

comptime BUG_MAGIC = 0x4755424C  # "LBUG"
comptime BUG_FORMAT = 2

comptime BUG_SUFFIX = ".ludensbug"

comptime LINE_SUSPEND = "@suspend"  # no console command begins with @
comptime LINE_RESUME = "@resume"

comptime FR_MAP = 1  # which parts a frame holds
comptime FR_COMMANDS = 2
comptime FR_INTENT = 4
comptime FR_CONTEXT = 8
comptime FR_POINTER = 16
comptime FR_ACTIONS = 32
comptime FR_AUDIO = 64
comptime FR_TOUCHES = 128
comptime FR_TOUCH_MS = 256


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


@fieldwise_init
struct _MapAction(Copyable, Equatable, Movable):
    """An action of the game's map: what does not change from frame to frame."""
    var name: String
    var kind: Int  # 0 button, 1 stick, 2 look
    var buffer_bits: UInt64  # buffer_ms


def _kind_code(k: ActionKind) -> Int:
    match k:
        case .button:
            return 0
        case .stick:
            return 1
        case .look:
            return 2


def _kind_of(code: Int) raises -> ActionKind:
    for k in [ActionKind.button, ActionKind.stick, ActionKind.look]:
        if _kind_code(k) == code:
            return k
    raise Error("bug report: action kind " + String(code))


def _same_pointer(a: PointerState, b: PointerState) -> Bool:
    return (
        a.x == b.x and a.y == b.y and a.width == b.width and a.height == b.height and a.press_ms == b.press_ms
        and a.down == b.down and a.pressed == b.pressed and a.released == b.released and a.cancelled == b.cancelled
    )


def _same_intent(a: Intent, b: Intent) -> Bool:
    return (
        a.forward == b.forward and a.right == b.right and a.look_dx == b.look_dx and a.look_dy == b.look_dy
        and a.jump_buffer_ms == b.jump_buffer_ms and a.jump == b.jump and a.pause == b.pause and a.restart == b.restart
    )


def _same_audio(a: AudioClock, b: AudioClock) -> Bool:
    return a.rate == b.rate and a.played == b.played and a.latency_us == b.latency_us and a.valid == b.valid


struct _Carry(Copyable, Movable):
    """What a frame inherits from the one before when its record leaves a part out."""
    var map: Int
    var intent: Intent
    var context: String
    var pointer: PointerState
    var audio: AudioClock
    var touch_ms: Int

    def __init__(out self):
        self.map = -1
        self.intent = Intent.idle()
        self.context = String()
        self.pointer = PointerState()
        self.audio = AudioClock()
        self.touch_ms = 0

    def after(mut self, map: Int, input: GameInput):
        """The coming frame's inheritance: held sticks and buttons stay, edges and look deltas do not."""
        self.map = map
        self.intent = Intent(input.intent.forward, input.intent.right, 0, 0, False, False, False, input.intent.jump_buffer_ms)
        self.context = input.context
        self.pointer = input.pointer
        self.pointer.pressed = False
        self.pointer.released = False
        self.pointer.cancelled = False
        self.pointer.press_ms = -1.0
        self.audio = input.audio
        self.touch_ms = input.touch_ms


def _put_f64(mut out: List[UInt8], x: Float64):
    put_uint(out, _f64_bits(x), 8)


def _put_lines(mut out: List[UInt8], lines: List[ConsoleLine]):
    put_uint(out, UInt64(len(lines)), 4)
    for c in lines:
        out.append(UInt8(1 if c.cheat else 0))
        _put_str(out, c.text())


def _read_lines(mut r: _Reader, frame: Int) raises -> List[ConsoleLine]:
    var out = List[ConsoleLine]()
    for _ in range(Int(r.u(4))):
        var cheat = r.u(1) != 0
        var words = split_words(r.str())
        if len(words) == 0:
            raise Error("bug report: an empty console line")
        var name = words.pop(0)
        out.append(ConsoleLine(name, words^, frame, cheat))
    return out^


def suspended(reason: Int) -> ConsoleLine:
    """The line that records `GameMode.on_suspend(reason)`."""
    var args: List[String] = [String(reason)]
    return ConsoleLine(LINE_SUSPEND, args^, 0, False)


def resumed(hidden_ms: Float64) -> ConsoleLine:
    """The line that records `GameMode.on_resume(hidden_ms)`, exact to the bit."""
    var args: List[String] = [String(Int(_f64_bits(hidden_ms)))]
    return ConsoleLine(LINE_RESUME, args^, 0, False)


def run_line[M: GameMode](mut game: M, line: ConsoleLine) raises:
    """Do again what a recorded line did."""
    if line.name == LINE_SUSPEND or line.name == LINE_RESUME:
        if len(line.args) != 1:
            raise Error("bug report: `" + line.name + "` has no number")
        if line.name == LINE_SUSPEND:
            _ = game.on_suspend(Int(line.args[0]))
        else:
            game.on_resume(_bits_f64(UInt64(Int(line.args[0]))))
        return
    try:
        _ = game.run_command(line)
    except:
        pass  # refused when it was typed as well: the host prints the reason and goes on


def _put_frame(mut out: List[UInt8], carry: _Carry, whole: Bool, map: Int, dt: Float64, commands: List[ConsoleLine], input: GameInput):
    """One frame. `whole` writes every part, so reading can begin here."""
    var held = List[Int]()  # actions not at rest
    for i in range(len(input.actions)):
        ref a = input.actions[i]
        if a.down or a.pressed or a.released or a.buffered or a.x != 0.0 or a.y != 0.0 or a.press_ms != -1.0 or a.presses != 0:
            held.append(i)
    var bits = 0
    if whole or map != carry.map:
        bits |= FR_MAP
    if len(commands) > 0:
        bits |= FR_COMMANDS
    if whole or not _same_intent(input.intent, carry.intent):
        bits |= FR_INTENT
    if whole or input.context != carry.context:
        bits |= FR_CONTEXT
    if whole or not _same_pointer(input.pointer, carry.pointer):
        bits |= FR_POINTER
    if len(held) > 0:
        bits |= FR_ACTIONS
    if whole or not _same_audio(input.audio, carry.audio):
        bits |= FR_AUDIO
    if len(input.touches) > 0:
        bits |= FR_TOUCHES
    if whole or input.touch_ms != carry.touch_ms:
        bits |= FR_TOUCH_MS
    put_uint(out, UInt64(bits), 2)
    _put_f64(out, dt)
    if bits & FR_MAP:
        put_uint(out, UInt64(map), 4)
    if bits & FR_COMMANDS:
        _put_lines(out, commands)
    if bits & FR_INTENT:
        ref t = input.intent
        for v in [Float64(t.forward), Float64(t.right), Float64(t.look_dx), Float64(t.look_dy), Float64(t.jump_buffer_ms)]:
            _put_f64(out, v)
        out.append(UInt8((1 if t.jump else 0) | (2 if t.pause else 0) | (4 if t.restart else 0)))
    if bits & FR_CONTEXT:
        _put_str(out, input.context)
    if bits & FR_POINTER:
        ref p = input.pointer
        for v in [p.x, p.y, p.width, p.height, p.press_ms]:
            _put_f64(out, v)
        out.append(UInt8((1 if p.down else 0) | (2 if p.pressed else 0) | (4 if p.released else 0) | (8 if p.cancelled else 0)))
    if bits & FR_ACTIONS:
        put_uint(out, UInt64(len(held)), 4)
        for i in held:
            ref a = input.actions[i]
            put_uint(out, UInt64(i), 4)
            out.append(UInt8((1 if a.down else 0) | (2 if a.pressed else 0) | (4 if a.released else 0) | (8 if a.buffered else 0)))
            for v in [a.x, a.y, a.press_ms]:
                _put_f64(out, v)
            put_uint(out, UInt64(a.presses), 4)
    if bits & FR_AUDIO:
        for v in [input.audio.rate, input.audio.played, input.audio.latency_us]:
            put_uint(out, UInt64(v), 8)
        out.append(UInt8(1 if input.audio.valid else 0))
    if bits & FR_TOUCHES:
        put_uint(out, UInt64(len(input.touches)), 4)
        for t in input.touches:
            put_uint(out, UInt64(t.id), 8)
            out.append(UInt8(t.phase.code()))
            _put_f64(out, Float64(t.x))
            _put_f64(out, Float64(t.y))
            put_uint(out, UInt64(t.t_ms), 8)
    if bits & FR_TOUCH_MS:
        put_uint(out, UInt64(input.touch_ms), 8)


struct BugFrame(Movable):
    """One recorded frame."""
    var dt: Float64
    var commands: List[ConsoleLine]
    var input: GameInput

    def __init__(out self):
        self.dt = 0.0
        self.commands = List[ConsoleLine]()
        self.input = GameInput()


struct FrameReader:
    """The frames of a report, in order."""
    var _r: _Reader
    var _maps: List[List[_MapAction]]
    var _carry: _Carry
    var left: Int
    var at: Int  # the coming frame

    def __init__(out self, report: BugReport):
        self._r = _Reader(report.frames, len(report.frames))
        self._maps = report.maps.copy()
        self._carry = _Carry()
        self.left = report.frame_count
        self.at = report.start_frame

    def next(mut self) raises -> BugFrame:
        """Raises on a damaged record; call while `left` > 0."""
        var out = BugFrame()
        var bits = Int(self._r.u(2))
        if bits >= 2 * FR_TOUCH_MS:
            raise Error("bug report: frame " + String(self.at) + " has unknown parts")
        out.dt = _bits_f64(self._r.u(8))
        if not (out.dt >= 0.0 and out.dt <= 3600.0):
            raise Error("bug report: frame " + String(self.at) + " has no valid time")
        var map = Int(self._r.u(4)) if bits & FR_MAP else self._carry.map
        if map < 0 or map >= len(self._maps):
            raise Error("bug report: frame " + String(self.at) + " names no action map")
        if bits & FR_COMMANDS:
            out.commands = _read_lines(self._r, self.at)
        out.input.intent = self._carry.intent
        if bits & FR_INTENT:
            var v = self._floats(5)
            var f = Int(self._r.u(1))
            out.input.intent = Intent(Real(v[0]), Real(v[1]), Real(v[2]), Real(v[3]), (f & 1) != 0, (f & 2) != 0, (f & 4) != 0, Real(v[4]))
        out.input.context = self._r.str() if bits & FR_CONTEXT else self._carry.context
        out.input.pointer = self._carry.pointer
        if bits & FR_POINTER:
            var v = self._floats(5)
            var f = Int(self._r.u(1))
            ref p = out.input.pointer
            p.x = v[0]
            p.y = v[1]
            p.width = v[2]
            p.height = v[3]
            p.press_ms = v[4]
            p.down = (f & 1) != 0
            p.pressed = (f & 2) != 0
            p.released = (f & 4) != 0
            p.cancelled = (f & 8) != 0
        for a in self._maps[map]:
            out.input.actions.append(ActionState(a.name, _kind_of(a.kind), False, False, False, 0.0, 0.0, _bits_f64(a.buffer_bits), -1.0, False, 0))
        if bits & FR_ACTIONS:
            for _ in range(Int(self._r.u(4))):
                var i = Int(self._r.u(4))
                if i >= len(out.input.actions):
                    raise Error("bug report: frame " + String(self.at) + " has an action its map lacks")
                var f = Int(self._r.u(1))
                var v = self._floats(3)
                ref a = out.input.actions[i]
                a.down = (f & 1) != 0
                a.pressed = (f & 2) != 0
                a.released = (f & 4) != 0
                a.buffered = (f & 8) != 0
                a.x = v[0]
                a.y = v[1]
                a.press_ms = v[2]
                a.presses = Int(self._r.u(4))
        out.input.audio = self._carry.audio
        if bits & FR_AUDIO:
            out.input.audio.rate = Int(self._r.u(8))
            out.input.audio.played = Int(self._r.u(8))
            out.input.audio.latency_us = Int(self._r.u(8))
            out.input.audio.valid = self._r.u(1) != 0
        if bits & FR_TOUCHES:
            for _ in range(Int(self._r.u(4))):
                var id = Int(self._r.u(8))
                guard case .some(phase) = TouchPhase.from_code(Int(self._r.u(1))) else:
                    raise Error("bug report: frame " + String(self.at) + " has an unknown touch phase")
                var v = self._floats(2)
                out.input.touches.append(TouchEvent(id, phase, Float32(v[0]), Float32(v[1]), Int(self._r.u(8))))
        out.input.touch_ms = Int(self._r.u(8)) if bits & FR_TOUCH_MS else self._carry.touch_ms
        self._carry.after(map, out.input)
        self.left -= 1
        self.at += 1
        return out^

    def _floats(mut self, n: Int) raises -> List[Float64]:
        var out = List[Float64]()
        for _ in range(n):
            out.append(_bits_f64(self._r.u(8)))
        return out^


struct BugReport(Copyable, Movable):
    var build_id: String
    var seed: UInt64
    var scene: String
    var start_frame: Int
    var end_frame: Int
    var hash: UInt64  # the game's hash before frame `end_frame`
    var snapshot: List[UInt8]  # save_state() before frame `start_frame`; empty = the run starts at the reset
    var clock: LoopClock  # the loop at the snapshot
    var has_reset: Bool  # `seed` and `scene` were given to `reset`
    var maps: List[List[_MapAction]]
    var frame_count: Int
    var frames: List[UInt8]  # `FrameReader` reads them
    var tail: List[ConsoleLine]  # run after the last frame
    var vars_before: List[ConsoleLine]  # console variables set before the reset
    var vars: List[ConsoleLine]  # and between the reset and the snapshot
    var error: String  # the last frame failed with this; "" = it did not
    var screenshot: List[UInt8]  # PNG from the host, may be empty
    var settings: List[UInt8]
    var log: String
    var note: String

    def __init__(out self):
        self.build_id = String()
        self.seed = 0
        self.scene = String()
        self.start_frame = 0
        self.end_frame = 0
        self.hash = 0
        self.snapshot = List[UInt8]()
        self.clock = LoopClock(0, 1, 1, 0)
        self.has_reset = False
        self.maps = List[List[_MapAction]]()
        self.frame_count = 0
        self.frames = List[UInt8]()
        self.tail = List[ConsoleLine]()
        self.vars_before = List[ConsoleLine]()
        self.vars = List[ConsoleLine]()
        self.error = String()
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
        put_uint(b, UInt64(self.start_frame), 8)
        put_uint(b, UInt64(self.end_frame), 8)
        put_uint(b, self.hash, 8)
        _put_bytes(b, self.snapshot)
        for v in [self.clock.acc, self.clock.scale_num, self.clock.scale_den, self.clock.scale_rem]:
            put_uint(b, UInt64(v), 8)
        b.append(UInt8(1 if self.has_reset else 0))
        put_uint(b, UInt64(len(self.maps)), 4)
        for m in self.maps:
            put_uint(b, UInt64(len(m)), 4)
            for a in m:
                _put_str(b, a.name)
                b.append(UInt8(a.kind))
                put_uint(b, a.buffer_bits, 8)
        put_uint(b, UInt64(self.frame_count), 4)
        _put_bytes(b, self.frames)
        _put_lines(b, self.tail)
        _put_lines(b, self.vars_before)
        _put_lines(b, self.vars)
        _put_str(b, self.error)
        _put_bytes(b, self.screenshot)
        _put_bytes(b, self.settings)
        _put_str(b, self.log)
        _put_str(b, self.note)
        put_uint(b, fnv1a64(b, 0, len(b), FNV_BASIS), 8)
        return b^


def decode_report(data: List[UInt8]) raises -> BugReport:
    """Raises on a bad magic, an unknown format, a truncation, a checksum mismatch or a frame that does not read."""
    if len(data) < 14:
        raise Error("bug report: too short")
    var end = len(data) - 8
    if get_uint(data, end, 8) != fnv1a64(data, 0, end, FNV_BASIS):
        raise Error("bug report: checksum mismatch")
    var r = _Reader(data, end)
    if r.u(4) != UInt64(BUG_MAGIC):
        raise Error("bug report: not a bug report (magic)")
    var fmt = r.u(2)
    if fmt != 1 and fmt != UInt64(BUG_FORMAT):
        raise Error("bug report: format " + String(fmt) + " is not 1 or 2")
    var out = BugReport()
    out.build_id = r.str()
    out.seed = r.u(8)
    out.scene = r.str()
    out.start_frame = Int(r.u(8))
    out.end_frame = Int(r.u(8))
    out.hash = r.u(8)
    out.snapshot = r.bytes()
    if fmt == 1:
        if r.u(4) != 0:
            raise Error("bug report: a format 1 file with input has no frame times and cannot be replayed")
    else:
        out.clock.acc = Int(r.u(8))
        out.clock.scale_num = Int(r.u(8))
        out.clock.scale_den = Int(r.u(8))
        out.clock.scale_rem = Int(r.u(8))
        out.has_reset = r.u(1) != 0
        for _ in range(Int(r.u(4))):
            var m = List[_MapAction]()
            for _ in range(Int(r.u(4))):
                var name = r.str()
                var kind = Int(r.u(1))
                _ = _kind_of(kind)
                m.append(_MapAction(name, kind, r.u(8)))
            out.maps.append(m^)
        out.frame_count = Int(r.u(4))
        out.frames = r.bytes()
        out.tail = _read_lines(r, out.end_frame)
        out.vars_before = _read_lines(r, out.start_frame)
        out.vars = _read_lines(r, out.start_frame)
        out.error = r.str()
        if out.error.byte_length() > 0 and out.frame_count == 0:
            raise Error("bug report: a failure with no frame")
    out.screenshot = r.bytes()
    out.settings = r.bytes()
    out.log = r.str()
    out.note = r.str()
    if r.at != end:
        raise Error("bug report: " + String(end - r.at) + " bytes left over")
    var fr = FrameReader(out)
    while fr.left > 0:
        _ = fr.next()
    if fr._r.at != len(out.frames):
        raise Error("bug report: bytes left over after the last frame")
    return out^


def _set_var(mut vars: List[ConsoleLine], line: ConsoleLine):
    for i in range(len(vars)):
        if vars[i].name == line.name:
            _ = vars.pop(i)
            break
    vars.append(line.copy())


def _keep_vars[M: GameMode](mut vars: List[ConsoleLine], game: M, lines: List[ConsoleLine]):
    """The lines of `lines` that set a console variable take the place of the ones that set it before."""
    if len(lines) == 0:
        return
    var specs = game.console_commands()
    specs.extend(game.mod_commands())
    for line in lines:
        for s in specs:
            if s.name == line.name and s.kind != SPEC_COMMAND and len(line.args) > 0:
                _set_var(vars, line)


struct _Segment(Copyable, Movable):
    """A snapshot and the frames from it to the next one."""
    var start: Int
    var snapshot: List[UInt8]
    var clock: LoopClock
    var vars: List[ConsoleLine]  # console variables set since the reset, by the snapshot
    var count: Int
    var data: List[UInt8]

    def __init__(out self, start: Int, var snapshot: List[UInt8], clock: LoopClock, var vars: List[ConsoleLine]):
        self.start = start
        self.vars = vars^
        self.snapshot = snapshot^
        self.clock = clock
        self.count = 0
        self.data = List[UInt8]()


struct BugRecorder(Movable):
    var window: Int  # frames kept behind now, 0 = the whole session
    var snapshot_every: Int
    var seed: UInt64
    var scene: String
    var has_reset: Bool
    var frame: Int  # frames since the start or the last `restart`
    var vars_before: List[ConsoleLine]  # the console variables set before the last reset, one line each
    var vars: List[ConsoleLine]  # and since
    var _segments: List[_Segment]
    var _maps: List[List[_MapAction]]
    var _carry: _Carry

    def __init__(out self, window: Int = 0, snapshot_every: Int = 600) raises:
        if snapshot_every <= 0 or window < 0:
            raise Error("BugRecorder: snapshot_every must be > 0 and window >= 0")
        self.window = window
        self.snapshot_every = snapshot_every
        self.seed = 0
        self.scene = String()
        self.has_reset = False
        self.frame = 0
        self.vars_before = List[ConsoleLine]()
        self.vars = List[ConsoleLine]()
        self._segments = List[_Segment]()
        self._maps = List[List[_MapAction]]()
        self._carry = _Carry()

    def restart(mut self, seed: UInt64, scene: String, has_reset: Bool = True):
        """The game started over (`GameMode.reset`): forget what was recorded."""
        self.seed = seed
        self.scene = scene
        self.has_reset = has_reset
        self.frame = 0
        for v in self.vars:
            _set_var(self.vars_before, v)
        self.vars.clear()
        self.jumped()

    def jumped(mut self):
        """The game's state changed outside a step (a save was loaded): the recording begins again at the next frame."""
        self._segments = List[_Segment]()
        self._maps = List[List[_MapAction]]()
        self._carry = _Carry()

    def _map_index(mut self, input: GameInput) -> Int:
        """The table entry of the input's actions; a new one when a rebind or a context changed them."""
        for back in range(len(self._maps)):
            var i = len(self._maps) - 1 - back
            ref m = self._maps[i]
            var same = len(m) == len(input.actions)
            for k in range(len(m)):
                if not same:
                    break
                ref a = input.actions[k]
                same = m[k].name == a.name and m[k].kind == _kind_code(a.kind) and m[k].buffer_bits == _f64_bits(a.buffer_ms)
            if same:
                return i
        var m = List[_MapAction]()
        for a in input.actions:
            m.append(_MapAction(a.name, _kind_code(a.kind), _f64_bits(a.buffer_ms)))
        self._maps.append(m^)
        return len(self._maps) - 1

    def before_frame[M: GameMode](mut self, game: M, loop: FrameLoop, input: GameInput, frame_dt: Float64, commands: List[ConsoleLine]) raises:
        """Call right before `loop.advance_input(game, input, frame_dt)`; `commands` are the console lines the game ran since
        the frame before. A game that cannot be saved is recorded only from its start."""
        var saves = game.save_version() > 0
        var n = len(self._segments)
        var due = n == 0 or (saves and self.frame - self._segments[n - 1].start >= self.snapshot_every)
        if n == 0 and not saves and self.frame == 0:
            self._segments.append(_Segment(0, List[UInt8](), loop.loop_clock(), self.vars.copy()))
        _keep_vars(self.vars, game, commands)
        if due and saves and loop.at_rest():
            self._segments.append(_Segment(self.frame, game.save_state(), loop.loop_clock(), self.vars.copy()))
        var k = len(self._segments) - 1
        if k >= 0:
            var map = self._map_index(input)
            var whole = self._segments[k].count == 0
            _put_frame(self._segments[k].data, self._carry, whole, map, loop.next_frame_time(frame_dt, game.tick_dt()), commands, input)
            self._segments[k].count += 1
            self._carry.after(map, input)
        self.frame += 1
        if self.window > 0:
            while len(self._segments) > 1 and self._segments[1].start <= self.frame - self.window:
                _ = self._segments.pop(0)

    def kept_frames(self) -> Int:
        var n = 0
        for i in range(len(self._segments)):
            ref s = self._segments[i]
            n += s.count
        return n

    def kept_bytes(self) -> Int:
        """What the recording holds: snapshots and frames."""
        var n = 0
        for i in range(len(self._segments)):
            ref s = self._segments[i]
            n += len(s.snapshot) + len(s.data)
        return n

    def report[M: GameMode](
        self, game: M, build_id: String, var screenshot: List[UInt8], var settings: List[UInt8], log: String, note: String,
        tail: List[ConsoleLine] = List[ConsoleLine](),
    ) raises -> BugReport:
        """The report now: after the step of the last `before_frame` and the lines of `tail`, run since."""
        var r = self._report(build_id, screenshot^, settings^, log, note)
        r.hash = game.hash()
        r.tail = tail.copy()
        return r^

    def report_failed(
        self, error: String, build_id: String, var screenshot: List[UInt8], var settings: List[UInt8], log: String, note: String,
    ) raises -> BugReport:
        """The report when the step of the last `before_frame` failed, by a raise or a trap; the game may be gone."""
        var r = self._report(build_id, screenshot^, settings^, log, note)
        r.error = error if error.byte_length() > 0 else String("failed")
        return r^

    def _report(self, build_id: String, var screenshot: List[UInt8], var settings: List[UInt8], log: String, note: String) raises -> BugReport:
        if len(self._segments) == 0:
            raise Error("BugRecorder.report: nothing recorded")
        var r = BugReport()
        r.build_id = build_id
        r.seed = self.seed
        r.scene = self.scene
        r.has_reset = self.has_reset
        r.start_frame = self._segments[0].start
        r.end_frame = self.frame
        r.vars_before = self.vars_before.copy()
        r.vars = self._segments[0].vars.copy()
        r.snapshot = self._segments[0].snapshot.copy()
        r.clock = self._segments[0].clock
        r.maps = self._maps.copy()
        for i in range(len(self._segments)):
            ref s = self._segments[i]
            r.frame_count += s.count
            for b in s.data:
                r.frames.append(b)
        r.screenshot = screenshot^
        r.settings = settings^
        r.log = log
        r.note = note
        return r^


def reproduce[M: GameMode](mut game: M, mut loop: FrameLoop, report: BugReport) raises -> UInt64:
    """Put `game` (fresh from `M.create()`) and `loop` (a new one) at the report's frame: reset to its seed and scene, load the
    snapshot, run the frames. Returns the hash; equal to `report.hash` when the run reproduced."""
    for v in report.vars_before:
        run_line(game, v)
    if report.has_reset and not game.reset(report.seed, report.scene):
        raise Error("reproduce: the game has no scenes to reset to")
    for v in report.vars:
        run_line(game, v)
    if len(report.snapshot) > 0 and not game.load_state(report.snapshot):
        raise Error("reproduce: the game refused the snapshot")
    loop.set_loop_clock(report.clock)
    var frames = FrameReader(report)
    while frames.left > (1 if report.error.byte_length() > 0 else 0):
        var in_snapshot = frames.at == report.start_frame and len(report.snapshot) > 0  # its lines ran before it was taken
        var f = frames.next()
        for c in f.commands:
            if in_snapshot:
                break
            run_line(game, c)
        _ = loop.advance_input(game, f.input, f.dt)
    for c in report.tail:
        run_line(game, c)
    return game.hash()


def last_frame(report: BugReport) raises -> BugFrame:
    """The frame that failed, of a report with `error`: run its commands and step it to see the failure again."""
    var frames = FrameReader(report)
    while frames.left > 1:
        _ = frames.next()
    return frames.next()


def vars_after[M: GameMode](game: M, report: BugReport) raises -> List[ConsoleLine]:
    """The console variables set since the reset, as they stand at the end of the report."""
    var vars = report.vars.copy()
    var frames = FrameReader(report)
    while frames.left > 0:
        _keep_vars(vars, game, frames.next().commands)
    return vars^
