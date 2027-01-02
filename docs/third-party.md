# Third-party licenses in what a build ships

Every build that leaves this repository carries `THIRD_PARTY_NOTICES.txt` beside the game: the license and copyright
notice of each component compiled or copied into it. `scripts/third_party.py` writes it; `scripts/build_web.py` and
`scripts/android_apk.py` call it and fail when the file is missing or lacks a required section.

| Build | Where the file goes | Size (2026-12-08) |
|---|---|---|
| Web site (`build_web.py`) | `build/web/THIRD_PARTY_NOTICES.txt` | 30 106 bytes (2026-12-09, with the game assets) |
| Android APK / AAB (`android_apk.py`) | `assets/THIRD_PARTY_NOTICES.txt` in the APK | 1 006 986 bytes |

The font and the music keep their own files beside them (`font-LICENSE.txt`, `audio-LICENSE.txt`), as before.

## Game assets (#219)

`assets/shipped.toml` lists every asset file a build of this repository ships: `built` (its path in the build, a glob),
`what`, `source`, `license`, `copyright` and `license_file`. The notices get a "Game assets" part with each asset file of
the build and its entry, then each license text once. `build_web.py` and `android_apk.py` fail when the build holds an
asset file (a font, sound, picture or mesh extension, `ASSET_EXT` in `third_party.py`) that no entry matches, or when an
entry has a field missing or empty, or a `license_file` that does not exist:

```
$ python3 scripts/third_party.py --built build/web          # after deleting `license` from the font's entry
third_party --built: shipped.toml: font.lfont lacks license; font.lfont has no license entry in shipped.toml
```

On 2026-12-09 the web site has 13 asset files (the font, 3 clips, the track list, the favicon and 7 icons), all matched, and
its notices grew from 25 234 to 30 106 bytes. `python3 scripts/third_party.py --selftest` (in `pixi run -e wasm lint`) deletes each field in turn and adds an
unlisted file, and expects a problem every time. A game passes its own list: `third_party.py web build/page --deps
build/deps --assets assets/shipped.toml`, then `--built build/page --assets assets/shipped.toml`.

An entry may also say how the asset was made (#310): `generated = "none"` (no generative AI), `"pre"` (made with
generative AI before release and shipped) or `"live"` (generated while the game runs), the two kinds Steam's content
survey asks about. `python3 scripts/third_party.py --ai-disclosure [--assets FILE]` prints the answer and exits 1 when
an entry lacks the field; `release.py check` prints it too and fails on a missing field when the project has a
`[steam]` table. Every entry of this repository's list is `"none"`.

## What is in a build and what each license asks

| Component | License | In | What the license asks of a build |
|---|---|---|---|
| ludens-engine | MIT | wasm module, shell JS | copyright and license text |
| ludens-core | MIT or Apache-2.0 (used under MIT) | wasm module | copyright and license text; core's `NOTICE` is copied too |
| ludens-wasm-rt (`runtime.c`, `host.mjs`) | Apache-2.0 | wasm module, `host.mjs` | license text |
| musl libc subset (math, string) | MIT (with the Sun / FreeBSD notices in musl's `COPYRIGHT`) | wasm module | musl's `COPYRIGHT`, whole |
| wgpu-mojo, miniaudio-mojo | Apache-2.0 | JS hosts, bindings | license text |
| miniaudio | public domain or MIT No Attribution | wasm module | nothing; credited |
| Basis Universal transcoder, ported (`game/uastc.mojo`, `game/uastc_tables.mojo`, `game/etc1s.mojo`, `game/ktx2.mojo`) | Apache-2.0 | wasm module | license text |
| Noto Sans TC (`font.lfont`) | SIL OFL 1.1 | font | copyright and OFL text (`font-LICENSE.txt`); not sold on its own |
| WABT wasm2c runtime | Apache-2.0 | APK native code | license text |
| SIMDe headers | MIT | APK native code | copyright and license text |
| Draco mesh decoder, ported (`editor/importer_draco.mojo`) | Apache-2.0 | editor module (`build/editor.wasm`), `ludens-core`; no game | license text |
| meshoptimizer buffer decoder, ported (`editor/importer_meshopt.mojo`) | MIT | the same | copyright and license text |
| ufbx 0.25.0, unchanged C (`third_party/fbx/ufbx/`) | MIT or public domain (used under MIT) | the same | copyright and license text |
| webgpu.h | BSD-3-Clause | APK native code | copyright, conditions and disclaimer |
| NDK libc++ (`c++_static`), compiler-rt | Apache-2.0 with LLVM exception | APK native code | nothing for compiled code; credited |
| wgpu-native 29.0.1.1 and 61 Rust crates | MIT / Apache-2.0 / Zlib / BSD / ISC / CC0 / Unicode-3.0 | `libwgpu_native.so` | each crate's license file: `shell/android/licenses/wgpu-native.txt` |
| AndroidX, Kotlin, Guava and other Maven libraries | Apache-2.0, one MIT (checker-qual) | APK Java code | license text; the MIT text comes from the jar |
| Google Play libraries (Billing, Ads, UMP, Play Games, Review, Play services) | Android SDK License, Play Core SDK Terms | APK Java code | the terms allow shipping them in an app; their AARs carry `third_party_licenses.txt`, copied in whole |

How the Android part is found, so it stays right when a dependency moves:

- Maven: `gradle :app:ludensDeps` (in `shell/android/app/build.gradle.kts`) lists the release runtime classpath; on
  2026-12-08 it is 87 artifacts. `third_party.py` reads each POM's `<licenses>` (following parent POMs) and copies
  every notice embedded in the artifacts: 88 distinct texts, from Google's `third_party_licenses.txt` and from
  `META-INF/LICENSE*`. Files come from Gradle's cache, else from Google's Maven or Maven Central.
- Rust: `python3 scripts/third_party.py crates <wgpu-native checkout at the pinned tag>` runs `cargo metadata` for
  both APK targets and keeps the crates reached through normal dependencies (build scripts and proc-macro crates do
  not ship). The result is committed because it changes only with the pin; `pixi run -e wasm lint` (check
  `third-party`) fails when its version line is not `w2c_host.WGPU_NATIVE_VERSION`.

## What a game has to add

- A game in its own repository builds its own site: run the engine's script there with the game's export of the
  dependencies, e.g. ludens-playground's `python3 build/deps/ludens-engine/scripts/third_party.py web build/page
  --deps build/deps`.

- Show the notices. A file in the APK meets the letter of MIT and Apache-2.0; Google asks apps that use Play services
  to show the notices to the user. The engine has the screen (#370, `ui/licenses.mojo`, "Licenses screen" below):
  give the game a menu entry that returns True from `GameMode.licenses_request`, or an action named `licenses` in its
  action map.
- Its own assets: every asset with its license and author, as ludens-playground's `assets/manifest.toml` and
  `docs/asset-policy.md` do (CC0, CC-BY 4.0 with credit, OFL). The same fields in a `shipped.toml` of the game's own,
  passed with `--assets`, put them in the notices and fail the build on a missing one (above).

## Licenses screen (#370)

`ui/licenses.mojo` shows `THIRD_PARTY_NOTICES.txt` and the license files beside it inside the game, on the web and on
Android, as one document with a heading per component (the layout of Android's own Settings > Legal information >
Third-party licenses). The shells load the files and pass them with `app_load_notices`: `shell/web/app.ts` fetches
`THIRD_PARTY_NOTICES.txt`, `font-LICENSE.txt` and `audio-LICENSE.txt` from beside the page, `shell/native/w2c_android.c`
reads the same names from the APK's assets. The screen opens with `GameMode.licenses_request`, an action named
`licenses` (the demo binds L, a gamepad's Select and the on-screen pad's (c) button), or `app_licenses(app, 1)` from a
host menu. While it is open the game is not stepped.

- Input: a drag scrolls (with inertia), the wheel 40 px a notch wherever the pointer is; Up / Down (held) and the d-pad
  scroll, Page Up / Down and the triggers a page, Home and End, Left / Right and the shoulder buttons step a component,
  Escape (Android's Back) or B closes it. The bar has previous, next and Close buttons.
- Parts between rules of 100 `-` inside a section are sections of their own: the Android notices' one Maven section
  becomes its artifact list plus one section per notice the libraries carry.
- Only the lines in view are drawn, and the text column is at most 40 em: `tests/ui_licenses.mojo` pages through a 2 MB
  file (162 sections, a 200 KB word, CJK text) in a 3840 x 2160 area, a 2304 x 1080 phone area and a 100 x 60 one, at 8,
  12 and 44 px: the worst page has 7,725 non-space text bytes, under the HUD's 8,192 glyphs. Wrapping the 2 MB takes
  19 to 22 ms natively; in the browser the first frame after opening it takes 370 ms (SwiftShader, with the capture).
- Checks: `pixi run -e wasm test-ui` (`ui_licenses`, 59 checks), `pixi run -e wasm licenses-web` (headless Chrome: L
  opens it over 494,348 of 518,400 pixels, Page Down, 3 wheel notches = 120 px, End, Home, Escape back to the same
  frame, 178 frames of a 2 MB file at most 2,685 text bytes, the game hash unchanged while it is open),
  `scripts/android_apk.py --run` on the emulator (the APK's notices loaded, L, Page Down, Back, the (c) button), and
  the bundle gate `scripts/play_policy.py aab` (the notices are in the assets with sections and the Play services
  artifacts, and `libludens.so` loads them). `scripts/compliance.py check android-play` item `play.licenses-screen`.

## Spine and DragonBones data

`scripts/assets/convert_spine.py` and `scripts/assets/convert_dragonbones.py` are readers of the exported JSON
written for this repository; no code of the Spine Runtimes or of the DragonBones runtimes is used, and no example
skeleton of either is in the repository (the selftests generate their own sample).

- Spine: the Spine Runtimes License covers the Spine Runtimes and works derived from them, and requires each user of
  such a product to hold a Spine Editor license. A reader written without that code is not covered by it; Esoteric
  Software's staff say the same on their forum ("anyone could write their own code to read the data exported from
  Spine ... as long as they don't use any code from the Spine Runtimes"), and the Spine Editor License gives the
  exported data to the licensee who made it. A game that ships Spine data still needs that data to have been made
  with a licensed Spine Editor: that is the artist's license, not the engine's.
- DragonBones: the format and the runtimes are MIT; nothing is owed either way.

Do not copy code from `spine-runtimes` into this repository, and do not add Esoteric's example skeletons (spineboy,
raptor and the others are under the Spine Runtimes License) as test data.

## External agent skills

`docs/external-skills.toml` records each skill source's license. Nothing from those repositories is copied into this
one: `scripts/external_skills.py fetch` downloads one file at the pinned commit into the user's cache when an agent
reads it, so the repositories' licenses apply to that local copy, not to this repository or to a game.
