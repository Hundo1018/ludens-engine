# tier: integration
"""Occlusion and reverb zones (app/audio_space.mojo, app/mixer.mojo; issue #137 phases 2 and 3), measured against the
model: gain and high-frequency loss behind a wall found by ludens-core's ray query, restored when the wall goes; zone
weights; reverb decay longer for a larger room; nothing changes without zones or occlusion; the mixing cost.
Native == wasm64 is `pixi run -e wasm audio-same` (value 7). Run: `pixi run -e wasm test-spatial-audio`."""
from std.math import sqrt
from std.time import perf_counter_ns

from audio_event import AudioEvent, BUS_SFX
from audio_math import Rng
from audio_space import Occlusion, Reverb, ReverbParams, ReverbZone, lowpass_coefficient, occlusion_amount, occlusion_corner, zone_params
from mixer import Mixer
from collision.world_query import QueryFilter
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from physics.rigid6 import QuatBody6, Inertia3
from physics.solver6 import ContactScene6

comptime RATE = 48000
comptime ALL = QueryFilter(0xFFFFFFFF, -1, False)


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
        else:
            print("  FAIL", label)


def _noise(frames: Int, seed: UInt64) -> List[Float32]:
    """Interleaved stereo white noise, both channels the same, amplitude 0.5."""
    var r = Rng(seed)
    var out = List[Float32]()
    for _ in range(frames):
        var v = r.range(-0.5, 0.5)
        out.append(v)
        out.append(v)
    return out^


def _rms(x: List[Float32], start: Int, end: Int) -> Float64:
    var s = Float64(0)
    for i in range(start, end):
        s += Float64(x[i]) * Float64(x[i])
    return sqrt(s / Float64(end - start))


def _hf(x: List[Float32], start: Int, end: Int) -> Float64:
    """RMS of the first difference of the left channel: a measure of the energy above a few kHz."""
    var s = Float64(0)
    for i in range(start + 1, end):
        var d = Float64(x[2 * i] - x[2 * i - 2])
        s += d * d
    return sqrt(s / Float64(end - start - 1))


def _mixer() raises -> Mixer:
    var m = Mixer(RATE, 7)
    _ = m.add_clip("noise", _noise(RATE * 4, 3))
    var e = AudioEvent("n")
    e.clip_names.append("noise")
    e.bus = BUS_SFX
    e.spatial = True
    e.min_distance = 1.0
    e.max_distance = 100.0
    _ = m.add_event(e^)
    m.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    return m^


def _render(mut m: Mixer, blocks: Int) raises -> List[Float32]:
    var all = List[Float32]()
    var buf = List[Float32]()
    for _ in range(blocks):
        m.render(buf, 128)
        for v in buf:
            all.append(v)
    return all^


def _st(p: Vec3) -> QuatBody6:
    return QuatBody6.at_rest(p, Inertia3.box(1, 1, 1, 1))


def main() raises:
    var c = Check()
    c.ok(abs(occlusion_corner(0.0) - 20000.0) < 1.0 and abs(occlusion_corner(1.0) - 700.0) < 0.1, "corner 20 kHz at 0, 700 Hz at 1; at 0.5: " + String(occlusion_corner(0.5)))
    c.ok(occlusion_amount(0) == 0.0 and occlusion_amount(1) == 0.5 and occlusion_amount(2) == 0.75, "surfaces 0, 1, 2 -> 0, 0.5, 0.75")
    var k = lowpass_coefficient(700.0, RATE)
    c.ok(k > 0.08 and k < 0.09, "low-pass coefficient at 700 Hz, 48 kHz: " + String(k))

    # ---- a wall from ludens-core's ray query ----
    var walled = ContactScene6[QuatBody6]()
    _ = walled.add(_st(Vec3(0, 0, -3, 0)), Vec3(5, 3, 0.1, 0), True)
    var open = ContactScene6[QuatBody6]()
    var hits_wall = len(walled.ray_cast_all(Vec3(0, 0, 0, 0), Vec3(0, 0, -1, 0), 6, ALL))
    var hits_open = len(open.ray_cast_all(Vec3(0, 0, 0, 0), Vec3(0, 0, -1, 0), 6, ALL))
    c.ok(hits_wall == 1 and hits_open == 0, "ray listener -> source: one wall, then none")

    # ---- the same voice clear, behind the wall, clear again ----
    var m = _mixer()
    var id = m.play_event(0, 0.0, 0.0, -6.0).value()
    var out = _render(m, 375)  # 1 s
    var frames = len(out) // 2
    var rms_clear = _rms(out, 2 * (frames // 2), 2 * frames)
    var hf_clear = _hf(out, frames // 2, frames)
    m.set_occlusion(id, occlusion_amount(hits_wall))
    out = _render(m, 375)
    var rms_wall = _rms(out, 2 * (frames // 2), 2 * frames)
    var hf_wall = _hf(out, frames // 2, frames)
    m.set_occlusion(id, occlusion_amount(hits_open))
    out = _render(m, 375)
    var rms_back = _rms(out, 2 * (frames // 2), 2 * frames)
    var hf_back = _hf(out, frames // 2, frames)
    print("   clear: rms", rms_clear, "hf", hf_clear, "| behind one wall: rms", rms_wall, "hf", hf_wall, "| wall gone: rms", rms_back, "hf", hf_back)
    c.ok(rms_wall < 0.75 * rms_clear, "behind the wall the level drops (rms ratio " + String(rms_wall / rms_clear) + ")")
    c.ok(hf_wall / rms_wall < 0.6 * hf_clear / rms_clear, "...and the highs drop more than the level (hf/rms " + String(hf_wall / rms_wall) + " vs " + String(hf_clear / rms_clear) + ")")
    c.ok(abs(rms_back / rms_clear - 1.0) < 0.05 and abs(hf_back / hf_clear - 1.0) < 0.05, "the wall gone: level and highs back within 5 %")

    # ---- reverb zones ----
    var zones = List[ReverbZone]()
    zones.append(ReverbZone(-5.0, -2.0, -5.0, 5.0, 6.0, 5.0, 2.0, 0.85, 0.3, 0.5))
    var inside = zone_params(zones, 0.0, 0.0, 0.0)
    var edge = zone_params(zones, 4.0, 0.0, 0.0)  # 1 m inside a 2 m fade
    var outside = zone_params(zones, 9.0, 0.0, 0.0)
    c.ok(abs(inside.wet - 0.5) < 1e-6 and abs(inside.room - 0.85) < 1e-6, "inside: the zone's wet 0.5, room 0.85")
    c.ok(abs(edge.wet - 0.25) < 1e-6, "1 m into a 2 m fade: wet 0.25, got " + String(edge.wet))
    c.ok(outside.wet == 0.0, "outside every zone: wet 0")
    zones.append(ReverbZone(3.0, -2.0, -5.0, 15.0, 6.0, 5.0, 1.0, 0.3, 0.7, 0.2))
    var both = zone_params(zones, 4.0, 0.0, 0.0)  # weight 0.5 in the first, 1 in the second
    c.ok(abs(both.room - (0.85 * 0.5 + 0.3) / 1.5) < 1e-6, "two zones: room weighted 0.5 : 1, got " + String(both.room))

    # decay: impulse through the reverb alone, time until the tail is 60 dB under its peak
    var decays = List[Float64]()
    for room in [Float32(0.3), Float32(0.85)]:
        var rv = Reverb(RATE)
        rv.set(ReverbParams(room, 0.3, 1.0))
        rv.room = room
        rv.damp = 0.3
        rv.wet = 1.0
        var n = RATE * 6
        var send = List[Float32](length=2 * n, fill=0.0)
        send[0] = 1.0
        send[1] = 1.0
        var o = List[Float32](length=2 * n, fill=0.0)
        rv.process(send, o, n)
        var win = RATE // 100  # 10 ms windows
        var peak = Float64(0)
        var last_loud = 0
        var levels = List[Float64]()
        for w in range(n // win):
            var e = _rms(o, 2 * w * win, 2 * (w + 1) * win)
            levels.append(e)
            peak = max(peak, e)
        for w in range(len(levels)):
            if levels[w] > peak * 0.001:
                last_loud = w
        decays.append(Float64(last_loud) * 0.01)
    print("   reverb decay to -60 dB: room 0.3", decays[0], "s, room 0.85", decays[1], "s")
    c.ok(decays[1] > 2.0 * decays[0], "a larger room decays at least twice as long")

    # no zones and no occlusion: the same bytes as a mixer that never heard of either; outside a zone: the same too
    var a = _mixer()
    var b = _mixer()
    b.set_reverb_zones(zones.copy())
    b.set_listener(40.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    a.set_listener(40.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    _ = a.play_event(0, 40.0, 0.0, -6.0)
    _ = b.play_event(0, 40.0, 0.0, -6.0)
    var oa = _render(a, 200)
    var ob = _render(b, 200)
    var same = len(oa) == len(ob)
    for i in range(len(oa)):
        same = same and oa[i].to_bits() == ob[i].to_bits()
    c.ok(same, "listener outside every zone: output bit-identical to a mixer without zones")
    # walk into the hall with a voice 3 m away: the reverb adds level; the dry part is the same in both
    b.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    a.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    _ = a.play_event(0, 0.0, 0.0, -3.0)
    _ = b.play_event(0, 0.0, 0.0, -3.0)
    var ob2 = _render(b, 375)
    var oa2 = _render(a, 375)
    var wet_ratio = _rms(ob2, len(ob2) // 2, len(ob2)) / _rms(oa2, len(oa2) // 2, len(oa2))
    print("   in the hall (wet 0.5, room 0.85): level", wet_ratio, "times the dry mix")
    c.ok(wet_ratio > 1.05, "inside the hall the reverb adds level")

    # cost: 16 voices, 128-frame blocks
    for mode in range(3):
        var mm = Mixer(RATE, 9)
        _ = mm.add_clip("noise", _noise(RATE * 20, 5))
        var e = AudioEvent("n")
        e.clip_names.append("noise")
        e.bus = BUS_SFX
        e.spatial = True
        _ = mm.add_event(e^)
        mm.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
        if mode == 2:
            mm.set_reverb(ReverbParams(0.7, 0.4, 0.4))
        for i in range(16):
            var v = mm.play_event(0, Float32(i % 5) * 3.0 - 6.0, 0.0, Float32(i % 3) * 4.0 - 8.0).value()
            if mode >= 1:
                mm.set_occlusion(v, 0.5)
        var buf = List[Float32]()
        for _ in range(20):
            mm.render(buf, 128)
        var t0 = perf_counter_ns()
        for _ in range(500):
            mm.render(buf, 128)
        var us = Float64(perf_counter_ns() - t0) / 500.0 / 1000.0
        var names: List[String] = ["16 voices", "16 voices occluded", "16 voices occluded + reverb"]
        print("   mix cost,", names[mode], ":", us, "us per 128-frame block (2667 us of audio)")
    print("spatial_audio:", c.passed, "/", c.total, "checks")
    if c.passed != c.total:
        raise Error("spatial_audio failed")
