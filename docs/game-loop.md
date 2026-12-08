# The game loop: fixed ticks, input latch, interpolation (#126)

`game/loop.mojo` `FrameLoop` runs a game's fixed simulation ticks for the host. The shell (`app/main.mojo`) calls
`FrameLoop.advance(game, intent, frame_dt)` once per display frame and draws `FrameLoop.items(game)` with
`FrameLoop.camera(game)`, so a game writes one tick instead of its own accumulator loop, and motion is smooth on
displays faster than the step.

## What a game implements

A game opts in by returning its step from `GameMode.tick_dt` (seconds; 60 Hz is `1.0 / 60.0`). The default 0 keeps the
old contract: the host calls `GameMode.step` once a frame and draws the latest state, so a game that has not moved yet
runs as before.

| Method | Called | What goes there |
|---|---|---|
| `begin_frame(intent, frame_dt) -> Bool` | once per display frame, before its ticks | what does not wait for a tick: a camera turn, the pause key. False = paused this frame (no ticks, no `end_frame`, the clock stands still) |
| `ticks_due(frame_dt) -> Int` | after `begin_frame` | only for a game that keeps its own clock (a world whose saved state holds the accumulator): add `frame_dt`, return the ticks to run. -1 (default) uses the loop's accumulator |
| `tick_alpha() -> Float64` | after the ticks | with its own clock: accumulator / step |
| `fixed_tick(intent)` | once per tick | the game rules and the physics tick |
| `end_frame(frame_dt)` | after the ticks, not while paused | per-frame bookkeeping (timers in wall time, HUD text) |
| `snapped() -> Bool` | after each frame | True once after the scene jumped (restart, load, teleport): no interpolation across it |
| `step(intent, frame_dt)` | by tests and tools that drive the game directly | `game.loop.run_frame(self, intent, frame_dt)`, the same ticks without the latch or interpolation |

`game/demo_mode.mojo` is the example: its world keeps the clock (`EmbedWorld.ticks_due`, whose accumulator is in the
world's saved state and hash), the pause key and the camera turn are in `begin_frame`, the movement and the physics tick
in `fixed_tick`, the jump buffer's ageing in `end_frame`.

## What the loop does

- **Ticks.** Without a game clock the loop accumulates `frame_dt` and runs one tick per whole step, at most `max_steps`
  (8) per frame; time still owed after that is dropped and counted (`debt_dropped`), the rule of ludens-core
  `scheduler.gameloop.FixedLoop`. A game with its own clock gets the same rule from `EmbedWorld.ticks_due`
  (`GAMELOOP_DEBT_DROPPED`).
- **Input.** `IntentLatch` collects the frames since the last tick: axes take the latest frame, look deltas add up, and a
  key that went down (jump, pause, restart) stays down until a tick takes it. At 144 Hz with a 60 Hz step 169 of 288
  frames run no tick; a press in one of them reaches the next tick, once (`tests/game_loop.mojo`).
- **Pause.** `pause(reason)` / `resume(reason)` with `PAUSE_MENU`, `PAUSE_HIDDEN`, `PAUSE_HOST` as bits. While any is
  held nothing ticks, no time accumulates and latched input is dropped, so pausing N frames and resuming equals not
  pausing (test: 47 frames at 144 Hz, same hash). A game's own pause (`begin_frame` returning False) behaves the same.
- **Interpolation.** Before the last tick of a frame the loop keeps `scene()` and `camera()`. `items` blends each item
  from that copy to the current one by `alpha` (position lerp, rotation nlerp), when the item at that index has the same
  kind and mesh; a changed count draws the current scene as it is. The camera keeps the game's current rotation (a mouse
  turn shows in the same frame) and moves its position back by `(1 - alpha)` of its last tick's motion, so a camera that
  follows a body stays on the interpolated body. The cost is one tick of latency (16.7 ms at 60 Hz).
  `interpolate = False` draws the latest tick (the old picture, for comparison).

## Measured

`pixi run -e wasm test-game` (`tests/game_loop.mojo`, 28 checks):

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

- ludens-playground's arena and Frontier still step themselves (`tick_dt` 0); moving them is a change in that repository,
  with their hashes checked unchanged the same way.
- The web shell does not yet hold `PAUSE_HIDDEN` when the tab is hidden; it clamps the frame time to 0.1 s as before.
- ludens-core `gameplay/runtime.mojo` `Runtime` (ECS systems, timers, host inbox) is not wired in: the demo has no ECS
  world. A game built on `Runtime` calls `Runtime.advance` from its `fixed_tick`.
