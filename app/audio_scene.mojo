"""A fixed audio scene for the native / wasm64 byte comparison and the mixing-cost benchmark (ludens-engine #120).

Clips are made from integer arithmetic and an integer `Rng`, no sin / cos, so the input is the same on every platform.
`parity_values` runs six scripted renders and folds every output sample into a `ParityStream`; `bench_blocks` renders blocks
with `voices` voices playing, the number the cost report varies."""
from audio_event import AudioEvent, BUS_MASTER, BUS_MUSIC, BUS_SFX, BUS_UI, BUS_VOICE
from audio_math import Rng
from audio_space import ReverbZone, occlusion_amount
from hrtf import HeadSet
from mixer import Mixer
from music import MusicTrack
from ui.testing import STREAM_VALUES, ParityStream

comptime SCENE_RATE = 48000
comptime SCENE_BLOCK = 128
comptime PARITY_VALUES = 8 * STREAM_VALUES + 2


def _saw(frames: Int, period: Int, amp: Float32) -> List[Float32]:
    var out = List[Float32](capacity=2 * frames)
    for i in range(frames):
        var s = (Float32(i % period) / Float32(period) * 2.0 - 1.0) * amp
        out.append(s)
        out.append(s * 0.5)
    return out^


def _noise(frames: Int, seed: UInt64, amp: Float32) -> List[Float32]:
    var r = Rng(seed)
    var out = List[Float32](capacity=2 * frames)
    for _ in range(frames):
        out.append(r.range(-1.0, 1.0) * amp)
        out.append(r.range(-1.0, 1.0) * amp)
    return out^


def _event(name: String, clips: List[String], bus: Int, spatial: Bool) -> AudioEvent:
    var e = AudioEvent(name)
    for c in clips:
        e.clip_names.append(c)
    e.bus = bus
    e.spatial = spatial
    return e^


def build_mixer(seed: UInt64) raises -> Mixer:
    var m = Mixer(SCENE_RATE, seed)
    _ = m.add_clip("saw", _saw(9000, 109, 0.6))
    _ = m.add_clip("saw_low", _saw(12000, 211, 0.5))
    _ = m.add_clip("noise", _noise(6000, 5, 0.5))
    _ = m.add_clip("line", _saw(30000, 157, 0.4))
    _ = m.add_clip("m_bass_a", _saw(192000, 401, 0.3))
    _ = m.add_clip("m_lead_a", _saw(192000, 97, 0.15))
    _ = m.add_clip("m_bass_b", _saw(192000, 503, 0.3))
    var hit_clips = List[String]()
    hit_clips.append("saw")
    hit_clips.append("saw_low")
    hit_clips.append("noise")
    var hit = _event("hit", hit_clips, BUS_SFX, True)
    hit.pitch_lo = 0.85
    hit.pitch_hi = 1.2
    hit.volume_lo_db = -9.0
    hit.volume_hi_db = -1.0
    hit.limit = 6
    hit.priority = 2
    hit.min_distance = 2.0
    hit.max_distance = 80.0
    _ = m.add_event(hit^)
    var ui_clips = List[String]()
    ui_clips.append("saw_low")
    _ = m.add_event(_event("ui", ui_clips, BUS_UI, False))
    var line_clips = List[String]()
    line_clips.append("line")
    _ = m.add_event(_event("line", line_clips, BUS_VOICE, False))
    var a = List[Int]()
    a.append(m.clip_id("m_bass_a").value())
    a.append(m.clip_id("m_lead_a").value())
    var b = List[Int]()
    b.append(m.clip_id("m_bass_b").value())
    b.append(m.clip_id("m_lead_a").value())
    _ = m.music.add_track(MusicTrack(120.0, 4, a^))
    _ = m.music.add_track(MusicTrack(120.0, 4, b^))
    m.set_bus_db(BUS_MUSIC, -9.0)
    return m^


def parity_values() raises -> List[UInt64]:
    """[all (stream), 3D only (stream), music + ducking only (stream), voices at the end, plays dropped, momentary LUFS
    (stream of one value), occlusion and reverb zones (stream), master limiter output (stream), limiter lowest gain (stream
    of one value), headphones (stream)]: PARITY_VALUES u64. The samples are presentation output
    (`ParityStream`: bit for bit or within scripts/parity_tol.py's tolerance); the voice and drop counts are exact."""
    var out = List[UInt64]()
    # 1. everything: events, positioned voices that move, the sidechain, a bar-quantized track change, a layer change
    var m = build_mixer(11)
    m.music.start(0)
    var h = ParityStream()
    var pos = Rng(3)
    var buf = List[Float32]()
    var hit = m.event_id("hit").value()
    var ui = m.event_id("ui").value()
    var line = m.event_id("line").value()
    var last_hit = Optional[Int]()
    for block in range(1500):
        var t = Float32(block) / 1500.0
        m.set_listener(-10.0 + 20.0 * t, 0.0, 5.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
        if block % 40 == 0:
            last_hit = m.play_event(hit, pos.range(-30.0, 30.0), pos.range(0.0, 3.0), pos.range(-30.0, 30.0), 0.0, False, pos.range(-40.0, 40.0), 0.0, pos.range(-40.0, 40.0))
        if block % 5 == 0 and last_hit is not None:
            m.move_voice(last_hit.value(), -20.0 + 40.0 * t, 1.0, -8.0, 30.0, 0.0, 0.0)
        if block % 211 == 0:
            _ = m.play_event(ui)
        if block == 100:
            _ = m.play_event(line)
        if block == 300:
            m.music.request_track(1)
        if block == 700:
            m.music.request_layer(1, False)
        m.render(buf, SCENE_BLOCK)
        h.add_all(buf)
    h.emit(out)
    var voices_end = m.active_voices()
    var dropped = m.dropped
    var lufs = m.meter.momentary()
    # 2. 3D only: six voices at fixed positions around the listener, constant for 40 blocks
    var s = build_mixer(12)
    s.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    for i in range(6):
        _ = s.play_event(hit, Float32(i) * 7.0 - 15.0, 0.0, Float32(i % 3) * 6.0 - 6.0)
    var h3 = ParityStream()
    for _ in range(40):
        s.render(buf, SCENE_BLOCK)
        h3.add_all(buf)
    h3.emit(out)
    # 3. music with a track change and the sidechain, no events but one line, blocks of 100 frames (boundary inside a block)
    var d = build_mixer(13)
    d.music.start(0)
    var hd = ParityStream()
    var nblocks = 2200
    for block in range(nblocks):
        if block == 10:
            _ = d.play_event(line)
            d.music.request_track(1)
        d.render(buf, 100)
        hd.add_all(buf)
    hd.emit(out)
    out.append(UInt64(voices_end))
    out.append(UInt64(dropped))
    var loud = ParityStream()
    loud.add64(Float64(lufs))
    loud.emit(out)
    # 7. occlusion and reverb zones (#137): the listener walks through a hall zone; a voice goes behind walls and out
    var o = build_mixer(14)
    var zones = List[ReverbZone]()
    zones.append(ReverbZone(-5.0, -2.0, -5.0, 5.0, 6.0, 5.0, 2.0, 0.85, 0.3, 0.5))
    zones.append(ReverbZone(3.0, -2.0, -5.0, 15.0, 6.0, 5.0, 1.0, 0.3, 0.7, 0.2))
    o.set_reverb_zones(zones^)
    var ho = ParityStream()
    var held = Optional[Int]()
    for block in range(900):
        var t = Float32(block) / 900.0
        o.set_listener(-12.0 + 30.0 * t, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
        if block % 60 == 0:
            held = o.play_event(hit, 4.0, 0.0, -6.0)
        if case .some(voice) = held:
            o.set_occlusion(voice, occlusion_amount((block // 150) % 3))
        o.render(buf, SCENE_BLOCK)
        ho.add_all(buf)
    ho.emit(out)
    # 8. the master limiter (#324): master at +18 dB so the mix goes far over 0 dBFS, hits every 7 blocks
    var lm = build_mixer(21)
    lm.set_bus_db(BUS_MASTER, 18.0)
    lm.set_limiter(True, -1.0, 50.0)
    var hl = ParityStream()
    for block in range(600):
        if block % 7 == 0:
            _ = lm.play_event(hit, 1.0, 0.0, -2.0)
        lm.render(buf, SCENE_BLOCK)
        hl.add_all(buf)
    hl.emit(out)
    # 9. the limiter's lowest gain (stream of one value)
    var lg = ParityStream()
    lg.add(lm.limiter_min_gain())
    lg.emit(out)
    # 10. headphones (#137): voices at rest and moving, a turning listener, switched off and on while they play
    var p = build_mixer(31)
    p.set_head(made_up_head())
    p.set_headphones(True)
    var hp = ParityStream()
    var near = Optional[Int]()
    for block in range(600):
        var t = Float32(block) / 600.0
        p.set_listener(0.0, 0.0, 0.0, 2.0 * t - 1.0, 0.2, -1.0 + t, 0.0, 1.0, 0.0)
        if block % 50 == 0:
            near = p.play_event(hit, 3.0 - 6.0 * t, 1.0 - 3.0 * t, 2.0)
        if block % 3 == 0 and near:
            p.move_voice(near.value(), 5.0 * t, 2.0 - 4.0 * t, -3.0 + 6.0 * t)
        if block == 220 or block == 260:
            p.set_headphones(block == 260)
        p.render(buf, SCENE_BLOCK)
        hp.add_all(buf)
    hp.emit(out)
    return out^


def made_up_head() raises -> HeadSet:
    """A head of the shipped one's size (17 x 17 directions of 64 samples) with filters from an integer `Rng`: this module reads no files."""
    var b: List[UInt8] = [76, 72, 82, 84, 1, 0, 0, 0, 0x80, 0xBB, 0, 0, 17, 0, 0, 0, 64, 0, 0, 0, 0, 0, 0, 0x38]  # 48000 Hz, scale 2^-15
    var r = Rng(41)
    for _ in range(17 * 17):
        var d = r.below(15360) - 7680  # within 30 samples
        b.append(UInt8(d & 255))
        b.append(UInt8((d >> 8) & 255))
        for t in range(64):
            var v = (r.below(40000) - 20000) // (1 + t)
            b.append(UInt8(v & 255))
            b.append(UInt8((v >> 8) & 255))
    return HeadSet(b)


def bench_blocks(voices: Int, spatial: Bool, blocks: Int, headphones: Bool = False) raises -> Mixer:
    """A mixer with `voices` voices of the long music clip playing (spatial or not, through a head or not); rendering is the caller's."""
    var m = Mixer(SCENE_RATE, 1)
    if headphones:
        m.set_head(made_up_head())
        m.set_headphones(True)
    _ = m.add_clip("long", _saw(SCENE_RATE * 20, 211, 0.1))
    var names = List[String]()
    names.append("long")
    _ = m.add_event(_event("v", names, BUS_SFX, spatial))
    m.set_listener(0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 1.0, 0.0)
    for i in range(voices):
        _ = m.play_event(0, Float32(i % 7) * 4.0 - 12.0, 0.0, Float32(i % 5) * 3.0 - 6.0)
    return m^
