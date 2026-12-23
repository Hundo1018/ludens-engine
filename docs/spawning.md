# Object pools and spawning prefabs

Issue #144. Code: `game/spawn.mojo` (`Prefab`, `Spawner`). Test: `tests/game_spawn.mojo` (`pixi run -e wasm test-spawn`).
ludens-core's `ecs/pool.mojo` pools ECS entities; this module pools what a host game draws and simulates: an
`EmbedWorld` body, a `DrawItem` and a spawn sound.

```mojo
var spawner = Spawner()
var shot = spawner.add_prefab(Prefab("shot", SpawnShape.sphere, Vec3(0.1, 0, 0, 0), mass=0.1, lifetime=90, cue=CUE_FIRE), 256)
# in a tick:
var h = spawner.spawn(world, shot, muzzle, vel=aim * 30.0)   # NO_HANDLE when the 256 are all live
_ = spawner.tick(world)                                      # lifetimes
world.physics_tick()
# when it hits:
_ = spawner.despawn(world, h)                                # False if h is stale
# each frame:
spawner.draw_items(world, items)                             # GameMode.scene
cues.extend(spawner.take_cues())                             # GameMode.positioned_cues
```

| rule | how |
|---|---|
| handles | (prefab, slot, generation) in a `UInt64`; a despawn moves the slot's generation on, so a stale handle is refused, also after the slot is reused |
| capacity | per prefab; a spawn into a full pool returns `NO_HANDLE` and counts `dropped` (drop the newest) |
| order | the lowest free slot; lifetimes expire in (prefab, slot) order; no clock, no hash map, so the same calls give the same handles |
| shapes | `SpawnShape.box`, `SpawnShape.sphere` (an `EmbedWorld` body), `SpawnShape.none` (drawn only, moved by `set_pose`) |
| collision layer | `category` and `mask` go to `EmbedWorld.set_layer` when `category` is not 0 |

## Measured

`tests/game_spawn.mojo`, native x86-64 in the container, 10 000 spawns and 10 000 despawns a second at 60 ticks a second
(167 of each per tick), each copy living 60 ticks, about 9 800 live spheres, averaged over 120 steady ticks:

| part | per tick |
|---|---|
| 167 spawns | 65 us |
| lifetime pass with 167 despawns | 113 us |
| `physics_tick` of the world (not the spawner's cost) | 13.5 ms |

A spawn's starting velocity is an impulse (`apply_impulse(vel * mass)`), because `EmbedWorld.set_velocity` and `teleport`
wake the body's island with a pass over every body: 167 calls cost 3.7 ms at 10 000 bodies against 4 us for 167
impulses. A spawn with a rotation still costs one `teleport`.

Two runs with the same 300 ticks of random spawns and despawns end with the same spawner hash
(1165246844951681383) and world hash (11243593963112200027).
