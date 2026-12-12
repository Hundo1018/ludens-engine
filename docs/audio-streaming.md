# Streaming music from compressed files

Issue #142, the audio part. `app/audio_stream.mojo` (`AudioStream`) plays an MP3 or a FLAC file through miniaudio's
decoders (dr_mp3, dr_flac), decoding only the frames of the current render block. The mixer owns the streams:

```mojo
var id = mixer.add_stream("calm", flac_bytes^)          # the whole file, kept compressed
mixer.play_stream(id, BUS_MUSIC, gain=0.8, loop=True, loop_start=96000)
mixer.stop_stream(id)
```

From the page: `app_load_audio(app, "calm.flac", bytes)` registers a stream (`.flac` or `.mp3`), and
`app_stream(app, "calm", bus, gain, loop, loop_start)` plays it; a negative bus stops it.

## What happens

- miniaudio converts to stereo f32 at the mixer's rate. A 44.1 kHz file plays in a 48 kHz mixer through its resampler.
- At the end of the file a looping stream seeks to `loop_start` (a frame at the output rate) and reads on inside the
  same block, so a block boundary never adds a gap. A stream that does not loop stops on the block that reaches its end.
- `play` makes a fresh decoder over the same bytes. A seek to 0 is not enough: miniaudio's resampler keeps part of its
  filter history across a seek. Measured on calm.mp3 at 48 kHz: after an earlier read, frame 0 differed by 3e-45.
- Bytes that are no MP3 or FLAC make `add_stream` raise. `app_load_audio` then returns -1.

## Measured (tests/audio_streaming.mojo)

The fixtures are tests/data/stream/calm.flac and calm.mp3. Both are encoded by `scripts/assets/gen_stream_fixtures.py`
from the committed music loops (calm_pad on the left, calm_perc on the right): 192000 frames, 4 s.

| | f32 clip in memory | FLAC 48 kHz | MP3 44.1 kHz, 128 kbit/s |
|---|---|---|---|
| bytes | 1,536,000 | 123,963 (12.4x smaller) | 65,220 (23.6x smaller) |
| decode cost per 512-frame block (10.7 ms), native | | 6.9 to 8.2 µs | 69 to 76 µs |
| frames after decoding at 48 kHz | 192000 | 192000 | 192000 |
| step from the last frame to the first (largest step in the file) | | 0.009 (0.228) | 0.013 (0.153) |

- **FLAC decode against the source.** The int16 FNV-1a of the decode equals the hash of the source samples
  (`tests/data/stream/stream.json` `pcm_fnv`).
- **Streamed against a whole-file decode.** A render in blocks of 256, 441 and 4096 frames equals a single read of the
  file bit for bit, for both files. For the MP3 that includes the resampler.
- **Loops.** After 195000 frames the loop has gone back once, and frames 192000.. equal frames 0... With
  `loop_start=96000` the second half of the loop repeats exactly. A `loop_start` past the end stops the stream instead of
  spinning.
- **Mixer.** With no voice there is no ducking, so the mixer output equals the decode times the gain, exactly.
- **MP3 length.** dr_mp3 reads the LAME header's encoder delay and padding. calm.mp3 decodes to exactly 192000 frames,
  with the first non-zero frame at 1, so it loops without a gap.

`pixi run -e wasm audio-stream-same` builds `app/audio_stream_parity.mojo` native and wasm64 and compares six sample
streams, bit for bit or within `scripts/parity_tol.py`'s tolerance (presentation output, AGENTS.md), and the loop count.
The wasm module gets the two files from node. The hashes cover each file decoded whole and in 441-frame blocks, a FLAC
loop from frame 96000, and the mixer playing both looping streams, plus the loop counts. All seven are equal:

```
flac whole decode                    native 5323881173494884232  wasm64 5323881173494884232  equal
mp3 whole decode (44.1 -> 48 kHz)    native 6969050499694005064  wasm64 6969050499694005064  equal
mixer: flac music + mp3 sfx, looping native 15928820776522557117  wasm64 15928820776522557117  equal
```

`pixi run -e wasm test-audio-app` loads calm.flac into the real app under node and plays it on the ambience bus
(RMS 0.131 over 1 s). A negative bus then gives silence.

## Not done (rest of #142)

- The page does not fetch any `.flac` / `.mp3` yet. `assets/audio/` holds only `.lsound` clips, and the music still
  plays from them.
- The whole compressed file is in memory. Reading it in pieces as it plays (miniaudio-mojo's decoder over a stream you implement, reading from a
  fetch or a file) is not done. No Ogg Vorbis: the miniaudio build has no stb_vorbis.
- Decoding runs on the audio render call. At 76 µs per 10.7 ms block an MP3 costs 0.7 % of one core. Decoding ahead on a
  worker is not done.
- Video playback and voice chat are not started.
