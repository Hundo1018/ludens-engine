"""A game's `SoundOut` (game/sound_out.mojo) onto the mixer, once per game frame (#321)."""
from app.audio_event import BUS_COUNT
from app.mixer import Mixer
from game.sound_out import SoundOut


def apply_sound(mut m: Mixer, mut out: SoundOut) raises:
    for b in range(BUS_COUNT):
        if out.bus_db[b]:
            m.set_bus_db(b, out.bus_db[b].value())
            out.bus_db[b] = None
        if out.bus_mute[b]:
            m.set_bus_mute(b, out.bus_mute[b].value())
            out.bus_mute[b] = None
        if out.bus_send[b]:
            m.set_reverb_send(b, out.bus_send[b].value())
            out.bus_send[b] = None
    if out.ducking:
        var d = out.ducking.value()
        m.set_ducking(d.source, d.target, d.db, d.threshold, d.attack_ms, d.release_ms)
        out.ducking = None
    if out.limiter:
        m.set_limiter(out.limiter.value()[0], out.limiter.value()[1])
        out.limiter = None
    if out.zones:
        m.set_reverb_zones(out.zones.take())
    if out.reverb:
        m.set_reverb(out.reverb.value())
        out.reverb = None
    if out.music_asked:
        if not out.music:
            m.music.stop()
            out.music_asked = False
        else:
            var id = m.track_id(out.music.value())
            if id:  # else its .music file is not here yet: asked again next frame
                m.music.request(id.value(), out.layers)
                out.music_asked = False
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


def hear_streams(m: Mixer, mut out: SoundOut):
    """What `SoundOut.playing` answers from here on: the streams that play now."""
    for i in range(len(out.streams)):
        var id = m.stream_id(out.streams[i].name)
        out.streams[i].playing = Bool(id) and m.streams[id.value()].playing


def silence_game(mut m: Mixer, mut out: SoundOut):
    """The game is replaced by another one (a bug report was opened): its music and streams end."""
    m.music.stop()
    for i in range(len(m.streams)):
        m.streams[i].stop()
    out = SoundOut()
