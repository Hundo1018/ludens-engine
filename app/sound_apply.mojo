"""A game's `SoundOut` (game/sound_out.mojo) onto the mixer, once per game frame (#321)."""
from app.audio_event import BUS_COUNT
from app.audio_space import ReverbParams, ReverbZone
from app.mixer import Mixer
from game.sound_out import SoundOut


@fieldwise_init
struct DuckWas(Copyable, ImplicitlyCopyable, Movable):
    var source: Int
    var target: Int
    var gain: Float32
    var threshold: Float32
    var attack: Float32
    var release: Float32


struct MixerWas(Movable):
    """What the mixer held before the game first changed it, so that a restart can put it back (`give_back`)."""

    var bus_db: List[Optional[Float32]]
    var bus_mute: List[Optional[Bool]]
    var bus_send: List[Optional[Float32]]
    var ducking: Optional[DuckWas]
    var limiter: Optional[Tuple[Bool, Float32]]  # on, the ceiling as a gain
    var reverb: Optional[ReverbParams]
    var zones: Optional[List[ReverbZone]]
    var music: Optional[Int]  # the track that played (-1: none)

    def __init__(out self):
        self.bus_db = List[Optional[Float32]](length=BUS_COUNT, fill=None)
        self.bus_mute = List[Optional[Bool]](length=BUS_COUNT, fill=None)
        self.bus_send = List[Optional[Float32]](length=BUS_COUNT, fill=None)
        self.ducking = None
        self.limiter = None
        self.reverb = None
        self.zones = None
        self.music = None


def apply_sound(mut m: Mixer, mut out: SoundOut, mut was: MixerWas) raises:
    for b in range(BUS_COUNT):
        if out.bus_db[b]:
            if not was.bus_db[b]:
                was.bus_db[b] = m.bus_db[b]
            m.set_bus_db(b, out.bus_db[b].value())
            out.bus_db[b] = None
        if out.bus_mute[b]:
            if not was.bus_mute[b]:
                was.bus_mute[b] = m.bus_mute[b]
            m.set_bus_mute(b, out.bus_mute[b].value())
            out.bus_mute[b] = None
        if out.bus_send[b]:
            if not was.bus_send[b]:
                was.bus_send[b] = m.reverb_send[b]
            m.set_reverb_send(b, out.bus_send[b].value())
            out.bus_send[b] = None
    if out.ducking:
        if not was.ducking:
            was.ducking = DuckWas(m.duck_source, m.duck_target, m.duck_gain_target, m.duck_threshold, m.duck_attack, m.duck_release)
        var d = out.ducking.value()
        m.set_ducking(d.source, d.target, d.db, d.threshold, d.attack_ms, d.release_ms)
        out.ducking = None
    if out.limiter:
        if not was.limiter:
            was.limiter = (m.limiter_on, m.limiter_ceiling)
        m.set_limiter(out.limiter.value()[0], out.limiter.value()[1])
        out.limiter = None
    if out.zones or out.reverb:
        if not was.reverb:
            was.reverb = m.reverb.target
            was.zones = m.zones.copy()
    if out.zones:
        m.set_reverb_zones(out.zones.take())
    if out.reverb:
        m.set_reverb(out.reverb.value())
        out.reverb = None
    _apply_music(m, out, was)
    for i in range(len(out.streams)):
        ref s = out.streams[i]
        var id = m.stream_id(s.name)
        if not id:
            s.stop = False
            continue
        var k = id.value()
        if s.stop:
            m.stop_stream(k)
            s.stop = False
        if s.waiting:
            m.play_stream(k, s.bus, s.gain, s.loop, s.loop_start)
            s.waiting = False
            s.regain = False
        elif s.regain:
            m.streams[k].gain = s.gain
            s.regain = False
    hear_streams(m, out)


def _apply_music(mut m: Mixer, mut out: SoundOut, mut was: MixerWas) raises:
    if (out.music_asked or out.layers_asked) and not was.music:
        was.music = m.music.current
    if not out.music:
        if out.music_asked:
            m.music.stop()
        elif out.layers_asked and m.music.current >= 0:  # the track the page started
            m.music.request(m.music.current, out.layers)
        out.music_asked = False
        out.layers_asked = False
        return
    if out.music_asked or out.layers_asked:
        var id = m.track_id(out.music.value())
        if id:  # else its .music file is not here yet: asked again next frame
            m.music.request(id.value(), out.layers)
            out.music_asked = False
            out.layers_asked = False


def hear_streams(m: Mixer, mut out: SoundOut):
    """What `SoundOut.playing` answers from here on: the streams that play now."""
    for i in range(len(out.streams)):
        var id = m.stream_id(out.streams[i].name)
        out.streams[i].playing = Bool(id) and m.streams[id.value()].playing


def give_back(mut m: Mixer, mut out: SoundOut, mut was: MixerWas) raises:
    """The game starts over or is replaced by another one: its streams end, its music gives way to the track that played before
    it, and every setting it changed is what it was. A mixer the game never touched is left alone."""
    for s in out.streams:
        var id = m.stream_id(s.name)
        if id:
            m.stop_stream(id.value())
    for b in range(BUS_COUNT):
        if was.bus_db[b]:
            m.set_bus_db(b, was.bus_db[b].value())
        if was.bus_mute[b]:
            m.set_bus_mute(b, was.bus_mute[b].value())
        if was.bus_send[b]:
            m.set_reverb_send(b, was.bus_send[b].value())
    if was.ducking:
        var d = was.ducking.value()
        m.duck_source = d.source
        m.duck_target = d.target
        m.duck_gain_target = d.gain
        m.duck_threshold = d.threshold
        m.duck_attack = d.attack
        m.duck_release = d.release
    if was.limiter:
        m.set_limiter(was.limiter.value()[0])
        m.limiter_ceiling = was.limiter.value()[1]
    if was.reverb:
        m.set_reverb_zones(was.zones.value().copy())
        m.set_reverb(was.reverb.value())
    if was.music:
        if was.music.value() < 0:
            m.music.stop()
        else:
            m.music.request(was.music.value(), List[Bool]())
    out = SoundOut()
    was = MixerWas()
