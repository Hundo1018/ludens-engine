"""Native / wasm64 parity probe for streamed audio (ludens-engine #142): decoded and streamed MP3 and FLAC samples as
`ParityStream`s (presentation output: bit for bit or within scripts/parity_tol.py's tolerance) and the loop count.

`audio_stream_parity_run(flac, flac_len, mp3, mp3_len, out)` takes the two files from the host (wasm64 has no file
system here) and writes STREAM_PARITY_VALUES u64; `main` reads tests/data/stream/ and prints the same values.
scripts/audio_stream_same.py compares the two."""
from std.memory import ArcPointer

from audio_event import BUS_MUSIC, BUS_SFX
from audio_stream import AudioStream
from miniaudio import MaLib
from mixer import Mixer
from ui.testing import STREAM_VALUES, ParityStream

comptime STREAM_PARITY_VALUES = 6 * STREAM_VALUES + 1
comptime RATE = 48000


def _stream(mut s: AudioStream, total: Int, block: Int, mut v: List[UInt64]) raises:
    var h = ParityStream()
    var buf = List[Float32]()
    var done = 0
    while done < total:
        var n = block if total - done >= block else total - done
        buf.resize(2 * n, 0.0)
        for i in range(2 * n):
            buf[i] = 0.0
        s.render(buf, n)
        h.add_all(buf)
        done += n
    h.emit(v)


def _whole(x: List[Float32], mut v: List[UInt64]):
    var h = ParityStream()
    h.add_all(x)
    h.emit(v)


def stream_parity_values(var flac: List[UInt8], var mp3: List[UInt8]) raises -> List[UInt64]:
    """whole-file decode and 441-frame streaming of each file, a FLAC loop from frame 96000, and the mixer with both."""
    var lib = ArcPointer(MaLib.default())
    var v = List[UInt64]()
    var f = AudioStream(lib, "flac", flac.copy(), RATE)
    var m = AudioStream(lib, "mp3", mp3.copy(), RATE)
    _whole(f.decode_all(), v)
    f.play(BUS_MUSIC)
    _stream(f, f.length_frames(), 441, v)
    _whole(m.decode_all(), v)
    m.play(BUS_MUSIC)
    _stream(m, m.length_frames(), 441, v)
    f.play(BUS_MUSIC, gain=0.8, loop=True, loop_start=96000)
    _stream(f, 400000, 512, v)
    var mixer = Mixer(RATE, 11)
    var a = mixer.add_stream("flac", flac^)
    var b = mixer.add_stream("mp3", mp3^)
    mixer.play_stream(a, BUS_MUSIC, gain=0.5, loop=True)
    mixer.play_stream(b, BUS_SFX, gain=0.25, loop=True, loop_start=48000)
    var h = ParityStream()
    var out = List[Float32]()
    for _ in range(500):
        mixer.render(out, 480)
        h.add_all(out)
    h.emit(v)
    v.append(UInt64(f.loops * 1000 + mixer.streams[b].loops))
    return v^


def _bytes(ptr: UInt64, n: UInt64) -> List[UInt8]:
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var out = List[UInt8](capacity=Int(n))
    for i in range(Int(n)):
        out.append(p.unsafe_offset(i)[])
    return out^


@export
def audio_stream_parity_run(flac_ptr: UInt64, flac_len: UInt64, mp3_ptr: UInt64, mp3_len: UInt64, out_ptr: UInt64) abi("C") -> Int32:
    """Writes STREAM_PARITY_VALUES u64 to out_ptr. 0 = ok."""
    try:
        var v = stream_parity_values(_bytes(flac_ptr, flac_len), _bytes(mp3_ptr, mp3_len))
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(STREAM_PARITY_VALUES):
            out.unsafe_offset(i)[] = v[i]
        return 0
    except e:
        print("audio_stream_parity_run:", e)
        return -1


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def main() raises:
    var v = stream_parity_values(_read("tests/data/stream/calm.flac"), _read("tests/data/stream/calm.mp3"))
    var line = String("stream")
    for i in range(len(v)):
        line += " " + String(v[i])
    print(line)
