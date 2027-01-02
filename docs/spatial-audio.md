# Spatial audio (issue #137, a sub-issue of #120)

All four phases are built: positioned sounds (#120, `docs/audio.md`), occlusion, reverb zones and headphone placement (below).
"What exists" and "What is missing" are the state of 2026-11-23, before phase 1.

#120 (E26, `docs/capability-gaps.md`) already asks for the basic 3D part: a listener on the camera and positioned
emitters with attenuation and panning through the spatializer. Phase 1 below is that item. #137 adds occlusion,
reverb zones, HRTF and impact sounds at core's contact positions.

## What exists

- **miniaudio-mojo** wraps miniaudio's standalone 3D DSP in `src/miniaudio/spatializer.mojo`:
  - `SpatializerListener`: position, facing, world up, velocity, cone, speed of sound.
  - `Spatializer`: position, direction, velocity, attenuation model with distance and gain limits and rolloff, cone,
    doppler, master volume.

  Bindings and API have tests, and the library builds for wasm. It does distance attenuation, panning and doppler. It
  has no HRTF, so it cannot place a sound in front of, behind, above or below the listener.
- **ludens-core:**
  - Contact events carry position and impulse (C-ABI 0.6), so impact sounds have a place.
  - World ray queries can test occlusion.
- **This engine:**
  - `GameMode.cues()` returns cue numbers and `sounds()` returns stereo clips.
  - `app/sim.mojo` mixes through miniaudio's `Scene`.

  Mixing runs inside the wasm module, so web and native hear the same result.

## What is missing

- **Cue position:** cues carry no position, so every sound plays non-spatially.
- **Listener:** it does not follow the camera.
- **Spatializer:** the mixer does not use it.
- **Occlusion and reverb:** there is neither.

## Phases

1. **Positioned cues** (#120's 3D item). Built: `GameMode.positioned_cues()`, `SoundCue`, `Mixer`.
   - A cue carries position, velocity and gain.
   - Each playing voice gets a `Spatializer`.
   - The listener is set from the camera every frame.
   - Impact sounds take the position of core's contact events.
2. **Occlusion.** Built in `app/audio_space.mojo`, used through `Mixer.set_occlusion(voice, amount)`.
   - The game counts the surfaces between the listener and the source with core's `ray_cast_all`, which gives one
     entry per convex collider the ray enters. `occlusion_amount(n)` turns the count into an amount: 0, 0.5, 0.75 and
     so on.
   - At amount a, the gain is 1 - 0.6 a. A one-pole low-pass corner moves from 20 kHz to 700 Hz in even log steps,
     reaching 3.7 kHz at a = 0.5.
   - The voice glides to a new amount over 30 ms.
3. **Reverb zones.** Built in `app/audio_space.mojo`, used through `Mixer.set_reverb_zones` or `set_reverb`.
   - The reverb has Freeverb's layout: eight damped combs and four allpasses, with the right channel 23 samples
     longer. It is fed by the Sfx, Ambience and Voice buses (`set_reverb_send`).
   - A zone is a box with a fade margin, a room size, damping and a wet level. The listener's position blends the
     zones it is in, and the wet level fades out at the faces.
   - Outside every zone the reverb is not run. A game with no zones and no occlusion gets the same bytes as before:
     the first six `audio-same` values did not change.
4. **HRTF**, for headphones. Built in `app/hrtf.mojo`: see "Headphones".

## Acceptance

- **Phase 1:** a test places a source to the left, to the right and behind the listener, at 1, 10 and 100 m, and
  checks gain and pan against the attenuation model.
- **Phase 2:** a wall between source and listener lowers the gain and cuts high frequencies. Removing the wall
  restores both.
- **Every phase:**
  - the audio output is bit-identical between the native and wasm builds for the same input;
  - the per-frame mixing cost is reported for N voices.

## Headphones

With the player's setting `headphones on` (`game/access.mojo`, saved in the profile; off by default) a positioned sound goes
through the filters of a measured head instead of left / right panning, so that ahead, behind, above and below sound
different. It is for headphones: on speakers each ear hears both channels and the filters only colour the sound. A game
does nothing for it except offer the setting; `Mixer.set_headphones` is the call underneath.

| What | How |
|---|---|
| The head | `assets/audio/head.lhrtf` (37 594 bytes): subject D1, a Neumann KU100 dummy head, of the SADIE II database (Apache-2.0). `assets/audio/README.md` has the source and the command that makes the file |
| Loading | it is in `audio/index.txt`, so the page and the Android shell hand it to `app_load_audio` with the music. A game with its own page copies it and does the same (`scripts/check_audio_asset.py` `copy_to_build`). Without it the setting changes nothing |
| Another head | `python3 scripts/assets/convert_hrtf.py <file>.sofa <name>.lhrtf`, any SOFA file of impulse responses at 48 kHz |
| Direction to filter | 17 x 17 directions on an octahedron unfolded to a square; the 4 around a direction are blended. Only + - * /, so native and wasm64 agree |
| One ear | a minimum-phase filter of 64 samples after a whole-sample delay (0 to 33 samples); the right ear is the left one mirrored |
| A source or head that moves | a block with a new direction is filtered with the old and the new filters and crossfaded |
| Distance, Doppler, occlusion, buses, reverb | as without the setting |
| Level | the mean power over all directions equals panning's |
| `mono on` | turns it off: the sum of the two ears would only colour the sound |

Left out: individual heads (a stranger's ears place sounds less well than one's own, above and below most of all), and a change of
the filters for sources closer than about 1 m.

Why our own filters and not Steam Audio or Resonance Audio: what is needed is one table and one loop (about 250 lines);
their builds bring their own scene, threads and FFT, and would have to be built for wasm64 and checked against native.

### Measured

`pixi run -e wasm test-headphones` (20 checks), `scripts/assets/convert_hrtf.py` and `pixi run -e wasm audio-bench`:

- **Against the head's own 8802 measured directions** (third octaves from 200 Hz to 16 kHz, root mean square per direction): 0.96 dB off on
  average, 1.9 dB at the 95th percentile, 4.9 dB at worst. Part of that is the averaging of the two ears. Time between the
  ears: 10 us off on average, 51 us at worst, of up to 685 us.
- **Size.** 13 x 13 directions: 1.06 dB, 22 KB. 25 x 25: 0.83 dB, 81 KB. 128 samples instead of 64: 0.94 dB, 75 KB.
- **Ahead, behind, above, below:** identical samples with panning; at least 3.8 dB apart from each other with the head.
- **Level:** 0.07 dB below panning over 60 directions.
- **Clicks**, as the largest step between two samples of a 300 Hz tone: 0.016 at rest, 0.017 when the source jumps to another place every
  block, 0.015 when the head turns 10 times a second, 0.018 when the setting is switched. Without the crossfade: 0.27.
- **Native == wasm64:** the last value of `audio-same`, equal bits.
- **Cost per 128-frame block** (2.667 ms of audio), wasm64 under node, on a shared 4-core container:

  | Voices | Panning | Headphones, at rest | Headphones, the listener turning |
  |---|---|---|---|
  | 1 | 0.017 ms | 0.022 ms | 0.023 ms |
  | 8 | 0.037 ms | 0.039 ms | 0.056 ms |
  | 16 | 0.034 ms | 0.071 ms | 0.105 ms |
  | 24 | 0.046 ms (1.7 %) | 0.100 ms (3.7 %) | 0.151 ms (5.7 %) |

Nobody has judged by ear how well it places sounds; the checks above compare it with measurements only.

## Measured (phases 2 and 3)

`pixi run -e wasm test-spatial-audio` (`tests/spatial_audio.mojo`, 14 checks) on 4 s of white noise from a voice
6 m in front of the listener.

| Condition | Level (RMS) | High-frequency measure |
|---|---|---|
| Clear line | 0.0241 | 0.0340 |
| Behind one wall found by `ray_cast_all` (amount 0.5) | 0.0075 | 0.0060 |
| Wall removed | 0.0241 | 0.0343 |

- **Highs:** the measure is the RMS of the first difference. Relative to the level, it falls from 1.41 to 0.80.
  After the wall is removed, level and highs are back within 5 %.
- **Reverb decay to -60 dB:** 0.87 s with room 0.3, 3.02 s with room 0.85.
- **Zones:** 1 m into a 2 m fade gives half the wet level. Two zones blend by weight. A listener outside every zone
  hears output bit-identical to a mixer without zones. Inside a hall (wet 0.5, room 0.85) the mix is 1.10 times as
  loud as the dry mix.
- **Native == wasm64:** `pixi run -e wasm audio-same` value 7 is a 900-block walk through two zones with a voice going
  behind 0, 1 and 2 walls, and it is equal on both.
- **Cost per 128-frame block** (2.67 ms of audio), 16 positioned voices, native:

  | Setup | µs per block |
  |---|---|
  | 16 voices | 42 |
  | all occluded | 53 |
  | all occluded, with reverb | 69 |

  The timings move by about 10 µs between runs on this container.

