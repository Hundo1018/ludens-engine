# Spatial audio (issue #137, a sub-issue of #120)

Phases 1 to 3 are built (phase 1 in #120, `docs/audio.md`; occlusion and reverb zones below); phase 4, HRTF, is not. Decided 2026-11-23: on the roadmap now, built later. This note records what each layer already offers,
what the engine lacks, and the phases.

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
4. **HRTF**, for headphones. Two options:
   - our own convolution in wasm with a public HRTF set (SOFA format);
   - a binding to Steam Audio or Resonance Audio (both Apache-2.0 C libraries that can be built to wasm).

   Measure CPU cost against the number of voices.

## Acceptance

- **Phase 1:** a test places a source to the left, to the right and behind the listener, at 1, 10 and 100 m, and
  checks gain and pan against the attenuation model.
- **Phase 2:** a wall between source and listener lowers the gain and cuts high frequencies. Removing the wall
  restores both.
- **Every phase:**
  - the audio output is bit-identical between the native and wasm builds for the same input;
  - the per-frame mixing cost is reported for N voices.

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

