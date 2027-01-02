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

Launched with the extra `ludens_script` (as `--run` does), the first 300 frames replay `game_node.mjs`'s script on a
fixed 1/60 s step (240 frames, then 60 more with D still held) and write `LUDENS_RESULT {"meshHash":...,"hash":...,
"hash300":...}` to logcat (`hash` after 240 frames, `hash300` after 300); `--run --expect build/w2c/report.json`
installs the APK, waits for that line and compares it with node, and `--expect-300 build/node300.json` compares
`hash300` with node's hash after 300 frames (written by `target-parity`, below). CI does this on the API 35
x86_64 emulator (`apk` job), then plays: screenshot, a tap on Jump, a drag of the move stick, a drag on the open
screen, a key, Home and back to the game, a second screenshot, and the counts of `LUDENS_STATS` lines in logcat.

## Android shell: what the page does, done natively (2026-12-07)

| Web shell (`shell/web/app.ts`) | Android (`shell/native/w2c_android.c`, `shell/android/.../MainActivity.java`) |
|---|---|
| `font.lfont`, `audio/*.lsound`, music `calm` fetched and loaded | the same files in the APK's assets (`android_apk.py` stages them with their licences), read with AAssetManager |
| packed files the game asks for while it runs (`stream_host.mjs`, #154) | two reader threads (`asset_worker.h`), each file through an `AAsset` of its own; the Linux probe reads them from its `assets` directory (`docs/streaming.md`) |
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

## Android shell: files, crash reports, clipboard, network (2026-12-07)

| Web shell | Android |
|---|---|
| `os_file_*` over OPFS (`os_host.mjs`) | real files under the app's private directory, `files/ludens/<path>` (`w2c_host.c` with `g_files_root` set): written to `<path>.tmp`, `fsync`, renamed over the old file, so a kill during a write leaves the previous version. Same path rules and 64 MiB limit; a read answers 0 / 1 not found / 2 error |
| `crash.capture(error)` after a trap (`crash_host.mjs`) | `frame()` runs `app_frame` under wasm2c's trap handler (`setjmp` on `g_wasm_rt_jmp_buf`). On a trap it copies the context the game armed with `os_crash_arm` and writes the report (same format, reason `wasm trap: <name>`, the native stack; a fault signal writes one too, `docs/telemetry.md`) to `saves/crash/pending`, logs `LUDENS_CRASH`, and closes the activity; `CrashUpload` sends it on the next launch |
| `navigator.clipboard` | `ClipboardManager` on the UI thread; the read answers with a `KIND_CLIPBOARD` packet at a later `os_poll` (status 2 when empty or not readable: Android 10+ lets only the focused app read it) |
| `showOpenFilePicker` / `showSaveFilePicker` (`os_host.mjs` `browserDialogs`) | the Storage Access Framework (`Pickers.java`): `ACTION_OPEN_DOCUMENT` / `ACTION_CREATE_DOCUMENT`, read and written on a background thread; the game gets the display name and bytes, never a URI. One picker at a time; no storage permission |
| a hidden `<textarea>` and composition events (`browserTextInput`) | `TextInputView.java`: a 1 x 1 view takes the focus and opens the soft keyboard; its `InputConnection` turns `setComposingText` / `commitText` / `finishComposingText` into the kind 6 packets, edit keys into key events, and reports the caret as `CursorAnchorInfo`. The IME's window inset goes to `app_set_keyboard` (#17) |
| WebSocket from `?ws=<url>` (`net_host.mjs`) | `WebSocket.java` (RFC 6455, ws:// and wss:// with the platform's TLS and host name check) opened from the launch extra `ludens_ws`; packets sent before it opens are queued, as in the browser. `INTERNET` permission |

Checked in CI (`scripts/android_apk.py --run`): the script launch gets `ludens_ws=ws://127.0.0.1:8765` (`adb reverse`
to `scripts/echo_server.py`) and, after the script, sends one packet through the game's Transport and logs
`LUDENS_NET {...}` with the echo compared byte for byte. Then `app/os_probe.mojo`, a third wasm2c module in the APK
(`shell/native/w2c_os_probe.c`, launch extra `ludens_os_probe`), runs twice in two processes: phase 1 writes and reads a
file, reads a missing one, has a path out of the storage refused, round-trips the clipboard, then arms a 40-byte crash
context and traps; phase 2 reads the file and the crash report back. The pulled report is checked byte by byte
(`w2c_host.check_crash_report`). The same probe runs on Linux: `pixi run -e wasm w2c-host -- --os-probe` (no clipboard
there, so both clipboard calls are refused, as on a web page without one).

The directory list, the open / save dialogs and text input (#8) are in `w2c_host.c` too. `os_dir_list_request` lists
the in-memory storage, or the directory on disk under `g_files_root` (a left-over `<name>.tmp` is not listed). The
dialogs and the text input are a shell's own: `g_dialogs` (`OsDialogs`: `open`, `save`) and `g_text_input`
(`OsTextInput`: `start`, `rect`, `end`); left NULL, the calls return -1, as on a web page without them. The shell
answers with `os_host_open_result`, `os_host_save_result` and `os_host_text_event`, or with whole packets through its
own locked queue from another thread. `pixi run -e wasm w2c-host -- --os-input` runs tests/test_os_input.mjs's checks
on Linux through the same module (`app/os_input_probe.mojo` as the wasm2c module "oip",
`shell/native/w2c_os_input_main.c`) with scripted dialogs and a recording text input: 38 checks, the directory list
both in memory and on disk.

wasm2c bug found on the way (WABT 1.0.41, `--enable-tail-call`): a plain function that ends in `return_call` runs the
callee through a trampoline whose `instance_ptr_storage` is never set, so the callee reads its instance from the stack
and crashes. Mojo's `abort()` prints its message through such a call; `app.c` has 11 of these places.
`fix_w2c_decls` in `scripts/w2c_host.py` sets the pointer to the caller's instance. Before the fix the os probe's trap
became a SIGSEGV inside the message printing (reported as "Out-of-bounds access"); after it, the abort message is
printed and the trap is "Unreachable instruction executed", as in node.

## Android release bundle (2026-12-07)

`pixi run -e wasm android-apk -- --aab` builds `build/android/ludens-release.aab`, the file Play takes:

- Release build type: R8 shrinks the Java side (`classes.dex` 6,818,216 bytes in the debug APK, 647,436 in the
  bundle); `shell/android/app/proguard-rules.pro` keeps the classes and methods the native code calls by name.
- Signed with the upload key. `LUDENS_UPLOAD_KEYSTORE` (path), `LUDENS_UPLOAD_STORE_PASSWORD`, optional
  `LUDENS_UPLOAD_KEY_PASSWORD` and `LUDENS_UPLOAD_ALIAS` (default `upload`) name the real one; the passwords are read
  from the environment only. Without them a throwaway key is made at `build/android/upload-test.jks`: enough to check
  and install the bundle, never to upload it. With Play App Signing, Google holds the app signing key and the upload
  key can be reset if lost.
- `--version-code` / `--version-name` (Play refuses a version code it has seen).
- Checked: bundletool 1.18.3 (from Google's Maven through Gradle) `validate`; the APK set it would serve and the
  download size per ABI (`get-size total`); target SDK 36 (Play needs 35 or later); every native library 16 KB aligned.
  With `--run`, the APKs for the connected device are installed from the set and run through the script: the release
  build must give the same hashes as node.

Measured 2026-12-07: bundle 23,824,838 bytes; download 7,822,047 to 7,838,468 bytes on arm64-v8a, 7,947,401 to
7,963,812 on x86_64; `jarsigner -verify`: jar verified.

## Play policy gate (#23, 2026-12-08)

Play forbids code downloaded from anywhere but Play, except code in a VM or interpreter that reaches Android only
indirectly (Device and Network Abuse policy). Play says nothing about wasm by name, so the reach of the game's module
is kept small and checked by `scripts/play_policy.py` (standard library only, `pixi run -e wasm play-policy`):

| Check | What fails it | Where it runs |
|---|---|---|
| `imports build/app.wasm`: every import is in `shell/imports.allow` (each entry with its reason; `env.wgpu*` is the one wildcard) | an import outside the list, named; an `os_*` name with `exec`, `spawn`, `system`, `shell`, `dlopen`, `load_lib`, `load_code`, `install`, `abs_path` or `chmod`, even when listed | android workflow, after the build |
| R9 of `scripts/check_layout.py`: every `w2c_env_<name>` a native host implements is in the same list (read with the same parser) | a host function outside the list | `check-layout` |
| `aab <bundle>`: the native libraries are exactly `shell/android/aab_libs.allow` | an extra or a missing `.so` | `android-apk --aab` |
| same: no dex code calls `DexClassLoader`, `PathClassLoader`, `InMemoryDexClassLoader`, `BaseDexClassLoader`, `DexFile`, `System.load` or `Runtime.load` outside `shell/android/code_loading.allow` | a call from any other class. The callers are found by walking the invoke instructions of every method and named through R8's map kept in the bundle (`proguard.map`) | `android-apk --aab` |
| same: 16 KB alignment from each library's ELF program headers | a LOAD segment aligned below 16,384 | `android-apk --aab` |

`--selftest` (in `lint`) injects one violation per row: an import outside the list, an `os_exec` import, an extra
`.so`, a `DexClassLoader` call, a `System.load` call, a 4 KB-aligned library, a listed library missing; each must fail.

Measured on the release bundle of main (2026-12-07, Billing 9.1.0, AdMob 25.5.0, UMP 4.0.0, Play Games 22.1.0,
review 2.0.2): 4 native libraries, all 16,384-aligned; 1 dex file with 23,208 methods with code, every instruction walk
ending exactly at its code size; 4 code loader calls, all in Google Play services client code
(`com.google.android.gms.dynamite.DynamiteModule` -> `PathClassLoader`, three classes of
`com.google.android.gms.internal.ads` -> `DexClassLoader`), listed with their reason; the shell's own classes call
none. `app.wasm` imports 81 names, all listed. The check of a 28.8 MB bundle takes 0.4 s.

Not covered: code loaded by reflection (a class name in a string) is not seen by the call walk; the Play Console's own
pre-launch report is the check for that.

## `ludens build --target native` (#15, 2026-12-12)

`scripts/ludens.py build --target native` runs `scripts/build_wasm.sh`, then `w2c_host.build` (the steps above, range
checks off) into `build/w2c/native/`, and writes `build/native/`: `app_native`, the assets the project's scene names
(`assets/`, by hash, with `index.txt`) and `MANIFEST.sha256`. `pixi run -e wasm test-build-native` builds it in a
temporary project and runs it against node on the same module. Measured (4 shared cores, clang 18.1.3, release config):

| | |
|---|---:|
| wasm2c / clang on the module | 1.2 s / 88 s |
| build/app.wasm / app_native | 4,718,305 / 8,206,504 bytes |
| imports stubbed (wgpu, headless) | 73 of 81 |
| 300 frames, whole process: app_native / node | 0.02 s / 0.46 s |
| meshHash, hash and rmsAfterJump after 240 frames, `hashAfterStats` after 300 | equal to node |

`hashAfterStats` is the world hash after the stats frames, printed by both `w2c_host.c` and `scripts/game_node.mjs`.
Not done: a window and GPU (`--gpu` above is the probe, not part of the build), the module reading `assets/` (the web
build does not either), other targets than Linux x86-64.

## `ludens build --target android` (#15)

`scripts/ludens.py build --target android` runs `scripts/build_wasm.sh`, packs the scene's assets into
`build/android/game/assets/` (the same `ludens pack` as the other targets), then `scripts/android_apk.py --pack` puts
them into the app as `assets/pack/`. `--config release` (the default) builds the signed bundle with `--aab` (R8, the
upload key from `LUDENS_UPLOAD_KEYSTORE` or a throwaway test key, bundletool validate, `play_policy.py`, 16 KB
alignment, target SDK) and copies `ludens-release.aab` into `build/android/game/`; `--config debug` copies the debug APK.
The packed files inside the app (`base/assets/pack/` of the bundle) are compared byte for byte with the pack, and the
build fails if one differs. A store build ships the license of every asset in `THIRD_PARTY_NOTICES.txt`
(`docs/third-party.md`): the project lists its own in `assets/shipped.toml` (the engine's format, `built` naming the
source path such as `assets/rock.glb` or `assets/*.glb`, `license_file` a path in the project), and the build stops
naming each packed asset that has no entry. `LUDENS_ANDROID_ARGS` passes more options to `android_apk.py` (`--games-app-id`,
`--permissions`, `--version-code`). At start `load_assets` hands the module `assets/pack/index.txt`'s meshes and sounds (`load_pack`, shared with
the Linux probe; #12) and logs how many loaded, failed or were skipped and the mesh scene hash.

Measured in this container (first build, SDK, NDK and Gradle fetched; 4 shared cores), the temporary project of
`target-parity` (a 1,000-triangle mesh and a FLAC packed):

| | |
|---|---:|
| Gradle: debug APK / release bundle | 538 s / 580 s |
| ludens-debug.apk / ludens-release.aab | 40,320,181 / 30,486,779 bytes |
| download size from the bundle (bundletool, max): x86_64 / arm64-v8a | 10,888,472 / 10,769,999 bytes |
| play policy | 4 native libraries as listed, 4 code loader calls (4 allowed), target SDK 36 |
| `base/assets/pack/` | the 3 packed files, the same SHA-256 as `build/web/assets` and `build/native/assets` |

## One game, every target (#15)

`pixi run -e wasm target-parity` (`scripts/target_parity.py`) builds a temporary project (a glTF mesh, a WAV and a
FLAC imported, two named by the scene) for native and web, runs the script of `game_node.mjs` for 300 frames on each and
compares the world hash after 240 and after 300 frames with node's run of the same module. The browsers open the built
site with `?manual&offscreen` and step through `window.game` (`scripts/hook_web.mjs` for Chrome,
`scripts/hook_firefox.mjs` for Firefox over geckodriver), without drawing, so a browser with no WebGPU adapter runs it
too. Measured in this container (4 shared cores; Chrome 158, Firefox 162 headless):

| target | hash after 240 | after 300 | equal to node |
|---|---:|---:|:---:|
| node (`game_node.mjs`) | 6886449206455810333 | 2595947686076058561 | reference |
| native (`build/native/app_native`) | 6886449206455810333 | 2595947686076058561 | yes |
| Chrome (`build/web`) | 6886449206455810333 | 2595947686076058561 | yes |
| Firefox (`build/web`) | | | CI (`--require-firefox`) |
| Android x86_64 emulator (CI `apk` job, `--expect-300`) | | | CI |

The three rows were measured again on 2026-12-22 with ludens-core 9380b32 (#326); Firefox is not installed in that
container, so its row is the editor workflow's. Before the pin moved (core f7ef15f) the four targets gave
16719938116476347502 and 4543629714762782122, which was also the hash of the run without the packed mesh; with core
9380b32 the run without the mesh gives 17900875155251438148 (`scripts/game_same.py`), so the run with the packed
mesh and the run without it no longer end with the same hash.

The packed assets are the same three files (two artifacts by content hash and `index.txt`) with the same SHA-256 in
`build/web/assets`, `build/native/assets` and, with `--targets web,android`, the bundle's `base/assets/pack/`. CI runs
the web and native comparison in the editor workflow (`--require-firefox`) and the Android one in the android
workflow, whose `apk` job builds the APK and bundle through `ludens build --target android` and then runs them on the
emulator with `--expect-300`.

## Not done

- A window: the surface is a texture. A desktop shell needs SDL3 (or GLFW) for the window, input and audio device.
- Android: the store side (Play Billing with subscriptions, AdMob, Play Games, in-app review) and the share sheet, local
  notifications and location reach a game through `GameMode.service_requests` (`docs/store-ads.md`, `docs/platform.md`);
  none has been run on a real phone, only the x86_64 emulator.
- Play: the internal test track (#22) needs a Play developer account; the gate above runs on every bundle CI builds.
- Real phones: `scripts/phone_check.py` runs routes A and B, the APK and Godot 4 on phones over adb; what it measures
  and what still waits for phones is in `docs/bench-mobile.md` (#21, #22, #25).
- Steamworks: host imports on top of this, not started.
- Compile time: one 49.5 MB C file takes 82–94 s at -O3. wasm2c can split the output (`--num-outputs`); not tried.
