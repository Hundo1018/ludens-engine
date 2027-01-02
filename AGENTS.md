# AGENTS.md

Instructions for an agent (or a person) that makes a game on ludens-engine or changes this repo. `CLAUDE.md` only
imports this file. Repo skills are in `.claude/skills/` (`ludens-find-feature`, `ludens-new-game`, `ludens-check-game`,
`ludens-skill-router`).

## Project goal: one program over a dimension parameter

2D and 3D are not two code paths: they are one program over a dimension parameter. Every entity has its own dimension
and can be lowered by one dimension at run time (its shadow projected onto a plane, not a cross-section) or raised
back. Rules and order of work: ludens-core `docs/design/17.107-dimension-param.md` (core issue #194), this repo's
issue #343. Do not add a feature that exists only for 2D or only for 3D as a new parallel path; the sprite, tilemap,
2D light, 2D skeleton and `SpritePass` path that exists today is to be folded into one path, not extended sideways.

## Finding a feature

1. Search `docs/FEATURES.md` for the feature word: one row per module of this repo and of the pinned ludens-core,
   with the first sentence of its docstring, its main names, its docs and its tests.
2. No hit: search `docs/features.json`. It has every public name, the public method names and the whole docstring
   (first 2500 characters), so it finds words the first sentence lacks (`coyote` -> `gameplay/movement.mojo`,
   `button` -> `ui/immediate.mojo`).
3. Read the module's docstring, then one test that imports it (the `tests` column): the tests are the usage examples.
4. Still nothing: check "Not in the engine yet" below and `docs/capability-gaps.md` before concluding it is missing.
   Do not write your own version of something the index lists: ludens-playground's `docs/engine-audit.md` counts 10
   pieces of game code that duplicated an engine API.

Other people's game-development agent skills (genres, game feel, input, saves, AI, dialogue) are not copied here:
`docs/external-skills.toml` pins each one to a commit and maps its concepts to Ludens modules, and
`scripts/external_skills.py` fetches one when a request needs it (`.claude/skills/ludens-skill-router` says how).
Each agent's hooks run it on every prompt, so routing does not wait for an agent to choose a skill:

| Agent | Hook file | Event | What reaches the agent |
|---|---|---|---|
| Claude Code, GitHub Copilot CLI | `.claude/settings.json` | `UserPromptSubmit` | matched skills, their files and `ludens` / `game` / `gap` rows (Copilot drops this output) |
| Codex | `.codex/hooks.json` | `UserPromptSubmit` | same |
| Gemini CLI | `.gemini/settings.json` (also makes it read this file) | `BeforeAgent` | same |
| Cursor | `.cursor/hooks.json` | `sessionStart` | the skill list and the instruction below; its prompt hook cannot add context |

An agent with no prompt hook (Cursor, Copilot, any other): before designing or writing a game system, run
`python3 scripts/external_skills.py route "<the request in English words>"` (in a game repository the script is
`build/deps/ludens-engine/scripts/external_skills.py`), then `fetch <id>` for each skill it prints and read that file.

`llms.txt` lists every doc with its title. All three files are written by `scripts/features.py` on main (CI); never edit
or commit them.

## Where the code is

| What | Where |
|---|---|
| The seam a game implements | `game/mode.mojo` (`GameMode`); the smallest game is `game/demo_mode.mojo` |
| The shell that runs a game | `app/main.mojo` (`AppOf[M: GameMode, P: RenderPass, ...]`), render passes `docs/PIPELINES.md` |
| ludens-core (physics, collision, ECS, navigation, AI, gameplay systems) | `build/deps/ludens-core/` after `bash scripts/deps.sh`, at the rev in `deps.lock` (not core's main). A Mojo game imports any public core module directly (`from gameplay.movement import Mover`); core's `scripts/exposure.toml` "pending" only means the C-ABI host cannot reach it |
| A whole game in its own repository | ludens-playground (`frontier/`, `arena/`, `app/main.mojo`, `scripts/build_wasm.sh`) |
| Why things are as they are | `docs/capability-gaps.md` (what game production needs and what is missing, ranked), `docs/audit-2026-11-response.md` (the November 2026 audit's findings and what was done), `docs/interaction-notes.md` (24 interaction design terms with engine code for each, and a checklist for a new API) |

## Features by need

| Need | Read | Code |
|---|---|---|
| Input: actions, rebinding, gamepad, touch, input buffer; raw fingers and gestures for a game that wants them | `docs/input.md` | `game/action_map.mojo`, `game/controls.mojo`, `shell/web/vpad.ts`; `GameMode.touch_input`, `game/touch.mojo`, `ui/gesture.mojo` (`GestureRecognizer.touch`) |
| Character movement: walk, jump, coyote time, double jump, swim, ladders | core `gameplay/movement.mojo` docstring | core `gameplay/movement.mojo` (`Mover`), `gameplay/character.mojo` (`CharacterController`) |
| Sounds heard ahead, behind, above and below with headphones; sounds behind walls; reverb zones | `docs/spatial-audio.md` | the player's setting `headphones` (`game/access.mojo`), `app/hrtf.mojo`; `Mixer.set_occlusion`, `SoundOut.set_reverb_zones` |
| Sound effects and music | `docs/audio.md`, `docs/spatial-audio.md`, `docs/audio-streaming.md` | `GameMode.sounds` / `cues` / `positioned_cues`; WAV to `.lsound`: `python3 scripts/assets/convert_wav.py in.wav out.lsound`; MP3 / FLAC music: `Mixer.add_stream`, `app_stream` |
| Meshes from glTF (Draco, meshopt or plain) at run time: import with a baked collision mesh, pack with the scene, load on every target, draw and collide | README "Assets" | `ludens import` / `pack` (`scripts/asset_pack.py`, `editor/importers.mojo`), `game/lmesh.mojo` (`LMesh`, `read_lmesh`), `GameMode.on_mesh`, `app_load_mesh`; the demo's use: `game/demo_mode.mojo` `on_mesh` |
| Prototype assets: blocks, ramp, stairs, door, a rigged humanoid (idle, walk, run, jump), grid textures, sound effects, a 2D tileset with an example room | `docs/starter-pack.md` | `assets/starter/`, `app/assets.mojo` (`parse_static_mesh`, `parse_character`), `game/tilemap.mojo` (`parse_ltilemap`) |
| Animation retargeting: bone maps across naming schemes, clips onto another skeleton, foot contacts | `docs/retargeting.md` | `game/retarget.mojo` (`auto_map`, `retarget`, `plant_feet`), `app/assets.mojo` (`joint_names`) |
| Rhythm games: audio clock, beat events, latency offsets and calibration, charts | `docs/rhythm.md` | `game/rhythm.mojo` (`BeatGrid`, `SongClock`, `TapCalibration`, `Chart`), `GameInput.audio` |
| Open and save dialogs from a game (the bytes of one file the user picks, never a path) | `docs/platform.md` (Files, dialogs and text input) | `GameMode.file_requests` / `file_result`, `game/files.mojo`, `app/game_files.mojo` |
| Save games, load-screen slot info (time, play time, summary, thumbnail) | `docs/save-games.md` | `GameMode.save_version` / `save_state` / `load_state` / `save_summary`, `platform/save_store.mojo`, `platform/save_meta.mojo` |
| HUD, menus, buttons, text, images, nine-slice panels, progress bars | `ui/README.md` | `ui/immediate.mojo` (`Ui.button`, `Ui.image_button`, `Ui.progress_bar`), `ui/image.mojo`, `ui/sdf_font.mojo`, `GameMode.hud`, `GameMode.hud_images` (the atlas of HUD images), `app/ui_images.mojo` |
| 2D sprites and tilemaps: atlases, draw layers, flipbooks, pixel snapping, Tiled import, autotiling, tile collision | `docs/2d.md` | `game/sprites.mojo`, `game/sprite_atlas.mojo`, `game/flipbook.mojo`, `game/tilemap.mojo`, `app/sprite_pass.mojo`, `scripts/assets/pack_atlas.py`, `scripts/assets/convert_tilemap.py`, `game/scene2d.mojo` (`GameMode.sprite_atlases` / `scene2d`) |
| 2D lights: ambient, point and spot lights per layer, lit skeleton meshes, normal maps, hard shadows from occluder segments | `docs/2d.md` (Lights) | `game/lights2d.mojo`, `SpritePass.lights`, `SpriteAtlas.normals` (`pack_atlas.py` manifest `normal`) |
| Quests and journal, quests as text, affinity and reputation, barks | `docs/narrative.md` | `game/quest.mojo`, `game/quest_text.mojo`, `game/standing.mojo`, `game/barks.mojo`; dialogue graphs: core `gameplay/dialogue.mojo` |
| Difficulty profiles, aim and steering assists, tutorial hints, dialogue graph checks | `docs/difficulty-hints.md` | `game/difficulty.mojo`, `game/hints.mojo`, `game/dialogue_check.mojo` |
| Dialogue as text, Ink / Yarn / Twine import | `docs/dialogue-format.md` | `game/dialogue_text.mojo`, `scripts/dialogue_import.py`; the graph: core `gameplay/dialogue.mojo` |
| Branch coverage of dialogue and quests at run time | `docs/narrative-coverage.md` | `game/narrative_walk.mojo` |
| Storylets: story picked from world state by weight, cooldown, play limits | `docs/storylets.md` | `game/storylets.mojo` |
| Translation: export to translators, import, missing / stale / overflow checks | `docs/localization-workflow.md` | `scripts/loc.py`, `game/data/strings/*.po`; at run time `ui/loc.mojo` |
| Dialogue text: markup, variables, plural and select forms, typewriter, wave and shake | `docs/rich-text.md` | `game/rich_text.mojo` |
| Spawning many copies at run time: projectiles, enemies, pickups, pools | `docs/spawning.md` | `game/spawn.mojo` (`Spawner`) |
| Game feel: hitstop, slow motion, screen shake, rumble patterns | `docs/game-feel.md` | `game/feel.mojo`, `game/camera_shake.mojo` |
| 2D camera: follow, dead zone, look-ahead, room bounds, screen to world | `docs/2d.md` (Camera) | `game/camera2d.mojo` (`Camera2D`) |
| 2D skeletal animation and mesh skinning (DragonBones and Spine import) | `docs/2d.md` (Skeletons) | `game/skeleton2d.mojo`, `scripts/assets/convert_dragonbones.py`, `scripts/assets/convert_spine.py` |
| From a game, without a host of its own: lights, sun, sky, shadows, post numbers, LUT, own textures (RGBA8 or compressed `.ktx2`), particle systems; music tracks and layers, streams, bus levels, ducking, reverb | `docs/game-look.md` | `GameMode.look` (`game/look.mojo`), `GameMode.sound` (`game/sound_out.mojo`), `GameMode.wants_asset` / `on_asset`, `ShellPasses` / `ShellPost`; example `app/shell_look/` |
| Alembic caches (`.abc`) in a game: deforming meshes with normals and UVs, particles with velocities, curves, cutscene cameras | `docs/geometry-cache.md` | `game/geometry_cache.mojo` (`read_geometry_cache`), `editor/importer_simcache.mojo` |
| Particles, decals, trails | `docs/particles.md`, `docs/rendering-tier2.md` | `game/particles.mojo`, `game/decals.mojo`, `game/trails.mojo` |
| Lights, camera, picture | `docs/LIGHTS_CAMERA.md`, `docs/rendering-tier1.md` .. `docs/rendering-tier4.md`, `docs/STYLE_PIPELINES.md` | `app/render3d.mojo`, `app/post_fx.mojo` |
| Enemies: pathfinding, behaviour trees, perception | core `nav/` and `ai/` rows of `docs/FEATURES.md` | core `nav/path.mojo`, `ai/bt.mojo`, `ai/perception.mojo` |
| Data tables and live tuning | `docs/data-tables.md` | `game/table.mojo`, `game/tuning.mojo` |
| Cutscene staging in dialogue: camera shots, animations, sounds, sequences, rigid bodies, skipping | `docs/staging.md` | `game/staging.mojo` (`SceneRun`, `SceneWorld`) |
| Console, cheats, photo mode | `docs/console.md` | `game/console.mojo`, `game/photo_camera.mojo` |
| Voice-over per line, lip sync visemes, subtitles timed to the clip | `docs/voice.md` | `game/voice.mojo`, `scripts/vo_import.py` |
| Accessibility | `docs/accessibility.md` | `game/access.mojo`, `game/captions.mojo` |
| Dialogue on screen: letter-by-letter reveal, backlog, auto play, skip read lines | `docs/dialogue.md` | core `gameplay/dialogue.mojo` (the graph), `game/dialogue_view.mojo` (`DialogueView`, `Typewriter`) |
| Platform services: achievements, cloud save, identity, haptics | `docs/platform.md` | `platform/` |
| Share sheet, local notifications, location | `docs/platform.md` "Share, notifications, location" | `game/services.mojo` (`Services.share` / `notify` / `location_start`) |
| In-app purchases, subscriptions, ads, Play Games, in-app review | `docs/store-ads.md` | from a game: `game/services.mojo` (`Services`, `GameMode.service_requests` / `service_results`); seams `platform/store.mojo`, `platform/ads.mojo`, `platform/review.mojo`; host `app/game_services.mojo`; fake web services `?services=fake` |
| Offline web build (service worker), local against cloud save conflicts | `docs/offline.md` | `scripts/offline_sw.py` (`ludens build --target web --offline`), `platform/save_sync.mojo` (`compare_saves`) |
| Networking | `docs/platform.md` (Transport) | `platform/transport*.mojo` |
| Mods: wasm32 modules in their own checked instances, a versioned import list, a step limit that stops endless loops | `docs/mods.md` | `GameMode.mod_commands` / `mod_events` (`game/mod_host.mojo`), `shell/web/mods_page.mjs`, `shell/web/mod_host.mjs`, `shell/web/mod_meter.mjs`, `shell/web/mod_api.h`, `scripts/build_mod.py` |
| Live operations: signed remote config, A/B buckets, content packs, server check of a submitted run | `docs/live-ops.md` | `platform/live_ops.mojo`, `game/remote_config.mojo`, `game/score_check.mojo`, `shell/web/live_host.mjs`, `scripts/live_ops.py` |
| Asset import rules (triangles, bones, texture size, names) and per-platform variants | `docs/asset-rules.md` | `scripts/assets/validate.py`, `asset_rules.toml` in the game |
| Licenses of what a build ships (THIRD_PARTY_NOTICES.txt), the in-game licenses screen, Spine / DragonBones data | `docs/third-party.md` | `scripts/third_party.py`, `ui/licenses.mojo` (`LicensesView`), `GameMode.licenses_request`, `app_load_notices` |
| Telemetry, crash reports, the consent screen | `docs/telemetry.md` | `GameMode.telemetry` (`game/telemetry_out.mojo`), `game/telemetry_host.mojo`, `ui/consent.mojo`, `platform/telemetry.mojo`, `platform/crash_report.mojo`, `scripts/telemetry_read.py` |
| Fixed step, interpolation between ticks, pause states, slow motion | `docs/game-loop.md` | `game/game_loop.mojo` (`GameLoop`, `IntentLatch`, `InputLatch`, `History2D`); the shell runs it as `game/loop.mojo` (`FrameLoop`) over `GameMode.tick_dt` / `fixed_tick` / `fixed_tick_input` |
| Bug reports that replay, playtest heatmaps, feedback prompts | `docs/playtest.md` | `game/bug_report.mojo`, `app/bug_host.mojo`, `shell/web/bug_view.ts` (`?report`, F10), `game/feedback.mojo`, `scripts/heatmap.py`; the editor's play: `editor/report.mojo` |
| Store and privacy compliance: checklists per target, privacy inventory | `docs/compliance.md` | `compliance/*.toml`, `scripts/compliance.py` |
| Releases: versions, player changelog, checks, upload to Steam, itch.io, Google Play | `docs/release.md` | `scripts/release.py` |
| Debug tools: trace, physics overlay, capture and replay, sessions, attach to a game running in a browser, code hot swap | `docs/debug-tools.md` | `scripts/ludens.py` (`trace`, `overlay`, `serve`, `attach`, `relay`, `hotswap`), `shell/web/attach.mjs`, `scripts/attach_relay.py` |
| Lines in the world with a width in pixels; seeing colliders, contacts, joints, rays, paths and light volumes in the running game | `docs/debug-tools.md` "Debug drawing in the game" | `GameMode.lines`, `game/lines.mojo` (`LineList`), `game/debug_draw.mojo` (`draw_world`), console `debug shapes` |
| Frame budgets and profiling | `docs/frame-budgets.md` | `app/frame_stats.mojo` |
| Streaming assets at run time: priorities, byte budgets, placeholders, memory cap | `docs/streaming.md` | `game/streaming.mojo` (`StreamSet`), `shell/web/stream_host.mjs` |
| Display settings: window mode, render scale, vsync, fps cap | `docs/display.md` | `game/display.mojo` (`DisplaySettings`, `FrameCap`), `app_display_set` |
| App icons, start screen, Steam Deck text size check | `docs/display.md` | `scripts/assets/make_icons.py`, `ui/legibility.mojo` (`legibility`) |
| Screen transitions: fade, cross-fade, wipe | `docs/transitions.md` | `game/transition.mojo`, `app/transition_post.mojo` (`TransitionPost`), `GameMode.transition` |
| Memory: wasm linear memory, peak, growth, bytes per asset kind; Aseprite import | `docs/memory.md` | `app/memory_report.mojo`, `app_memory_report`, `scripts/assets/convert_aseprite.py` |
| Automated play: seeds, scripted input, headless runs | `docs/automation.md` | `game/batch.mojo`, `scripts/game_run.mjs` |
| Scene files; merging scenes and data tables key by key (the git merge driver) | `docs/scene-format.md` (the next format; only its merge driver is implemented, §5) | core `embed/scene_io.mojo`; `scripts/scene_merge.py` (`ludens merge`) |

Save games have two layers. ludens-core's `gameplay/save.mojo` turns game state into bytes (`SaveWriter` sections
matched by field name, `save_bodies` / `load_bodies` for body poses). This repo's `platform/save_store.mojo` stores
those bytes: slots, autosave, a version per save with migrations, a checksum and a two-file write. A game returns
the first from `GameMode.save_state` and the host does the second.

## Not in the engine yet

What an agent will not find, so it can say so instead of searching on. Keep this list current: remove a row in the
change that adds the feature.

| Missing | State |
|---|---|
| One scene, camera and draw path for entities of dimension 2 and 3; changing an entity's dimension at run time | issue #343; today `GameMode.scene2d` and `SpritePass` are a separate 2D path; core side is ludens-core #194 |
| 2D and 3D physics as one world behind the engine: the host entry (`EmbedWorld`, C-ABI), a character controller over `D` | the pinned ludens-core has `physics2d/dim_world.mojo` (`World[D]`, D = 2 or 3: spheres, boxes, capsules and convex hulls, static triangle meshes and height fields in 3D, contacts, joints, sleep) and `physics2d/dim_mixed.mojo` (`MixedWorld`: 3D bodies with 2D bodies on planes, lowering a body to its shadow and raising it back); a Mojo game imports them directly (`tests/core_dim_world.mojo`). The rest is ludens-core #194; `EmbedWorld` and the character controller are still 3D only. Do not build on `physics2d/world2d.mojo` or `gameplay/character2d.mojo`: `World[2]` replaces them |
| The server that checks purchase tokens and subscription state | the client side is done: `GameMode.service_requests` / `service_results` with `game/services.mojo` (purchases, subscriptions, ads, Play Games, review; `docs/store-ads.md`) |
| Store SDKs for Steam | `platform/` has the traits (achievements, cloud save, identity) with local implementations; Google Play has them on Android (`docs/store-ads.md`) |
| Native desktop and mobile shells | only `shell/web/` ships. `docs/native-shell.md`: a Linux probe (wasm2c + wgpu-native, headless; `ludens build --target native` packs it with the scene's assets) and an Android APK and bundle (`ludens build --target android` packs it with the scene's assets; `shell/android/`: HUD text, sound, on-screen pad, gamepads, background and back, vibration, sensors, camera, microphone, files on disk, crash reports, clipboard, file pickers, text input and IME, WebSocket, share, local notifications, location, Play Billing, AdMob, Play Games, in-app review); Safari has no memory64, so no iOS |
| Editor screens past the A2 chrome and properties: gizmos, Ctrl+D and mouse wheel / right-drag, the world map, placing imported meshes and sounds from the strip, painting tiles | issue #10; the command layer, the `ludens` command line, the journal (`editor/journal.mojo`), the editor module `build/editor.wasm` with raw touches (orbit, pinch), the A2 rail, top row (filter, freeze, more), asset strip and brush, body and empty-space menus (copy, paste, delete), left-hand mode, panel (grouped properties of a multi-selection, entities), tap and box select, play with pinned fields changed while playing and kept or dropped on stop, 從這裡試玩, the play timeline, hotspots from the status chip (`editor/hotspot.mojo`), bug reports of a play saved, loaded and replayed with their error frames marked (`editor/report.mojo`), imported assets listed, previewed, re-imported with other settings and removed (`editor/shelf.mojo`, `editor/asset_view.mojo`), draw materials for the selection (`editor/materials.mojo`, `docs/materials.md`), the autosave, draft files and merge (`editor/draft.mojo`, `docs/drafts.md`), desktop keys and the 說明 panel (`editor/shortcuts.mojo`, `docs/shortcuts.md`), the curve page (`editor/curve_page.mojo`, README step 10a), the node graph page (`editor/graph_page.mojo`, README step 10b) the event sheet page with state machines played in 試玩 (`editor/sheet_edit.mojo`, `game/eventsheet.mojo`, README steps 10c-1, 12a, 12b; breakpoints and watched variables, step 12c) the dialogue page (`editor/builtin_dialogue.mojo`, README step 10c-2) the data table page (`editor/table_edit.mojo`, `docs/data-tables.md`, README step 14a) its drop simulation (`editor/table_sim.mojo`, README step 14b), the 檢查 page from the status chip (`editor/checks.mojo`, README step 14c), the page for a device without WebGPU or memory64 (`shell/web/unsupported.ts`), and the portrait notice (`editor/a2_layout.mojo`, `editor/editor_mode.mojo`, README "Editor module") exist |
| Extension API for built-ins | issue #18 |
| Video playback, voice chat | issue #142 (its MP3 / FLAC streaming is done: `docs/audio-streaming.md`) |

## Working in this repo

- Environment: `pixi run -e wasm <task>`; tasks are in `pixi.toml`, build and tests in `README.md`.
- Native against wasm64 (decided 2026-12-12, ludens-core 17.105): simulation state (physics, game logic, the game loop,
  event sheets, saves, replays, netcode, the world hash) stays bit for bit (`game-same`, `loop-same`, `sheet-same`, `staging-same`,
  `xfer-same`, `parity`, the world hash of `scripts/parity_hashes.py`). Presentation output (audio samples, font rasters,
  UI layout and scrolling, particles, sprite and skeleton records, the 2D camera view, terrain / decal / trail vertices,
  the PCM) is a `ui.testing.ParityStream` compared bit for bit or within `scripts/parity_tol.py`'s tolerance (rel 1e-5;
  measured worst 6.1e-8 with the native side built with FMA; `pixi run -e wasm fma-probe` measures it again). Counts, ids and draw order stay exact. A new presentation
  check uses `ParityStream`; a new simulation check compares hashes.
- Many PRs in one evening: merge them as one train with one CI run (`docs/merging.md`, `scripts/merge_train.py`);
  label the lower PRs of a stack `stacked` so only the top runs every job. Land with `--watch-main` and report what
  stays red on main (`scripts/main_ci.py`; `main-watch.yml` opens an issue labelled `main-red`).
- Mojo's next version: every Sunday `.github/workflows/mojo-dev.yml` runs part of the checks on Mojo's development version
  and keeps the result (errors, deprecations) in the issue labelled `mojo-dev`; it blocks nothing. ludens-core,
  ludens-wasm-rt and wgpu-mojo call this repository's `mojo-dev-run.yml` with their own commands (`scripts/mojo_dev.py`).
- Before a commit: `pixi run -e wasm lint` (about 5 s: code rules, stale names in docs, ruff, shellcheck, generated
  tables, the feature index) and `pixi run -e wasm check-layout`. `pixi run -e wasm install-hooks` makes git run them.
- Directory rules (`README.md` "Rules", `scripts/check_layout.py`): `ui/` and `platform/` stand alone, the renderer
  knows no game, no concrete game outside the shell.
- A new or reworked editor panel is HTML in `editor/web/`, not `ui/` (decided 2026-12-23, `docs/editor-web.md` "Panels are
  HTML"): it shows the JSON of `GameMode.page_panel` and acts by sending lines (`GameMode.page_line`). The panel the module
  drew is deleted in the same change. Game HUDs stay on `ui/`.
- The feature index (`docs/FEATURES.md`, `docs/features.json`, `llms.txt`) is written on main by CI after every push
  (`.github/workflows/features.yml`); a branch keeps main's version (lint checks it). Run `pixi run -e wasm features`
  locally to search, but do not commit the three files: `git checkout origin/main -- docs/FEATURES.md
  docs/features.json llms.txt` before committing.
- A new doc in `docs/` must be linked from this file or `README.md` (`lint` checks it).
- Commits: Conventional Commits with the package as scope, e.g. `feat(game): ...`, `docs: ...`; the commit-msg hook
  checks it. Branches: `feature/<issue>-<topic>`.
- Generated files are not edited by hand: `docs/FEATURES.md`, `docs/features.json`, `llms.txt`, `shell/web/exports.d.ts`,
  `game/demo_table.mojo`, `game/demo_actions.mojo`, `game/particles_table.mojo`, `game/demo_strings.mojo` (`scripts/loc.py gen`).
