# Rhythm timing of game/rhythm.mojo (ludens-engine #217), CPU only: the audio clock, beat events at several tempos and
# frame rates (none missed or repeated), tap calibration on synthetic taps, the offset rows and the chart format. The
# beat probe's hash is the one tests/test_rhythm.mjs reads from the wasm64 build.
from harness.runner import Suite
from game.rhythm import (
    CHART_HOLD, CHART_TAP, AudioClock, BeatGrid, Chart, RhythmOffsets, SongClock, TapCalibration, beat_probe,
)

comptime PROBE_HASH: UInt64 = 17474192215274666454


def beats_seen(grid: BeatGrid, step_us: Int, total_us: Int) -> List[Int]:
    var out = List[Int]()
    var prev = -1
    var t = 0
    var i = 0
    while t <= total_us:
        for e in grid.events(prev, t):
            out.append(e.beat)
        prev = t
        i += 1
        t = i * step_us + ((i * 7919) % 11 - 5) * 300  # +-1.5 ms of jitter
        if t <= prev:
            t = prev + 1
    return out^


def main() raises:
    var s = Suite("game_rhythm")

    var clock = AudioClock(48000, 48000, 20000, True)
    s.check(clock.heard_us() == 980_000, "48,000 frames played at 48 kHz with 20 ms latency: 980 ms heard")
    var song = SongClock()
    song.start(AudioClock(48000, 4800, 20000, True))
    s.check(song.song_us(clock) == 880_000, "a song started at frame 4,800 is at 880 ms, got " + String(song.song_us(clock)))
    s.check(song.press_song_ms(clock, 4.0, 1.0 / 60.0) > 867.33 and song.press_song_ms(clock, 4.0, 1.0 / 60.0) < 867.34, "a press 4 ms into a 16.67 ms window is at 867.33 ms")

    var g120 = BeatGrid(120.0, 4, 250.0)
    var ev = g120.events(0, 1_000_000)
    s.check(len(ev) == 2 and ev[0].beat == 0 and ev[0].at_us == 250_000 and ev[1].at_us == 750_000, "120 bpm, offset 250: beats at 250 and 750 ms in the first second")
    var ev2 = g120.events(1_000_000, 2_250_000)
    s.check(len(ev2) == 3 and ev2[2].beat == 4 and ev2[2].bar == 1 and ev2[2].in_bar == 0, "beat 4 is the downbeat of bar 1")
    s.check(len(g120.events(250_000, 250_000)) == 0 and len(g120.events(249_999, 250_000)) == 1, "a beat counts once, in the frame that reaches its start")

    for bpm in [90.0, 120.0, 128.0, 140.0, 174.0]:
        var g = BeatGrid(bpm, 4, 100.0)
        var fine = beats_seen(g, 1000, 30_000_000)
        var ok = True
        for step in [6944, 16667, 33333]:
            var coarse = beats_seen(g, step, 30_000_000)
            if len(coarse) != len(fine):
                ok = False
            for k in range(min(len(coarse), len(fine))):
                if coarse[k] != fine[k] or coarse[k] != k:
                    ok = False
        s.check(ok, String(bpm) + " bpm: 30 s at 144, 60 and 30 Hz with jitter give beats 0.." + String(len(fine) - 1) + ", none missed or repeated")

    # Tap calibration: 40 taps 37 ms late with -6 .. +6 ms of spread and two stray taps.
    var cal = TapCalibration(BeatGrid(100.0, 4, 0.0))
    for i in range(40):
        var spread = Float64((i * 37) % 13 - 6)
        var late = 37.0 + spread
        if i == 11:
            late = 160.0
        if i == 29:
            late = -90.0
        cal.tap(Float64(i + 1) * 600.0 + late)
    var off = cal.offset_ms()
    s.check(off > 36.0 and off < 38.0, "40 taps 37 ms late (spread 6 ms, 2 strays): offset " + String(off) + " ms, within 1 ms")

    var o = RhythmOffsets()
    s.check(o.rows() == "", "no rows at 0")
    o.audio_ms = 12.5
    o.display_ms = -8
    var o2 = RhythmOffsets()
    var bad = o2.load_rows("access captions on\n" + o.rows() + "rhythm input_ms 900\nrhythm speed 3\n")
    s.check(o2.audio_ms == 12.5 and o2.display_ms == -8 and o2.input_ms == 0, "offset rows round-trip: " + o.rows())
    s.check(bad == 2, "900 ms and an unknown key are 2 bad rows, got " + String(bad))
    s.check(o2.judge_ms(500.0) == 487.5 and o2.draw_song_ms(500.0) == 492.0, "judge 487.5, draw 492")

    var chart = Chart.parse("ludens-chart 1\nbpm 120\noffset 250\nnote 4 lane=1\nnote 6.5 lane=2 kind=hold len=2\nnote 1500ms lane=0  # ms\nnote 2 lane=3 kind=flick\n")
    s.check(len(chart.notes) == 4, "4 notes")
    s.check(chart.notes[0].ms == 1250 and chart.notes[1].ms == 1500 and chart.notes[1].lane == 0 and chart.notes[2].ms == 2250, "sorted: 1250 (beat 2), 1500 ms, 2250 (beat 4)")
    s.check(chart.notes[3].kind == CHART_HOLD and chart.notes[3].ms == 3500 and chart.notes[3].hold_ms == 1000, "beat 6.5 hold of 2 beats: 3500 ms, 1000 ms long")
    s.check(chart.notes[2].kind == CHART_TAP, "kind defaults to tap")
    var errors = 0
    for bad_text in ["bpm 120\n", "ludens-chart 1\nnote 1 lane=1 kind=hold\n", "ludens-chart 1\nnote 1 lane=99\n", "ludens-chart 1\nnote x\n", "ludens-chart 1\nnote 1 len=2\n", "ludens-chart 1\ntempo 3\n"]:
        try:
            _ = Chart.parse(bad_text)
        except e:
            if String(e).startswith("chart line"):
                errors += 1
    s.check(errors == 6, "6 bad charts raise with a line number, got " + String(errors))

    var h = beat_probe(128_000, 4, 37, 16_667, 3600)
    print("beat_probe", h)
    s.check(h == PROBE_HASH, "beat probe hash")
    s.finish()
