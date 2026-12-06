---
name: ludens-check-game
description: Check a Ludens game after a change - native test, native versus wasm64 parity, and a headless-browser frame - and report the measured numbers.
---

# Check a Ludens game

Run after any change to game code, before saying it works. Report numbers (hashes, check counts, timings), not
"looks fine".

## 1. Native

`bash scripts/test_native.sh tests/<game>_native.mojo` (from the engine's wasm environment:
`pixi run --manifest-path build/deps/ludens-engine/pixi.toml -e wasm ...`). It prints each check and `native ... <hash>`
lines. A failed check is a failure; do not change the expected value without saying why the old one was wrong.

## 2. Native equals wasm64

`bash scripts/check_parity.sh` builds both targets from the same sources and runs `node scripts/check_wasm.mjs`, which
compares every `native` line with the wasm export's value. Any difference is a bug (usually a float order or an
uninitialised value), not noise.

## 3. In a browser

For a page build (`scripts/build_showcase.sh` or `scripts/build_page.sh` in ludens-playground), serve the output
directory and run the page check in headless Chrome, e.g.
`node scripts/showcase_check.mjs <chrome> <url>/index.html?offscreen <out-prefix> 900 <native hash>`. It writes PNG
frames: open one and look at it before reporting. Pass the native hash so the page's world is compared too.

In ludens-engine itself the same three steps are `pixi run -e wasm test-game`, `pixi run -e wasm game-same` and
`pixi run -e wasm game-shot` (README "The demo game").

## Long runs

Builds and browser checks over 10 minutes go to CI: push the branch and read the check results.
