# Game feel: hitstop, time scale, screen shake, rumble

Issue #143. Code: `game/feel.mojo` (`TimeControl`, `Rumbler`), `game/camera_shake.mojo` (`CameraShake`). Test:
`tests/game_feel.mojo` (`pixi run -e wasm test-feel`). Per-owner freezes (attacker and target only) are ludens-core's
`gameplay/combat.mojo` `HitStop`.

## Time: real ticks and simulation ticks

The game keeps counting real ticks with `world.ticks_due(frame_dt)` and asks `TimeControl` how many simulation ticks
to run for them. The tick's `dt` never changes; a hitstop or a time scale only moves ticks to later real ticks.

```mojo
var t = TimeControl()
# on a hit:
t.hitstop(6)                    # the next 6 real ticks run no simulation tick
t.slow_motion(1, 4, 40)         # 1 tick per 4 real ticks for 40 real ticks, then the base scale
# each frame:
var real = world.ticks_due(frame_dt)
for _ in range(t.advance(real)):
    world.physics_tick()
for _ in range(real):
    shake.step(1.0 / 60.0)      # view effects run on real ticks: the shake goes on during a freeze
    rumble.tick()
```

| call | effect |
|---|---|
| `set_scale(num, den)` | base scale `num / den`, 0 / 1 pauses, at most 8 / 1; ticks are spread by an integer remainder |
| `slow_motion(num, den, n)` | that scale for `n` real ticks, then the base scale |
| `hitstop(n)` | no simulation tick for the next `n` real ticks; a longer freeze already running is kept |
| `alpha(real_alpha)` | interpolation factor between the last two simulation states; 0 while frozen or paused |

One `TimeControl` per group with its own time (world slowed, player at full speed). The calls come from game events, so
a replay that feeds the same inputs makes the same calls and runs the same ticks.

Measured (`tests/game_feel.mojo`): a falling stack of four boxes and a sphere, 180 simulation ticks; with a 6-tick and a
3-tick hitstop and 40 real ticks at 1 / 4 it takes 219 real ticks, and the world hash after the 180 ticks is the same as
stepping 180 ticks plainly (2473786843165005015 both).

## Screen shake

`CameraShake` (also `docs/accessibility.md`, "Camera shake"): `add(trauma)` on a hit, `step(dt)` once per real tick,
`apply(pose, scale)` for a 3D camera. A 2D camera sets `max_offset` in pixels and reads `offset_x`, `offset_y` and
`roll(scale, max_angle)`. The noise is a hash of (seed, frame, axis): the same seed and calls give the same offsets bit for
bit. `scale` is `Access.shake_factor()`.

## Rumble

`Rumbler.add(name, [ms, strength, ...], delay, cooldown)` registers a pattern within the `vibrate_wave` limits
(platform/haptics.mojo: 1 to 32 steps, 0 to 5000 ms, strength 0 to 255). `trigger(id, extra_delay)` queues it; a trigger
inside the cooldown is dropped and counted in `dropped`. `tick()` once per real tick; `take()` is what
`GameMode.haptics` returns. `extra_delay` lines a rumble up with the end of a hitstop. `strength_pct` scales every
strength (0 turns rumble off).
