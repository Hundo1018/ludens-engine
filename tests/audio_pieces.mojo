# tier: integration
"""Music read in pieces while it plays (app/audio_stream.mojo, #142): what is heard equals a decode of the whole file by
miniaudio's memory reader, bit for bit, whatever the block size and the order and delay of the pieces; late pieces give silence
and lose no frame; damaged and vanished files stop the stream; memory stays bounded.

The files are made here, larger than what is read ahead: an MP3 from calm.mp3's own frames, repeated (so without a length
header), and FLACs of random samples stored as they are (the largest blocks a FLAC can have).
Run: `pixi run -e wasm test-audio-stream`."""
from std.memory import ArcPointer

from audio_event import BUS_MUSIC
from audio_stream import AHEAD, MAX_MARGIN, PIECE, AudioStream
from miniaudio import MaLib
from miniaudio.decoder import Decoder
from mixer import Mixer

comptime RATE = 48000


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


struct Rng:
    var s: UInt64

    def __init__(out self, seed: Int):
        self.s = UInt64(seed) * 0x9E3779B97F4A7C15 + 1

    def next(mut self) -> UInt64:
        self.s ^= self.s << 13
        self.s ^= self.s >> 7
        self.s ^= self.s << 17
        return self.s >> 11

    def below(mut self, n: Int) -> Int:
        return Int(self.next() % UInt64(n))


def read_file(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


# ---- files ---------------------------------------------------------------------------------------------------------


def mp3_frame_bytes(b: List[UInt8], p: Int) raises -> Int:
    """Length of the MPEG-1 layer III frame at `p`."""
    if b[p] != 0xFF or (b[p + 1] & 0xFE) != 0xFA:
        raise Error("no MP3 frame at " + String(p))
    var kbps = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    var rates = [44100, 48000, 32000]
    return 144000 * kbps[Int(b[p + 2] >> 4)] // rates[Int((b[p + 2] >> 2) & 3)] + Int((b[p + 2] >> 1) & 1)


def long_mp3(calm: List[UInt8], times: Int) raises -> List[UInt8]:
    """calm.mp3 `times` times in a row without its first frame, which holds the length."""
    var start = 0
    if calm[0] == 0x49:
        start = 10 + (Int(calm[6]) << 21) + (Int(calm[7]) << 14) + (Int(calm[8]) << 7) + Int(calm[9])
    start += mp3_frame_bytes(calm, start)
    var out = List[UInt8](capacity=times * len(calm))
    for _ in range(times):
        out.extend(Span(calm)[start:])
    return out^


def tagged(mp3: List[UInt8], picture: Int, mut rng: Rng) -> List[UInt8]:
    """`mp3` behind an ID3v2 tag of `picture` random bytes, and before an APE and an ID3v1 tag."""
    var out: List[UInt8] = [0x49, 0x44, 0x33, 3, 0, 0]
    for shift in [21, 14, 7, 0]:
        out.append(UInt8((picture >> shift) & 127))
    for _ in range(picture):
        out.append(UInt8(rng.next() & 255))
    out.extend(Span(mp3))
    out.extend("APETAGEX".as_bytes())
    for v in [2000, 32, 1, 0, 0, 0]:
        for shift in [0, 8, 16, 24]:
            out.append(UInt8((v >> shift) & 255))
    out.extend("TAG".as_bytes())
    for _ in range(125):
        out.append(32)
    return out^


struct Bits:
    var out: List[UInt8]
    var acc: UInt64
    var n: Int

    def __init__(out self):
        self.out = List[UInt8]()
        self.acc = 0
        self.n = 0

    def put(mut self, v: Int, bits: Int):
        self.acc = (self.acc << UInt64(bits)) | (UInt64(v) & ((UInt64(1) << UInt64(bits)) - 1))
        self.n += bits
        while self.n >= 8:
            self.n -= 8
            self.out.append(UInt8((self.acc >> UInt64(self.n)) & 255))


def crc(b: List[UInt8], start: Int, poly: Int, width: Int) -> Int:
    var c = 0
    var top = 1 << (width - 1)
    for i in range(start, len(b)):
        c ^= Int(b[i]) << (width - 8)
        for _ in range(8):
            c = ((c << 1) ^ poly) if c & top else (c << 1)
        c &= (1 << width) - 1
    return c


def noise_flac(frames: Int, channels: Int, bits: Int, rate: Int, block: Int, picture: Int, mut rng: Rng) -> List[UInt8]:
    """A FLAC of random samples, each block stored as it is; `picture` bytes of a PICTURE block before the sound."""
    var w = Bits()
    for b in "fLaC".as_bytes():
        w.put(Int(b), 8)
    w.put(0x00 if picture else 0x80, 8)
    w.put(34, 24)
    w.put(block, 16)
    w.put(block, 16)
    w.put(0, 48)  # frame sizes: not known
    w.put(rate, 20)
    w.put(channels - 1, 3)
    w.put(bits - 1, 5)
    w.put(frames >> 32, 4)
    w.put(frames, 32)
    for _ in range(4):
        w.put(0, 32)
    if picture:
        w.put(0x86, 8)
        w.put(picture, 24)
        for _ in range(picture):
            w.put(Int(rng.next() & 255), 8)
    var number = 0
    var done = 0
    while done < frames:
        var n = min(block, frames - done)
        var start = len(w.out)
        w.put(0xFFF8, 16)
        w.put(7, 4)  # block size - 1 in 16 bits at the end of the header
        w.put(0, 4)  # rate: as STREAMINFO says
        w.put(channels - 1, 4)
        w.put(4 if bits == 16 else 6, 3)
        w.put(0, 1)
        if number < 128:
            w.put(number, 8)
        elif number < 2048:
            w.put(0xC0 | (number >> 6), 8)
            w.put(0x80 | (number & 63), 8)
        else:
            w.put(0xE0 | (number >> 12), 8)
            w.put(0x80 | ((number >> 6) & 63), 8)
            w.put(0x80 | (number & 63), 8)
        w.put(n - 1, 16)
        w.put(crc(w.out, start, 0x07, 8), 8)
        for _ in range(channels):
            w.put(2, 8)  # verbatim
            for _ in range(n):
                w.put(Int(rng.next()) >> 3, bits)
        w.put(crc(w.out, start, 0x8005, 16), 16)
        number += 1
        done += n
    return w.out.copy()


# ---- playing -------------------------------------------------------------------------------------------------------


struct Heard(Movable):
    var pcm: List[Float32]  # the frames that were heard, the waits left out
    var clean: Bool  # silence wherever no frame was heard
    var asked: Int
    var twice: Bool  # a piece asked for again while it was on its way
    var most_on_way: Int

    def __init__(out self):
        self.pcm = List[Float32]()
        self.clean = True
        self.asked = 0
        self.twice = False
        self.most_on_way = 0


def listen(
    mut s: AudioStream, file: List[UInt8], frames: Int, block: Int, mut rng: Rng, latest: Int = 0, hole: Int = -1, hole_blocks: Int = 0,
) raises -> Heard:
    """Render until `frames` were heard or the stream stopped. Each piece comes 0 .. `latest` blocks after it was asked for, in
    any order; while the stream is past frame `hole`, nothing comes for `hole_blocks` blocks."""
    var h = Heard()
    var way = List[Tuple[Int, Int]]()  # piece, blocks left
    var buf = List[Float32]()
    var hold = hole_blocks
    var idle = 0
    while s.playing and len(h.pcm) < 2 * frames:
        for k in s.asks():
            for w in way:
                h.twice |= w[0] == k
            way.append((k, rng.below(latest + 1)))
            h.asked += 1
        h.most_on_way = max(h.most_on_way, len(way))
        var held = hole >= 0 and s.frames_out >= hole and hold > 0
        if held:
            hold -= 1
        var still = List[Tuple[Int, Int]]()
        for w in way:
            if w[1] > 0 or held:
                still.append((w[0], max(0, w[1] - 1)))
                continue
            var bytes = List[UInt8]()
            bytes.extend(Span(file)[w[0] * PIECE : min(len(file), (w[0] + 1) * PIECE)])
            s.deliver(w[0], True, bytes^)
        way = still^
        buf.resize(2 * block, 0.0)
        for i in range(2 * block):
            buf[i] = 0.0
        var before = s.frames_out
        s.render(buf, block)
        var n = s.frames_out - before
        for i in range(2 * n):
            h.pcm.append(buf[i])
        for i in range(2 * n, 2 * block):
            h.clean &= buf[i] == 0.0
        idle = 0 if n else idle + 1
        if idle > 10000:
            raise Error(s.name + ": nothing heard in 10000 blocks")
    for w in way:  # the host answers every request
        var bytes = List[UInt8]()
        bytes.extend(Span(file)[w[0] * PIECE : min(len(file), (w[0] + 1) * PIECE)])
        s.deliver(w[0], True, bytes^)
    return h^


def reference(lib: ArcPointer[MaLib], file: List[UInt8]) raises -> List[Float32]:
    var dec = Decoder.from_memory(lib, file.copy(), channels=2, sample_rate=RATE)
    var out = List[Float32]()
    var part = List[Float32]()
    while dec.read(part, 1 << 16) > 0:
        out.extend(Span(part))
    return out^


def equal(a: List[Float32], a0: Int, b: List[Float32], b0: Int, n: Int) -> Bool:
    """`n` frames of `a` from frame a0 and of `b` from frame b0; False when one is too short."""
    if 2 * (a0 + n) > len(a) or 2 * (b0 + n) > len(b):
        return False
    for i in range(2 * n):
        if a[2 * a0 + i] != b[2 * b0 + i]:
            return False
    return True


def in_pieces(lib: ArcPointer[MaLib], name: String, file: List[UInt8]) raises -> AudioStream:
    return AudioStream(lib, name, name + ".bin", len(file), RATE)


def main() raises:
    var c = Check()
    var rng = Rng(142)
    var lib = ArcPointer(MaLib.default())
    var calm = read_file("tests/data/stream/calm.mp3")
    var plain = long_mp3(calm, 8)

    var names = List[String]()
    var files = List[List[UInt8]]()

    def add(name: String, var file: List[UInt8]) {mut names, mut files}:
        names.append(name)
        files.append(file^)

    add("mp3", plain.copy())
    add("mp3 with a 300 kB picture and tags at its end", tagged(plain, 300000, rng))
    add("flac 16 bit 48 kHz", noise_flac(300000, 2, 16, 48000, 4096, 0, rng))
    add("flac 24 bit 96 kHz, 400 kB picture", noise_flac(400000, 2, 24, 96000, 4608, 400000, rng))
    add("flac 44.1 kHz mono, blocks of 16384", noise_flac(500000, 1, 16, 44100, 16384, 0, rng))
    add("flac with blocks of 65535", noise_flac(400000, 2, 16, 48000, 65535, 0, rng))
    add("flac with blocks of 16", noise_flac(150000, 2, 16, 48000, 16, 0, rng))
    add("one piece exactly", noise_flac(16368, 2, 16, 48000, 16368, 0, rng))
    add("calm.mp3", calm.copy())
    add("calm.flac", read_file("tests/data/stream/calm.flac"))

    for k in range(len(files)):
        var want = reference(lib, files[k])
        var total = len(want) // 2
        var s = in_pieces(lib, names[k], files[k])
        # ---- once through, in blocks of four sizes, pieces at once and up to 40 blocks late -----------------------------
        for run in [(128, 0), (256, 40), (441, 7), (4096, 3)]:
            s.play(BUS_MUSIC)
            var h = listen(s, files[k], total + 1, run[0], rng, latest=run[1])
            var what = names[k] + ", blocks of " + String(run[0]) + ", pieces up to " + String(run[1]) + " blocks late"
            c.ok(len(h.pcm) == len(want) and equal(h.pcm, 0, want, 0, total), what + ": the whole decode, got " + String(len(h.pcm) // 2) + " of " + String(total) + " frames " + s.error)
            c.ok(h.clean and not s.playing and not s.error, what + ": silence elsewhere, and it ends")
            c.ok(not h.twice and s.held_bytes() == 0, what + ": no piece twice at once, nothing kept after the end")
        print(" ", names[k], "-", len(files[k]), "bytes,", total, "frames, at most", s.peak_bytes, "bytes held")
        c.ok(s.peak_bytes <= AHEAD + MAX_MARGIN + 2 * PIECE, names[k] + ": held " + String(s.peak_bytes))

        # ---- a hole of 50 blocks in the middle: one wait, the same frames -----------------------------------------------
        if "flac" in names[k] and len(files[k]) > 1000000 and "65535" not in names[k]:
            s.play(BUS_MUSIC)
            var h = listen(s, files[k], total + 1, 512, rng, hole=total // 3, hole_blocks=1200)
            c.ok(s.waits == 1 and s.late_frames > 0, names[k] + ": one wait, got " + String(s.waits))
            c.ok(equal(h.pcm, 0, want, 0, total) and h.clean, names[k] + ": nothing lost in the hole")

        # ---- loops ------------------------------------------------------------------------------------------------------
        for from_frame in [0, 1, total // 2 + 77, total * 9 // 10]:
            s.play(BUS_MUSIC, loop=True, loop_start=from_frame)
            var pass_len = total - from_frame
            var h = listen(s, files[k], total + 2 * pass_len + 500, 441, rng, latest=2)
            var what = names[k] + " looped from " + String(from_frame)
            var good = equal(h.pcm, 0, want, 0, total)
            for p in range(2):
                good &= equal(h.pcm, total + p * pass_len, want, from_frame, pass_len)
            good &= equal(h.pcm, total + 2 * pass_len, want, from_frame, min(500, pass_len))
            c.ok(good and s.loops >= 3, what + ": the frames from there, " + String(s.loops) + " loops " + s.error)
            # the file in memory gives the same, and never waits
            var m = AudioStream(lib, names[k], files[k].copy(), RATE)
            m.play(BUS_MUSIC, loop=True, loop_start=from_frame)
            var hm = listen(m, files[k], total + 2 * pass_len + 500, 1000, rng)
            c.ok(equal(hm.pcm, 0, h.pcm, 0, total + 2 * pass_len + 500) and m.waits == 0 and m.late_frames == 0, what + ": the same from memory")
            s.stop()
        s.play(BUS_MUSIC, loop=True, loop_start=total)
        _ = listen(s, files[k], total + 5000, 512, rng)
        c.ok(not s.playing and not s.error and s.frames_out == total, names[k] + ": a loop start at the end stops it")

    # ---- late at the start: silence until it comes, not counted as an interruption ---------------------------------------
    var flac = files[2].copy()
    var want = reference(lib, flac)
    var s = in_pieces(lib, "late", flac)
    s.play(BUS_MUSIC)
    var h = listen(s, flac, 2000, 256, rng, hole=0, hole_blocks=100)
    c.ok(s.waits == 0 and s.late_frames >= 100 * 256 and equal(h.pcm, 0, want, 0, 2000), "a late start: " + String(s.late_frames) + " frames of silence, then frame 0")

    # ---- stopped and started again while pieces are on their way ----------------------------------------------------------
    s.stop()
    s.play(BUS_MUSIC)
    var first = s.asks()
    c.ok(len(first) >= 1 and first[0] == 0 and len(s.asks()) == 0, "each piece is asked for once")
    s.stop()
    c.ok(len(s.asks()) == 0, "a stopped stream asks for nothing")
    s.play(BUS_MUSIC)
    c.ok(0 not in s.asks(), "what is on its way is not asked for again")
    for k in first:
        var bytes = List[UInt8]()
        bytes.extend(Span(flac)[k * PIECE : (k + 1) * PIECE])
        s.deliver(k, True, bytes^)
    h = listen(s, flac, 50000, 256, rng)
    c.ok(equal(h.pcm, 0, want, 0, 50000), "and is used when it comes")
    s.stop()
    s.deliver(3, True, List[UInt8](length=PIECE, fill=0))
    c.ok(s.held_bytes() == 0, "a piece for a stopped stream is dropped")

    # ---- files that are damaged, cut off, gone or something else ------------------------------------------------------------
    s.play(BUS_MUSIC)
    _ = s.asks()
    s.deliver(0, False, List[UInt8]())
    c.ok(not s.playing and "could not read" in s.error, "a piece that cannot be read stops it: " + s.error)
    s.play(BUS_MUSIC)
    _ = s.asks()
    s.deliver(0, True, List[UInt8](length=100, fill=0))
    c.ok(not s.playing and Bool(s.error), "so does a short piece")
    s.play(BUS_MUSIC)
    h = listen(s, flac, 1000, 256, rng)
    c.ok(equal(h.pcm, 0, want, 0, 1000) and not s.error, "played again, it starts afresh")

    var junk = List[UInt8]()
    for _ in range(1500000):
        junk.append(UInt8(rng.next() & 127))
    var j = in_pieces(lib, "junk", junk)
    j.play(BUS_MUSIC)
    h = listen(j, junk, 1000, 256, rng)
    c.ok(not j.playing and Bool(j.error) and len(h.pcm) == 0, "1.5 MB that are no music: " + j.error)
    for at in [0, 1, 9, 30, 5000]:
        var cut = List[UInt8]()
        cut.extend(Span(flac)[: at + 1])
        var t = in_pieces(lib, "cut", cut)
        t.play(BUS_MUSIC)
        _ = listen(t, cut, 1000, 256, rng)
        c.ok(not t.playing, "cut off after byte " + String(at))
    var cut = List[UInt8]()
    cut.extend(Span(plain)[:400001])
    var cut_want = reference(lib, cut)
    var t = in_pieces(lib, "cut mp3", cut)
    t.play(BUS_MUSIC)
    h = listen(t, cut, len(cut_want), 256, rng, latest=3)
    c.ok(len(h.pcm) == len(cut_want) and equal(h.pcm, 0, cut_want, 0, len(cut_want) // 2), "an MP3 cut off inside a frame plays to the cut")
    var hole = plain.copy()
    for i in range(150000, 250000):
        hole[i] = 0
    var hole_want = reference(lib, hole)
    t = in_pieces(lib, "hole", hole)
    t.play(BUS_MUSIC)
    h = listen(t, hole, 10000000, 256, rng)
    c.ok(not t.error and len(h.pcm) == len(hole_want) and equal(h.pcm, 0, hole_want, 0, len(hole_want) // 2), "100 kB of zeros inside an MP3: skipped, as from memory " + t.error)
    for i in range(50000, 500000):  # more than is read ahead
        hole[i] = 0
    t = in_pieces(lib, "hole", hole)
    t.play(BUS_MUSIC)
    h = listen(t, hole, 10000000, 256, rng)
    c.ok("damaged" in t.error and len(h.pcm) > 0, "450 kB of zeros inside an MP3: " + t.error)

    var eight = noise_flac(70000, 8, 24, 48000, 65535, 0, rng)
    t = in_pieces(lib, "eight", eight)
    t.play(BUS_MUSIC)
    _ = listen(t, eight, 100, 256, rng)
    c.ok("smaller block size" in t.error, "blocks too large to read ahead: " + t.error)
    var em = AudioStream(lib, "eight", eight.copy(), RATE)
    em.play(BUS_MUSIC)
    h = listen(em, eight, 70000, 512, rng)
    c.ok(equal(h.pcm, 0, reference(lib, eight), 0, 70000), "in memory the same file plays")

    # ---- 200 copies with changed bytes: the same as the file in memory, or a message -----------------------------------------
    var same = 0
    var stopped = 0
    for n in range(100):
        var bad = (flac if n & 1 else plain).copy()
        for _ in range(1 + rng.below(30)):
            bad[rng.below(len(bad)) if n % 4 < 2 else rng.below(3000)] = UInt8(rng.next() & 255)
        var bt = in_pieces(lib, "changed", bad)
        bt.play(BUS_MUSIC)
        var bh = listen(bt, bad, 120000, 700, rng, latest=1)
        var bw = List[Float32]()
        try:
            bw = reference(lib, bad)
        except:
            pass
        var got = len(bh.pcm) // 2
        if bt.error:
            stopped += 1
        elif equal(bh.pcm, 0, bw, 0, got) and (got >= 120000 or 2 * got == len(bw)):
            same += 1
        else:
            print("    copy", n, "heard", got, "of", len(bw) // 2)
    c.ok(same + stopped == 100 and same > 50, "100 changed copies: " + String(same) + " as from memory, " + String(stopped) + " stopped with a message")
    print("  changed copies:", same, "as from memory,", stopped, "stopped with a message")

    # ---- through the mixer -----------------------------------------------------------------------------------------------------
    var mixer = Mixer(RATE, 7)
    var a = mixer.add_stream_file("noise", "noise.flac", len(flac))
    var b = mixer.add_stream_file("gone", "gone.mp3", 5000000)
    c.ok(len(mixer.stream_asks()) == 0, "no file is read before it plays")
    mixer.play_stream(a, BUS_MUSIC, gain=0.5)
    mixer.play_stream(b, BUS_MUSIC)
    var out = List[Float32]()
    var exact = True
    var at = 0
    for _ in range(300):
        for p in mixer.stream_asks():
            if p.stream == b:
                mixer.stream_piece(p, False, List[UInt8]())
                continue
            var bytes = List[UInt8]()
            bytes.extend(Span(flac)[p.index * PIECE : min(len(flac), (p.index + 1) * PIECE)])
            mixer.stream_piece(p, True, bytes^)
        mixer.render(out, 480)
        for i in range(960):
            exact &= out[i] == want[at + i] * 0.5
        at += 960
    c.ok(exact, "the mixer plays one stream while the other's file is gone")
    var errors = mixer.take_stream_errors()
    c.ok(len(errors) == 1 and "gone.mp3" in errors[0] and len(mixer.take_stream_errors()) == 0, "and says so once")

    print("audio_pieces:", c.passed, "passed,", c.failed, "failed")
    if c.failed:
        raise Error("audio_pieces failed")
