# tier: integration
"""Music streamed from compressed files (app/audio_stream.mojo, #142): the FLAC decode against the source samples, a
streamed render against a whole-file decode, loops, stops, the mixer path, bad files, memory and cost.
Native only here; native == wasm64 is `pixi run -e wasm audio-stream-same`. Run: `pixi run -e wasm test-audio-stream`."""
from std.memory import ArcPointer
from std.time import perf_counter_ns

from audio_event import BUS_MUSIC
from audio_stream import AudioStream
from miniaudio import MaLib
from mixer import Mixer

comptime RATE = 48000
comptime FNV_BASIS: UInt64 = 0xCBF29CE484222325
comptime FNV_PRIME: UInt64 = 0x100000001B3


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def read_file(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def json_string_field(text: String, key: String) raises -> String:
    """The value of `"key": "value"` in a flat JSON file (tests/data/stream/stream.json)."""
    var at = text.find('"' + key + '": "').or_else(-1)
    if at < 0:
        raise Error("no " + key + " in stream.json")
    var start = at + key.byte_length() + 5
    var end = text.find('"', start).or_else(-1)
    return String(text[byte=start:end])


def parse_u64(text: String) raises -> UInt64:
    """Decimal digits to UInt64 (an FNV hash does not fit in Int)."""
    var v: UInt64 = 0
    for b in text.as_bytes():
        if b < 48 or b > 57:
            raise Error("not a decimal number: " + text)
        v = v * 10 + UInt64(b - 48)
    return v


def fnv_bytes(mut h: UInt64, b: UInt8):
    h = (h ^ UInt64(b)) * FNV_PRIME


def pcm16_fnv(samples: List[Float32]) -> UInt64:
    """FNV-1a of the samples as little-endian int16 (x * 32768): the bytes scripts/assets/gen_stream_fixtures.py hashed."""
    var h = FNV_BASIS
    for i in range(len(samples)):
        var v = Int(samples[i] * 32768.0)
        var u = v & 0xFFFF
        fnv_bytes(h, UInt8(u & 0xFF))
        fnv_bytes(h, UInt8(u >> 8))
    return h


def same(a: List[Float32], a0: Int, b: List[Float32], b0: Int, n: Int) -> Bool:
    for i in range(n):
        if a[a0 + i] != b[b0 + i]:
            return False
    return True


def stream_render(mut s: AudioStream, total: Int, block: Int) raises -> List[Float32]:
    """`total` frames rendered `block` frames at a time into a zeroed buffer, as the mixer does."""
    var out = List[Float32]()
    var done = 0
    var buf = List[Float32]()
    while done < total:
        var n = block if total - done >= block else total - done
        buf.resize(2 * n, 0.0)
        for i in range(2 * n):
            buf[i] = 0.0
        s.render(buf, n)
        for i in range(2 * n):
            out.append(buf[i])
        done += n
    return out^


def max_step(x: List[Float32]) -> Float32:
    var m: Float32 = 0.0
    for i in range(2, len(x)):
        m = max(m, abs(x[i] - x[i - 2]))
    return m


def seam_step(x: List[Float32]) -> Float32:
    var n = len(x)
    return max(abs(x[0] - x[n - 2]), abs(x[1] - x[n - 1]))


def first_sound(x: List[Float32]) -> Int:
    for i in range(len(x) // 2):
        if x[2 * i] != 0.0 or x[2 * i + 1] != 0.0:
            return i
    return -1


def cost_us(mut s: AudioStream, blocks: Int) raises -> Float64:
    s.play(BUS_MUSIC, loop=True)
    var buf = List[Float32](length=1024, fill=0.0)
    var t0 = perf_counter_ns()
    for _ in range(blocks):
        s.render(buf, 512)
    return Float64(perf_counter_ns() - t0) / 1000.0 / Float64(blocks)


def main() raises:
    var c = Check()
    var lib = ArcPointer(MaLib.default())
    var meta = String(from_utf8=read_file("tests/data/stream/stream.json"))
    var want_fnv = parse_u64(json_string_field(meta, "pcm_fnv"))

    # ---- FLAC: lossless, so the decode is the source -------------------------------------------------------------
    var flac = AudioStream(lib, "calm_flac", read_file("tests/data/stream/calm.flac"), RATE)
    c.ok(flac.length_frames() == 192000, "flac length 192000 frames, got " + String(flac.length_frames()))
    var flac_ref = flac.decode_all()
    c.ok(len(flac_ref) == 2 * 192000, "flac decodes 192000 frames")
    c.ok(pcm16_fnv(flac_ref) == want_fnv, "flac decode == the source samples (FNV of int16)")

    # ---- streamed == whole-file decode, for any block size ------------------------------------------------------
    for bs in [256, 441, 4096]:
        flac.play(BUS_MUSIC)
        var got = stream_render(flac, 192000, bs)
        c.ok(same(got, 0, flac_ref, 0, 2 * 192000), "flac streamed in " + String(bs) + "-frame blocks == whole decode")
    c.ok(not flac.playing, "a stream that does not loop stops at the end")
    var after = List[Float32](length=512, fill=0.0)
    flac.render(after, 256)
    var silent = True
    for i in range(512):
        if after[i] != 0.0:
            silent = False
    c.ok(silent, "a stopped stream adds nothing")

    var mp3 = AudioStream(lib, "calm_mp3", read_file("tests/data/stream/calm.mp3"), RATE)
    var mp3_ref = mp3.decode_all()
    var mp3_frames = len(mp3_ref) // 2
    for bs in [256, 441, 4096]:
        mp3.play(BUS_MUSIC)
        var got = stream_render(mp3, mp3_frames, bs)
        c.ok(same(got, 0, mp3_ref, 0, 2 * mp3_frames), "mp3 (44.1 kHz -> 48 kHz) streamed in " + String(bs) + "-frame blocks == whole decode")
    var lead = first_sound(mp3_ref)
    print("  mp3 at 48 kHz:", mp3_frames, "frames (source 192000), first non-zero frame", lead)
    c.ok(mp3_frames == 192000, "mp3 length == the source's (dr_mp3 drops the LAME header's delay and padding)")
    print("  loop seam (largest step left/right over the file, then the step from the last frame to the first):")
    print("    flac", max_step(flac_ref), seam_step(flac_ref), " mp3", max_step(mp3_ref), seam_step(mp3_ref))

    # ---- loops -------------------------------------------------------------------------------------------------
    flac.play(BUS_MUSIC, loop=True)
    var looped = stream_render(flac, 192000 + 3000, 512)
    c.ok(flac.loops == 1, "one loop after 195000 frames, got " + String(flac.loops))
    c.ok(same(looped, 2 * 192000, flac_ref, 0, 2 * 3000), "after the end the loop goes on from frame 0, inside a block")
    flac.play(BUS_MUSIC, loop=True, loop_start=96000)
    var bar2 = stream_render(flac, 192000 + 96000 + 2000, 1000)
    c.ok(flac.loops == 2, "loop_start 96000: two loops after 290000 frames, got " + String(flac.loops))
    c.ok(same(bar2, 2 * 192000, flac_ref, 2 * 96000, 2 * 96000), "the first loop plays frames 96000.. again")
    c.ok(same(bar2, 2 * 288000, flac_ref, 2 * 96000, 2 * 2000), "the second loop too")
    flac.play(BUS_MUSIC, loop=True, loop_start=500000)
    _ = stream_render(flac, 192000 + 100, 512)
    c.ok(not flac.playing, "a loop start past the end stops the stream instead of spinning")

    # ---- through the mixer ------------------------------------------------------------------------------------
    var mixer = Mixer(RATE, 7)
    var id = mixer.add_stream("calm", read_file("tests/data/stream/calm.flac"))
    c.ok(mixer.stream_id("calm") == id and mixer.stream_id("none") is None, "stream ids by name")
    mixer.play_stream(id, BUS_MUSIC, gain=0.5)
    var out = List[Float32]()
    var exact = True
    for b in range(10):
        mixer.render(out, 480)
        for i in range(960):
            if out[i] != flac_ref[960 * b + i] * 0.5:
                exact = False
    c.ok(exact, "mixer output == decode x 0.5 on the music bus (no voice, so no ducking)")
    mixer.stop_stream(id)
    mixer.render(out, 480)
    var quiet = True
    for i in range(960):
        if out[i] != 0.0:
            quiet = False
    c.ok(quiet, "stop_stream silences it")
    var raised = False
    try:
        mixer.play_stream(id, 0)
    except:
        raised = True
    c.ok(raised, "the master bus is refused")

    # ---- bad files -------------------------------------------------------------------------------------------
    var junk = List[UInt8]()
    for i in range(4000):
        junk.append(UInt8((i * 37) & 0xFF))
    var bad = False
    try:
        _ = AudioStream(lib, "junk", junk^, RATE)
    except:
        bad = True
    c.ok(bad, "bytes that are no audio file raise")

    # ---- memory and cost -------------------------------------------------------------------------------------
    var pcm = 192000 * 2 * 4
    print("  memory: f32 clip", pcm, "B; flac", flac.compressed_bytes, "B (", Float64(pcm) / Float64(flac.compressed_bytes), "x ); mp3",
          mp3.compressed_bytes, "B (", Float64(pcm) / Float64(mp3.compressed_bytes), "x )")
    c.ok(flac.compressed_bytes * 4 < pcm and mp3.compressed_bytes * 8 < pcm, "flac < 1/4 and mp3 < 1/8 of the f32 clip")
    var fc = cost_us(flac, 400)
    var mc = cost_us(mp3, 400)
    print("  decode cost per 512-frame block (10.7 ms of audio): flac", fc, "us, mp3", mc, "us")

    print("audio_streaming:", c.passed, "passed,", c.failed, "failed")
    if c.failed:
        raise Error("audio_streaming failed")
