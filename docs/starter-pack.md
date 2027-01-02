# Starter asset pack

Issue #155. `assets/starter/` holds prototype meshes, a rigged humanoid, grid and checker textures, six sound effects
and a 2D tileset with an example room, in the engine's own formats, so a new game has something better than the demo's boxes on day one. The pack is
optional: nothing loads it unless a game does. The file list, sizes and licence are in `assets/starter/README.md`.

All 35 files (856 KB) are computed by `scripts/assets/gen_starter.py`. No third-party material is used, so the
licence is the repository's (MIT). The glTF and PNG sources are under `src/` for Blender and image editors. The engine
files come from the same converters as a game's own assets: `convert_glb.py`, `convert_texture.py`, `convert_tilemap.py`
and the `.lsound` writer of `gen_audio.py`. The script uses only + - * / and a Taylor-series sine, so
`gen_starter.py --check` rebuilds the pack and matches the committed bytes.

## Through the asset pipeline

The files import and pack like a game's own. In a project:

```sh
ludens import build/deps/ludens-engine/assets/starter/{door.lcharacter,click.lsound,tiles.latlas,room.ltilemap}
```

copies them to `assets/` and checks each one. A scene then names them (`asset.door = assets/door.lcharacter`), and
`ludens pack` writes them, byte for byte, beside the scene. A game gets a `.lsound` in its sounds and every other file in
`GameMode.on_asset` (`docs/game-look.md`). The glTF sources (`src/*.glb`) import as `.lmesh`.

## Loading

The page or host hands each file's bytes to the module (as for any asset; `docs/streaming.md` for loading at run time).

| Kind | Read with | Then |
|---|---|---|
| Props (`block_1m`, `block_2x1`, `wall_4x3`, `floor_10x10`, `ramp_1x2`, `stairs_4`, `door`) | `parse_static_mesh(bytes)` (app/assets.mojo) | `MeshRegistry.add_static(m.positions, m.normals, m.uv, m.indices)` |
| The door with its moving slab | `parse_character(bytes, 100)` | `pose_palette_frame(c, frame)` (31 frames, 0 shut, 30 open) |
| The humanoid | `parse_character(bytes, 100)` | `c.motion[0..3]` are idle, walk, run, jump; `pose_palette_clip(c, c.motion[k], frame)` |
| Textures | `parse_ltexture(bytes)` | 8 mip levels, 128 x 128 down to 1 x 1, RGBA8 |
| The tiles and the room | `parse_latlas(bytes)`, `parse_ltilemap(bytes, layers, 16.0)` | `docs/2d.md` (Tilemaps) |
| Sounds | `GameMode.sounds` / the mixer, as `docs/audio.md` | 48 kHz mono `.lsound` |

Shapes:

- Every prop stands on y = 0 and is centred on x and z.
- The ramp rises toward +z.
- The stairs start at z = 0 and climb toward +z.
- The humanoid faces +z, its feet are at y = 0 and it is 1.84 m tall. It has 14 joints: hips, spine, chest, head, and the upper arm, lower arm, upper leg, lower leg and foot of each side.
- uv are metres along each face, so the grid textures show one cell per metre on every prop without scaling.

The humanoid's clips run in place. The feet move, but the root does not travel. A game moves the capsule (core
`gameplay/movement.mojo`) and picks the clip by speed.

| Clip | Ankle sweep along z per step | Speed with no foot sliding |
|---|---|---|
| walk, 1 s cycle | 0.79 m | about 1.6 m/s |
| run, 0.5 s cycle | 1.27 m | about 5.1 m/s |

The ankles keep the soles level, so no clip pushes a foot under y = 0.

The jump lasts 1 s:

| Time | Phase | Hips height |
|---|---|---|
| 0 to 0.2 s | crouch | down to 0.69 m |
| 0.2 to 0.8 s | in the air | up to 1.46 m at 0.5 s |
| 0.8 to 1.0 s | landing | dips to 0.78 m, then back to 0.95 m |

To line the jump up with physics, start the clip 0.2 s before take-off.

## The tileset

`tiles.latlas` has 96 tiles of 16 x 16 pixels, `room.ltilemap` a 40 x 20 room that uses them. `src/tiles.tsj` and
`src/room.tmj` open in Tiled; change the room there and run `convert_tilemap.py` (`docs/2d.md`).

| Tiles | What |
|---|---|
| 0 to 46 | ground, terrain 1: the 47 tiles of the 8-neighbour rule |
| 47 | empty |
| 48 to 63 | the wall behind, terrain 2: the 16 tiles of the 4-neighbour rule |
| 64 to 95 | things, below |

`autotile` picks the ground and wall tiles from a grid of terrain ids, and Tiled's terrain brush does the same. The
things, with the id that is also the atlas frame `tiles/<id>` and, in Tiled, the tile's class:

| Things |
|---|
| 64 platform left end, 65 platform, 66 platform right end, 67 platform, one tile |
| 68 ladder, 69 ladder top, 70 spikes, 71 crate |
| 72 door, top, 73 door, bottom, 74 open door, top, 75 open door, bottom |
| 76 half block, 77 bricks, 78 metal block, 79 spring |
| 80 coin 1, 81 coin 2, 82 coin 3, 83 coin 4 |
| 84 key, 85 heart, 86 gem, 87 bonus block |
| 88 bonus block, used, 89 flag, 90 sign, 91 button |
| 92 water surface, 93 water, 94 lava surface, 95 lava |

The room keeps its tiles in layers a game treats differently:

| Layer | Meant as |
|---|---|
| `back`, `things` | a picture only |
| `ground`, `blocks` | solid: `solid_rects` into `add_to_world` |
| `platforms` | the platforms and the ladder tops: stand on them, jump up through them. The layer only carries the rectangles; `add_to_world` makes plain solid boxes of them, and passing from below is the game's (core's `World2.set_one_way` in 2D) |
| `hazards` | the spikes' rectangles, 2 pixels smaller than the picture at each side and the tip, so that a near miss is one |
| `water` | water and lava, no collision |

- Jumps: the highest step in the room is 3 tiles, so a jump has to clear 3 tiles (3 m at 16 pixels per unit).
- The coin turns in Tiled by itself. In a game it is a flipbook over the frames `tiles/80` to `tiles/83`, 120 ms each.

## Tests

`pixi run -e wasm test-starter-pack` (CI, editor workflow group 1) first runs `gen_starter.py --check`: 35 files
identical, and it fails on any file the script did not make unless that file is listed in `EXTERNAL` and in the
README. Then `tests/starter_pack.mojo` reads every file through app/assets.mojo, 75 checks:

- Props: the triangle counts, the height, standing on y = 0, and each one registered as a static mesh.
- Humanoid: 14 joints and 4 clips with their frame counts.
  - No sole corner goes more than 3 mm below y = 0 in any frame of any clip.
  - Walk frame 0: the left foot is ahead and the right foot behind.
  - Jump: the hips are below 0.75 m at the crouch, above 1.35 m at the top, and at 0.95 m at the end.
- Door: the slab's free edge moves from (0.5, 0) to (-0.5, z 1.0).
- Textures: 8 levels, plus the grid and checker pixel values.
- Sounds: the frame counts.
- Tiles: the room's ground and wall are what `autotile` makes; 65 terrains (one cell, diagonals, checkerboards, random ones)
  have no line that stops at a tile's edge, and use all 47 ground tiles; balls dropped on the floor, a half block, a
  crate, a platform, a ladder's top and the spikes rest at the height that is drawn.
- Damaged files: each kind cut short or with bytes changed, and headers with impossible sizes, are refused or read, never
  a crash.

`tests/test_import.py` imports and packs the pack's files and compares the packed bytes.

`convert_glb.py --selftest` on the sources reproduces the rest pose within 4.5e-8 m (humanoid) and 0 (props).

## Not here

- Slopes: tile collision is rectangles. A 2D player and enemies.
- Materials beyond a base colour wait for #16.
