---
name: ludens-new-game
description: Start a new game on Ludens in its own repository, as a GameMode built into one wasm64 module with native tests, following ludens-playground.
---

# Start a new game on Ludens

A game is a struct that implements `GameMode` (`game/mode.mojo` in ludens-engine) in its own repository. The engine
knows no game (layout rule R7). ludens-playground is the working template: copy its structure, not its game.

## Layout to create

| Path | Copy from ludens-playground | What to change |
|---|---|---|
| `deps.lock` | `deps.lock` | revs of ludens-core, wgpu-mojo, miniaudio-mojo, ludens-engine; take ludens-core's rev from ludens-engine's own `deps.lock` so both agree |
| `scripts/deps.sh` | `scripts/deps.sh` | nothing |
| `scripts/native_libs.py` | `scripts/native_libs.py` | nothing |
| `scripts/build_wasm.sh`, `scripts/test_native.sh` | same | the entry file and the `--export` prefix |
| `<game>/mode.mojo` | `arena/arena_mode.mojo` | your state; `create`, `step`, `scene`, `camera`, `hud`, `hash`, `state`, `reset` |
| `app/main.mojo` | `app/main.mojo` | `@export def <game>_hash(frames: Int32) abi("C") -> UInt64` that steps the mode with `Intent.idle()` |
| `tests/<game>_native.mojo` | `tests/frontier_world.mojo` | checks with `print("native frames N <hash>")` lines |
| `AGENTS.md`, `CLAUDE.md` (`@AGENTS.md`) | ludens-playground's | the game's own rules |
| `.claude/skills/` | `bash scripts/deps.sh` copies ludens-engine's | nothing; do not edit the copies |
| `.claude/settings.json`, `.codex/hooks.json`, `.gemini/settings.json`, `.cursor/hooks.json` | ludens-playground's | keep the hooks that run `build/deps/ludens-engine/scripts/external_skills.py hook`: they route every prompt (Cursor: every session) of Claude Code, Codex, Gemini CLI and Cursor to the external skills in ludens-engine `docs/external-skills.toml` |

## Order

1. `bash scripts/deps.sh`, then read `build/deps/ludens-engine/AGENTS.md` and `game/demo_mode.mojo` (the smallest game).
2. Before each system, run the `ludens-find-feature` skill; use the module it finds.
3. Write the mode with no rendering first; a native test steps it and prints a hash:
   `pixi run --manifest-path build/deps/ludens-engine/pixi.toml -e wasm bash scripts/test_native.sh tests/<game>_native.mojo`.
4. Build the module: `... -e wasm bash scripts/build_wasm.sh`, then check native == wasm with the
   `ludens-check-game` skill.
5. Rendering in a page: follow `app/showcase_host.mojo` and `scripts/build_showcase.sh` in ludens-playground
   (`SceneRendererOf`, render passes from ludens-engine `docs/PIPELINES.md`).

## Rules that bite

- Determinism: same seed, same inputs, same hash on native and wasm64. Use `scheduler.rng.Pcg32` (ludens-core), not your
  own generator, and step physics at a fixed rate.
- No `print` in game code except tests and exports' error paths.
- Commits: Conventional Commits; branches `feature/<issue>-<topic>`.
