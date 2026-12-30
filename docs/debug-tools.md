# Debug tools, sessions and reload (ludens-engine #13, #14)

What the command line gives for looking into a running world and changing it without a restart. The GUI panels
(trace, counters and log, timeline) wait for the editor (#10); everything below is what they will call.

## Tools that already ran on scene files

| Tool | Command | Checked by |
|---|---|---|
| Chrome trace / Perfetto JSON of the engine's spans | `ludens trace <ticks> -o t.json` | `tests/test_cli.py`: hash equals a run without tracing; every event has a name, a phase, an integer `ts`, a `pid`; spans a `tid` and a duration and nest per thread; counters numeric `args` |
| Physics overlay (one arrow per contact point) | `ludens overlay <ticks> -o o.json` | `tests/test_cli.py`: hash equals a run without the overlay; the plain build draws nothing |
| Capture and replay | `ludens capture <ticks> -o c.cap`, `ludens replay c.cap` | `tests/test_cli.py`: one flipped bit in frame k is reported as frame k |
| Colliders, contacts, joints, rays, paths and light volumes over the running game | the console's `debug` | [below](#debug-drawing-in-the-game-314) |
| In-game frame overlay and trace | `app/perf_overlay.mojo` | `docs/frame-budgets.md` |

## Debug drawing in the game (#314)

![the demo with `debug all`](images/debug_draw.png)

In the console (docs/console.md), or `window.game.console("debug shapes")`:

| Line | What is drawn |
|---|---|
| `debug shapes` | every collider: grey does not move, purple kinematic, green awake, blue asleep, yellow a sensor; hidden edges faint |
| `debug contacts` | the last tick's contact points and normals, red, over everything |
| `debug joints` | from each body to its anchor, orange, over everything |
| `debug rays`, `debug paths` | what the game draws for them (`draw_ray`, white to the hit; `draw_path`, cyan, off-mesh links orange); the demo has neither |
| `debug lights` | the volumes of the shadow maps drawn last: the sun's cascades, spot and directional lights, six per point light, pink; nothing without a shadow pass (the demo has none) |
| `debug all`, `debug off`, `debug` | everything, nothing, say what is on |
| `debug reach 80` | triangle meshes and height fields within 80 m of the camera (40 at the start) |

Naming a kind that is on turns it off. Lines behind a surface are drawn at a quarter of their alpha. Release builds have no
console, so no debug drawing. Photo mode keeps the lines, in the saved picture too, but not the text. A game takes part with one
method; without it (the editor's mode has none yet) `debug` answers but only the light volumes are drawn:

```mojo
def lines(mut self, mut out: LineList, debug: DebugWhat) raises:   # GameMode, every drawn frame
    draw_world(out, self.world, debug)                             # game/debug_draw.mojo: an EmbedWorld
    if debug.rays:
        draw_ray(out, self.eye, self.aim, 30.0, self.hit_t)
    draw_queue(out, self.queue)                                    # ludens-core's diag.draw, text included
    out.line(self.muzzle, self.target, RED, px=3.0)                # lines of the game itself: always drawn
```

`game/lines.mojo` (`LineList`) has lines, polylines, boxes, spheres, capsules, ellipsoids, arrows, points, view frustums and labels.
Widths are pixels of the picture the scene is drawn into. For a 2D scene set `out.flat = True` and give x and y in the units of
`Scene2D`: the same pass draws them with the 2D camera, over the sprites. `app/line_pass.mojo` draws the list inside the
scene's render pass, so post stages apply to it and any pass list gets it; the renderer makes it on the first frame with a
line, and a game that never draws one makes no GPU resource.

Limits: 65 536 segments and 256 labels a frame, the rest is counted in `LineList.dropped` and said on the screen. Meshes and
height fields get three quarters of the segments: 1 m cells fill them at a reach of about 60 m. Lines are pulled up to 5 % of their distance
towards the camera (1 % for 2 px at 1080 lines), so a line on a floor keeps its width; something closer than that in front of
a line does not hide it. Bodies are where the last tick
left them, light volumes where the last frame drew them. A distance grid (SDF) shows its box, not its surface.

Cost on lavapipe (a CPU rasteriser, 320 x 180, over the empty frame): 1 000 segments 0.8 ms, 10 000 7.3 ms, 65 536 45 ms, of it
building the buffer 0.02, 0.16 and 1.9 ms. No GPU was measured.

Checks: `test-lines` (each shape against its surface; on lavapipe widths of 1, 2 and 8 px at 2 m and 200 m, depth modes, ends
behind the camera), `tier2-same` (the lines of a falling pile, native against wasm64), `test-debug-draw-web` (91 frames in
Chrome with and without `debug all`: the same game hash; the frame after `debug off` has the bytes of one that never had it).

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

## Attach to a game in a browser

A game running in the web shell answers the same session lines over WebSocket. `ludens relay` (scripts/attach_relay.py,
Python standard library only) listens on two ports: the page connects to the WebSocket one, `ludens attach`,
`session_client.Client` or the editor to the TCP one with the TcpTransport framing. Each framed line goes to the page as
one WebSocket message and its one reply comes back framed, so a peer drives a game in a browser the way it drives
`ludens serve`.

```
ludens relay --port 7000 --ws-port 7001        # prints `listening 7000 ws 7001`
# open the game with ?attach=ws://127.0.0.1:7001 (the page retries every second until the relay is up)
ludens attach --port 7000 pause
ludens attach --port 7000 "cmd teleport 0 3 -4"
```

The game side is `shell/web/attach.mjs`: `createSession({game, isPaused, setPaused, step})` answers a line through the
`window.game` hook (docs/automation.md), so it knows no game; `attach(url, session)` is the socket. `scripts/attach_node.mjs`
runs the same session over the wasm module under node, for CI and for headless runs. The lines a game answers:

```
pause | resume           the page stops / restarts stepping the game from its animation loop
tick <n>                 n steps of 1/60 s; refused unless paused, so a peer's hashes can be compared with a local run
hash                     hash <16 hex> tick <t>   (GameMode.hash and the tick of GameMode.state)
reset <seed> [scene]     start the game over (window.game.configure)
cmd <console line>       one console line (docs/console.md), run before the next step: cmd teleport 0 3 -4
cvar <name> <value>      a console cvar, checked now (type and bounds), applied before the next step;  cvars  the console's help
press | hold | release <key>    input: a DOM KeyboardEvent.code or one letter or digit
state                    GameMode.state() as JSON;  log  the console log (`frame line` per line)
quit                     detach: the page runs its own frames again; answers `bye`
```

`undo`, `redo`, `reload` and `save` are editor-core lines and are refused with the list above. The console is left out of
release builds (`-D LUDENS_RELEASE`), so there `cmd` and `cvar` answer `ok` and do nothing.

`pixi run -e wasm test-attach` (node, 13 checks) and `pixi run -e wasm attach-web` (the built page in headless Chrome,
`?offscreen&attach=`, 15 checks): `pause`, `reset 0`, `hold KeyD`, `tick 60`, `cmd teleport 0 3 -4`, `tick 120` give
`hash 36fdd3ed86ad457e tick 60` and `hash 6ca146fd9cdf2f9e tick 180`, the hashes of the same run made locally under
node (scripts/game_run.mjs, the console line before step 60); without the teleport the run ends at 291027246b7f00de. The
page also shows its animation loop stepping the game before `pause` (tick 4 to 36 in 0.5 s) and not after. A cvar out of
bounds, `tick 2.5`, `undo`, an unknown command and `tick` after `resume` are refused.

Round trip of one `hash` line, TCP peer to relay to game and back, 200 lines, 4-core container:

| game | median ms | p95 ms | max ms |
|---|---:|---:|---:|
| node (attach_node.mjs) | 0.134 | 1.271 | 7.255 |
| headless Chrome, page loop paused | 0.309 | 0.720 | 6.671 |

`createSession` is what the editor (#10) would use when it hosts the game in its own page: it answers the same lines
without a socket.

## Code hot swap (#14)

`ludens hotswap` (scripts/hotswap.py, host scripts/hotswap_host.mjs) runs a wasm64 module under node, rebuilds it when
its Mojo changes and hands the world to the new build at a tick boundary:

1. build the new module (`ludens_wasm_rt.build_wasm`, the running module keeps ticking meanwhile);
2. instantiate it beside the old one;
3. `hs_save` in the old module (`embed.transfer.transfer_save`, ludens-core 17.91), `hs_load` in the new one;
4. drop the old module.

If the build fails (the compiler's message names file and line), the file does not instantiate, or the new build
refuses the world (`transfer_load` checks the format version, the scalar size and the names registered outside the
snapshot), the old module keeps running and the reason is printed. The module is `app/hotswap_mod.mojo`, the program
in `app/hotswap.mojo` (the world of `app/xfer.mojo` plus a game rule: every 20th tick kick the first box up by
`-D HOTSWAP_KICK` tenths of a m/s), so two builds that differ in one define or one line are two versions of the code.

```
ludens hotswap watch [-D HOTSWAP_KICK=50]   # run; rebuild and swap whenever app/hotswap*.mojo or app/xfer.mojo changes
pixi run -e wasm test-hotswap               # the checks below
pixi run -e wasm hotswap-timing             # edit one line, rebuild, swap: the time of each part
```

`test-hotswap` (19 checks): module A (kick 0) runs to tick 60, is swapped for module B (kick 5 m/s), runs 60 more
ticks; the hash equals module A switching the rule at tick 60 inside one module (13116726425833770344; without the
swap 9325901733632264466). A build that registers one more system refuses A's world (`transfer_load(-6): registered
names differ`), a file that is not wasm does not instantiate, a source with a type error does not build: in all three
the old module runs on and its hash after 60 more ticks equals the run without any swap.

Edge cases (#14): a missing file, an empty file, half of module B, a wasm32 module with no exports, module B built
without `hs_ticks`, and a directory are each refused at instantiate, and the old module runs on with the hash of the
run without a swap. A swap at tick 0 equals the new rule from the start (4010805202139106641); a swap onto the same
build equals no swap (9325901733632264466); 24 swaps between A and B at random ticks (seed 14, 0 to 37 ticks apart,
457 ticks) equal one module switching its rule at the same ticks (8952863874191663194), slowest swap 30.2 ms. The host
requires `hs_tick_with` and `hs_ticks` among the exports: before, a module without `hs_ticks` was taken and every
later reply broke.

`hotswap-timing`, one line changed (the kick period), 4-core container shared with other builds, 3 runs:

| part | ms |
|---|---:|
| rebuild (Mojo -> LLVM -> wasm64, 1.11 MB module) | 30,503 to 32,254 |
| instantiate the new module | 2.9 to 5.4 |
| hand-over: save 14.7 to 15.1 KB, load | 12.3 to 13.0 |

The rebuild is the whole cost; the swap itself takes under 20 ms, about one frame at 60 Hz.

`Session` in scripts/hotswap.py is the interface an editor (#10) would use: `swap(path)` returns `{ok, stage, error,
version, ms}`, and `tick` / `hash` drive the running module.

## Not done yet

- **Attach to a native or Android build.** The web page and node answer through `window.game`; the wasm2c host
  (shell/native) and the Android shell have no session agent yet. The relay would stay the same.
- **Asset reload.** `watch` reloads the scene file. Reimporting a changed asset needs `ludens import` (#12).
- **Code hot swap of the game in a browser, and of a native build.** `ludens hotswap` (below) swaps a wasm64 module
  under node. The web shell would do the same between frames with the app's own world (the `app_*` exports need a
  save / load pair over `embed.transfer`); a native build would reload a shared library the same way.
- **CVar panel** (#10): it would send the same `cvar` lines.
