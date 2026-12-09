# Debug tools, sessions and reload (ludens-engine #13, #14)

What the command line gives for looking into a running world and changing it without a restart. The GUI panels
(trace, counters and log, timeline) wait for the editor (#10); everything below is what they will call.

## Tools that already ran on scene files

| Tool | Command | Checked by |
|---|---|---|
| Chrome trace / Perfetto JSON of the engine's spans | `ludens trace <ticks> -o t.json` | `tests/test_cli.py`: hash equals a run without tracing; every event has a name, a phase, an integer `ts`, a `pid`; spans a `tid` and a duration and nest per thread; counters numeric `args` |
| Physics overlay (one arrow per contact point) | `ludens overlay <ticks> -o o.json` | `tests/test_cli.py`: hash equals a run without the overlay; the plain build draws nothing |
| Capture and replay | `ludens capture <ticks> -o c.cap`, `ludens replay c.cap` | `tests/test_cli.py`: one flipped bit in frame k is reported as frame k |
| In-game frame overlay and trace | `app/perf_overlay.mojo` | `docs/frame-budgets.md` |

## Sessions: one world kept between lines

`ludens-core` (the native build of `editor/`) can hold a scene and take lines one at a time:

```
tick <n>                 step n ticks (the event sheet, if the scene has one, steps before each physics tick)
hash                     hash <16 hex> bodies <n> tick <t>
cmd <name> <args...>     one editor command, as `ludens cmd` (undoable)
undo | redo
cvar <name> <value>      queue a setting: type and range checked now, applied at the start of the next tick
cvars                    every setting and its value
reload <scene file>      swap the scene at the current tick; if the file does not load, the old world stays
save <file>              write the scene
log                      the messages the log panel will show (errors, reloads)
quit
```

A refused line answers `error: <message>` and changes nothing. The settings are `editor/cvar.mojo`'s table:
`physics.iterations` (whole, 1..64), `physics.substeps` (whole, 1..16), `physics.gravity_y` (-1000..1000).

| Command | What |
|---|---|
| `ludens session lines.txt` | the lines of a file in one process; an error names the file and line, exit 1 |
| `ludens serve [--port P]` | a running core that answers the lines from one TCP peer at a time (127.0.0.1; prints `listening <port>`) |
| `ludens attach --port P [LINE]` | send one line, or the lines of stdin, to a running core; prints each reply, exit 1 if one was refused |
| `ludens watch [--ticks-per-poll K]` | serve the scene and send `reload` whenever its file changes (mtime polled every `--interval` s) |

`serve` uses the native `TcpTransport` (`platform/transport_tcp.mojo`: u32 little-endian length, then the bytes), so
`scripts/session_client.py` (Python) and any other `Transport` speak to it. The peer drives the clock (`tick`): a
remote session is lockstep, so its hashes can be compared with a local one.

`pixi run -e wasm test-session` (18 checks, about 1 s once the core is built):

- `tick 60` twice equals `ludens run 120`;
- 8 lines sent over TCP and the same 8 run locally give identical replies; a `move_body` sent to the running core then
  120 ticks equals `ludens cmd` then `ludens run 120`;
- `cvar physics.gravity_y -5` at tick 0 equals a scene written with gravity -5, `cvar physics.iterations 4` equals
  `solver.iters = 4`; set at tick 60 the result differs from both; a queued cvar leaves the hash alone until the next
  tick; 2.5 iterations, 65 iterations, `nan` and an unknown name are refused with the line named;
- `reload` at tick 60 equals the new scene run to tick 60; a scene with `solver.iters = eight` answers
  `error: reload failed`, the hash stays, the log has it, and 60 more ticks equal `ludens run 120`;
- `watch` over 6 polls with a broken edit and then a good one reports one error, reloads once, and ends on the hash of
  the new scene run 120 ticks.

## Cost of the debug builds

`pixi run -e wasm debug-cost` (`scripts/debug_cost.py`): 1000 boxes resting in a grid on a floor, 300 ticks, per-tick
time of each build with the 0-tick run (load and write) subtracted, best of 3, native, 4-core container shared with
another build:

| build | ms / tick | vs plain | world hash |
|---|---:|---:|---|
| plain | 4.052 | 1.00x | 847912f78d78b9ae |
| trace (`-D LUDENS_TRACE=True`) | 5.052 | 1.25x | 847912f78d78b9ae |
| overlay (`-D LUDENS_DEBUG_DRAW=True`) | 8.345 | 2.06x | 847912f78d78b9ae |

The overlay figure includes the CLI formatting every frame's arrows as JSON text, which an in-game overlay does not do.
At 100 boxes and 60 ticks: plain 1.49, trace 1.57 (1.05x), overlay 2.19 ms (1.47x). The three hashes agree in both, so
neither tool changes the simulation.

## Not done yet

- **Attach to the game in a browser.** `serve` is the native editor core. The web build's `net_*` imports
  (`WebSocketTransport`) are the other end: the game would answer the same lines from its `Transport` between ticks,
  with a WebSocket-to-TCP relay on the host. That needs a `GameMode` hook for the lines it accepts.
- **Asset reload.** `watch` reloads the scene file. Reimporting a changed asset needs `ludens import` (#12).
- **Code hot swap** (#14): rebuild, start a new module, hand the world over with `transfer_save` / `transfer_load`
  (`embed.transfer`, ludens-core 17.91; `pixi run -e wasm xfer-same` already shows the hand-over between two modules is
  bit-identical), keep the old module when the build or the load fails, and test "swap at tick 60 == switch at tick 60".
  The build is the long part. Measured once on the 4-core container: `bash scripts/build_wasm.sh` (wasm64, the whole
  app) 70 s; a native editor-core rebuild after a one-line change 14.5 s.
- **CVar panel** (#10): it would send the same `cvar` lines.
