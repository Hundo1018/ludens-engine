"""Native / web parity probe: one fixed schedule on the shared Sim, hashed.

    frames x ( step(1/60), then `blocks` audio blocks of AUDIO_BLOCK frames )  ->  world hash, PCM stream, contacts

The world hash is simulation state (bit for bit); the PCM is presentation output, a `ParityStream` (bit for bit or within
scripts/parity_tol.py's tolerance).

Built for native (`main` prints the hashes) and for wasm64 (`parity_run` is exported); the JS and native drivers
only call this, so neither can change the schedule."""
from sim import Sim, AUDIO_BLOCK
from ui.testing import STREAM_VALUES, ParityStream

comptime PARITY_RUN_VALUES = 2 + STREAM_VALUES


def run(frames: Int, blocks: Int) raises -> List[UInt64]:
    """[world hash, PCM stream (6) over every rendered sample, contact events seen]."""
    var s = Sim()
    var pcm = ParityStream()
    for _ in range(frames):
        s.step(1.0 / 60.0)
        for _ in range(blocks):
            s.render_audio(AUDIO_BLOCK)
            for i in range(AUDIO_BLOCK * 2):
                pcm.add(s.pcm[i])
    var out = List[UInt64]()
    out.append(s.world.hash())
    pcm.emit(out)
    out.append(UInt64(s.contacts))
    return out^


@export
def parity_run(frames: Int32, blocks: Int32, out_ptr: UInt64) abi("C") -> Int32:
    """Writes PARITY_RUN_VALUES u64 (see `run`) to out_ptr. 0 = ok."""
    try:
        var r = run(Int(frames), Int(blocks))
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(PARITY_RUN_VALUES):
            out.unsafe_offset(i)[] = r[i]
        return 0
    except e:
        print("parity_run:", e)
        return -1


def main() raises:
    var r = run(240, 4)
    var line = String("parity")
    for i in range(len(r)):
        line += " " + String(r[i])
    print(line)
