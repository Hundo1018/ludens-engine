"""The game's mixer: events, voices, buses with sidechain ducking, music, 3D voices and a loudness meter (ludens-engine #120).

    play_event -> voice (clip, rate, gain; a miniaudio `Spatializer` when positioned) -> bus -> master -> LUFS meter

Everything on the render path uses + - * / and comparisons on Float32 / integers, plus miniaudio's spatializer, which is C
code that runs unchanged in the wasm module, so native and wasm64 give the same bytes (`pixi run -e wasm audio-same`).

Events: an event names several clips; each play draws, in this order, the clip, the pitch and the volume from a seeded
`Rng` (all three even when a range is a single value), so a replay with the same seed and the same calls sounds the same.
When an event is at its concurrency limit the oldest voice of that event is replaced if the new play has an equal or
higher priority, otherwise the new play is dropped. When all `MAX_VOICES` are busy the lowest-priority, oldest voice is
replaced under the same rule.

Buses: Master, Music, Sfx, Ambience, Ui, Voice, each with a volume in dB and a mute. One sidechain: while the source
bus (Voice) is louder than a threshold, the target bus (Music) is pulled down by `duck_db`; attack and release are
one-pole filters per sample (5 ms level detector, attack and release on the gain), so the result does not depend on how the output is cut into blocks.

3D: a positioned voice runs through its own `Spatializer` (inverse attenuation between `min_distance` and
`max_distance`, panning from the source's direction in the listener's frame). The listener is set from the camera each
frame. miniaudio smooths a gain change over the first block after it, so a voice that moves every block is not at its
exact gain until it stops (see tests/audio_mixer.mojo).

Occlusion and reverb zones (#137, app/audio_space.mojo): `set_occlusion(voice, amount)` ducks and low-passes one
voice; `set_reverb_zones` gives the listener's position a reverb that the Sfx, Ambience and Voice buses feed. With no
occlusion set and no zone around the listener, both are skipped and the output is the same as without them.

Master limiter (#324): after the master gain, a peak limiter keeps every output sample at or below a ceiling
(default 0 dBFS, so only samples that would clip are touched; on by default). A game that wants headroom for lossy
encoders or inter-sample peaks sets a lower one (-1 dBFS is EBU R 128's true-peak limit). Instant attack, no look-ahead: when a sample's
louder channel is above the ceiling the gain drops at once to ceiling / peak, then returns towards 1 with a one-pole
release (default 100 ms, the same filter form as the ducking). Both channels share the gain, so the stereo image does
not move. While nothing goes over the ceiling the gain is exactly 1 and the output is bit-identical to a mixer without
it. `limiter_gain()` / `limiter_min_gain()` (and `limiter_reduction_db()` / `limiter_max_reduction_db()`) read the gain reduction; `set_limiter(False)` turns
it off.

Headphones (#137, app/hrtf.mojo): `set_headphones(True)` with a measured head loaded (`set_head`) replaces the panning of
the positioned voices by that head's filters, so that ahead, behind, above and below sound different. Distance,
Doppler shift, occlusion and the buses are as without. Mono output turns it off, since the sum of the two ears would only colour the sound."""
from std.math import log10, sqrt
from std.memory import ArcPointer

from audio_stream import AudioStream
from audio_event import AudioEvent, BUS_AMBIENCE, BUS_COUNT, BUS_MASTER, BUS_MUSIC, BUS_SFX, BUS_VOICE
from audio_space import Occlusion, Reverb, ReverbParams, ReverbZone, zone_params
from audio_math import Rng, db_to_gain
from hrtf import Ears, Facing, HeadSet
from loudness import LoudnessMeter
from miniaudio import MaLib
from miniaudio.sound import AttenuationModel
from miniaudio.spatializer import Spatializer, SpatializerListener
from music import Music

comptime MAX_VOICES = 24
comptime MIXER_CHANNELS: UInt32 = 2
comptime SPEED_OF_SOUND: Float32 = 343.3  # m/s, miniaudio's default for the listener


struct Voice(Copyable, Movable):
    var active: Bool
    var id: Int  # the play count when it started; the handle `play_event` returns
    var clip: Int
    var event: Int
    var bus: Int
    var pos: Int  # read position in 1/65536 frames
    var step: Int  # 65536 * playback rate
    var gain: Float32
    var priority: Int
    var spatial: Bool
    var x: Float32
    var y: Float32
    var z: Float32
    var vx: Float32  # m/s; the playback rate follows the Doppler shift of the velocity toward the listener
    var vy: Float32
    var vz: Float32

    def __init__(out self):
        self.active = False
        self.id = 0
        self.clip = 0
        self.event = -1
        self.bus = BUS_SFX
        self.pos = 0
        self.step = 65536
        self.gain = 1.0
        self.priority = 0
        self.spatial = False
        self.x = 0.0
        self.y = 0.0
        self.z = 0.0
        self.vx = 0.0
        self.vy = 0.0
        self.vz = 0.0


struct Mixer(Movable):
    var lib: ArcPointer[MaLib]
    var rate: Int
    var clips: List[List[Float32]]  # interleaved stereo at `rate`
    var clip_names: List[String]
    var events: List[AudioEvent]
    var event_clips: List[List[Int]]
    var waiting: List[AudioEvent]  # events whose clips are not all registered yet (`add_event_later`, #390)
    var voices: List[Voice]
    var spats: List[Spatializer]  # one per voice slot; valid while the slot's voice is spatial
    var listener: SpatializerListener
    var listener_x: Float32
    var listener_y: Float32
    var listener_z: Float32
    var rng: Rng
    var plays: Int
    var dropped: Int
    var bus_db: List[Float32]
    var bus_mute: List[Bool]
    var bus_gain: List[Float32]  # linear, from bus_db and bus_mute
    var user_gain: List[Float32]  # the player's volume per bus (game/access.mojo): 1.0 leaves the game's setting alone
    var mono: Bool  # the player's mono output: left and right of the final mix both become their mean
    var duck_source: Int
    var duck_target: Int
    var duck_gain_target: Float32
    var duck_threshold: Float32
    var duck_attack: Float32  # per-sample filter coefficients of the target gain
    var duck_release: Float32
    var duck_follow: Float32  # per-sample coefficient of the level detector (5 ms)
    var duck_env: Float32
    var duck_now: Float32  # current ducking gain on the target bus, 1.0 = none
    var music: Music
    var track_names: List[String]  # the name of each music track, by id
    var meter: LoudnessMeter
    var scratch: List[List[Float32]]  # one stereo buffer per bus
    var streams: List[AudioStream]  # compressed music and ambience, decoded per block (#142)
    var occl: List[Occlusion]  # one per voice slot (#137)
    var head: Optional[HeadSet]  # a measured head (#137), if its file was loaded
    var headphones: Bool  # the player listens with headphones
    var ears: List[Ears]  # one per voice slot
    var facing: Facing  # the listener's axes
    var reverb: Reverb
    var zones: List[ReverbZone]
    var reverb_send: List[Float32]  # per bus: how much of the bus feeds the reverb (Sfx, Ambience, Voice: 1)
    var send_buf: List[Float32]
    var reverb_out: List[Float32]
    var limiter_on: Bool  # #324: peak limiter after the master gain
    var limiter_ceiling: Float32  # linear
    var limiter_release: Float32  # per-sample one-pole coefficient back towards gain 1
    var limiter_now: Float32  # current gain, 1 = no reduction
    var limiter_min: Float32  # lowest gain since `reset_limiter_stats`

    def __init__(out self, rate: Int, seed: UInt64) raises:
        self.lib = ArcPointer(MaLib.default())
        self.rate = rate
        self.clips = List[List[Float32]]()
        self.clip_names = List[String]()
        self.events = List[AudioEvent]()
        self.event_clips = List[List[Int]]()
        self.waiting = List[AudioEvent]()
        self.voices = List[Voice]()
        self.spats = List[Spatializer]()
        for _ in range(MAX_VOICES):
            self.voices.append(Voice())
            self.spats.append(Spatializer.create(self.lib, channels_in=1, channels_out=MIXER_CHANNELS))
        self.listener = SpatializerListener.create(self.lib, channels_out=MIXER_CHANNELS)
        self.listener_x = 0.0
        self.listener_y = 0.0
        self.listener_z = 0.0
        self.rng = Rng(seed)
        self.plays = 0
        self.dropped = 0
        self.bus_db = List[Float32]()
        self.bus_mute = List[Bool]()
        self.bus_gain = List[Float32]()
        self.user_gain = List[Float32]()
        self.mono = False
        self.scratch = List[List[Float32]]()
        for _ in range(BUS_COUNT):
            self.bus_db.append(0.0)
            self.bus_mute.append(False)
            self.bus_gain.append(1.0)
            self.user_gain.append(1.0)
            self.scratch.append(List[Float32]())
        self.duck_source = BUS_VOICE
        self.duck_target = BUS_MUSIC
        self.duck_gain_target = db_to_gain(-12.0)
        self.duck_threshold = 0.01
        self.duck_attack = 0.0
        self.duck_release = 0.0
        self.duck_follow = 0.0
        self.duck_env = 0.0
        self.duck_now = 1.0
        self.music = Music(rate)
        self.track_names = List[String]()
        self.meter = LoudnessMeter()
        self.streams = List[AudioStream]()
        self.occl = List[Occlusion]()
        for _ in range(MAX_VOICES):
            self.occl.append(Occlusion())
        self.head = None
        self.headphones = False
        self.ears = List[Ears]()
        for _ in range(MAX_VOICES):
            self.ears.append(Ears())
        self.facing = Facing()
        self.reverb = Reverb(rate)
        self.zones = List[ReverbZone]()
        self.reverb_send = List[Float32](length=BUS_COUNT, fill=0.0)
        self.reverb_send[BUS_SFX] = 1.0
        self.reverb_send[BUS_AMBIENCE] = 1.0
        self.reverb_send[BUS_VOICE] = 1.0
        self.send_buf = List[Float32]()
        self.reverb_out = List[Float32]()
        self.limiter_on = True
        self.limiter_ceiling = 1.0
        self.limiter_release = 0.0
        self.limiter_now = 1.0
        self.limiter_min = 1.0
        self.set_ducking(BUS_VOICE, BUS_MUSIC, -12.0, 0.01, 10.0, 250.0)
        self.set_limiter(True)

    def __init__(out self, *, deinit move: Self):
        self.lib = move.lib^
        self.rate = move.rate
        self.clips = move.clips^
        self.clip_names = move.clip_names^
        self.events = move.events^
        self.event_clips = move.event_clips^
        self.waiting = move.waiting^
        self.voices = move.voices^
        self.spats = move.spats^
        self.listener = move.listener^
        self.listener_x = move.listener_x
        self.listener_y = move.listener_y
        self.listener_z = move.listener_z
        self.rng = move.rng^
        self.plays = move.plays
        self.dropped = move.dropped
        self.bus_db = move.bus_db^
        self.bus_mute = move.bus_mute^
        self.bus_gain = move.bus_gain^
        self.user_gain = move.user_gain^
        self.mono = move.mono
        self.duck_source = move.duck_source
        self.duck_target = move.duck_target
        self.duck_gain_target = move.duck_gain_target
        self.duck_threshold = move.duck_threshold
        self.duck_attack = move.duck_attack
        self.duck_release = move.duck_release
        self.duck_follow = move.duck_follow
        self.duck_env = move.duck_env
        self.duck_now = move.duck_now
        self.music = move.music^
        self.track_names = move.track_names^
        self.meter = move.meter^
        self.scratch = move.scratch^
        self.streams = move.streams^
        self.occl = move.occl^
        self.head = move.head^
        self.headphones = move.headphones
        self.ears = move.ears^
        self.facing = move.facing
        self.reverb = move.reverb^
        self.zones = move.zones^
        self.reverb_send = move.reverb_send^
        self.send_buf = move.send_buf^
        self.reverb_out = move.reverb_out^
        self.limiter_on = move.limiter_on
        self.limiter_ceiling = move.limiter_ceiling
        self.limiter_release = move.limiter_release
        self.limiter_now = move.limiter_now
        self.limiter_min = move.limiter_min

    # ---- assets -------------------------------------------------------------------------------------------------

    def add_clip(mut self, name: String, var stereo: List[Float32]) raises -> Int:
        """Register interleaved stereo f32 frames at the mixer's rate; returns the clip id."""
        if len(stereo) == 0 or len(stereo) % 2 != 0:
            raise Error("clip `" + name + "` must be a non-empty whole number of stereo frames")
        self.clips.append(stereo^)
        self.clip_names.append(name)
        var id = len(self.clips) - 1
        self._admit_waiting()
        return id

    def add_clip_mono(mut self, name: String, mono: List[Float32]) raises -> Int:
        var stereo = List[Float32](capacity=2 * len(mono))
        for s in mono:
            stereo.append(s)
            stereo.append(s)
        return self.add_clip(name, stereo^)

    def add_stream(mut self, name: String, var data: List[UInt8]) raises -> Int:
        """Register a whole MP3 or FLAC file to stream (app/audio_stream.mojo); returns the stream id. Nothing plays
        until `play_stream`."""
        self.streams.append(AudioStream(self.lib, name, data^, self.rate))
        return len(self.streams) - 1

    def stream_id(self, name: String) -> Optional[Int]:
        for i in range(len(self.streams)):
            if self.streams[i].name == name:
                return i
        return None

    def play_stream(mut self, id: Int, bus: Int = BUS_MUSIC, gain: Float32 = 1.0, loop: Bool = False, loop_start: Int = 0) raises:
        """Start stream `id` from its first frame on `bus`; `loop_start` is the output-rate frame a loop goes back to."""
        if id < 0 or id >= len(self.streams):
            raise Error("no audio stream " + String(id))
        if bus <= BUS_MASTER or bus >= BUS_COUNT:
            raise Error("audio stream bus must be a bus other than master")
        self.streams[id].play(bus, gain, loop, loop_start)

    def stop_stream(mut self, id: Int):
        if id >= 0 and id < len(self.streams):
            self.streams[id].stop()
    def clip_bytes(self) -> Int:
        """Bytes of every registered clip (interleaved stereo f32)."""
        var n = 0
        for c in self.clips:
            n += len(c) * 4
        return n

    def clip_id(self, name: String) -> Optional[Int]:
        for i in range(len(self.clip_names)):
            if self.clip_names[i] == name:
                return i
        return None

    def add_event(mut self, var event: AudioEvent) raises -> Int:
        """Register an event; every clip name it uses must already be registered."""
        var ids = List[Int]()
        for n in event.clip_names:
            guard case .some(c) = self.clip_id(n) else:
                raise Error("event `" + event.name + "`: unknown clip `" + n + "`")
            ids.append(c)
        self.events.append(event^)
        self.event_clips.append(ids^)
        return len(self.events) - 1

    def add_event_later(mut self, var event: AudioEvent) raises -> Optional[Int]:
        """Register an event now if every clip it names is registered (returns its id, like `add_event`), else keep it
        waiting and return None: it is registered, in the order it came, by the `add_clip` that brings its last clip (#390:
        a game's events are known when it starts, its clip files arrive later). `waiting_text` names what is missing."""
        if self._missing(event) is not None:
            self.waiting.append(event^)
            return None
        return self.add_event(event^)

    def _missing(self, event: AudioEvent) -> Optional[Int]:
        """The index in `event.clip_names` of the first clip not registered, None when all are."""
        for i in range(len(event.clip_names)):
            if self.clip_id(event.clip_names[i]) is None:
                return i
        return None

    def _admit_waiting(mut self) raises:
        if len(self.waiting) == 0:
            return
        var still = List[AudioEvent]()
        for ev in self.waiting:
            if self._missing(ev) is not None:
                still.append(ev.copy())
            else:
                _ = self.add_event(ev.copy())
        self.waiting = still^

    def is_waiting(self, name: String) -> Bool:
        for ev in self.waiting:
            if ev.name == name:
                return True
        return False

    def waiting_text(self) -> String:
        """One line per waiting event: `<event>: <missing clip> <missing clip> ...`; empty when none waits."""
        var out = String()
        for ev in self.waiting:
            out += ev.name + ":"
            for n in ev.clip_names:
                if self.clip_id(n) is None:
                    out += " " + n
            out += "\n"
        return out

    def track_id(self, name: String) -> Optional[Int]:
        for i in range(len(self.track_names)):
            if self.track_names[i] == name:
                return i
        return None

    def event_id(self, name: String) -> Optional[Int]:
        for i in range(len(self.events)):
            if self.events[i].name == name:
                return i
        return None

    # ---- buses --------------------------------------------------------------------------------------------------

    def set_bus_db(mut self, bus: Int, db: Float32):
        self.bus_db[bus] = db
        self._bus_changed(bus)

    def set_bus_mute(mut self, bus: Int, mute: Bool):
        self.bus_mute[bus] = mute
        self._bus_changed(bus)

    def set_user_volume(mut self, bus: Int, gain: Float32):
        """The player's volume for a bus as an amplitude factor, 0 .. 1 (`Access.volume_gain`). It multiplies what `set_bus_db` and
        `set_bus_mute` set, so a game's own mix (music at -14 dB) is kept and the player scales it."""
        self.user_gain[bus] = 0.0 if gain < 0.0 else (1.0 if gain > 1.0 else gain)

    def set_mono(mut self, on: Bool):
        self.mono = on

    def _bus_changed(mut self, bus: Int):
        self.bus_gain[bus] = 0.0 if self.bus_mute[bus] else db_to_gain(self.bus_db[bus])

    def set_ducking(mut self, source: Int, target: Int, duck_db: Float32, threshold: Float32, attack_ms: Float32, release_ms: Float32):
        """While `source`'s level (per-sample peak of L and R, smoothed with a 5 ms time constant) is above `threshold`,
        `target` is attenuated by `duck_db` (negative); its gain approaches the new value with `attack_ms` going down and
        `release_ms` coming back (one-pole time constants)."""
        self.duck_source = source
        self.duck_target = target
        self.duck_gain_target = db_to_gain(duck_db)
        self.duck_threshold = threshold
        self.duck_attack = Float32(1.0) / (Float32(1.0) + attack_ms * Float32(self.rate) / 1000.0)
        self.duck_release = Float32(1.0) / (Float32(1.0) + release_ms * Float32(self.rate) / 1000.0)
        self.duck_follow = Float32(1.0) / (Float32(1.0) + 5.0 * Float32(self.rate) / 1000.0)

    def set_limiter(mut self, on: Bool, ceiling_db: Float32 = 0.0, release_ms: Float32 = 100.0):
        """The master peak limiter (#324): `on`, its ceiling in dBFS (clamped to at most 0) and its release time
        constant. Turning it off leaves the output exactly as the buses and the master gain make it, peaks above 1
        included."""
        self.limiter_on = on
        self.limiter_ceiling = db_to_gain(ceiling_db if ceiling_db < 0.0 else Float32(0.0))
        var ms = release_ms if release_ms > 0.0 else Float32(0.0)
        self.limiter_release = Float32(1.0) / (Float32(1.0) + ms * Float32(self.rate) / 1000.0)
        if not on:
            self.limiter_now = 1.0

    def limiter_gain(self) -> Float32:
        """The limiter's gain after the last rendered sample: 1 = no reduction, 0.5 = -6 dB."""
        return self.limiter_now

    def limiter_min_gain(self) -> Float32:
        """The lowest limiter gain since the mixer was made or `reset_limiter_stats` was called."""
        return self.limiter_min

    def limiter_reduction_db(self) -> Float32:
        """`limiter_gain()` in dB (0 or negative)."""
        return _gain_db(self.limiter_now)

    def limiter_max_reduction_db(self) -> Float32:
        """`limiter_min_gain()` in dB (0 or negative)."""
        return _gain_db(self.limiter_min)

    def reset_limiter_stats(mut self):
        self.limiter_min = self.limiter_now

    # ---- listener -----------------------------------------------------------------------------------------------

    def set_listener(
        mut self, x: Float32, y: Float32, z: Float32, fx: Float32, fy: Float32, fz: Float32, ux: Float32, uy: Float32, uz: Float32
    ) raises:
        """The ear: position, facing direction and world up (the camera's pose, every frame)."""
        self.listener.set_position(x, y, z)
        self.listener_x = x
        self.listener_y = y
        self.listener_z = z
        self.listener.set_direction(fx, fy, fz)
        self.listener.set_world_up(ux, uy, uz)
        self.facing.look(fx, fy, fz, ux, uy, uz)
        if len(self.zones) > 0:
            self.reverb.set(zone_params(self.zones, x, y, z))

    def set_head(mut self, var head: HeadSet) raises:
        """The measured head that `set_headphones` uses."""
        if head.rate != self.rate:
            raise Error("the head's filters are for " + String(head.rate) + " Hz, the mixer runs at " + String(self.rate))
        for i in range(len(self.ears)):
            self.ears[i] = Ears()
        self.head = head^

    def set_headphones(mut self, on: Bool):
        """Place sounds all around the head instead of only left and right; on speakers it only colours them. Without a loaded
        head (`set_head`) it does nothing yet."""
        self.headphones = on

    def _through_head(self) -> Bool:
        return self.headphones and not self.mono and Bool(self.head)

    def set_reverb_zones(mut self, var zones: List[ReverbZone]):
        """Replace the reverb zones; the listener's position picks the reverb from the next `set_listener` on."""
        self.zones = zones^
        self.reverb.set(zone_params(self.zones, self.listener_x, self.listener_y, self.listener_z))

    def set_reverb(mut self, p: ReverbParams):
        """Set the reverb directly (room, damping, wet), for a game without zones; it glides there over 50 ms."""
        self.reverb.set(p)

    def set_reverb_send(mut self, bus: Int, amount: Float32):
        self.reverb_send[bus] = amount

    def set_occlusion(mut self, id: Int, amount: Float32):
        """How hidden a playing voice is, 0 (clear) .. 1 (`audio_space.occlusion_amount` of the surfaces in between).
        The voice glides there over OCC_GLIDE_MS. No effect once the voice has ended."""
        var a = min(max(amount, Float32(0.0)), Float32(1.0))
        for i in range(len(self.voices)):
            if self.voices[i].active and self.voices[i].id == id:
                self.occl[i].target = a

    # ---- playing ------------------------------------------------------------------------------------------------

    def play_event(
        mut self, event: Int, x: Float32 = 0.0, y: Float32 = 0.0, z: Float32 = 0.0, gain_db: Float32 = 0.0, flat: Bool = False,
        vx: Float32 = 0.0, vy: Float32 = 0.0, vz: Float32 = 0.0,
    ) raises -> Optional[Int]:
        """Start `event`; returns the voice id, or None when the play is dropped (limit or priority). The position is used
        when the event is spatial and `flat` is False (a cue that carries no position plays flat); the velocity (m/s) Doppler-shifts
        its playback rate by the speed toward the listener, c / (c - v) with c = SPEED_OF_SOUND, re-read every block."""
        if event < 0 or event >= len(self.events):
            raise Error("unknown event id")
        var n_clips = len(self.event_clips[event])
        var pick = self.rng.below(n_clips)
        var pitch = self.rng.range(self.events[event].pitch_lo, self.events[event].pitch_hi)
        var vol_db = self.rng.range(self.events[event].volume_lo_db, self.events[event].volume_hi_db)
        var priority = self.events[event].priority
        var slot = -1
        var limit = self.events[event].limit
        if limit > 0:
            var count = 0
            var oldest = -1
            for i in range(len(self.voices)):
                if self.voices[i].active and self.voices[i].event == event:
                    count += 1
                    if oldest < 0 or self.voices[i].id < self.voices[oldest].id:
                        oldest = i
            if count >= limit:
                if priority < self.voices[oldest].priority:
                    self.dropped += 1
                    return None
                slot = oldest
        if slot < 0:
            for i in range(len(self.voices)):
                if not self.voices[i].active:
                    slot = i
                    break
        if slot < 0:
            var victim = 0
            for i in range(1, len(self.voices)):
                if self.voices[i].priority < self.voices[victim].priority or (
                    self.voices[i].priority == self.voices[victim].priority and self.voices[i].id < self.voices[victim].id
                ):
                    victim = i
            if priority < self.voices[victim].priority:
                self.dropped += 1
                return None
            slot = victim
        self.plays += 1
        var v = Voice()
        v.active = True
        v.id = self.plays
        v.clip = self.event_clips[event][pick]
        v.event = event
        v.bus = self.events[event].bus
        v.step = Int(pitch * 65536.0 + 0.5)
        v.gain = db_to_gain(vol_db + gain_db)
        v.priority = priority
        v.spatial = self.events[event].spatial and not flat
        if v.spatial:
            self.spats[slot] = Spatializer.create(self.lib, channels_in=1, channels_out=MIXER_CHANNELS)
            self.spats[slot].set_attenuation_model(AttenuationModel.INVERSE)
            self.spats[slot].set_min_distance(self.events[event].min_distance)
            self.spats[slot].set_max_distance(self.events[event].max_distance)
            self.spats[slot].set_position(x, y, z)
            self.spats[slot].set_velocity(vx, vy, vz)
        v.x = x
        v.y = y
        v.z = z
        v.vx = vx
        v.vy = vy
        v.vz = vz
        self.voices[slot] = v^
        self.occl[slot] = Occlusion()
        self.ears[slot] = Ears()
        return self.plays

    def move_voice(mut self, id: Int, x: Float32, y: Float32, z: Float32, vx: Float32 = 0.0, vy: Float32 = 0.0, vz: Float32 = 0.0) raises:
        """Move a positioned voice and set its velocity (no effect once it has ended or for a non-spatial voice)."""
        for i in range(len(self.voices)):
            if self.voices[i].active and self.voices[i].id == id and self.voices[i].spatial:
                self.spats[i].set_position(x, y, z)
                self.spats[i].set_velocity(vx, vy, vz)
                self.voices[i].x = x
                self.voices[i].y = y
                self.voices[i].z = z
                self.voices[i].vx = vx
                self.voices[i].vy = vy
                self.voices[i].vz = vz

    def active_voices(self) -> Int:
        var n = 0
        for v in self.voices:
            if v.active:
                n += 1
        return n

    # ---- rendering ----------------------------------------------------------------------------------------------

    def _doppler(self, slot: Int) -> Float32:
        """Playback-rate factor of a moving positioned voice: c / (c - v), v the speed of the source toward the listener
        (the listener is taken as still). 1 when the voice does not move or is at the listener; v is capped at 0.9 c."""
        ref v = self.voices[slot]
        var dx = self.listener_x - v.x
        var dy = self.listener_y - v.y
        var dz = self.listener_z - v.z
        var d2 = dx * dx + dy * dy + dz * dz
        if d2 < 1e-12:
            return 1.0
        var toward = (v.vx * dx + v.vy * dy + v.vz * dz) / sqrt(d2)
        if toward > 0.9 * SPEED_OF_SOUND:
            toward = 0.9 * SPEED_OF_SOUND
        return SPEED_OF_SOUND / (SPEED_OF_SOUND - toward)

    def _mix_voice(mut self, slot: Int, frames: Int) raises:
        var bus = self.voices[slot].bus
        var n = len(self.clips[self.voices[slot].clip]) // 2
        var pos = self.voices[slot].pos
        var step = self.voices[slot].step
        var gain = self.voices[slot].gain
        var spatial = self.voices[slot].spatial
        if spatial:
            step = Int(Float32(step) * self._doppler(slot) + 0.5)
        var done = False
        var left = List[Float32](length=frames, fill=0.0)
        var right = List[Float32](length=frames, fill=0.0)
        ref clip = self.clips[self.voices[slot].clip]
        for i in range(frames):
            var idx = pos >> 16
            if idx >= n:
                done = True
                break
            var frac = Float32(pos & 0xFFFF) / 65536.0
            var nxt = idx + 1 if idx + 1 < n else idx
            left[i] = clip[2 * idx] + (clip[2 * nxt] - clip[2 * idx]) * frac
            right[i] = clip[2 * idx + 1] + (clip[2 * nxt + 1] - clip[2 * idx + 1]) * frac
            pos += step
        if self.occl[slot].active():
            self.occl[slot].process(left, right, frames, self.rate)
        ref buf = self.scratch[bus]
        if spatial:
            var mono = List[Float32](capacity=frames)
            for i in range(frames):
                mono.append((left[i] + right[i]) * 0.5)
            var through = self._through_head()
            var was = self.ears[slot].started
            if through != was:  # the head's filters take the place of the panning: the spatializer then gives both channels the distance's gain
                self.spats[slot].set_directional_attenuation_factor(Float32(0.0) if through else Float32(1.0))
            var heard = self.spats[slot].process(self.listener, mono)
            if not through and not was:
                for i in range(frames):
                    buf[2 * i] += heard[2 * i] * gain
                    buf[2 * i + 1] += heard[2 * i + 1] * gain
            else:
                for i in range(frames):
                    mono[i] = heard[2 * i]
                var d = self.facing.local(
                    self.voices[slot].x - self.listener_x, self.voices[slot].y - self.listener_y, self.voices[slot].z - self.listener_z
                )
                self.ears[slot].process(self.head.value(), mono, d[0], d[1], d[2], left, right)
                # switched while the voice plays: fade from one to the other over this block
                var fade = through != was and self.voices[slot].pos > 0
                var step = Float32(1.0) / Float32(frames)
                for i in range(frames):
                    var l = left[i]
                    var r = right[i]
                    if fade:
                        var w = Float32(i + 1) * step
                        if not through:
                            w = Float32(1.0) - w
                        l = heard[2 * i] + (l - heard[2 * i]) * w
                        r = heard[2 * i + 1] + (r - heard[2 * i + 1]) * w
                    buf[2 * i] += l * gain
                    buf[2 * i + 1] += r * gain
                if not through:
                    self.ears[slot] = Ears()
        else:
            for i in range(frames):
                buf[2 * i] += left[i] * gain
                buf[2 * i + 1] += right[i] * gain
        self.voices[slot].pos = pos
        if done or (pos >> 16) >= n:
            if self.ears[slot].started and self.ears[slot].rest > 0:  # the head's filters still give a few samples
                self.ears[slot].rest -= frames
            else:
                self.voices[slot].active = False

    def render(mut self, mut out: List[Float32], frames: Int) raises:
        """Mix `frames` stereo frames into `out` (resized to 2 * frames)."""
        for b in range(BUS_COUNT):
            self.scratch[b].resize(2 * frames, 0.0)
            for i in range(2 * frames):
                self.scratch[b][i] = 0.0
        for slot in range(len(self.voices)):
            if self.voices[slot].active:
                self._mix_voice(slot, frames)
        self.music.render(self.clips, self.scratch[BUS_MUSIC], frames)
        for k in range(len(self.streams)):
            if self.streams[k].playing:
                self.streams[k].render(self.scratch[self.streams[k].bus], frames)
        var wet = not self.reverb.quiet()
        if wet:
            self.send_buf.resize(2 * frames, 0.0)
            self.reverb_out.resize(2 * frames, 0.0)
            for i in range(2 * frames):
                self.send_buf[i] = 0.0
                self.reverb_out[i] = 0.0
            for b in range(1, BUS_COUNT):
                if self.reverb_send[b] > 0.0:
                    var g = self.bus_gain[b] * self.user_gain[b] * self.reverb_send[b]
                    for i in range(2 * frames):
                        self.send_buf[i] += self.scratch[b][i] * g
            self.reverb.process(self.send_buf, self.reverb_out, frames)
        out.resize(2 * frames, 0.0)
        var master = self.bus_gain[BUS_MASTER] * self.user_gain[BUS_MASTER]
        for i in range(frames):
            ref s = self.scratch[self.duck_source]
            var peak = s[2 * i]
            if peak < 0.0:
                peak = -peak
            var pr = s[2 * i + 1]
            if pr < 0.0:
                pr = -pr
            if pr > peak:
                peak = pr
            self.duck_env += (peak - self.duck_env) * self.duck_follow
            var target = self.duck_gain_target if self.duck_env > self.duck_threshold else Float32(1.0)
            var kd = self.duck_attack if target < self.duck_now else self.duck_release
            self.duck_now += (target - self.duck_now) * kd
            var l = Float32(0.0)
            var r = Float32(0.0)
            for b in range(1, BUS_COUNT):
                var g = self.bus_gain[b] * self.user_gain[b]
                if b == self.duck_target:
                    g = g * self.duck_now
                l += self.scratch[b][2 * i] * g
                r += self.scratch[b][2 * i + 1] * g
            if wet:
                l += self.reverb_out[2 * i]
                r += self.reverb_out[2 * i + 1]
            if self.mono:
                var m = (l + r) * 0.5
                l = m
                r = m
            l = l * master
            r = r * master
            if self.limiter_on:
                var pk = l if l >= 0.0 else -l
                var pr2 = r if r >= 0.0 else -r
                if pr2 > pk:
                    pk = pr2
                var g = self.limiter_now + (Float32(1.0) - self.limiter_now) * self.limiter_release
                if pk > self.limiter_ceiling:
                    var need = self.limiter_ceiling / pk
                    if need < g:
                        g = need
                self.limiter_now = g
                if g < self.limiter_min:
                    self.limiter_min = g
                l = l * g
                r = r * g
            out[2 * i] = l
            out[2 * i + 1] = r
        self.meter.feed(out, frames)


def map_cue_events(mut mixer: Mixer, names: List[String], count: Int) raises -> List[Int]:
    """The mixer event each game cue plays, by cue number (index 0 is unused: cues start at 1), for cues 1 .. `count`.

    Cue N plays the event `names[N - 1]` when the game names it (`GameMode.cue_names`), else the event `cueN`. A missing
    `cueN` gets a default spatial event on the clip `cueN` (a game that gives only `sounds()`); a missing named event gets
    none. -1: no event, or the event still waits for its clips (#390); run again when clips arrive."""
    var ids = List[Int]()
    ids.append(-1)
    for i in range(count):
        var named = i < len(names) and names[i].byte_length() > 0
        var name = names[i] if named else "cue" + String(i + 1)
        if not named and mixer.event_id(name) is None and not mixer.is_waiting(name) and mixer.clip_id(name) is not None:
            var ev = AudioEvent(name)
            ev.clip_names.append(name)
            ev.spatial = True
            ev.min_distance = 8.0
            _ = mixer.add_event(ev^)
        ids.append(mixer.event_id(name).or_else(-1))  # -1 is this list's contract: a host keeps it as plain numbers
    return ids^


def _gain_db(g: Float32) -> Float32:
    if g >= 1.0:
        return 0.0
    if g <= 0.0:
        return -200.0
    return Float32(20.0) * Float32(log10(Float64(g)))
