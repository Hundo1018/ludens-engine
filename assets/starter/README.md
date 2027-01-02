# assets/starter/

The starter pack for prototyping (#155). Optional: nothing in the engine loads it; a game copies or fetches the files it
wants. `docs/starter-pack.md` says how to load each kind. Every file is made by `scripts/assets/gen_starter.py`
(`pixi run -e wasm test-starter-pack` rebuilds them and compares bytes), so the licence of all of them is the
repository's (MIT, `LICENSE.txt`). `src/` holds the glTF and PNG sources; the engine files next to them were converted
by `convert_glb.py`, `convert_texture.py`, `convert_tilemap.py` and `gen_audio.lsound`.

| File | What | Source | Licence |
|---|---|---|---|
| `block_1m.lcharacter` | 1 x 1 x 1 m box on y = 0 | `src/block_1m.glb`, gen_starter.py | MIT |
| `block_2x1.lcharacter` | 2 x 1 x 1 m box | `src/block_2x1.glb`, gen_starter.py | MIT |
| `wall_4x3.lcharacter` | 4 m wide, 3 m high, 0.2 m thick wall | `src/wall_4x3.glb`, gen_starter.py | MIT |
| `floor_10x10.lcharacter` | 10 x 10 m slab, 0.1 m thick | `src/floor_10x10.glb`, gen_starter.py | MIT |
| `ramp_1x2.lcharacter` | wedge 1 m wide, rising 1 m over 2 m toward +z (26.6 degrees) | `src/ramp_1x2.glb`, gen_starter.py | MIT |
| `stairs_4.lcharacter` | 4 steps, 0.25 m rise, 0.3 m run, 1 m wide | `src/stairs_4.glb`, gen_starter.py | MIT |
| `door.lcharacter` | 1 x 2.1 m opening in a frame; slab on joint `hinge`, clip `open` turns it 90 degrees in 1 s | `src/door.glb`, gen_starter.py | MIT |
| `humanoid.lcharacter` | 1.84 m box humanoid, 14 joints, faces +z; clips rest (kind 100), idle 2 s (101), walk 1 s (102), run 0.5 s (103), jump 1 s (104), 30 fps, in place | `src/humanoid.glb`, gen_starter.py | MIT |
| `grid_light.ltexture`, `grid_dark.ltexture`, `grid_orange.ltexture` | 128 x 128, one cell = 1 m with lines every 0.25 m (uv are metres on every prop face) | `src/grid_*.png`, gen_starter.py | MIT |
| `checker.ltexture` | 128 x 128, 8 x 8 checker | `src/checker.png`, gen_starter.py | MIT |
| `tiles.latlas` | 96 tiles of 16 x 16 pixels: ground (47, by the 8-neighbour rule), back wall (16), 32 things | `src/tiles.png`, `src/tiles.tsj`, gen_starter.py (`starter_tiles.py`) | MIT |
| `room.ltilemap` | 40 x 20 room that uses the tiles, in 7 layers | `src/room.tmj`, gen_starter.py (`starter_tiles.py`) | MIT |
| `jump.lsound` | rising sweep 220 to 660 Hz, 0.18 s | gen_starter.py | MIT |
| `land.lsound` | 70 Hz thud with noise, 0.25 s | gen_starter.py | MIT |
| `footstep.lsound` | low-passed noise scuff, 0.08 s | gen_starter.py | MIT |
| `pickup.lsound` | two notes, 880 then 1320 Hz, 0.19 s | gen_starter.py | MIT |
| `hit.lsound` | noise and 140 Hz, 0.15 s | gen_starter.py | MIT |
| `click.lsound` | 2 kHz blip, 0.025 s | gen_starter.py | MIT |

A file added here from elsewhere needs its source and licence in this table first (CC0, or made for this project);
and its name goes into `EXTERNAL` in `gen_starter.py`, because `--check` fails on any other file it did not make.
