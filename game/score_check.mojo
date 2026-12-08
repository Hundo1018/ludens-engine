"""Server-side check of a submitted run (docs/live-ops.md, issue #149): replay the inputs and compare the result.

A client that submits a score also submits its `RunRecord`: the seed, the scene, every tick's `Intent` and the
`GameMode.hash()` it ended on. The server builds the same game, runs the same inputs at the fixed step and accepts
the run only if it reaches the same hash and the game says no cheat was used (`GameMode.cheated()`). A client that
edits its score, its state or its inputs after the fact ends on another hash. What this cannot catch: inputs a bot
produced, played through the real game (they are valid inputs), and a modified client whose simulation the server
does not run.

Record format (little-endian): magic "LRUN", u16 format 1, u64 seed, u16 scene length, scene bytes, u64 claimed hash,
u32 ticks, then per tick: f32 forward, f32 right, f32 look_dx, f32 look_dy, f32 jump_buffer_ms, u8 flags (1 jump,
2 pause, 4 restart)."""
from std.memory import bitcast
from game.intent import Intent
from game.mode import GameMode
from geometry.vec import Real

comptime RUN_MAGIC = 0x4E55524C  # "LRUN" read as bytes 4C 52 55 4E
comptime RUN_FORMAT = 1
comptime RUN_STEP = 1.0 / 60.0
comptime RUN_TICK_BYTES = 21


@fieldwise_init
struct RunRecord(Copyable, Movable):
    var seed: UInt64
    var scene: String
    var intents: List[Intent]
    var claimed_hash: UInt64


@fieldwise_init
struct RunCheck(Copyable, Movable):
    var ok: Bool
    var hash: UInt64  # the hash the server's run ended on
    var reason: String  # "" when ok


def _put(mut out: List[UInt8], v: UInt64, n: Int):
    for i in range(n):
        out.append(UInt8((v >> UInt64(8 * i)) & 0xFF))


def _get(b: List[UInt8], at: Int, n: Int) raises -> UInt64:
    if at + n > len(b):
        raise Error("run record: truncated at byte " + String(at))
    var v = UInt64(0)
    for i in range(n):
        v |= UInt64(b[at + i]) << UInt64(8 * i)
    return v


def _f32_bits(x: Real) -> UInt64:
    return UInt64(bitcast[DType.uint32](Float32(Float64(x))))


def _f32(bits: UInt64) -> Real:
    return Real(Float64(bitcast[DType.float32](UInt32(bits))))


def encode_run(r: RunRecord) -> List[UInt8]:
    var out = List[UInt8]()
    _put(out, UInt64(RUN_MAGIC), 4)
    _put(out, UInt64(RUN_FORMAT), 2)
    _put(out, r.seed, 8)
    var sb = r.scene.as_bytes()
    _put(out, UInt64(len(sb)), 2)
    for b in sb:
        out.append(b)
    _put(out, r.claimed_hash, 8)
    _put(out, UInt64(len(r.intents)), 4)
    for it in r.intents:
        _put(out, _f32_bits(it.forward), 4)
        _put(out, _f32_bits(it.right), 4)
        _put(out, _f32_bits(it.look_dx), 4)
        _put(out, _f32_bits(it.look_dy), 4)
        _put(out, _f32_bits(it.jump_buffer_ms), 4)
        out.append(UInt8((1 if it.jump else 0) | (2 if it.pause else 0) | (4 if it.restart else 0)))
    return out^


def decode_run(b: List[UInt8]) raises -> RunRecord:
    if len(b) < 4 or _get(b, 0, 4) != UInt64(RUN_MAGIC):
        raise Error("run record: bad magic (want LRUN)")
    if Int(_get(b, 4, 2)) != RUN_FORMAT:
        raise Error("run record: format " + String(_get(b, 4, 2)) + ", this build reads " + String(RUN_FORMAT))
    var seed = _get(b, 6, 8)
    var sl = Int(_get(b, 14, 2))
    var at = 16
    if at + sl > len(b):
        raise Error("run record: truncated scene name")
    var scene = String()
    for i in range(sl):
        scene += chr(Int(b[at + i]))
    at += sl
    var claimed = _get(b, at, 8)
    var n = Int(_get(b, at + 8, 4))
    at += 12
    if at + n * RUN_TICK_BYTES != len(b):
        raise Error("run record: " + String(n) + " ticks need " + String(at + n * RUN_TICK_BYTES) + " bytes, have " + String(len(b)))
    var intents = List[Intent](capacity=n)
    for _ in range(n):
        var f = b[at + 20]
        intents.append(Intent(
            _f32(_get(b, at, 4)), _f32(_get(b, at + 4, 4)), _f32(_get(b, at + 8, 4)), _f32(_get(b, at + 12, 4)),
            (f & 1) != 0, (f & 2) != 0, (f & 4) != 0, _f32(_get(b, at + 16, 4)),
        ))
        at += RUN_TICK_BYTES
    return RunRecord(seed, scene^, intents^, claimed)


def replay_hash[M: GameMode](r: RunRecord) raises -> Tuple[UInt64, Bool]:
    """(hash, cheated) of a fresh game run through the record's inputs at the fixed step."""
    var m = M.create()
    if not m.reset(r.seed, r.scene):
        raise Error("score check: this game has no seeds or scenes (GameMode.reset returned False)")
    for it in r.intents:
        m.step(it, RUN_STEP)
    return (m.hash(), m.cheated())


def verify_run[M: GameMode](r: RunRecord) raises -> RunCheck:
    var got = replay_hash[M](r)
    if got[1]:
        return RunCheck(False, got[0], "a cheat was used during the run")
    if got[0] != r.claimed_hash:
        return RunCheck(False, got[0], "the inputs end on hash " + String(got[0]) + ", the client claimed " + String(r.claimed_hash))
    return RunCheck(True, got[0], "")
