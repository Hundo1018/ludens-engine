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
from diag.bytes import put, take
from game.intent import Intent
from game.mode import GameMode
from geometry.vec import Real

comptime RUN_MAGIC = 0x4E55524C  # "LRUN" read as bytes 4C 52 55 4E
comptime RUN_FORMAT = 1
comptime RUN_STEP = 1.0 / 60.0
comptime RUN_TICK_BYTES = 21
comptime _TRUNCATED: StaticString = "run record: truncated"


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


def encode_run(r: RunRecord) -> List[UInt8]:
    var out = List[UInt8]()
    put(out, UInt32(RUN_MAGIC))
    put(out, UInt16(RUN_FORMAT))
    put(out, r.seed)
    var sb = r.scene.as_bytes()
    put(out, UInt16(len(sb)))
    for b in sb:
        out.append(b)
    put(out, r.claimed_hash)
    put(out, UInt32(len(r.intents)))
    for it in r.intents:
        put(out, Float32(Float64(it.forward)))
        put(out, Float32(Float64(it.right)))
        put(out, Float32(Float64(it.look_dx)))
        put(out, Float32(Float64(it.look_dy)))
        put(out, Float32(Float64(it.jump_buffer_ms)))
        out.append(UInt8((1 if it.jump else 0) | (2 if it.pause else 0) | (4 if it.restart else 0)))
    return out^


def decode_run(b: List[UInt8]) raises -> RunRecord:
    var at = 0
    if len(b) < 4 or take[DType.uint32](b, at, _TRUNCATED) != UInt32(RUN_MAGIC):
        raise Error("run record: bad magic (want LRUN)")
    var format = Int(take[DType.uint16](b, at, _TRUNCATED))
    if format != RUN_FORMAT:
        raise Error("run record: format " + String(format) + ", this build reads " + String(RUN_FORMAT))
    var seed = take[DType.uint64](b, at, _TRUNCATED)
    var sl = Int(take[DType.uint16](b, at, _TRUNCATED))
    if at + sl > len(b):
        raise Error("run record: truncated scene name")
    var scene = String()
    for i in range(sl):
        scene += chr(Int(b[at + i]))
    at += sl
    var claimed = take[DType.uint64](b, at, _TRUNCATED)
    var n = Int(take[DType.uint32](b, at, _TRUNCATED))
    if at + n * RUN_TICK_BYTES != len(b):
        raise Error("run record: " + String(n) + " ticks need " + String(at + n * RUN_TICK_BYTES) + " bytes, have " + String(len(b)))
    var intents = List[Intent](capacity=n)
    for _ in range(n):
        var v = List[Real](capacity=5)  # forward, right, look dx, look dy, jump buffer
        for _ in range(5):
            v.append(Real(Float64(take[DType.float32](b, at, _TRUNCATED))))
        var f = take[DType.uint8](b, at, _TRUNCATED)
        intents.append(Intent(v[0], v[1], v[2], v[3], (f & 1) != 0, (f & 2) != 0, (f & 4) != 0, v[4]))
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
