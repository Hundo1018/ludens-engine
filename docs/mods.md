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
- **Commands:** the lines a mod queues go to the game's console seam (`GameMode.run_command`) at the next tick. They
  are checked there like a typed command, so a mod can do what the game's console allows and nothing more.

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

## Not done (the issue stays open)

- **Page wiring:** the page does not yet pass the queued command lines to the module's console seam, and does not yet
  load a mod's `assets` (#12).
- **Native:** the shell has no wasm runtime to run mods, so mods run in browser builds only.
