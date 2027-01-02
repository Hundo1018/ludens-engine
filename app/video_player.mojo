"""Plays the videos a game asks for (`VideoOut`, game/video_out.mojo; ludens-engine #142).

One `Playback` is one video: it reads the packed file ahead in pieces of PIECE bytes, at most AHEAD of them in memory; finds the
compressed pictures (`WebmReader`); hands them to the host's decoder (`VideoDecoding`), which takes a few at a time; and keeps the
one decoded picture that is shown now.

**The sound is the clock.** The time is how much of the sound has been heard: what the mixer has rendered of it, less what still
waits in the output and the output's own delay (`app_audio_clock`). So the two cannot drift apart. The picture is the last one due
at that time; those passed over are dropped (`dropped`). When decoding falls BEHIND_US behind, it goes on from the next picture that
stands alone.

- The sound starts with the first decoded picture, once REFILL_US of the file is here.
- No sound file, or it is over: time goes on by the frame time.
- Nothing plays sound at all (a page before its first click): the same, and when the output starts the sound joins at the
  picture's time.
- The file does not keep up: the sound is held with the picture until REFILL_US of it is here (`stalls`).

**Loops.** The file is read again from its start while the end still plays, so the next pass follows without a gap. Each pass takes
the file's length; the sound's passes are laid on them, whatever its own length.

A video that cannot be played ends with a message and is silent; the game and the other videos go on."""
from std.collections import Dict
from app.game_assets import PartAsk, PartOwner
from app.mixer import Mixer
from game.rhythm import AudioClock
from game.video_out import VideoOut, VideoState
from game.webm import VideoCodec, VideoPacket, WebmReader

comptime PIECE = 131072
comptime AHEAD = 8 * PIECE  # bytes of the file read ahead of the decoder; a file up to this size is kept for its next loop
comptime BEHIND_US = 500_000
comptime REFILL_US = 500_000
comptime LEAST_US = 20_000  # of one pass: a loop of a single picture goes round no faster
comptime QUIET_S = 0.25  # the mixer rendered nothing for so long: no sound is played
comptime MAX_VIDEOS = 8  # at once; a phone's hardware decoders give out at about as many

comptime NONE_READY = -1
comptime DECODER_FAILED = -2
comptime DECODER_OVER = -3


trait VideoDecoding(Deinitable, Movable):
    """A decoder of one video. The host's is app/os_video.mojo; tests/video_player.mojo has one of its own."""

    def __init__(out self, id: Int):
        ...

    def open(mut self, codec: VideoCodec, width: Int, height: Int) -> Bool:
        ...

    def decode(mut self, data: Span[UInt8, _], time_us: Int, key: Bool) -> Int:
        """0: taken (copied); 1: full, offer it again later; -1: failed."""
        ...

    def flush(mut self):
        """Nothing follows: give out what is still inside."""
        ...

    def ready(mut self, n: Int) -> Int:
        """The time of the `n`-th decoded picture that waits (from 0), NONE_READY, DECODER_FAILED, or DECODER_OVER: every
        picture was given out after a `flush`."""
        ...

    def take(mut self, mut into: List[UInt8]) -> Int:
        """Copy the first waiting picture into `into` as I420 without padding: width << 32 | height. When `into` is too small
        nothing is taken: minus the bytes it needs."""
        ...

    def drop(mut self):
        """Throw the first waiting picture away."""
        ...

    def close(mut self):
        ...


struct Picture(Movable):
    """A decoded picture: I420, the planes one after the other without padding."""

    var bytes: List[UInt8]
    var width: Int
    var height: Int
    var time_us: Int
    var number: Int  # counts up with every new one; 0: none yet

    def __init__(out self):
        self.bytes = List[UInt8]()
        self.width = 0
        self.height = 0
        self.time_us = -1
        self.number = 0


struct Playback[D: VideoDecoding](Movable):
    var name: String
    var file_name: String
    var size: Int
    var serial: Int  # unlike any other Playback's of this run: late pieces of a stopped video find nobody
    var slot: Int
    var decoder: Self.D
    var opened: Bool
    var loop: Bool
    var bus: Int
    var gain: Float32
    var reader: WebmReader
    var next_ask: Int
    var next_feed: Int
    var flying: Int  # pieces asked for and not here
    var came: Dict[Int, List[UInt8]]  # pieces here that wait for an earlier one
    var kept: List[List[UInt8]]  # every piece, of a small file that loops
    var queue: List[VideoPacket]  # from `head` on: what the decoder did not take yet; the times count on over the loops
    var head: Int
    var queued_bytes: Int
    var base_us: Int  # the start of the pass being read
    var length_us: Int  # of one pass, known when the first was read to its end; 0 before
    var read_all: Bool
    var flushed: Bool
    var picture: Picture
    var bt709: Bool  # how its pictures are coded: a loop's next reader does not know yet
    var full_range: Bool
    var state: VideoState
    var error: String
    var now_us: Int
    var sound: Optional[Int]  # the mixer's stream, while it is the clock
    var started: Bool
    var paused: Bool
    var stalled: Bool
    var rendered_was: Int
    var quiet_s: Float64
    var alone: Bool  # time went on while nobody heard the sound
    var joined_us: Int  # the start of the pass in which the sound joined
    var shown: Int
    var dropped: Int
    var stalls: Int
    var peak_bytes: Int  # the most bytes of the file held at once

    def __init__(out self, name: String, size: Int, serial: Int, slot: Int, loop: Bool, bus: Int, gain: Float32):
        self.name = name
        self.file_name = name + ".webm"
        self.size = size
        self.serial = serial
        self.slot = slot
        self.decoder = Self.D(slot)
        self.opened = False
        self.loop = loop
        self.bus = bus
        self.gain = gain
        self.reader = WebmReader()
        self.next_ask = 0
        self.next_feed = 0
        self.flying = 0
        self.came = Dict[Int, List[UInt8]]()
        self.kept = List[List[UInt8]]()
        self.queue = List[VideoPacket]()
        self.head = 0
        self.queued_bytes = 0
        self.base_us = 0
        self.length_us = 0
        self.read_all = False
        self.flushed = False
        self.picture = Picture()
        self.bt709 = True
        self.full_range = False
        self.state = .loading
        self.error = String()
        self.now_us = 0
        self.sound = None
        self.started = False
        self.paused = False
        self.stalled = False
        self.rendered_was = 0
        self.quiet_s = 0
        self.alone = False
        self.joined_us = 0
        self.shown = 0
        self.dropped = 0
        self.stalls = 0
        self.peak_bytes = 0

    def held_bytes(self) -> Int:
        var n = self.queued_bytes + self.reader.held_bytes()
        for p in self.came.values():
            n += len(p)
        for p in self.kept:
            n += len(p)
        return n

    def close(mut self, mut mixer: Mixer):
        """Free the decoder and end the sound. The picture stays."""
        if self.opened:
            self.decoder.close()
            self.opened = False
        if self.sound:
            mixer.stop_stream(self.sound.value())
            self.sound = None
        self.queue.clear()
        self.head = 0
        self.queued_bytes = 0
        self.came.clear()
        self.kept.clear()
        self.reader = WebmReader()

    def fail(mut self, why: String, mut mixer: Mixer):
        self.close(mixer)
        self.state = .failed
        self.error = why

    def running(self) -> Bool:
        return self.state == .loading or self.state == .playing or self.state == .paused

    # ---- the file ------------------------------------------------------------------------------------------------------

    def pieces(self) -> Int:
        return (self.size + PIECE - 1) // PIECE

    def asks(mut self, mut out: List[PartAsk]):
        """The pieces to read next. Besides AHEAD it reads on for a picture that is larger than that."""
        if not self.running() or self.read_all:
            return
        var ahead = self.queued_bytes + self.reader.held_bytes()
        for p in self.came.values():
            ahead += len(p)
        while self.next_ask < self.pieces() and len(self.kept) < self.pieces():
            if ahead + self.flying * PIECE >= AHEAD and not (self.head == len(self.queue) and self.flying == 0):
                return
            var at = self.next_ask * PIECE
            out.append(PartAsk(.video, self.serial, self.next_ask, self.file_name, at, min(PIECE, self.size - at)))
            self.next_ask += 1
            self.flying += 1

    def deliver(mut self, index: Int, ok: Bool, var bytes: List[UInt8], mut mixer: Mixer):
        self.flying -= 1
        if not self.running():
            return
        if not ok or len(bytes) != min(PIECE, self.size - index * PIECE):
            self.fail("could not read bytes " + String(index * PIECE) + " and on of " + self.file_name, mixer)
            return
        self.came[index] = bytes^

    def _read(mut self) raises:
        """Find the packets in the pieces that came, in order; begin the next pass of a loop at the end."""
        while not self.read_all:
            if self.next_feed == self.pieces():
                self.reader.finish()
                self.length_us = max(self.reader.length_us, LEAST_US)
                if not self.loop:
                    self.read_all = True
                    return
                self.base_us += self.length_us
                self.reader = WebmReader()
                self.next_ask = 0
                self.next_feed = 0
            var small = self.loop and self.size <= AHEAD
            if small and len(self.kept) == self.pieces():
                if self.queued_bytes >= AHEAD or self._queued_us() >= 2 * REFILL_US:  # a short file goes round many times
                    return
                self.reader.feed(Span(self.kept[self.next_feed]))
            else:
                if self.next_feed not in self.came:
                    return
                var piece = self.came.pop(self.next_feed)
                self.reader.feed(Span(piece))
                if small:
                    self.kept.append(piece^)
            self.next_feed += 1
            var found = List[VideoPacket]()
            swap(found, self.reader.packets)
            while len(found) > 0:
                var p = found.pop(0)
                p.time_us += self.base_us
                self.queued_bytes += len(p.bytes)
                self.queue.append(p^)
            self.peak_bytes = max(self.peak_bytes, self.held_bytes())

    def _full(self) -> Bool:
        """Enough was read to play on for a while."""
        return self.read_all or self._queued_us() >= REFILL_US or self.queued_bytes >= AHEAD // 2

    def _queued_us(self) -> Int:
        if self.head == len(self.queue):
            return 0
        return self.queue[len(self.queue) - 1].time_us - self.queue[self.head].time_us

    # ---- the decoder ---------------------------------------------------------------------------------------------------

    def _skip_to_key(mut self):
        """Far behind: what lies before the last due picture that stands alone is not decoded."""
        if self.head == len(self.queue) or self.now_us - self.queue[self.head].time_us < BEHIND_US:
            return
        var to = self.head
        for i in range(self.head + 1, len(self.queue)):
            if self.queue[i].time_us > self.now_us:
                break
            if self.queue[i].key:
                to = i
        while self.head < to:
            self.queued_bytes -= len(self.queue[self.head].bytes)
            self.head += 1
            self.dropped += 1

    def _decode(mut self) raises:
        if not self.opened:
            if not self.reader.ready:
                return
            if not self.decoder.open(self.reader.codec, self.reader.width, self.reader.height):
                raise Error("nothing here can decode " + ("VP8" if self.reader.codec == .vp8 else "VP9") + " pictures of "
                            + String(self.reader.width) + " x " + String(self.reader.height))
            self.opened = True
            self.bt709 = self.reader.bt709
            self.full_range = self.reader.full_range
        self._skip_to_key()
        while self.head < len(self.queue):
            ref p = self.queue[self.head]
            var rc = self.decoder.decode(Span(p.bytes), p.time_us, p.key)
            if rc == 1:
                break
            if rc != 0:
                raise Error("a picture of " + self.file_name + " cannot be decoded")
            self.queued_bytes -= len(p.bytes)
            self.head += 1
        if self.head == len(self.queue):
            self.queue.clear()
            self.head = 0
            if self.read_all and not self.flushed:
                self.decoder.flush()
                self.flushed = True
        elif self.head >= 64:
            var rest = List[VideoPacket](capacity=len(self.queue) - self.head)
            for i in range(self.head, len(self.queue)):
                rest.append(self.queue[i].copy())
            self.queue = rest^
            self.head = 0

    def _take(mut self) raises:
        """The last decoded picture that is due becomes the one shown."""
        var due = 0
        while True:
            var t = self.decoder.ready(due)
            if t == DECODER_FAILED:
                raise Error("a picture of " + self.file_name + " cannot be decoded")
            if t < 0 or (t > self.now_us and not (due == 0 and self.picture.number == 0)):
                break
            due += 1
        if due == 0:
            return
        for _ in range(due - 1):
            self.decoder.drop()
            self.dropped += 1
        var t = self.decoder.ready(0)
        var size = self.decoder.take(self.picture.bytes)
        if size < 0:
            self.picture.bytes.resize(-size, 0)
            size = self.decoder.take(self.picture.bytes)
        if size <= 0:
            raise Error("a picture of " + self.file_name + " cannot be decoded")
        self.picture.width = size >> 32
        self.picture.height = size & 0xFFFFFFFF
        self.picture.time_us = t
        self.picture.number += 1
        self.shown += 1

    # ---- time ----------------------------------------------------------------------------------------------------------

    def _heard_us(self, mixer: Mixer, sid: Int, clock: AudioClock) -> Int:
        """How much of the sound has been heard, over all its passes."""
        ref s = mixer.streams[sid]
        var frames = s.frames_out
        if clock.valid:
            frames -= min(max(mixer.rendered - clock.played, 0), mixer.rate) + clock.latency_us * mixer.rate // 1_000_000
        if frames <= 0:
            return 0
        if s.loops == 0 or self.length_us == 0:
            return frames * 1_000_000 // mixer.rate
        var one = max((s.frames_out - s.pass_frames) // s.loops, 1)  # frames of the sound's own pass
        return frames // one * self.length_us + min(frames % one * 1_000_000 // mixer.rate, self.length_us - 1)

    def _sound_goes(mut self, dt: Float64, mixer: Mixer) -> Bool:
        """Whether the mixer's output is being played at all."""
        if mixer.rendered != self.rendered_was:
            self.rendered_was = mixer.rendered
            self.quiet_s = 0
        else:
            self.quiet_s += dt
        return self.quiet_s < QUIET_S

    def _advance(mut self, dt: Float64, mut mixer: Mixer, clock: AudioClock) raises:
        var goes = self._sound_goes(dt, mixer)
        if not self.started:
            if self.picture.number == 0 or not self._full():
                return
            self.started = True
            self.state = .playing
            var id = mixer.stream_id(self.name)
            if id:
                mixer.play_stream(id.value(), self.bus, self.gain, self.loop)
                self.sound = id.value()
        var dry = not self.read_all and self.head == len(self.queue) and self.decoder.ready(0) == NONE_READY
        if dry and not self.stalled:
            self.stalled = True
            self.stalls += 1
        elif self.stalled and self._full():
            self.stalled = False
        var hold = self.paused or self.stalled
        self.state = .paused if self.paused else .playing
        if self.sound:
            var sid = self.sound.value()
            ref s = mixer.streams[sid]
            s.gain = self.gain
            if not s.playing:
                self.sound = None  # over, or its file is damaged: the mixer says so
            elif not goes:  # nobody hears it: it joins at the picture's time when somebody does
                s.paused = True
                self.alone = True
            else:
                if self.alone and not hold:
                    var at = self.now_us % self.length_us if self.length_us > 0 else self.now_us
                    self.joined_us = self.now_us - at
                    mixer.play_stream(sid, self.bus, self.gain, self.loop, 0, at * mixer.rate // 1_000_000)
                    self.alone = False
                mixer.streams[sid].paused = hold
                if not hold:
                    self.now_us = max(self.now_us, self.joined_us + self._heard_us(mixer, sid, clock))
                return
        if not hold:
            self.now_us += Int(dt * 1e6)

    def step(mut self, dt: Float64, mut mixer: Mixer, clock: AudioClock):
        """Once a frame, `dt` seconds after the last."""
        if not self.running():
            return
        try:
            self._read()
            self._decode()
            if self.opened:
                self._advance(dt, mixer, clock)
                self._take()
                if self.flushed and self.decoder.ready(0) == DECODER_OVER and self.now_us >= self.length_us:
                    if self.picture.number == 0:
                        raise Error("no picture of " + self.file_name + " could be decoded")
                    self.now_us = self.length_us
                    self.close(mixer)
                    self.state = .ended
        except e:
            self.fail(String(e), mixer)


def _word(s: VideoState) -> String:
    match s:
        case .none:
            return "none"
        case .loading:
            return "loading"
        case .playing:
            return "playing"
        case .paused:
            return "paused"
        case .ended:
            return "ended"
        case .failed:
            return "failed"


struct VideoPlayer[D: VideoDecoding](Movable):
    """The videos that play, by the name the game gives them."""

    var files: Dict[String, Int]  # the packed videos and their sizes, by name without `.webm`
    var plays: List[Playback[Self.D]]
    var next_serial: Int

    def __init__(out self):
        self.files = Dict[String, Int]()
        self.plays = List[Playback[Self.D]]()
        self.next_serial = 1

    def find(self, name: String) -> Int:
        for i in range(len(self.plays)):
            if self.plays[i].name == name:
                return i
        return -1

    def serial_of(self, name: String) -> Int:
        var i = self.find(name)
        return self.plays[i].serial if i >= 0 else 0

    def report(self, mixer: Mixer, clock: AudioClock) -> String:
        var out = String("[")
        for i in range(len(self.plays)):
            ref p = self.plays[i]
            out += String("," if i else "") + '{"name":"' + p.name + '","state":"' + _word(p.state) + '","us":' + String(p.now_us)
            out += ',"picture":' + String(p.picture.time_us) + ',"number":' + String(p.picture.number)
            out += ',"sound":' + String(p.joined_us + p._heard_us(mixer, p.sound.value(), clock) if p.sound else -1)
            out += ',"shown":' + String(p.shown) + ',"dropped":' + String(p.dropped) + ',"stalls":' + String(p.stalls)
            out += ',"held":' + String(p.held_bytes()) + ',"peak":' + String(p.peak_bytes) + "}"
        return out + "]"

    def _end(mut self, i: Int, mut mixer: Mixer):
        self.plays[i].close(mixer)
        _ = self.plays.pop(i)

    def stop_all(mut self, mut mixer: Mixer):
        while len(self.plays) > 0:
            self._end(len(self.plays) - 1, mixer)

    def apply(mut self, mut out: VideoOut, mut mixer: Mixer):
        """What the game asked for since the last frame."""
        for v in out.videos:
            var i = self.find(v.name)
            if v.stop or v.start:
                if i >= 0:
                    self._end(i, mixer)
                v.stop = False
            if v.start:
                var size = self.files.get(v.name)
                if not size:
                    continue  # not in the pack, or the pack's list is still on its way: asked again next frame
                if len(self.plays) == MAX_VIDEOS:
                    v.start = False
                    v.state = .failed
                    v.error = "more than " + String(MAX_VIDEOS) + " videos at once"
                    continue
                var slot = 0
                while self._taken(slot):
                    slot += 1
                self.plays.append(Playback[Self.D](v.name, size.value(), self.next_serial, slot, v.loop, v.bus, v.gain))
                self.next_serial += 1
                v.start = False
            elif i >= 0:
                self.plays[i].gain = v.gain
            i = self.find(v.name)
            if i >= 0:
                self.plays[i].paused = v.paused

    def _taken(self, slot: Int) -> Bool:
        for p in self.plays:
            if p.slot == slot:
                return True
        return False

    def tell(self, mut out: VideoOut):
        """What `VideoOut.state`, `time_ms` and `error` answer from here on."""
        for v in out.videos:
            var i = self.find(v.name)
            if i >= 0 and not v.start:
                v.state = self.plays[i].state
                v.time_ms = self.plays[i].now_us // 1000
                v.error = self.plays[i].error

    def asks(mut self) -> List[PartAsk]:
        var out = List[PartAsk]()
        for p in self.plays:
            p.asks(out)
        return out^

    def deliver(mut self, serial: Int, index: Int, ok: Bool, var bytes: List[UInt8], mut mixer: Mixer):
        for p in self.plays:
            if p.serial == serial:
                p.deliver(index, ok, bytes^, mixer)
                return

    def step(mut self, dt: Float64, mut mixer: Mixer, clock: AudioClock) -> List[String]:
        """Play on. Returns the messages of the videos that failed in this frame."""
        var out = List[String]()
        for p in self.plays:
            var was = p.state
            p.step(dt, mixer, clock)
            if p.state == .failed and was != .failed:
                out.append("video `" + p.name + "`: " + p.error)
        return out^
