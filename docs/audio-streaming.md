# Streaming music from compressed files

Issue #142, the audio part. `app/audio_stream.mojo` (`AudioStream`) plays an MP3 or a FLAC file through miniaudio's
decoders (dr_mp3, dr_flac), decoding only the frames of the current render block. A packed file over 256 KB is not loaded:
it is read in pieces of 64 KB while it plays, by the same path on the web, Linux and Android.

A game does nothing for that. It puts `music/theme.mp3` in its pack and plays it by name:

```mojo
def sound(mut self, mut out: SoundOut) raises:
    out.play_stream("theme", BUS_MUSIC, 0.8, loop=True, loop_start=96000)   # docs/game-look.md
```

In the shell the mixer owns the streams:

```mojo
var id = mixer.add_stream("calm", flac_bytes^)                          # a whole file in memory, kept compressed
var id = mixer.add_stream_file("theme", "theme.mp3", size)              # a packed file, read in pieces
mixer.play_stream(id, BUS_MUSIC, gain=0.8, loop=True, loop_start=96000)
mixer.stop_stream(id)
```

| Export | |
|---|---|
| `app_list_stream(app, "theme.mp3", size)` | what a shell calls for each `.mp3` / `.flac` of the pack. 0: registered, the shell only keeps where the file is; 1: 256 KB or less, hand it over whole; -1: refused |
| `app_load_audio(app, "calm.flac", bytes)` | a whole file |
| `app_stream(app, "calm", bus, gain, loop, loop_start)` | play; a negative bus stops |
| `app_stream_report(app)` | JSON per stream: frames, loops, `waits` and `late` (below), bytes held now and at most |

## Reading in pieces

| | |
|---|---|
| held while playing | at most 458,752 bytes (7 pieces) for an MP3, or a FLAC with the usual blocks of 4096 samples; 720,896 (11 pieces) when it loops, because the next pass is decoded beside it |
| held while not playing | nothing |
| large FLAC blocks | the bound grows with the block size: 851,968 bytes measured for blocks of 65535 samples at 16 bit. A file whose blocks may need more than 1 MiB ahead is refused with a message |
| late piece | silence, and the music goes on from the same frame: none is skipped. `waits` counts the times, `late` the silent frames |
| after a wait | it starts again with one more piece than it needs, so a slow server does not stop it every few blocks |
| damaged, cut off or missing file | that stream stops, the reason is printed, the game goes on |
| server without byte ranges | the page downloads the file once and keeps it. It plays, and the memory is not saved |
| offline page | `sw.js` cuts the ranges out of its cached copy |

The pieces come through `os_asset_request(id, name, offset, length)`, the background reading of `docs/streaming.md`, ahead of
whole files that wait. miniaudio takes a read without bytes for the end of the file, so the stream decodes only when
all bytes the next 1024 frames can need are here.

A loop does not seek. A second decoder starts at the beginning of the file while the first plays, decodes up to `loop_start`
at four times the speed of playback, and takes over at the end. Seeking in an MP3 decodes from the start as well, all at
once, and would need the whole file there. If the track's end comes before the second decoder reached `loop_start`
(a `loop_start` beyond 4/5 of the file), the loop is silent until it has.

An MP3's ID3v1 and APE tags at the end of the file are left out. dr_mp3 otherwise takes them for a broken frame and drops
the last 26 ms.

### Measured

`pixi run -e wasm music-stream`: tracks of 300 s (MP3 at 192 kbit/s, 16-bit FLAC of pink noise and tones), the same module
under node, in the Linux shell and in headless Chrome on one machine. Every sample equals the one the file held whole gives.

| | MP3 | FLAC |
|---|---:|---:|
| file, held in memory before | 7,201,197 | 25,976,011 |
| held at most now | 393,216 | 393,216 |
| first sound after `play`: Linux / node / Chrome, ms | 11 / 30 / 90 | 8 / 38 / 25 |
| a server that takes 300 ms a read: first sound, ms | | 675 |

All of the pack's four tracks together: 123 MiB of linear memory before, 34 MiB now. A server that stood still for 30 s of
an MP3: one wait, 18.0 s of silence, every frame played. tests/audio_pieces.mojo compares ten kinds of file (tags, pictures, 96 kHz,
mono, block sizes 16 to 65535) in render blocks of 128, 256, 441 and 4096 frames, with pieces late and out of order, and 100
copies with changed bytes.

## What happens

- miniaudio converts to stereo f32 at the mixer's rate. A 44.1 kHz file plays in a 48 kHz mixer through its resampler.
- At the end of the file a looping stream goes on at `loop_start` (a frame at the output rate) inside the same block, so a
  block boundary never adds a gap. A stream that does not loop stops on the block that reaches its end.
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

- The example's own music (`assets/audio/`) still plays from `.lsound` clips.
- No Ogg Vorbis: the miniaudio build has no stb_vorbis.
- Android reads the pieces with the same code as Linux, except for the file access itself (`AAsset_seek64` on an entry that
  is not compressed in the APK). That part is compiled, not run with a long track.
- Decoding runs on the audio render call. At 76 µs per 10.7 ms block an MP3 costs 0.7 % of one core. Decoding ahead on a
  worker is not done.
- Video playback and voice chat are not started.
