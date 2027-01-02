# Mods

Issue #148, following core ROADMAP 17.89 and 17.104. The shipped engine module is trusted and runs without bounds
checks. Mods run in their own runtime instances, which keep the checks and never share memory with the engine.

## What a mod is

A mod is two files: `mod.json` and a wasm32 module.

```json
{"name": "double_jump", "version": "1.2.0", "api": 1, "wasm": "double_jump.wasm", "assets": ["sfx/boing.lsound"]}
```

Write it in C against `shell/web/mod_api.h` and build it with
`pixi run -e wasm python3 scripts/build_mod.py mod.c --name double_jump --version 1.2.0 --out build/mods/double_jump`.
Any language that compiles to wasm32 works, as long as the module imports only the API below.

## The mod API, version 1

Module `ludens`; nothing else can be imported.

| Import | Signature | What |
|---|---|---|
| `log` | (ptr i32, len i32) | UTF-8 text to the developer console |
| `get_var` | (key i32) -> i64 | the mod's variable, 0 when unset |
| `set_var` | (key i32, value i64) | at most 4096 variables per mod |
| `command` | (ptr i32, len i32) -> i32 | queue a command line for the game, at most 256 bytes and 16 a tick; -1 when refused |
| `event_count` | () -> i32 | events the game raised this tick |
| `event_kind` | (i i32) -> i32 | |
| `event_value` | (i i32, j i32) -> i64 | 0 past the end |

A mod exports `on_tick(tick i64)`, and may also export `on_load()`.

`shell/web/mod_host.mjs` `loadMod` reads the binary's import section itself, because the JS API gives names but no
types. It refuses the mod when:
- the module imports any other module or name;
- an API function is imported with a different signature;
- the module imports a memory, a table or a global;
- `mod.json` is malformed or asks for another API version;
- the file is over 8 MiB, or asks for more than 64 MiB of memory;
- it uses relaxed SIMD (results differ between machines), threads, exceptions, garbage-collected types, 64-bit memory,
  or an instruction the step count below does not know.

## Determinism

`ModRuntime.tick(tick, events)` runs after the game's step, inside the fixed step, and calls each enabled mod in load
order.

- **State:** a mod keeps state only in its variables, which the runtime owns. `snapshot()` and `restore()` put them in
  a save or a replay checkpoint, and `hash()` compares them.
- **Fresh instance every call:** linear memory and globals start from the module each time, so a mod cannot hide
  state from the snapshot. This costs 0.074 ms a tick in the test below.
- **Commands:** the lines a mod queues go to the game (`GameMode.run_command`) before the next frame. Only the commands
  the game lists for mods are taken (`GameMode.mod_commands`).

## Failure

These failures disable the mod and report `{mod, version, tick, call, error}` through `onReport`:
- an out-of-bounds access, `unreachable`, or a stack overflow;
- more than `fuel` (100000) API calls in one call;
- more than `steps` (4000000) of the mod's own code in one call: an endless loop, or too much work for one tick.

`log` prints at most 16 lines a tick, 1024 bytes each; the rest is dropped and the mod runs on.

Everything the failed call did is dropped: variables and commands are committed only when a call returns. The engine
and the other mods carry on.

## The step limit

`loadMod` rewrites the module before it runs (`shell/web/mod_meter.mjs`). Every function and every loop turn first
subtracts its cost from a counter and traps when the counter goes below zero. A step is about one byte of wasm code;
divisions, square roots, loads and `memory.grow` cost more, and `memory.fill` / `memory.copy` pay by length. The host
reads the counter to tell this stop from other traps. `loadMod(manifest, bytes, { steps })` sets another limit.

Why a count and not a time limit in a Worker the page terminates: a time limit stops a mod at a different tick on a
slower machine, so a save or a replay would not give the same result there. The count stops it at the same tick
everywhere.

Measured in Node on a cloud x86-64 machine:

| What | Time |
|---|---|
| six endless loops (empty, writing, nested, recursion, memset, memcpy), until stopped | 0.4 to 2.1 ms |
| the slowest code found by trying (reads scattered over 64 MiB), until stopped | 10 ms |
| one tick of the `work` mod, without / with the count | 52 / 54 us |

So a mod that misbehaves can cost one late frame, once. One thing still depends on the machine: how deep a mod can
recurse before the browser reports a stack overflow.

## On the page

`shell/web/mods_page.mjs` runs the mods beside the game.

- **Where they are:** `mods/index.txt` beside `index.html` names one folder per line, in the order they run; each folder
  holds a `mod.json`. `ludens build --target web` copies the project's `mods/` there (`scripts/build_mod.py` `pack`).
  `?nomods` starts without them. A page can add one a player picked: `await shell.mods.add(manifest, wasm, read)`.
- **What a game offers them:** `GameMode.mod_commands` lists the commands and cvars a mod may use, and
  `GameMode.run_command` runs them. Any other line is refused and listed in `shell.mods.refusals`. This works in
  release builds, where the developer console does not exist. The default offers nothing.
- **What they hear:** `GameMode.mod_events` returns `ModEvent(kind, values)` after each frame. The demo game offers
  `cam.distance` and `spawn`, and tells of jumps (kind 1) and impacts (kind 2).
- **When they run:** once per fixed tick of the game, after the frame that ran it, so a 144 Hz screen does not make a mod
  faster. Their commands run before the next frame's step. Paused, hidden or in photo mode, they do not run.
- **Assets:** `.lsound`, `.mp3`, `.flac` and `.lmesh` files, and files the game wants (`GameMode.wants_asset`), go in as
  `<mod>/<path>`, so a mod cannot replace a file of the game. All are fetched before the mod's code runs; a missing
  one keeps the mod out. At most 32 MiB a mod.
- **Saves:** the autosave carries the mods' variables beside the game's payload (`docs/save-games.md`, format 2). A
  save made without mods is the same file as before. Variables of a mod that is not installed wait in the save. A mod that
  was switched off stays off until its version changes. Starting over starts the mods over.
- **Bug reports:** the commands mods gave are recorded, so a report replays without the mods. A mod that brings meshes
  which the game gives a body (`GameMode.on_mesh`) still has to be installed for that.

Cost after each frame under node: 0.2 us without mods, 84 us with two. The release module grows by 128,797 bytes
(10,203,210 to 10,332,007, 1.3 %).

## Tests

`pixi run -e wasm test-mods` (CI, editor workflow group 1) builds `tests/data/mods/*.c` with `build_mod.py` and runs
`tests/test_mods.mjs`, 33 checks:

- **Refused at load:** an `env.system` import; `set_var` imported as `(i32)`; API version 2; a bad name; bytes that
  are not wasm.
- **The `oob` mod** writes 64 MiB past its memory at tick 5. It traps with "memory access out of bounds" and is
  disabled. Its `set_var(1, 5)` from that call is dropped, so variable 1 stays 4. A 256 KiB memory standing in for the
  engine's memory is unchanged.
- **The `spin` mod** loops on the API and runs out of fuel.
- **The `counter` mod** runs all 300 ticks. It sums only the kind-3 event values (60) and queues 5 commands.
- **The `loop` mod** has six loops that never return and never call the API. Each is stopped at its tick, twice with the
  same hash, and the `counter` mod beside it runs on.
- **The `work` mod** (jump table, function table, SIMD, moved blocks, recursion) gives the same 40 values with and
  without the count, and costs the same steps in two runs.
- **Refused for the limit's sake:** 1025 pages of memory, threads, relaxed SIMD, an export named like the counter, and a
  module cut short at every seventh byte. An endless loop in the module's start function is stopped too.
- **Determinism:** 400 ticks straight, and 173 ticks then snapshot, restore into a new runtime, then 227 ticks, end
  on the same hash and the same command list.

More tests run the whole app:

- `test-mods-native`: the command check, ticks, events and save data, with their limits (`tests/mod_host.mojo`, 31 checks).
- `test-mods-app`: the wasm module under node, 17 checks. A run with two mods is saved, loaded in a second module and
  played on for 450 frames: game hash and mod hash are equal in every frame. A bug report of a run with mods replays
  without them to the same hash. 5 s at 30, 60, 144 and 240 Hz give 300 ticks (one fewer at 144 Hz).
- `test-mods-web`: the built page in headless Chrome, 9 checks. A mod that never returns is added while the game runs: it
  is switched off after 7 ms and the longest frame stays 17 ms.

## Not done (the issue stays open)

- **A screen for players** to pick and switch mods: a game or its page builds one on `shell.mods`.
- **Native:** the shell has no wasm runtime to run mods, so mods run in browser builds only.
