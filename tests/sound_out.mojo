# tier: integration
"""What a game asks of the mixer through `SoundOut` (#321, game/sound_out.mojo, app/sound_apply.mojo), as samples: music that
waits for its file and changes on the bar with the right layers, streams, bus levels, and what is refused."""
from harness.runner import Suite
from app.audio_event import BUS_AMBIENCE, BUS_MASTER, BUS_MUSIC, BUS_SFX, BUS_VOICE
from app.audio_space import ReverbZone
from app.mixer import Mixer
from app.music import MusicTrack
from app.sound_apply import apply_sound, silence_game
from game.sound_out import SoundOut

comptime NAN: Float32 = Float32(0.0) / Float32(0.0)
comptime INF: Float32 = Float32(1.0) / Float32(0.0)


def tone(frames: Int, level: Float32) -> List[Float32]:
    """A constant, so a sample says which clip plays at which gain."""
    return List[Float32](length=frames * 2, fill=level)


def heard(mut m: Mixer, frames: Int) raises -> Float32:
    """The last left sample of `frames` rendered ones."""
    var out = List[Float32](length=frames * 2, fill=0)
    m.render(out, frames)
    return out[2 * frames - 2]


def near(a: Float32, b: Float32) -> Bool:
    return abs(a - b) < 1e-4


def test_music(mut s: Suite) raises:
    # 60 bpm, one beat a bar at 48 kHz: a bar is 48000 frames
    var m = Mixer(48000, 1)
    m.set_limiter(False)
    m.set_bus_db(BUS_MUSIC, 0.0)
    var o = SoundOut()
    apply_sound(m, o)
    s.check(near(heard(m, 100), 0.0) and m.music.current == -1, "nothing asked: nothing plays")
    o.play_music("hall")
    apply_sound(m, o)
    s.check(o.music_asked and m.music.current == -1, "the track's file is not there: the request waits")
    var a = m.add_clip("a", tone(96000, 0.1))
    var b = m.add_clip("b", tone(96000, 0.02))
    var c = m.add_clip("c", tone(96000, 0.3))
    var d = m.add_clip("d", tone(96000, 0.05))
    _ = m.music.add_track(MusicTrack(60, 1, [a, b]))
    m.track_names.append("hall")
    _ = m.music.add_track(MusicTrack(60, 1, [c, d]))
    m.track_names.append("fight")
    o.set_layer(1, False)
    apply_sound(m, o)
    s.check(not o.music_asked and near(heard(m, 1000), 0.1), "it starts when the file is there, without the layer turned off")
    o.set_layer(1, True)
    apply_sound(m, o)
    s.check(near(heard(m, 1000), 0.1), "a layer waits for the bar")
    s.check(near(heard(m, 47000), 0.12), "and is heard after it")
    o.play_music("hall")
    s.check(not o.music_asked, "asking for the track that plays does nothing")
    o.play_music("fight")
    o.set_layer(0, False)
    apply_sound(m, o)
    s.check(near(heard(m, 40000), 0.12), "the other track waits for the bar too")
    s.check(near(heard(m, 8000), 0.05), "and comes in with its first layer off from the first sample")
    o.play_music("hall")
    apply_sound(m, o)
    o.play_music("fight")
    apply_sound(m, o)
    s.check(near(heard(m, 48000), 0.35), "changed back before the bar: the track goes on, all layers on")
    o.set_layer(9, False)
    apply_sound(m, o)
    s.check(near(heard(m, 48000), 0.35), "a layer the track has not got changes nothing")
    o.stop_music()
    apply_sound(m, o)
    s.check(near(heard(m, 100), 0.0), "stopped at once")
    o.play_music("nobody")
    for _ in range(100):
        apply_sound(m, o)
    s.check(near(heard(m, 100), 0.0) and o.music_asked, "a track that never comes: silence, no error")
    o.play_music("hall")
    apply_sound(m, o)
    s.check(near(heard(m, 100), 0.12), "the next request counts")
    silence_game(m, o)
    s.check(near(heard(m, 100), 0.0) and not o.music, "a game taken away takes its music along")


def flac() raises -> List[UInt8]:
    with open("tests/data/look_tone.flac", "r") as f:
        return f.read_bytes()


def test_streams(mut s: Suite) raises:
    var m = Mixer(48000, 1)
    m.set_limiter(False)
    m.set_bus_db(BUS_MUSIC, 0.0)
    var o = SoundOut()
    o.play_stream("horn", gain=0.5)
    apply_sound(m, o)
    s.check(not o.playing("horn"), "a stream whose file is not there waits")
    _ = m.add_stream("horn", flac())  # 0.25 s of 0.5
    apply_sound(m, o)
    s.check(o.playing("horn") and near(heard(m, 1000), 0.25), "it starts when the file is there: 0.5 x 0.5")
    o.set_stream_gain("horn", 0.1)
    apply_sound(m, o)
    s.check(near(heard(m, 1000), 0.05), "its gain follows")
    s.check(near(heard(m, 48000), 0.0), "it ends")
    apply_sound(m, o)
    s.check(not o.playing("horn"), "and the game can tell")
    o.play_stream("horn", BUS_AMBIENCE, loop=True)
    apply_sound(m, o)
    _ = heard(m, 48000 * 3)
    apply_sound(m, o)
    s.check(o.playing("horn"), "a loop goes on")
    o.stop_stream("horn")
    apply_sound(m, o)
    s.check(not o.playing("horn") and near(heard(m, 100), 0.0), "until it is stopped")
    o.play_stream("horn")
    o.stop_stream("horn")
    apply_sound(m, o)
    s.check(not o.playing("horn"), "played and stopped in one frame: not heard")
    o.stop_stream("horn")
    o.play_stream("horn")
    apply_sound(m, o)
    s.check(o.playing("horn"), "stopped and played: heard")
    o.stop_stream("never loaded")
    o.set_stream_gain("never loaded", 0.3)
    apply_sound(m, o)
    s.check(True, "a stream nobody loaded: no error")


def bad_request(mut o: SoundOut, k: Int) -> Bool:
    try:
        if k == 0:
            o.set_bus(6, 0.0)
        elif k == 1:
            o.set_bus(BUS_SFX, NAN)
        elif k == 2:
            o.set_ducking(BUS_SFX, BUS_SFX)
        elif k == 3:
            o.set_ducking(BUS_SFX, BUS_MASTER)
        elif k == 4:
            o.set_ducking(BUS_SFX, BUS_MUSIC, 3.0)
        elif k == 5:
            o.set_reverb(1.5, 0.0, 0.0)
        elif k == 6:
            o.set_reverb_zones([ReverbZone(0, 0, 0, 0, 1, 1, 1.0, 0.5, 0.5, 0.5)])
        elif k == 7:
            o.play_stream("x", BUS_MASTER)
        elif k == 8:
            o.play_stream("x", gain=INF)
        elif k == 9:
            o.set_layer(16, True)
        elif k == 10:
            o.set_reverb_send(BUS_SFX, NAN)
        elif k == 11:
            o.set_bus(-1, 0.0)
        elif k == 12:
            o.play_stream("x", loop_start=-1)
        return False
    except:
        return True


def test_buses(mut s: Suite) raises:
    var m = Mixer(48000, 1)
    var before = m.bus_db.copy()
    var o = SoundOut()
    apply_sound(m, o)
    s.check(m.bus_db == before and m.duck_source == BUS_VOICE and m.limiter_on, "nothing asked: the host's own mix")
    m.set_user_volume(BUS_SFX, 0.5)
    o.set_bus(BUS_SFX, -20.0)
    o.mute_bus(BUS_AMBIENCE, True)
    o.set_ducking(BUS_SFX, BUS_MUSIC, -6.0)
    o.set_limiter(False)
    o.set_reverb(0.9, 0.1, 0.5)
    o.set_reverb_send(BUS_MUSIC, 0.25)
    apply_sound(m, o)
    s.check(near(m.bus_gain[BUS_SFX], 0.1) and near(m.user_gain[BUS_SFX], 0.5), "-20 dB is a tenth, the player's half is kept")
    s.check(m.bus_gain[BUS_AMBIENCE] == 0.0 and m.duck_source == BUS_SFX and not m.limiter_on, "mute, ducking and limiter")
    s.check(m.reverb_send[BUS_MUSIC] == 0.25, "the reverb send")
    m.set_bus_db(BUS_SFX, -3.0)
    apply_sound(m, o)
    s.check(m.bus_db[BUS_SFX] == -3.0, "a setting is done once: the page's later one stands")
    o.set_reverb_zones([ReverbZone(0, 0, 0, 10, 10, 10, 1.0, 0.5, 0.5, 0.5)])
    apply_sound(m, o)
    s.eqi(len(m.zones), 1, "a reverb zone")
    o.set_reverb_zones(List[ReverbZone]())
    apply_sound(m, o)
    s.eqi(len(m.zones), 0, "and none again")

    for k in range(13):
        s.check(bad_request(o, k), "bad request " + String(k) + " is refused")
    apply_sound(m, o)
    s.eqi(len(o.streams), 0, "and no stream is left waiting by it")


def main() raises:
    var s = Suite("sound_out")
    test_music(s)
    test_streams(s)
    test_buses(s)
    s.finish()
