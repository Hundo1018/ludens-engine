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
| A press in a frame with no tick | `IntentLatch.frame(intent)` every frame, `IntentLatch.tick()` per tick |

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

## Not done yet

- `app/main.mojo` and `GameMode` hand the loop to the game, and the demo game, the playground's arena and Frontier move
  to it with their hashes unchanged. That waits for the input work on `app/main.mojo` and `game/mode.mojo` (#209) to
  merge, and the edges of #209's game input get the same latch then.
- The 144 Hz per-frame CPU budget row (ticks + interpolation + scene extraction) for the demo game and the playground
  hub, native and wasm64.
