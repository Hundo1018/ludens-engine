# tier: integration
"""The headphones setting (app/hrtf.mojo, app/mixer.mojo; issue #137 phase 4): what comes out of the mixer for an impulse from
20 directions against the head's own measurements (tests/data/head_probe.txt, scripts/assets/convert_hrtf.py --probe), and the cases
around it: a source in the listener, jumps every block, switching while a voice plays, a clip that ends on a loud sample,
damaged files. Native == wasm64 is `pixi run -e wasm audio-same`. Run: `pixi run -e wasm test-headphones`."""
from std.math import cos, isfinite, log10, sin, sqrt
from std.pathlib import Path

from audio_event import AudioEvent, BUS_SFX
from audio_math import Rng
from hrtf import HeadSet
from mixer import Mixer

comptime RATE = 48000
comptime AT = 1280  # the impulse's place in its clip: past the block in which miniaudio's gain settles
comptime SPAN = 400  # samples looked at from there
comptime BANDS = 19
comptime TAU = 6.283185307179586


comptime V = SIMD[DType.float32, 4]


struct Check:
    var passed: Int
    var total: Int

    def __init__(out self):
        self.passed = 0
        self.total = 0

    def ok(mut self, cond: Bool, label: String):
        self.total += 1
        if cond:
            self.passed += 1
            print("  ok  ", label)
        else:
            print("  FAIL", label)


def _clip(samples: List[Float32]) -> List[Float32]:
    var out = List[Float32](capacity=2 * len(samples))
    for v in samples:
        out.append(v)
        out.append(v)
    return out^


def _mixer(bytes: List[UInt8], samples: List[Float32], headphones: Bool) raises -> Mixer:
    var m = Mixer(RATE, 7)
    _ = m.add_clip("c", _clip(samples))
    var e = AudioEvent("n")
    e.clip_names.append("c")
    e.bus = BUS_SFX
    e.spatial = True
    e.min_distance = 1.0
    e.max_distance = 100.0
    _ = m.add_event(e^)
    m.set_limiter(False)
    m.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    if len(bytes) > 0:
        m.set_head(HeadSet(bytes))
    m.set_headphones(headphones)
    return m^


def _render(mut m: Mixer, blocks: Int, size: Int = 128) raises -> List[Float32]:
    var all = List[Float32]()
    var buf = List[Float32]()
    for _ in range(blocks):
        m.render(buf, size)
        all.extend(buf.copy())
    return all^


def _impulse() -> List[Float32]:
    var s = List[Float32](length=AT + 800, fill=0.0)
    s[AT] = 1.0
    return s^


def _heard(bytes: List[UInt8], x: Float32, y: Float32, z: Float32, headphones: Bool = True) raises -> List[Float32]:
    """Both ears' response to an impulse 1 m away in direction (x, y, z), interleaved."""
    var m = _mixer(bytes, _impulse(), headphones)
    _ = m.play_event(0, x, y, z)
    var all = _render(m, 16)
    var out = List[Float32]()
    for i in range(2 * SPAN):
        out.append(all[2 * AT + i])
    return out^


def _bands(heard: List[Float32], ear: Int) -> List[Float64]:
    """Mean power in dB of each third octave from 200 Hz, on the bins of a 2048-point transform (as the converter does)."""
    var out = List[Float64]()
    var lo = Float64(200)
    for _ in range(BANDS):
        var hi = lo * 1.2599210498948732
        var sum = Float64(0)
        var n = 0
        var k = Int(lo * 2048 / RATE)
        while Float64(k) * RATE / 2048 < hi:
            if Float64(k) * RATE / 2048 >= lo:
                var re = Float64(0)
                var im = Float64(0)
                for i in range(SPAN):
                    var v = Float64(heard[2 * i + ear])
                    if v != 0:
                        re += v * cos(TAU * Float64(k * i) / 2048)
                        im += v * sin(TAU * Float64(k * i) / 2048)
                sum += re * re + im * im
                n += 1
            k += 1
        out.append(10 * log10(sum / Float64(n) + 1e-12))
        lo = hi
    return out^


def _apart(a: List[Float64], b: List[Float64]) -> Float64:
    """Root mean square difference in dB."""
    var s = Float64(0)
    for i in range(len(a)):
        s += (a[i] - b[i]) * (a[i] - b[i])
    return sqrt(s / Float64(len(a)))


def _first(heard: List[Float32], ear: Int) -> Int:
    for i in range(SPAN):
        if heard[2 * i + ear] != 0.0:
            return i
    return -1


def _same(a: List[Float32], b: List[Float32]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _worst(a: List[Float32], b: List[Float32]) -> Float32:
    var w = Float32(0)
    for i in range(len(a)):
        w = max(w, abs(a[i] - b[i]))
    return w


def _step(a: List[Float32], start: Int = 0) -> Float32:
    """The largest jump between two samples of one ear: a click is one."""
    var w = Float32(0)
    for i in range(max(start, 1), len(a) // 2):
        w = max(w, max(abs(a[2 * i] - a[2 * i - 2]), abs(a[2 * i + 1] - a[2 * i - 1])))
    return w


def _power(a: List[Float32]) -> Float64:
    var s = Float64(0)
    for v in a:
        s += Float64(v) * Float64(v)
    return s


def _sine(frames: Int, hz: Float64) -> List[Float32]:
    var s = List[Float32](capacity=frames)
    for i in range(frames):
        s.append(Float32(0.5 * sin(TAU * hz * Float64(i) / RATE)))
    return s^


def _spread(i: Int, n: Int) -> SIMD[DType.float32, 4]:
    """Direction i of n spread evenly over the sphere."""
    var y = 1.0 - 2.0 * (Float64(i) + 0.5) / Float64(n)
    var r = sqrt(1.0 - y * y)
    var a = Float64(i) * 2.399963229728653
    return SIMD[DType.float32, 4](Float32(r * cos(a)), Float32(y), Float32(r * sin(a)), 0)


def main() raises:
    var c = Check()
    var head = Path("assets/audio/head.lhrtf").read_bytes()
    var none = List[UInt8]()

    # ---- against the measurements ----
    var rows = Path("tests/data/head_probe.txt").read_text()
    var total = Float64(0)
    var worst = Float64(0)
    var late = Float64(0)
    var count = 0
    for line in rows.split("\n"):
        if line.byte_length() == 0:
            continue
        var v = List[Float64]()
        for w in line.split(" "):
            v.append(Float64(String(w)))
        var got = _heard(head, Float32(v[0]), Float32(v[1]), Float32(v[2]))
        for ear in range(2):
            var want = List[Float64]()
            for k in range(BANDS):
                want.append(v[4 + ear * BANDS + k])
            var d = _apart(_bands(got, ear), want)
            total += d
            worst = max(worst, d)
        var us = Float64(_first(got, 0) - _first(got, 1)) / RATE * 1e6
        late = max(late, abs(us - v[3]))
        count += 1
    c.ok(count == 20 and total / 40 < 1.5 and worst < 3.0, "20 measured directions, 2 ears: third octaves rms dB mean " + String(total / 40) + ", worst " + String(worst))
    c.ok(late < 40, "time between the ears: worst " + String(late) + " us off")

    # ---- ahead, behind, above and below: the same with panning, apart with the head ----
    var places: List[V] = [V(0, 0, -1, 0), V(0, 0, 1, 0), V(0, 1, 0, 0), V(0, -1, 0, 0)]
    var pan = List[List[Float32]]()
    var ear = List[List[Float64]]()
    for p in places:
        pan.append(_heard(head, p[0], p[1], p[2], False))
        ear.append(_bands(_heard(head, p[0], p[1], p[2]), 0))
    c.ok(_same(pan[0], pan[1]) and _same(pan[0], pan[2]) and _same(pan[0], pan[3]), "panning: ahead, behind, above and below are the same samples")
    var least = Float64(1e9)
    for i in range(4):
        for j in range(i):
            least = min(least, _apart(ear[i], ear[j]))
    c.ok(least > 3.0, "headphones: any two of them are at least " + String(least) + " dB apart (rms over third octaves)")

    # ---- left and right, and a turned head ----
    var w = Float32(0)
    for i in range(40):
        var d = _spread(i, 40)
        var a = _heard(head, d[0], d[1], d[2])
        var b = _heard(head, -d[0], d[1], d[2])
        for k in range(SPAN):
            w = max(w, max(abs(a[2 * k] - b[2 * k + 1]), abs(a[2 * k + 1] - b[2 * k])))
    c.ok(w < 1e-5, "a mirrored source swaps the ears: worst difference " + String(w))
    var side = _heard(head, 1, 0, 0)
    c.ok(_first(side, 0) - _first(side, 1) > 28, "from the right the left ear hears it " + String(_first(side, 0) - _first(side, 1)) + " samples later")
    var t = _mixer(head, _impulse(), True)
    t.set_listener(5.0, 1.0, 2.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0)  # facing +x: world +z is to the right
    _ = t.play_event(0, 5.0, 1.0, 3.0)
    var turned = _render(t, 16)
    w = 0
    for i in range(2 * SPAN):
        w = max(w, abs(turned[2 * AT + i] - side[i]))
    c.ok(w < 1e-5, "a listener that faces +x hears a source on +z from the right: worst difference " + String(w))

    # ---- as loud as before ----
    var on = Float64(0)
    var off = Float64(0)
    for i in range(60):
        var d = _spread(i, 60)
        for e in range(2):
            for db in _bands(_heard(head, d[0], d[1], d[2]), e):
                on += Float64(10) ** (db / 10)
            for db in _bands(_heard(head, d[0], d[1], d[2], False), e):
                off += Float64(10) ** (db / 10)
    var louder = 10 * log10(on / off)
    c.ok(abs(louder) < 1.0, "over 60 directions headphones are " + String(louder) + " dB louder than panning")

    # ---- nothing changes without them ----
    var rng = Rng(9)
    var noise = List[Float32]()
    for _ in range(6000):
        noise.append(rng.range(-0.5, 0.5))
    var outs = List[List[Float32]]()
    for kind in range(5):
        var m = _mixer(none if kind == 0 or kind == 1 else head, noise, kind == 1 or kind >= 3)
        m.set_mono(kind >= 3)
        if kind == 4:
            m.set_headphones(False)
        _ = m.play_event(0, 2.0, 1.0, -1.0)
        outs.append(_render(m, 20))
    c.ok(_same(outs[0], outs[1]), "headphones without a loaded head: the same samples as panning")
    c.ok(_same(outs[0], outs[2]), "a loaded head without headphones: the same samples as panning")
    c.ok(_same(outs[3], outs[4]), "mono output: headphones change nothing")

    # ---- clicks: a 300 Hz tone, whose own largest step is known ----
    var tone = _sine(RATE, 300.0)
    var loudest = Float32(0)
    for i in range(30):
        var d = _spread(i, 30)
        var m = _mixer(head, tone, True)
        _ = m.play_event(0, d[0], d[1], d[2])
        loudest = max(loudest, _step(_render(m, 20), 300))
    var j = _mixer(head, tone, True)
    var id = j.play_event(0, 0.0, 0.0, -1.0).value()
    var jumps = List[Float32]()
    var buf = List[Float32]()
    for i in range(300):
        var d = _spread((i * 37) % 97, 97)
        j.move_voice(id, d[0], d[1], d[2])
        j.render(buf, 128)
        jumps.extend(buf.copy())
    c.ok(_step(jumps, 300) < 2.0 * loudest, "a source that jumps every block: largest step " + String(_step(jumps, 300)) + ", a resting one " + String(loudest))
    var spin = _mixer(head, tone, True)
    _ = spin.play_event(0, 1.0, 0.2, 0.0)
    var spun = List[Float32]()
    for i in range(300):  # 10 turns a second
        var a = Float64(i) * 128 / RATE * 10 * TAU
        spin.set_listener(0, 0, 0, Float32(sin(a)), 0, Float32(-cos(a)), 0, 1, 0)
        spin.render(buf, 128)
        spun.extend(buf.copy())
    c.ok(_step(spun, 300) < 1.5 * loudest, "a head that turns 10 times a second: largest step " + String(_step(spun, 300)))
    var flip = _mixer(head, tone, False)
    _ = flip.play_event(0, 0.6, 0.0, -0.8)
    var flipped = List[Float32]()
    for i in range(100):
        if i % 10 == 5:
            flip.set_headphones(i % 20 == 5)
        flip.render(buf, 128)
        flipped.extend(buf.copy())
    c.ok(_step(flipped, 300) < 2.0 * loudest, "switched on and off while it plays: largest step " + String(_step(flipped, 300)))

    # ---- places with no or an awkward direction ----
    var m = _mixer(head, noise, True)
    var fine = True
    var peak = Float32(0)
    var odd: List[V] = [
        V(0, 0, 0, 0), V(1e-7, 0, 0, 0), V(0, 1, 0, 0), V(0, -1, 0, 0), V(1e6, -1e6, 1e6, 0), V(0.5, 0, 0.5, 0), V(-0.5, 0, 0.5, 0),
        V(0, 0, 1, 0), V(1e-3, -1, 1e-3, 0), V(-1, 0, 0, 0),
    ]
    for round in range(30):
        var at = m.play_event(0, 0, 0, 0).value()
        for p in odd:
            m.move_voice(at, p[0], p[1], p[2])
            if round % 3 == 1:
                m.set_listener(0, 0, 0, 0, 1, 0, 0, 1, 0)  # straight up, along the up vector
            elif round % 3 == 2:
                m.set_listener(0, 0, 0, 0, 0, 0, 0, 1, 0)
            m.render(buf, 1 + (round * 31) % 200)
            for v in buf:
                fine = fine and isfinite(v)
                peak = max(peak, abs(v))
    c.ok(fine and peak < 30.0, "in the listener, straight above, on the seams, looking straight up, blocks of 1 to 200 frames: finite, peak " + String(peak))
    var far = List[Float32]()
    var set = HeadSet(head)
    var bounded = True
    for i in range(20000):
        var d = _spread(i, 20000)
        var delay = set.left_ear(d[0], d[1], d[2], far)
        bounded = bounded and abs(delay) < 34.0
        for v in far:
            bounded = bounded and abs(v) < 4.0
    c.ok(bounded, "20000 directions: every filter and delay in range")

    # ---- the end of a clip ----
    var short = List[Float32](length=AT + 128, fill=0.0)  # its last sample is also a block's last
    short[AT + 127] = 1.0
    var cut = _mixer(head, short, True)
    _ = cut.play_event(0, 1.0, 0.0, 0.0)
    var all = _render(cut, 16)
    w = 0
    for i in range(2 * SPAN):
        w = max(w, abs(all[2 * (AT + 127) + i] - side[i]))
    c.ok(w < 1e-6 and cut.active_voices() == 0, "a clip that ends on its loudest sample is heard whole, then its voice is free")

    # ---- damaged files ----
    var refused = 0
    var cuts = 0
    for n in range(0, len(head), 97):
        cuts += 1
        try:
            _ = HeadSet(List[UInt8](Span(head)[0:n]))
        except:
            refused += 1
    c.ok(refused == cuts, String(cuts) + " cut files are refused")
    var read = 0
    for i in range(400):
        var bad = head.copy()
        for _ in range(1 + i % 5):
            bad[rng.below(28 if i % 2 == 0 else len(bad))] = UInt8(rng.below(256))
        try:
            var s = HeadSet(bad)
            _ = s.left_ear(0.3, -0.5, 0.2, far)
            read += 1
        except:
            pass
    c.ok(read > 100 and read < 399, "400 files with changed bytes: " + String(read) + " read, the others refused")
    var other = head.copy()
    other[8] = 0x44  # 44100 Hz
    other[9] = 0xAC
    var raised = False
    try:
        m.set_head(HeadSet(other))
    except:
        raised = True
    c.ok(raised, "a head measured for another sample rate is refused")

    print("headphones:", String(c.passed) + "/" + String(c.total))
    if c.passed != c.total:
        raise Error("headphones failed")
