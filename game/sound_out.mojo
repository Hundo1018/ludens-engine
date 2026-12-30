"""What a game asks of the mixer besides its sound cues (#321): music, streams, bus levels, ducking and reverb.

The host keeps one `SoundOut` and calls `GameMode.sound(out)` after each step; app/sound_apply.mojo then does what was asked.
Files arrive over the network after the game has started, so a track or stream asked for before its file is there waits
for it and starts when it comes.

    def sound(mut self, mut out: SoundOut) raises:
        if self.entered_hall:
            out.play_music("hall")                        # a track of a .music file: changes on the next bar
            out.set_layer(1, False)                       # its second layer is silent until a fight
        if self.fight_began:
            out.set_layer(1, True)
        if self.boss_died:
            out.play_stream("fanfare", gain=0.8)          # fanfare.flac or .mp3
        if out.fresh:                                     # the first frame, and after a restart
            out.set_bus(BUS_MUSIC, -13.0)                 # dB; the player's own volume is multiplied on top
            out.set_reverb(0.7, 0.4, 0.25)

A restart (`GameMode.reset`) or an opened bug report begins with an empty `SoundOut` (`fresh` is True): the game's music and
streams end, and what it changed in the mixer is as it was before.

Bus numbers are app/audio_event.mojo's (`BUS_MUSIC`, `BUS_SFX`, `BUS_AMBIENCE`, `BUS_UI`, `BUS_VOICE`, `BUS_MASTER`)."""
from std.math import isfinite
from app.audio_event import BUS_COUNT, BUS_MASTER, BUS_MUSIC
from app.audio_space import ReverbParams, ReverbZone

comptime MUSIC_LAYERS = 16


@fieldwise_init
struct Ducking(Copyable, ImplicitlyCopyable, Movable):
    """While bus `source` is louder than `threshold` (0 .. 1), bus `target` is `db` lower."""

    var source: Int
    var target: Int
    var db: Float32
    var threshold: Float32
    var attack_ms: Float32
    var release_ms: Float32


struct StreamAsk(Copyable, Movable):
    var name: String
    var bus: Int
    var gain: Float32
    var loop: Bool
    var loop_start: Int
    var waiting: Bool  # play it when its file is there
    var stop: Bool
    var regain: Bool
    var playing: Bool  # written by the host

    def __init__(out self, name: String):
        self.name = name
        self.bus = BUS_MUSIC
        self.gain = 1.0
        self.loop = False
        self.loop_start = 0
        self.waiting = False
        self.stop = False
        self.regain = False
        self.playing = False


def _bus(bus: Int) raises:
    if bus < BUS_MASTER or bus >= BUS_COUNT:
        raise Error("sound: no bus " + String(bus))


def _part(x: Float32, what: String) raises:
    if not (x >= 0 and x <= 1):
        raise Error("sound: " + what + " is 0 .. 1")


struct SoundOut(Movable):
    var music: Optional[String]  # the track the game wants; None: no music of the game's
    var layers: List[Bool]  # which of its layers are heard
    var music_asked: Bool  # the host has not done the latest request yet
    var layers_asked: Bool  # the same for `set_layer`, which without a track of the game's means the one that plays
    var fresh: Bool  # True in the first `sound` of an empty SoundOut: set here what lasts
    var streams: List[StreamAsk]
    # settings asked for since the last frame
    var bus_db: List[Optional[Float32]]
    var bus_mute: List[Optional[Bool]]
    var bus_send: List[Optional[Float32]]
    var ducking: Optional[Ducking]
    var limiter: Optional[Tuple[Bool, Float32]]
    var reverb: Optional[ReverbParams]
    var zones: Optional[List[ReverbZone]]

    def __init__(out self):
        self.music = None
        self.layers = List[Bool](length=MUSIC_LAYERS, fill=True)
        self.music_asked = False
        self.layers_asked = False
        self.fresh = True
        self.streams = List[StreamAsk]()
        self.bus_db = List[Optional[Float32]](length=BUS_COUNT, fill=None)
        self.bus_mute = List[Optional[Bool]](length=BUS_COUNT, fill=None)
        self.bus_send = List[Optional[Float32]](length=BUS_COUNT, fill=None)
        self.ducking = None
        self.limiter = None
        self.reverb = None
        self.zones = None

    # ---- layered music (a .music file) ---------------------------------------------------------------------------

    def play_music(mut self, name: String):
        """Change to track `name` on the next bar (at once when no music plays), all its layers on. Asking for the track
        that is already wanted does nothing."""
        if self.music and self.music.value() == name:
            return
        self.music = name
        for i in range(MUSIC_LAYERS):
            self.layers[i] = True
        self.music_asked = True

    def stop_music(mut self):
        """Stop at once. Fade it first with `set_bus` if that is too hard."""
        self.music = None
        self.music_asked = True

    def set_layer(mut self, layer: Int, on: Bool) raises:
        """Hear or silence one layer (from 0) of the wanted track, on the next bar. A layer the track lacks does nothing."""
        if layer < 0 or layer >= MUSIC_LAYERS:
            raise Error("sound: a music layer is 0 .. " + String(MUSIC_LAYERS - 1) + ", got " + String(layer))
        if self.layers[layer] != on:
            self.layers[layer] = on
            self.layers_asked = True

    # ---- streams (.mp3 / .flac) ------------------------------------------------------------------------------------

    def _ask(mut self, name: String) -> Int:
        for i in range(len(self.streams)):
            if self.streams[i].name == name:
                return i
        self.streams.append(StreamAsk(name))
        return len(self.streams) - 1

    def play_stream(
        mut self, name: String, bus: Int = BUS_MUSIC, gain: Float32 = 1.0, loop: Bool = False, loop_start: Int = 0,
    ) raises:
        """Play `name` from its start (again, if it is playing). `loop_start`: the 48 kHz frame a loop goes back to."""
        _bus(bus)
        if bus == BUS_MASTER:
            raise Error("sound: a stream plays on a bus other than master")
        if not isfinite(gain) or gain < 0 or loop_start < 0:
            raise Error("sound: a stream needs gain >= 0 and loop_start >= 0")
        ref s = self.streams[self._ask(name)]
        s.bus = bus
        s.gain = gain
        s.loop = loop
        s.loop_start = loop_start
        s.waiting = True
        s.stop = False
        s.regain = False

    def stop_stream(mut self, name: String):
        ref s = self.streams[self._ask(name)]
        s.waiting = False
        s.stop = True

    def set_stream_gain(mut self, name: String, gain: Float32) raises:
        """Louder or quieter from the next audio block on; call it every frame for a fade."""
        if not isfinite(gain) or gain < 0:
            raise Error("sound: a stream's gain is >= 0")
        ref s = self.streams[self._ask(name)]
        s.gain = gain
        s.regain = True

    def playing(self, name: String) -> Bool:
        """Whether stream `name` is playing (False once it has ended, while its file is not there, and in the frame that asks for it)."""
        for s in self.streams:
            if s.name == name:
                return s.playing
        return False

    def drop_past(mut self):
        """Forget the streams that were to play once: they belong to frames that are over (a bug report was replayed)."""
        var kept = List[StreamAsk]()
        for s in self.streams:
            if s.loop:
                kept.append(s.copy())
        self.streams = kept^

    # ---- buses -----------------------------------------------------------------------------------------------------

    def set_bus(mut self, bus: Int, db: Float32) raises:
        """The bus's level in dB (0 as recorded). The host starts the music bus at -14 dB."""
        _bus(bus)
        if not isfinite(db) or db > 24:
            raise Error("sound: a bus level is a finite number of dB, at most 24")
        self.bus_db[bus] = db

    def mute_bus(mut self, bus: Int, mute: Bool) raises:
        _bus(bus)
        self.bus_mute[bus] = mute

    def set_ducking(
        mut self, source: Int, target: Int, db: Float32 = -12.0, threshold: Float32 = 0.01, attack_ms: Float32 = 10.0,
        release_ms: Float32 = 250.0,
    ) raises:
        """Lower `target` by `db` while `source` is heard. There is one such rule: this one replaces the host's (voice over
        music, -12 dB). 0 dB turns it off."""
        _bus(source)
        _bus(target)
        if source == target or source == BUS_MASTER or target == BUS_MASTER:
            raise Error("sound: ducking needs two different buses other than master")
        if not isfinite(db) or db > 0 or not (threshold >= 0) or not (attack_ms >= 0) or not (release_ms >= 0):
            raise Error("sound: ducking needs db <= 0 and a threshold, attack and release >= 0")
        self.ducking = Ducking(source, target, db, threshold, attack_ms, release_ms)

    def set_limiter(mut self, on: Bool, ceiling_db: Float32 = 0.0) raises:
        if not isfinite(ceiling_db):
            raise Error("sound: the limiter's ceiling must be finite")
        self.limiter = (on, ceiling_db)

    # ---- reverb ----------------------------------------------------------------------------------------------------

    def set_reverb(mut self, room: Float32, damp: Float32, wet: Float32) raises:
        """One reverb everywhere (docs/spatial-audio.md); zones, when there are any, take its place."""
        _part(room, "the reverb's room")
        _part(damp, "the reverb's damping")
        _part(wet, "the reverb's level")
        self.reverb = ReverbParams(room, damp, wet)

    def set_reverb_zones(mut self, var zones: List[ReverbZone]) raises:
        """Boxes with a reverb of their own, picked by where the camera is; an empty list ends them."""
        for z in zones:
            _part(z.room, "a zone's room")
            _part(z.damp, "a zone's damping")
            _part(z.wet, "a zone's level")
            if not (z.x1 > z.x0 and z.y1 > z.y0 and z.z1 > z.z0) or not (z.fade >= 0):
                raise Error("sound: a reverb zone's second corner is past its first on every axis, and its fade >= 0")
        self.zones = zones^

    def set_reverb_send(mut self, bus: Int, amount: Float32) raises:
        """How much of a bus feeds the reverb, 0 .. 1."""
        _bus(bus)
        _part(amount, "a reverb send")
        self.bus_send[bus] = amount
