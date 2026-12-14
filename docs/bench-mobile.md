# Phone measurements: route A and B, Godot on the same phones (#21, #22, #25)

These issues need real phones (and #22 a Play Console account), so this repo ships the steps as one script,
`scripts/phone_check.py`, for the person who has the phones. Every step writes JSON under `build/phones/`; `report`
turns it into the tables below and the CSV #25 asks for. This page holds the dry run on a 4-core Linux container
(2026-12-12): the same steps with a desktop Chrome in place of the phone's, and Godot headless in place of its Android
export. Phone rows are added when someone runs the script on phones.

## Steps

On the computer (once, about 2 minutes):

```sh
pixi run -e wasm build-web
pixi run -e wasm w2c-host
pixi run -e wasm phone-check -- prepare
```

`prepare` builds `build/bench.wasm` (`app/bench.mojo`), stages `build/phones/site/` (the web shell plus
`scripts/phone/bench.html`), and records the reference every phone is compared with in `build/phones/reference.json`:
the demo game's world hash after 300 ticks (`scripts/game_run.mjs`), the bench hashes under node and under wasm2c here
(they must be equal), and an arm64-v8a build of the wasm2c bench with NDK r30 at API 26 whose LOAD segments must all be
16 KB aligned.

Per phone, with USB debugging on:

```sh
python3 scripts/phone_check.py inventory                         # model, SoC, GPU, Vulkan, RAM, Android, Chrome, WebView
python3 scripts/phone_check.py web --serial <S>                  # route A in the phone's Chrome
python3 scripts/phone_check.py native --serial <S> --apk --sustain 300   # route B, the APK, 5 minutes back to back
python3 scripts/phone_check.py godot --godot <Godot 4.5.1> --engine default --serial <S> --sustain 300
python3 scripts/phone_check.py godot --godot <Godot 4.5.1> --engine jolt --serial <S> --sustain 300
python3 scripts/phone_check.py report --csv docs/bench-mobile.csv
```

- `web`: `adb reverse tcp:8000` and a local server with COOP/COEP (localhost is a secure context, so WebGPU is
  allowed), Chrome started by intent, its DevTools socket forwarded (`adb forward tcp:9333
  localabstract:chrome_devtools_remote`); then `scripts/phone_web.mjs` over CDP checks `WebAssembly.Memory({address:
  'i64'})`, reads the WebGPU adapter, runs the game page `?manual&seed=0` 300 ticks and compares the hash, times 600
  drawn frames (CPU per `step`, p50 / p95), counts frames per second on the normal page for 10 s, and runs the bench
  scenes from `bench.html`. The hashes must equal the reference.
- `native`: pushes the arm64 bench to `/data/local/tmp`, runs it 3 times under `/system/bin/time -v` (peak RSS), and
  compares the hashes; `--apk` also runs `scripts/android_apk.py --run` on that phone and records start time
  (`am start -W`, TotalTime) and APK size; `--sustain 300` runs the 1000-body scene back to back for 300 s and prints
  the last block's time over the first.
- `godot`: writes a Godot project in `build/phones/godot-<engine>/` (`scripts/phone/godot/main.gd`), exports a release
  APK for arm64-v8a, installs it, starts it (start time), samples `dumpsys meminfo` every 5 s (peak RSS) and reads the
  result line from logcat. Godot's editor settings must have the Android SDK and the export templates of that exact
  version. Without `--serial` it runs here, headless, `--fixed-fps 60` (one tick per frame, no waiting).
- The game's own APK is `pixi run -e wasm android-apk` (debug) or `-- --aab` (release bundle, `docs/native-shell.md`).

Devices table to fill (from `inventory`):

| phone | SoC | GPU | Android | Chrome | WebView | RAM | runs route A | runs route B |
|---|---|---|---|---|---|---|---|---|
| | Qualcomm | Adreno | | | | | | |
| | | ARM Mali | | | | | | |
| (low end) | | | | | | | | |

## The scenes

The same definitions in `app/bench.mojo` and `scripts/phone/godot/main.gd`: a static floor box (half extents 400 x 1
x 400 at y = -1), unit cubes (half 0.5, mass 1), fixed tick 1/60 s, gravity 9.81.

- `boxes n`: n cubes in one layer on the floor, a square grid at 1.2 m spacing. Per frame one tick, then the pose
  gather (ours: positions into the staging array; Godot: transforms into one MultiMesh). n = 100 (600 frames), 1000
  (300), 10000 (60).
- `stack`: 10 cubes in one column with a 0.01 m gap, 600 ticks (10 s); the largest horizontal distance any cube moves
  from its start. A stack that stays up drifts by micrometres to millimetres; one that falls over drifts by metres.

Each Godot scene runs in a new physics space, so contacts and sleep state of one scene do not carry into the next (run
after the other scenes in the same space, the stack drifted 297 mm instead of 11.8 mm with Jolt).

## Dry run on this machine (2026-12-12)

4-core x86-64 container, no GPU (Chrome drew through SwiftShader). Ours is one thread on every route. Godot 4.5.1
stable (official build, SHA-512 checked against the release's SHA512-SUMS.txt), headless.

Reference: game world hash after 300 ticks 12360974159558154732 (node and the desktop Chrome agree). #21 names
13883357122404866714, a hash of the demo world when the issue was written (2026-11); the demo has changed since, so the
script compares against what `prepare` computes from the current build. Bench hashes, the same under node, wasm2c and Chrome:

| scene | hash |
|---|---|
| boxes 100 | 16678631524742340064 |
| boxes 1000 | 5209369188769295226 |
| boxes 10000 | 3818850694891941993 |
| stack | 12638177023620253994 (drift 1421 µm) |

Physics time per tick, ms (ours: median of the measured frames; Godot: the time from the end of the
script's physics callback to its next frame callback, which holds the physics step of that frame):

| engine | 100 p50 | 100 mean | 1000 p50 | 1000 mean | 1000 p95 | 10000 p50 | 10000 mean | 10000 p95 | stack drift µm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| ours, A (desktop Chrome, wasm64) | 0.185 | | 2.035 | | | 163.6 | | | 1,421 |
| ours, B (wasm2c, x86-64 here) | 0.132 | | 1.868 | | | 159.0 | | | 1,421 |
| ours, node (wasm64) | 0.302 | | 2.136 | | | 183.9 | | | 1,421 |
| Godot Physics, 1 thread | 0.002 | 0.024 | 0.002 | 0.367 | 3.263 | 33.0 | 21.2 | 52.2 | 83,531 |
| Godot Physics, all cores | 0.002 | 0.023 | 0.002 | 0.319 | 2.758 | 24.4 | 15.8 | 37.1 | 83,531 |
| Jolt, 1 thread | 0.004 | 0.019 | 0.004 | 0.258 | 2.308 | 19.1 | 11.6 | 26.4 | 11,847 |
| Jolt, all cores | 0.004 | 0.023 | 0.004 | 0.147 | 1.329 | 8.7 | 5.3 | 13.8 | 11,847 |

Ratios from these numbers, one thread each: at 10000 bodies ours (wasm2c, 159.0 ms p50) takes 4.8x Godot Physics (33.0)
and 8.3x Jolt (19.1); at 1000 bodies ours (1.868 ms) against the means 0.367 and 0.258 is 5.1x and 7.2x. Godot's
medians at 100 and 1000 are the cost of a world where every body sleeps (0.002 to 0.004 ms); its means include the
first ticks before they sleep. The stack: ours drifts 1.4 mm, Jolt 11.8 mm, Godot Physics 83.5 mm (none fell over).

Desktop Chrome, route A, the rest of `web`: memory64 yes; CPU per drawn frame of the demo game 0.22 ms p50, 0.31 ms
p95; the normal page 60.08 frames per second over 10 s. Sustained run here (wasm2c, 1000 bodies, 20 s, 13 blocks):
1.715 ms first block, 1.730 last, ratio 1.01; Jolt 15 s, 108 blocks, ratio 1.00.

## Deviations from #25's rules

- Sleeping: both engines put resting bodies to sleep, but Godot's step falls to 0.002 ms once all sleep and ours stays
  at 0.13 ms for 100 bodies; why ours costs that much at rest has not been measured.
- Threads: ours is one thread on every route (the bench module is built without threads). Godot is measured both
  ways; `--threads 1` sets `threading/worker_pool/max_threads=1`, and Jolt's numbers change with it (10000 bodies:
  19.1 ms p50 on one thread, 8.7 on all cores).
- Solver iterations: not matched. Godot Physics has `physics/3d/solver/solver_iterations`, Jolt its own velocity and
  position steps, ours core's defaults; every side is left at its defaults.
- Timing: ours times the tick inside the module; Godot's `Performance` monitors are refreshed only once a second, so
  the Godot script times from its physics callback to its frame callback with Godot's microsecond clock. That interval also holds
  Godot's own work between the two callbacks, so it is an upper bound of the step.
- Frame time on the phone (screen resolution, vsync the same on both sides) is only in the Godot export and in the web
  route's paced count; the bench scenes of route B draw nothing.

## The app on a phone: suspend, licenses screen, crash reports (#199, #370, #147)

The CI emulator is x86_64, so these run on arm64 only on a real phone. With USB debugging on and one phone attached:

```sh
pixi run -e wasm build-wasm
ANDROID_SERIAL=<S> pixi run -e wasm android-apk -- --run --expect build/w2c/report.json
```

`--run` does on the phone what the emulator job does: the hashes against node, then `check_suspend` (#199: Home,
`LUDENS_SUSPEND` with the autosave written, back to the app, `LUDENS_RESUME`, then `am kill` in the background and
`LUDENS_RESTORE` with the hash at the suspend), `check_licenses` (#370: the screen opens with L and with the pad's (c) button, Page Down scrolls it, Back closes it)
and `check_telemetry` (#147: taps Send on the consent screen, crashes the game from the console, relaunches, and the
collector on the computer, reached through `adb reverse tcp:8147`, must receive the report byte for byte with frames
named from the unstripped `libludens.so`, at least one `w2c_app_` frame, then the (i) button withdraws). Keep
`build/android/report.json`, `build/android/telemetry/` and the logcat it prints.

By hand on the same phone, because no script reaches them:

| issue | what | record |
|---|---|---|
| #199 | swipe the app away from recent apps, then start it; lock the screen for 1 minute; take a phone call (or an alarm) over the game; Doze (`adb shell dumpsys deviceidle force-idle`, wait, `unforce`) | after each: does the game come back to the frame it left, and the `LUDENS_SUSPEND` / `LUDENS_RESUME` / `LUDENS_RESTORE` lines (`adb logcat -s ludens`) |
| #370 | open the licenses screen with the pad's (c) button on the smallest phone; scroll to the end with a finger and with a fling | can the text be read at arm's length, how long the fling to the last page takes, a screenshot of the first page |
| #147 | the crash report from an arm64 phone: `fault_pc` reads the aarch64 `pc` register, which neither the emulator nor CI runs | the report's first frames (`python3 scripts/telemetry_read.py build/android/telemetry/*.bin`) and whether the innermost one is a `w2c_app_` function |

## What still needs phones or a Play Console

| issue | needs | the script's step |
|---|---|---|
| #21 | two phones with different GPU vendors; route A results (memory64, adapter, first frame, frame time against desktop, hash), route B1 (memory64 runtime and wgpu-native on Vulkan) and B2 (the hash on the phone), then the A or B decision with these numbers | `inventory`, `web`, `native --apk` |
| #22 | the Play internal test track (a Play developer account), install from Play and the same hash; an editor app and a player app; the same AAB twice from one commit | AAB, signing, 16 KB alignment and bundletool already run in `android-apk --aab` (`docs/native-shell.md`); none of the Play steps |
| #147, #199, #370 | one arm64 phone; the scripted checks and the table above | `android-apk -- --run` |
| #25 | at least three phones (Qualcomm and ARM GPUs, one low end); per phone frame time p50 / p95, start time, APK size, peak RSS, 5 minutes sustained, stack drift; one issue per item Godot wins | `native --apk --sustain 300`, `godot ... --sustain 300` (both engines), `report --csv` |

On 12-09 the native route was decided (Mojo → wasm-rt → app.wasm → wasm2c), so B1 (a wasm runtime on the phone) and
B2 (Mojo straight to AArch64) are only needed again if #21's numbers ask for them.
