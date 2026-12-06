# Native shell probe: one app.wasm, compiled ahead of time by wasm2c

Status on 2026-12-06: a Linux probe, not a shipping shell. It answers one question: can the same `build/app.wasm` that
the web shell loads run as a native program with the same results, and draw through wgpu-native, so that desktop and
Android shells can share one module (core ROADMAP 17.104 measured the physics side of this).

```sh
pixi run -e wasm build-wasm
pixi run -e wasm w2c-host                      # headless build: hashes against node, frame timing
pixi run -e wasm w2c-host -- --gpu             # also the wgpu-native build: draw, capture one frame, time it
pixi run -e wasm w2c-host -- --bench           # also B3 (app/bench.mojo): native Mojo serial, node, wasm2c
```

`scripts/w2c_host.py` gets WABT 1.0.41, simde and wgpu-native 29.0.1.1 (the pin in wgpu-mojo's `pixi.toml`) through
`pixi exec`; they are not in the lock. On a machine without a GPU, wgpu-native picks Mesa's lavapipe (a Vulkan driver
that renders on the CPU) when it is installed.

## Pieces

| File | What it does |
|---|---|
| `scripts/w2c_host.py` | wasm2c `--enable-memory64 --enable-tail-call`, fixes the split local declarations WABT 1.0.41 writes, removes the memory64 range checks (trusted module, as in 17.104), clang `-O3 -march=x86-64 -ffp-contract=off`, runs the binary and `scripts/game_node.mjs`, compares, writes `build/w2c/report.json` |
| `shell/native/w2c_host.c` | `main` and the `host_*`, `os_*` (in-memory files, results delivered between frames like the web host's Promise callbacks) and `net_*` (no socket) imports. Runs the `game_node.mjs` script and prints the same JSON |
| `shell/native/w2c_wgpu.c` | the 16 wgpu imports that cannot be generated: adapter and device requests, buffer mapping, mapped ranges, adapter info, the surface (headless: a texture stands in for the window) |
| `scripts/w2c_wgpu_gen.py` | the other 53 wgpu imports from `wgpu-mojo/web/webgpu_layout.json` into `build/w2c/gpu/wgpu_imports.c` |
| `shell/native/w2c_bench.c` | host for `build/bench.wasm` (B3) |

How the wgpu imports map:

- Handles are native pointers, passed through as 64-bit numbers (wasm64 has the same struct layout as LP64 native).
- A pointer inside a descriptor is a wasm offset. Each descriptor is copied to a scratch arena and its pointers are
  rebased onto the wasm memory; nested arrays and `nextInChain` structs (by `sType`) are copied the same way.
- Callbacks are queued and delivered from `wgpuInstanceProcessEvents`, where the web host delivers them too. They call
  the module's function table entry with the wasm argument order the web host uses.
- `wgpuBufferGetMappedRange` returns a copy in wasm memory; `wgpuBufferUnmap` copies it back.

## Measured (2026-12-06, 4-core container, clang 18.1.3, node 22)

Build: `app.wasm` 4,083,258 bytes, 76 imports → C 49.5 MB / 1,141,267 lines (wasm2c 0.8 s) → object 7.7 MB
(clang -O3 82–94 s, one translation unit) → executable 7.2 MB.

Same results as node in every run (3 runs each, 600 and 6000 stats frames):

| field | value |
|---|---|
| meshHash | 1985477819491230858 |
| game hash | 16719938116476347502 |
| audio RMS after the jump | 0.11218794090582637 |

The wgpu-native build gives the same two hashes and draws the scene and the HUD text on lavapipe
(llvmpipe, Mesa 25.2.8); the capture arrives one frame after it is asked for.

Per frame, last 300 of N frames, median of 3 runs (`app_frame_stats`, microseconds):

| N | segment | node (V8) | wasm2c | node / wasm2c |
|---:|---|---:|---:|---:|
| 600 | step | 28.8 | 10.3 | 2.79 |
| 600 | frame | 31.9 | 10.9 | 2.93 |
| 6000 | step | 20.3 | 9.9 | 2.05 |
| 6000 | physics | 13.4 | 7.7 | 1.74 |
| 6000 | frame | 21.8 | 10.4 | 2.09 |

B3 (1e3 / 1e4 boxes, one core): wasm2c 0.82–1.05× native Mojo, node 1.14–1.15×.

wgpu-native build, 6000 frames: step 25.2 µs, draw (encode + submit) 562 µs, frame 595 µs. lavapipe rasterises on the
CPU, so the draw figure says nothing about a real GPU; the step is slower than the headless build's 9.9 µs with
lavapipe's threads on the same 4 cores (not investigated).

## Android (2026-12-06)

`--android` compiles the same `build/w2c/app.c` with the Android NDK r30 (LTS; downloaded to `build/ndk/` and checked
against the SHA-1 Google publishes) into executables for arm64-v8a and x86_64, API 26. Each is about 7.0 MB, takes
87–91 s to compile in this container, and every LOAD segment is 16 KB aligned (Play's rule for native code from
2027-02-01). simd128 goes through simde to NEON on arm64.

`.github/workflows/android.yml` checks them where this container cannot (no KVM, no arm64):

| Job | Runs | Compared with |
|---|---|---|
| `build` | app.wasm, wasm2c on x86-64 against node, the NDK executables | node |
| `arm64-linux` | wasm2c output compiled by the arm64 runner's clang (`--expect`) | node's results from `build` |
| `android-emulator` | the x86_64 NDK executable on an API 35 emulator through adb (`--adb x86_64`) | node's results from `build` |

An arm64 Android device is still untested: the emulator job is x86_64, and the arm64 job is Linux (glibc) rather than
Android (bionic). The C maths functions the compiled module (build/w2c/app.o) imports are `sqrt`, `sqrtf`, `floor`, `floorf`, `ceil` and `trunc`
(`nm -u`), which IEEE 754 defines exactly, so bionic and glibc give the same bits; the difference left is the compiler
target, which the arm64 job covers.

## Android APK (2026-12-06)

`pixi run -e wasm android-apk` (`scripts/android_apk.py`) builds `build/android/ludens-debug.apk` from `shell/android/`:
GameActivity 4.4.2 starts `libludens.so`, whose entry point (in `shell/native/w2c_android.c`) runs the same imports
as the Linux probe and gives `w2c_wgpu.c` the activity's window, so the surface is a real Vulkan swapchain
(`wgpuSurfacePresent` after each frame; the module never imports it because the browser presents on its own). The
script fetches and hash-checks the SDK command-line tools, Gradle 9.9.3 and wgpu-native's Android libraries, and
installs platform 36, build-tools 36.0.0 and NDK r30 with sdkmanager. compileSdk and targetSdk 36, minSdk 26.

First build in this container: 378 s of Gradle, APK 28,692,437 bytes for two ABIs. Per ABI: `libludens.so` 5.1 MB,
`libwgpu_native.so` 7.2 MB (arm64-v8a) / 8.0 MB (x86_64).

Launched with the extra `ludens_script` (as `--run` does), the first 240 frames replay `game_node.mjs`'s script on a
fixed 1/60 s step and write `LUDENS_RESULT {"meshHash":...,"hash":...}` to logcat; `--run --expect
build/w2c/report.json` installs the APK, waits for that line and compares it with node. CI does this on the API 35
x86_64 emulator (`apk` job), then plays: screenshot, a tap on Jump, a drag of the move stick, a drag on the open
screen, a key, Home and back to the game, a second screenshot, and the counts of `LUDENS_STATS` lines in logcat.

## Android shell: what the page does, done natively (2026-12-07)

| Web shell (`shell/web/app.ts`) | Android (`shell/native/w2c_android.c`, `shell/android/.../MainActivity.java`) |
|---|---|
| `font.lfont`, `audio/*.lsound`, music `calm` fetched and loaded | the same files in the APK's assets (`android_apk.py` stages them with their licences), read with AAssetManager |
| AudioWorklet reading a ring that the page fills with `app_audio_render` | AAudio stream, 48 kHz float stereo, low latency, usage game; the data callback reads a lock-free ring of 16384 frames that the game thread keeps at least 6144 frames full (the web's 128 ms) in blocks of 128, more when frames are slow (1.5 frame lengths plus 2048 frames). Headphones out: the stream is reopened |
| on-screen pad (`vpad.ts`, `DEFAULT_PAD`) | `VirtualPad.java` + `PadView.java`: same stick, buttons, dead zone, key codes (460 + n) and AXIS events; a drag on no control turns the camera. Hidden while a gamepad or keyboard is in use, back on the next touch |
| gamepads (`pad.ts`, standard mapping) | GameActivity key and motion events mapped to the standard layout (A=0 ... Start=9, D-pad 12-15, triggers and hat as buttons), axes 0-3, the right stick turns the camera at 900 px/s, three gamepads |
| keyboard (`keys.ts`), mouse, wheel | Android key codes to the same GLFW codes; a real mouse (Chromebook, DeX) as cursor, buttons and wheel |
| `env(safe-area-inset-*)`, `?textscale`, `navigator.language` through `app_set_ui` | the display cutout insets, the system font scale and the locale, sent again when they change |
| `blur` / `visibilitychange`: release everything held | pause, focus loss and the window going away release all input; in the background no frames run and the sound stream is closed |
| (the browser keeps the canvas) | the window is destroyed in the background: `w2c_wgpu.c` keeps the app's surface handle and makes a surface for the new window with the app's last configuration |
| Escape | the back button or back gesture sends Escape (the demo's pause) |

Also: no system bars (they come back on an edge swipe), drawn into the camera cutout, screen kept on, landscape
either way round, `appCategory="game"`, touch screen and gamepad not required.

## Not done

- A window: the surface is a texture. A desktop shell needs SDL3 (or GLFW) for the window, input and audio device.
- Android: vibration with strength, sensors, camera, microphone, files on disk, an AAB with a release signing key, the store side (Play Billing, AdMob, Play Games). Planned in that order.
- Store SDKs (Steamworks, Play Billing): host imports on top of this, not started.
- Compile time: one 49.5 MB C file takes 82–94 s at -O3. wasm2c can split the output (`--num-outputs`); not tried.
