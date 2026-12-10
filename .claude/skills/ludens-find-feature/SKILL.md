---
name: ludens-find-feature
description: Find the ludens-engine or ludens-core module that provides a game feature (jump, save, sound, menu, pathfinding, ...) before writing code for it, or confirm the feature does not exist.
---

# Find a feature in Ludens

Use before writing any game system: the engine and ludens-core already have about 500 modules, and game code that
re-implemented one of them is the most common waste (ludens-playground `docs/engine-audit.md`, section A).

## Steps

1. Make sure the index matches the pinned libraries: `bash scripts/deps.sh` (exports `deps.lock` revs to
   `build/deps/`). In ludens-engine the index is `docs/FEATURES.md`; in a game repository read it from
   `build/deps/ludens-engine/docs/FEATURES.md`.
2. Search the index for two or three words of the feature, the English words a docstring would use:
   `grep -i -E 'jump|coyote' docs/FEATURES.md`. A row gives the module path, one line, main names, docs, tests.
3. No row: search `docs/features.json` (whole docstrings, every public name and method name):
   `grep -i -o '"module": "[^"]*"[^}]*coyote' docs/features.json | cut -c1-120`.
4. Open the module's docstring, then one test from the row's `tests` column: the test shows the calls in order.
   ludens-core modules are under `build/deps/ludens-core/<package>/<module>.mojo`; a Mojo game imports them directly
   (`from gameplay.movement import Mover`), whatever core's `scripts/exposure.toml` says.
5. Still nothing: read the "Not in the engine yet" table of `AGENTS.md` and `docs/capability-gaps.md`. If the feature
   is listed there, say so and name the issue; do not keep searching.

## Report

Give the user: the module path, the struct or function to call, the doc and the test you read, and a 5 to 15 line
example taken from that test. For a missing feature: that it is missing, the issue number if there is one, and the
nearest existing piece (for 2D: `DrawItem` quads or the HUD `DrawList`).

## Keep it current

The index is generated (`pixi run -e wasm features`); `pixi run -e wasm lint` fails when a docstring, doc, test import
or `deps.lock` changed without regenerating it. A feature that lands removes its row from "Not in the engine yet" in
the same change.
