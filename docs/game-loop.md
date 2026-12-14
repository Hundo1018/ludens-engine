# Game loop: fixed step, interpolation, pause

Issue #126. `game/game_loop.mojo` is the loop a game runs instead of calling `EmbedWorld.ticks_due` itself: how many
fixed ticks a display frame runs, how far the picture is between the last two ticks, pause states, slow motion, and
the input a frame hands to its ticks.

| Need | Code |
|---|---|
| Ticks per display frame, max ticks per frame, dropped debt | `GameLoop.advance(frame_dt)` / `advance_ns(ns)`, `max_steps`, `debt_dropped` |
| Draw between ticks | `GameLoop.alpha()`; 2D: `History2D` (`capture`, `teleport`, `x` / `y` / `angle`); 3D: ludens-core `gameplay/interpolation.mojo` (PoseHistory) |
| Pause menu, dialogs, photo mode, frame by frame | `GameLoop.pause(id)`, `push_state(id, mask)`, `resume()`, `step_once()` (ludens-core `gameplay/flow.mojo` `FlowStack`) |
| Slow motion | `GameLoop.set_time_scale(num, den)` |
| A press in a frame with no tick | `IntentLatch.frame(intent)` every frame, `IntentLatch.tick()` per tick; the game's own actions: `InputLatch.frame(input)` / `tick()` / `after_tick(input)` (docs/input.md "On the engine's ticks") |

```mojo
var loop = GameLoop(60)              # 60 ticks per second; max_steps 8
var latch = IntentLatch()
var hist = History2D()

# each display frame:
latch.frame(intent)
for _ in range(loop.advance(frame_dt)):
    var i = latch.tick()
    # ...game rules, world.physics_tick()...
    hist.capture(0, hero_x, hero_y, hero_angle)
var a = loop.alpha()
sprite.x = hist.x(0, a)
sprite.y = hist.y(0, a)
```

Rules the code keeps (the reasons are in the module docstring):

- Time is an integer accumulator in nanoseconds x tick rate, so tick counts and `alpha` depend only on the frame
  times, and are the same on native and wasm64.
- Paused: no ticks, no time accumulates, `alpha` holds. Resuming continues at the same fraction, so a pause does not
  change what the game computes.
- Edges (jump, pause, restart) wait for the first tick that runs; look deltas add up until then.

## Measured

`pixi run -e wasm test-loop` (30 checks): every display rate below shows 0 frames without motion and a worst step
error under 1 % at a 60 Hz step; 900 scripted frames with 120 or 7 paused frames give the same hash, tick count and
jump count (39) as without; a press in a 4 ms frame with 0 ticks reaches the tick two frames later, once; time scale
1/2 runs 300 ticks in 600 frames of 1/60 s; a 0.5 s hitch with `max_steps` 4 runs 4 ticks and counts one debt.

`pixi run -e wasm loop-same`: 5000 uneven frames with a pause, a single step, slow motion and a hitch; every frame's
tick count, `alpha` and interpolated x are equal on native and wasm64 (4666 ticks, 1 debt).

`pixi run -e wasm frame-pacing`, a body at 5 units/s in the real `EmbedWorld`, 60 Hz step, display rate across:

| display Hz | frames that do not move, `ticks_due` and no interpolation | frames that do not move, `GameLoop` + `History2D` | worst step error, `GameLoop` |
|---:|---:|---:|---:|
| 60 | 0 of 60 | 0 of 60 | 0.0015 % |
| 120 | 60 of 120 | 0 of 120 | 0.0015 % |
| 144 | 84 of 144 | 0 of 144 | 0.0015 % |
| 165 | 105 of 165 | 0 of 165 | 0.0015 % |
| 240 | 180 of 240 | 0 of 240 | 0.0015 % |

The 0.0015 % is the Float32 positions of the physics world; with Float64 positions (`tests/game_loop.mojo`) it is
below 1e-5 %.

## In the shell: `FrameLoop` and `GameMode`

`game/loop.mojo` `FrameLoop` runs a game on `GameLoop` for the host. The shell (`app/main.mojo`) calls
`FrameLoop.advance(game, intent, frame_dt)` once per display frame and draws `FrameLoop.items(game)` with
`FrameLoop.camera(game)`: the game writes one tick instead of its own accumulator loop, and the 3D scene and camera are
interpolated between the last two ticks. `FrameLoop` keeps a `GameLoop` (clock, pause stack, `step_once`, debt) and an
`IntentLatch` (edges to the first tick); `pause(id)` / `resume()` / `step_once()` are `GameLoop`'s.

In the background (#126): a hidden tab (`app_suspend` reason 1) calls `FrameLoop.background_pause()`, and nothing runs
(no tick, no `step`, no play time) until `app_resume` calls `background_resume()`. This is kept apart from the pause
stack, so a game's own menu or dialog pause is still there when the tab comes back. The first frame back runs at most one
tick: its time is cut to one tick, and the web shell restarts its frame clock. Before this, the first frame back was
clamped to 0.1 s and ran 6 ticks at once. A page that is unloaded (`pagehide`, reason 2) does not stop the loop, because
the back/forward cache can show it again without a resume. The Android shell already sends no frames while in the
background and restarts its clock (`shell/native/w2c_android.c` `pause_app` / `resume_app`). `pixi run -e wasm
test-suspend` checks this under node; `test-hidden-web` checks it in headless Chrome with the tab really hidden.

### What a game implements

A game opts in by returning its step from `GameMode.tick_dt` (seconds; 60 Hz is `1.0 / 60.0`). The default 0 keeps the
old contract: the host calls `GameMode.step` once a frame and draws the latest state, so a game that has not moved yet
runs as before.

| Method | Called | What goes there |
|---|---|---|
| `begin_frame(intent, frame_dt) -> Bool` | once per display frame, before its ticks | what does not wait for a tick: a camera turn, the pause key. False = paused this frame (no ticks, no `end_frame`, the clock stands still) |
| `ticks_due(frame_dt) -> Int` | after `begin_frame` | only for a game that keeps its own clock (a world whose saved state holds the accumulator): add `frame_dt`, return the ticks to run. -1 (default) uses `GameLoop`'s accumulator |
| `tick_alpha() -> Float64` | after the ticks | with its own clock: accumulator / step |
| `fixed_tick(intent)` | once per tick | the game rules and the physics tick |
| `fixed_tick_input(input)` | once per tick, instead of `fixed_tick` | the same, reading the game's own actions by name and the pointer through `InputLatch`; the default calls `fixed_tick(input.intent)` |
| `end_frame(frame_dt)` | after the ticks, not while paused | per-frame bookkeeping (timers in wall time, HUD text) |
| `snapped() -> Bool` | after each frame | True once after the scene jumped (restart, load, teleport): no interpolation across it |
| `step(intent, frame_dt)` | by tests and tools that drive the game directly | `game.loop.run_frame(self, intent, frame_dt)`, the same ticks without the latch or interpolation |

`game/demo_mode.mojo` is the example: its world keeps the clock (`EmbedWorld.ticks_due`, whose accumulator is in the
world's saved state and hash), the pause key and the camera turn are in `begin_frame`, the movement and the physics tick
in `fixed_tick`, the jump buffer's ageing in `end_frame`.

### Drawing between ticks (3D)

Before the last tick of a frame the loop keeps `scene()` and `camera()`. `items` blends each item from that copy to the
current one by `alpha` (position lerp, rotation nlerp), when the item at that index has the same kind and mesh; a
changed count draws the current scene as it is, and nothing is blended after `snapped()`. The camera keeps the game's
current rotation (a mouse turn shows in the same frame) and moves its position back by `(1 - alpha)` of its last tick's
motion, so a camera that follows a body stays on the interpolated body. The cost is one tick of latency (16.7 ms at
60 Hz). `interpolate = False` draws the latest tick (the old picture, for comparison). For a game with its own clock
`alpha` is `tick_alpha()`; pausing drops the latched input.

### Measured in the shell

`pixi run -e wasm test-game` (`tests/frame_loop.mojo`, 30 checks):

- the demo's hash after 600 frames at 60, 120, 144, 165, 240 and 30 Hz frames, through `step` and through `advance`,
  equals the value recorded on main d3a110e before the move; `scripts/game_same.py` gives 16719938116476347502 native and
  wasm64, the same as main;
- a body at constant speed, 60 Hz step: 0 frames without motion at 60 / 120 / 144 / 165 / 240 Hz and a worst drawn step
  error of 0.003 % (the Float32 position), for the item and the camera.

`pixi run -e wasm frame-pacing`, the demo game (ball rolling in the "bare" scene, 60 Hz step), second second of two:

| display Hz | still frames, latest tick | still frames, interpolated | worst ball step error, interpolated | worst camera step error, interpolated |
|---:|---:|---:|---:|---:|
| 60 | 0 of 60 | 0 of 60 | 0.000 % | 0.000 % |
| 120 | 60 of 120 | 0 of 120 | 0.001 % | 0.001 % |
| 144 | 84 of 144 | 0 of 144 | 0.002 % | 0.002 % |
| 165 | 105 of 165 | 0 of 165 | 0.002 % | 0.002 % |
| 240 | 180 of 240 | 0 of 240 | 0.002 % | 0.002 % |

The step error is against the ball's own mean step over that second (rolling contact keeps it about 1 % under the
velocity the game sets). CPU per display frame (advance + items + camera, median) is in the README section "144 Hz frame
budget".

## Not done yet

- The Android shell does not call `app_suspend` / `app_resume`, so a game's `on_suspend` autosave and `on_resume` do not
  run there yet (its loop does stop: no frames while in the background).
- ludens-core `gameplay/runtime.mojo` `Runtime` (ECS systems, timers, host inbox) is not wired in: the demo has no ECS
  world. A game built on `Runtime` calls `Runtime.advance` from its `fixed_tick`.
