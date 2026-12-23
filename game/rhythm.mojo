"""Rhythm game timing (ludens-engine #217): the audio clock the game reads, beat and bar events, latency offsets with a tap
calibration, and a chart format. Standard library only.

**Audio clock.** A game that matches presses to music must count time in what has been heard, not in frames. Each frame the
web shell passes how many frames the audio worklet has played and the output latency the browser reports
(`app_audio_clock`); the game reads them as `GameInput.audio`, an `AudioClock`:

    heard_us = played_frames * 1e6 / rate - latency_us     (integer microseconds)

`SongClock.start(clock)` marks the song's first sample when the game starts the track; `song_ms(clock)` is the song time
the player hears now. `press_song_ms(clock, press_ms, frame_dt)` turns a press's time in the frame window
(`GameInput.press_ms`, #209) into song time. The played count moves in steps of the worklet's 128-frame block (2.7 ms at
48 kHz), read when the worklet reports.

**Beats.** `BeatGrid(bpm, beats_per_bar, offset_ms)` puts beat 0 at `offset_ms` of the song. `beat_at(song_us)` is the beat
under a time (floor; negative before the offset) and `events(prev_us, now_us)` lists every beat whose start falls in
(prev, now], each a `BeatEvent` (beat, bar, beat in bar, start). Step it with the song time of consecutive frames and no
beat is missed or repeated however the frames fall.

**Offsets.** `RhythmOffsets` holds three player settings, all milliseconds: `audio_ms` (the sound reaches the ear later
than the clock says: subtract from presses), `input_ms` (the device reports presses late), `display_ms` (draw notes this
much ahead). `judge_ms(press_song_ms)` is the press in song time with the first two removed, `draw_song_ms(song_ms)` the
time to draw at. `rows()` writes `rhythm audio_ms 12` rows for the ones that are not 0, `load_rows` reads them back;
`TapCalibration` takes taps against a known beat and returns the offset (the mean after dropping the lowest and highest
fifth).

**Charts.** A chart is text, `#` starts a comment:

    ludens-chart 1
    bpm 120
    offset 250
    note 4 lane=1                    # beat 4 (a tap)
    note 6.5 lane=2 kind=hold len=2  # a hold of 2 beats
    note 1500ms lane=0               # or a time in ms

`Chart.parse(text)` raises with the line number on a bad row; the notes come sorted by time, with times and hold lengths
in ms computed from the chart's grid."""
from std.math import floor


enum NoteKind(Equatable, ImplicitlyCopyable, Writable):
    """How a note is played."""

    case tap
    case hold
    case flick



@fieldwise_init
struct AudioClock(Copyable, ImplicitlyCopyable, Movable):
    var rate: Int  # frames a second
    var played: Int  # frames the audio output has played since it started
    var latency_us: Int  # from the played frame to the speaker
    var valid: Bool  # the shell reported a clock (False: no audio, or a host that has none)

    def __init__(out self):
        self.rate = 48000
        self.played = 0
        self.latency_us = 0
        self.valid = False

    def heard_us(self) -> Int:
        """The time of the sample the player hears now, from the start of the audio output, in microseconds."""
        if self.rate <= 0:
            return 0
        return self.played * 1_000_000 // self.rate - self.latency_us


struct SongClock(Copyable, ImplicitlyCopyable, Movable):
    var start_us: Int
    var started: Bool

    def __init__(out self):
        self.start_us = 0
        self.started = False

    def start(mut self, clock: AudioClock):
        """The song's first sample is the one played next. Call it in the step that starts the track."""
        self.start_us = clock.played * 1_000_000 // max(1, clock.rate)
        self.started = True

    def song_us(self, clock: AudioClock) -> Int:
        return clock.heard_us() - self.start_us if self.started else 0

    def song_ms(self, clock: AudioClock) -> Float64:
        return Float64(self.song_us(clock)) / 1000.0

    def press_song_ms(self, clock: AudioClock, press_ms: Float64, frame_dt: Float64) -> Float64:
        """Song time of a press `press_ms` into this frame's window of `frame_dt` seconds (the window ends now)."""
        return self.song_ms(clock) - (frame_dt * 1000.0 - press_ms)


@fieldwise_init
struct BeatEvent(Copyable, ImplicitlyCopyable, Movable):
    var beat: Int
    var bar: Int
    var in_bar: Int  # 0 .. beats_per_bar - 1; 0 is the downbeat
    var at_us: Int  # the beat's start in song time


@fieldwise_init
struct BeatGrid(Copyable, ImplicitlyCopyable, Movable):
    var bpm: Float64
    var beats_per_bar: Int
    var offset_ms: Float64  # song time of beat 0

    def beat_us(self) -> Float64:
        return 60_000_000.0 / self.bpm

    def start_us(self, beat: Int) -> Int:
        return Int(floor(self.offset_ms * 1000.0 + Float64(beat) * self.beat_us()))

    def beat_at(self, song_us: Int) -> Int:
        """The beat whose start is the last one at or before `song_us`."""
        var b = Int(floor((Float64(song_us) - self.offset_ms * 1000.0) / self.beat_us()))
        # floor of a quotient can land one off at an exact boundary; settle it on the integer start times
        while self.start_us(b + 1) <= song_us:
            b += 1
        while self.start_us(b) > song_us:
            b -= 1
        return b

    def ms_of_beats(self, beats: Float64) -> Float64:
        return self.offset_ms + beats * 60_000.0 / self.bpm

    def events(self, prev_us: Int, now_us: Int) -> List[BeatEvent]:
        """Every beat that starts in (prev_us, now_us]."""
        var out = List[BeatEvent]()
        if now_us <= prev_us or self.bpm <= 0:
            return out^
        var first = self.beat_at(prev_us) + 1
        var last = self.beat_at(now_us)
        var bpb = max(1, self.beats_per_bar)
        for b in range(first, last + 1):
            var bar = b // bpb
            out.append(BeatEvent(b, bar, b - bar * bpb, self.start_us(b)))
        return out^


struct RhythmOffsets(Copyable, ImplicitlyCopyable, Movable):
    var audio_ms: Float64
    var input_ms: Float64
    var display_ms: Float64

    def __init__(out self):
        self.audio_ms = 0
        self.input_ms = 0
        self.display_ms = 0

    def judge_ms(self, press_song_ms: Float64) -> Float64:
        return press_song_ms - self.audio_ms - self.input_ms

    def draw_song_ms(self, song_ms: Float64) -> Float64:
        return song_ms + self.display_ms

    def rows(self) -> String:
        var s = String()
        if self.audio_ms != 0:
            s += "rhythm audio_ms " + String(self.audio_ms) + "\n"
        if self.input_ms != 0:
            s += "rhythm input_ms " + String(self.input_ms) + "\n"
        if self.display_ms != 0:
            s += "rhythm display_ms " + String(self.display_ms) + "\n"
        return s

    def load_rows(mut self, text: String) -> Int:
        """Read the `rhythm` rows of `text` (others are left alone). Values outside -500 .. 500 ms and unknown keys are
        counted and skipped."""
        var bad = 0
        for line in text.split("\n"):
            var ln = String(String(line).strip())
            var p = ln.split(" ")
            if len(p) == 0 or String(p[0]) != "rhythm":
                continue
            if len(p) != 3:
                bad += 1
                continue
            var key = String(p[1])
            try:
                var v = Float64(String(p[2]))
                if v < -500 or v > 500:
                    bad += 1
                elif key == "audio_ms":
                    self.audio_ms = v
                elif key == "input_ms":
                    self.input_ms = v
                elif key == "display_ms":
                    self.display_ms = v
                else:
                    bad += 1
            except:
                bad += 1
        return bad


struct TapCalibration(Copyable, Movable):
    """Taps against a known beat: the player taps along to a metronome; each tap's distance to the nearest beat is kept."""

    var grid: BeatGrid
    var diffs: List[Float64]

    def __init__(out self, grid: BeatGrid):
        self.grid = grid
        self.diffs = List[Float64]()

    def tap(mut self, song_ms: Float64):
        var us = Int(floor(song_ms * 1000.0))
        var b = self.grid.beat_at(us)
        var before = Float64(us - self.grid.start_us(b))
        var after = Float64(us - self.grid.start_us(b + 1))
        self.diffs.append((before if before <= -after else after) / 1000.0)

    def __len__(self) -> Int:
        return len(self.diffs)

    def offset_ms(self) -> Float64:
        """The mean distance after dropping the lowest and the highest fifth of the taps; 0 with fewer than 5 taps."""
        var n = len(self.diffs)
        if n < 5:
            return 0
        var d = self.diffs.copy()
        for i in range(1, n):  # insertion sort: a few dozen taps
            var v = d[i]
            var j = i - 1
            while j >= 0 and d[j] > v:
                d[j + 1] = d[j]
                j -= 1
            d[j + 1] = v
        var cut = n // 5
        var total = 0.0
        for i in range(cut, n - cut):
            total += d[i]
        return total / Float64(n - 2 * cut)


@fieldwise_init
struct ChartNote(Copyable, ImplicitlyCopyable, Movable):
    var ms: Float64
    var lane: Int
    var kind: NoteKind
    var hold_ms: Float64  # 0 unless a hold


struct Chart(Copyable, Movable):
    var grid: BeatGrid
    var notes: List[ChartNote]

    def __init__(out self):
        self.grid = BeatGrid(120.0, 4, 0.0)
        self.notes = List[ChartNote]()

    @staticmethod
    def parse(text: String) raises -> Chart:
        var c = Chart()
        var n = 0
        var header = False
        for raw in text.split("\n"):
            n += 1
            var whole = String(raw)
            var hash = whole.find("#").or_else(-1)
            var line = String(whole[byte=:hash]) if hash >= 0 else whole
            var ln = String(line.strip())
            if ln == "":
                continue
            var p = ln.split(" ")
            var head = String(p[0])
            if not header:
                if ln != "ludens-chart 1":
                    raise Error("chart line " + String(n) + ": expected `ludens-chart 1`")
                header = True
                continue
            try:
                if head == "bpm" and len(p) == 2:
                    c.grid.bpm = Float64(String(p[1]))
                    if c.grid.bpm <= 0 or c.grid.bpm > 1000:
                        raise Error("bpm out of range")
                elif head == "offset" and len(p) == 2:
                    c.grid.offset_ms = Float64(String(p[1]))
                elif head == "beats_per_bar" and len(p) == 2:
                    c.grid.beats_per_bar = Int(String(p[1]))
                elif head == "note" and len(p) >= 2:
                    var fields = List[String]()
                    for f in p:
                        fields.append(String(f))
                    c.notes.append(Chart._note(c.grid, fields))
                else:
                    raise Error("unknown row")
            except e:
                raise Error("chart line " + String(n) + ": " + String(e))
        if not header:
            raise Error("chart: empty")
        for i in range(1, len(c.notes)):  # stable insertion sort by time
            var v = c.notes[i]
            var j = i - 1
            while j >= 0 and c.notes[j].ms > v.ms:
                c.notes[j + 1] = c.notes[j]
                j -= 1
            c.notes[j + 1] = v
        return c^

    @staticmethod
    def _time(grid: BeatGrid, f: String) raises -> Float64:
        if f.endswith("ms"):
            return Float64(String(f[byte = : f.byte_length() - 2]))
        return grid.ms_of_beats(Float64(f))

    @staticmethod
    def _note(grid: BeatGrid, p: List[String]) raises -> ChartNote:
        var at = String(p[1])
        var ms = Chart._time(grid, at)
        var lane = 0
        var kind = NoteKind.tap
        var hold = 0.0
        var length = String()
        for k in range(2, len(p)):
            var f = String(p[k])
            var eq = f.find("=").or_else(-1)
            if eq <= 0:
                raise Error("expected key=value, got `" + f + "`")
            var key = String(f[byte=:eq])
            var val = String(f[byte = eq + 1 :])
            if key == "lane":
                lane = Int(val)
                if lane < 0 or lane > 63:
                    raise Error("lane out of range")
            elif key == "kind":
                if val == "tap":
                    kind = .tap
                elif val == "hold":
                    kind = .hold
                elif val == "flick":
                    kind = .flick
                else:
                    raise Error("unknown kind `" + val + "`")
            elif key == "len":
                length = val
            else:
                raise Error("unknown key `" + key + "`")
        if kind == .hold:
            if length == "":
                raise Error("a hold needs len=")
            if length.endswith("ms"):
                hold = Float64(String(length[byte = : length.byte_length() - 2]))
            else:
                var beats = Float64(length)
                var start_beats = Float64(at) if not at.endswith("ms") else (ms - grid.offset_ms) * grid.bpm / 60_000.0
                hold = grid.ms_of_beats(start_beats + beats) - ms
            if hold <= 0:
                raise Error("len must be positive")
        elif length != "":
            raise Error("len= only on a hold")
        return ChartNote(ms, lane, kind, hold)


def beat_probe(bpm_milli: Int, beats_per_bar: Int, offset_ms: Int, step_us: Int, steps: Int) -> UInt64:
    """FNV-1a over every beat event of `steps` frames of `step_us` (the native and the wasm64 build must agree)."""
    var grid = BeatGrid(Float64(bpm_milli) / 1000.0, beats_per_bar, Float64(offset_ms))
    var h: UInt64 = 0xCBF29CE484222325
    var prev = -1
    for i in range(steps):
        var now = i * step_us
        for e in grid.events(prev, now):
            for v in [e.beat, e.bar, e.in_bar, e.at_us, i]:
                var u = UInt64(v & 0xFFFFFFFFFFFF)
                for k in range(8):
                    h = (h ^ ((u >> UInt64(8 * k)) & 0xFF)) * 0x100000001B3
        prev = now
    return h
