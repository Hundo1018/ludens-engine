# Rhythm timing

`game/rhythm.mojo` (issue #217) gives a rhythm game its clock, its beats, the player's latency offsets and a chart format.
It holds no judgement windows or scoring: the game compares the times itself.

## The audio clock

A press has to be compared with what the player heard, not with the frame it arrived in. Before each `app_frame` the web
shell calls `app_audio_clock(app, played_frames, rate, latency_us)` with the frames the audio worklet has played and the
browser's `baseLatency + outputLatency`; the game reads it as `GameInput.audio` (an `AudioClock`, `valid` False until the
audio has started):

    heard_us = played_frames * 1e6 / rate - latency_us

`SongClock.start(input.audio)` in the step that starts the track; then `song_ms(input.audio)` is the song time heard now,
and `press_song_ms(input.audio, input.press_ms("hit"), frame_dt)` the song time of a press (#209 gives the press's time in
the frame window). The played count moves by the worklet's 128-frame blocks (2.7 ms at 48 kHz). When the audio restarts
(the page went to the background and back) the count starts again from 0, so start the song clock again then.

## Beats and bars

`BeatGrid(bpm, beats_per_bar, offset_ms)`: beat 0 starts at `offset_ms` of the song. `events(prev_us, now_us)` lists the
beats that start in (prev, now] as `BeatEvent(beat, bar, in_bar, at_us)`; pass the song time of the previous and this frame
and every beat comes once, whatever the frame rate. `beat_at(song_us)` is the beat under a time.

## Latency offsets and calibration

`RhythmOffsets` holds three player settings in ms: `audio_ms` (sound reaches the ear later), `input_ms` (presses are
reported later), `display_ms` (draw notes this much ahead). `judge_ms(press_song_ms)` removes the first two from a press,
`draw_song_ms(song_ms)` adds the third. `rows()` writes `rhythm audio_ms 12` rows for values that are not 0 and
`load_rows` reads them (-500 .. 500 ms). The engine's profile has no game rows yet, so a game keeps them in a file of its own.

`TapCalibration(grid)`: play a metronome on `grid`, `tap(song_ms)` on each press; `offset_ms()` is the mean distance to the
nearest beat after dropping the lowest and highest fifth (0 under 5 taps).

## Charts

```
ludens-chart 1
bpm 120
offset 250                         # ms of beat 0
beats_per_bar 4
note 4 lane=1                      # beat 4, a tap
note 6.5 lane=2 kind=hold len=2    # a hold of 2 beats
note 1500ms lane=0 kind=flick      # a time in ms
```

`Chart.parse(text)` raises `chart line N: ...` on a bad row (an unknown row or key, a lane outside 0 .. 63, a hold without
`len`, `len` on a note that is not a hold). Notes come sorted by `ms`, with `hold_ms` for holds.

## Measured

- `tests/game_rhythm.mojo` (`test-game`): 22 checks. At 90, 120, 128, 140 and 174 bpm, 30 s stepped at 1 ms and at 144, 60
  and 30 Hz with +-1.5 ms of jitter give the same beats 0 .. N, none missed or repeated. 40 synthetic taps 37 ms late
  (spread +-6 ms, two stray taps at +160 and -90 ms) calibrate to within 1 ms of 37. The chart example parses to 1250,
  1500, 2250 and 3500 ms (the hold 1000 ms long); 6 bad charts raise with a line number.
- `tests/test_rhythm.mjs` (`test-rhythm`, wasm64 under node): the beat events of 3,600 frames of 16.667 ms at 128 bpm hash
  to 17474192215274666454 on both builds; 30 frames run with `app_audio_clock` set before each.
