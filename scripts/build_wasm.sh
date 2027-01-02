#!/usr/bin/env bash
# Build the shell as one wasm64 module: app/main.mojo + ludens-core + wgpu-mojo + miniaudio-mojo, around the demo game or
# (LUDENS_SHELL_GAME=editor/shell) the editor GUI.
#   pixi run -e wasm build-wasm [out.wasm]       (default build/app.wasm)
# Libraries come from the revs pinned in deps.lock (scripts/deps.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/deps.sh
ENGINE=build/deps/ludens-core
WGPU=build/deps/wgpu-mojo
MA=build/deps/miniaudio-mojo
OUT="${1:-build/app.wasm}"
# The game the shell runs: a directory whose shell_game.mojo names it `ShellGame` (app/main.mojo). The default is the demo
# game; LUDENS_SHELL_GAME=editor/shell builds the editor GUI (#10, build/editor.wasm: `pixi run -e wasm build-editor-wasm`).
SHELL_GAME="${LUDENS_SHELL_GAME:-app/shell_demo}"
mkdir -p build
# LUDENS_CONFIG=release (what `ludens build` passes by default): built with -D LUDENS_RELEASE, which leaves the in-game
# console out (game/console.mojo). The define reaches the driver as a library of its own whose manifest only sets it.
CONFIG_LIB=()
if [ "${LUDENS_CONFIG:-debug}" = "release" ]; then
  mkdir -p build/config-release
  printf '[lib]\nname = "ludens-config-release"\nmojo_defines = ["LUDENS_RELEASE"]\n' > build/config-release/wasm.toml
  CONFIG_LIB=(--lib build/config-release)
fi

# The editor imports .fbx files: third_party/fbx is C that only its module has.
FBX_LIB=()
if [ "$SHELL_GAME" = "editor/shell" ]; then
  FBX_LIB=(--lib third_party/fbx)
fi

# LUDENS_WASM_DEBUG=line-tables: DWARF line tables in the module, for a source map of crash stacks (scripts/wasm_sourcemap.py,
# docs/telemetry.md; scripts/telemetry_web.py --map).
DEBUG_ARGS=()
if [ -n "${LUDENS_WASM_DEBUG:-}" ]; then
  DEBUG_ARGS=(--debug "$LUDENS_WASM_DEBUG")
fi

python3 -m ludens_wasm_rt.build_wasm \
  --lib "$ENGINE" --lib "$WGPU" --lib "$MA" --lib . "${CONFIG_LIB[@]}" "${FBX_LIB[@]}" \
  -I "$ENGINE" -I "$WGPU" -I "$MA" -I "$MA/examples/web" -I . -I "$SHELL_GAME" \
  app/main.mojo -o "$OUT" --export 'app_*' "${DEBUG_ARGS[@]}"
