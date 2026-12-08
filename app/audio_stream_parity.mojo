"""Native / wasm64 parity probe for streamed audio (ludens-engine #142): hashes of decoded and streamed MP3 and FLAC.

`audio_stream_parity_run(flac, flac_len, mp3, mp3_len, out)` takes the two files from the host (wasm64 has no file
system here) and writes STREAM_PARITY_VALUES u64; `main` reads tests/data/stream/ and prints the same values.
scripts/audio_stream_same.py compares the two."""
from std.memory import ArcPointer

from audio_event import BUS_MUSIC, BUS_SFX
from audio_stream import AudioStream
from miniaudio import MaLib
from mixer import Mixer

comptime STREAM_PARITY_VALUES = 7
comptime RATE = 48000


def _hash(mut h: UInt64, x: List[Float32]):
    for i in range(len(x)):
        var bits = UInt64(x[i].to_bits())
        for k in range(4):
            h = (h ^ ((bits >> UInt64(8 * k)) & 0xFF)) * 0x100000001B3


def _fresh() -> UInt64:
    return 0xCBF29CE484222325


def _stream(mut s: AudioStream, total: Int, block: Int) raises -> UInt64:
    var h = _fresh()
    var buf = List[Float32]()
    var done = 0
    while done < total:
        var n = block if total - done >= block else total - done
        buf.resize(2 * n, 0.0)
        for i in range(2 * n):
            buf[i] = 0.0
        s.render(buf, n)
        _hash(h, buf)
        done += n
    return h


def stream_parity_hashes(var flac: List[UInt8], var mp3: List[UInt8]) raises -> List[UInt64]:
    """whole-file decode and 441-frame streaming of each file, a FLAC loop from frame 96000, and the mixer with both."""
    var lib = ArcPointer(MaLib.default())
    var v = List[UInt64]()
    var f = AudioStream(lib, "flac", flac.copy(), RATE)
    var m = AudioStream(lib, "mp3", mp3.copy(), RATE)
    var h = _fresh()
    _hash(h, f.decode_all())
    v.append(h)
    f.play(BUS_MUSIC)
    v.append(_stream(f, f.length_frames(), 441))
    h = _fresh()
    _hash(h, m.decode_all())
    v.append(h)
    m.play(BUS_MUSIC)
    v.append(_stream(m, m.length_frames(), 441))
    f.play(BUS_MUSIC, gain=0.8, loop=True, loop_start=96000)
    v.append(_stream(f, 400000, 512))
    var mixer = Mixer(RATE, 11)
    var a = mixer.add_stream("flac", flac^)
    var b = mixer.add_stream("mp3", mp3^)
    mixer.play_stream(a, BUS_MUSIC, gain=0.5, loop=True)
    mixer.play_stream(b, BUS_SFX, gain=0.25, loop=True, loop_start=48000)
    h = _fresh()
    var out = List[Float32]()
    for _ in range(500):
        mixer.render(out, 480)
        _hash(h, out)
    v.append(h)
    v.append(UInt64(f.loops * 1000 + mixer.streams[b].loops))
    return v^


def _bytes(ptr: UInt64, n: UInt64) -> List[UInt8]:
    var p = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=Int(ptr))
    var out = List[UInt8](capacity=Int(n))
    for i in range(Int(n)):
        out.append(p[i])
    return out^


@export
def audio_stream_parity_run(flac_ptr: UInt64, flac_len: UInt64, mp3_ptr: UInt64, mp3_len: UInt64, out_ptr: UInt64) abi("C") -> Int32:
    """Writes STREAM_PARITY_VALUES u64 to out_ptr. 0 = ok."""
    try:
        var v = stream_parity_hashes(_bytes(flac_ptr, flac_len), _bytes(mp3_ptr, mp3_len))
        var out = Pointer[UInt64, MutUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(STREAM_PARITY_VALUES):
            out[i] = v[i]
        return 0
    except e:
        print("audio_stream_parity_run:", e)
        return -1


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def main() raises:
    var v = stream_parity_hashes(_read("tests/data/stream/calm.flac"), _read("tests/data/stream/calm.mp3"))
    var line = String("stream")
    for i in range(len(v)):
        line += " " + String(v[i])
    print(line)
