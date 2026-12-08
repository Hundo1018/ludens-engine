# Starter asset pack

Issue #155. `assets/starter/` holds prototype meshes, a rigged humanoid, grid and checker textures and six sound
effects, in the engine's own formats, so a new game has something better than the demo's boxes on day one. The pack is
optional: nothing loads it unless a game does. The file list, sizes and licence are in `assets/starter/README.md`.

All 30 files (672 KB) are computed by `scripts/assets/gen_starter.py`. No third-party material is used, so the
licence is the repository's (MIT). The glTF and PNG sources are under `src/` for Blender and image editors. The engine
files come from the same converters as a game's own assets: `convert_glb.py`, `convert_texture.py` and the
`.lsound` writer of `gen_audio.py`. The script uses only + - * / and a Taylor-series sine, so
`gen_starter.py --check` rebuilds the pack and matches the committed bytes.

## Loading

The page or host hands each file's bytes to the module (as for any asset; `docs/streaming.md` for loading at run time).

| Kind | Read with | Then |
|---|---|---|
| Props (`block_1m`, `block_2x1`, `wall_4x3`, `floor_10x10`, `ramp_1x2`, `stairs_4`, `door`) | `parse_static_mesh(bytes)` (app/assets.mojo) | `MeshRegistry.add_static(m.positions, m.normals, m.uv, m.indices)` |
| The door with its moving slab | `parse_character(bytes, 100)` | `pose_palette_frame(c, frame)` (31 frames, 0 shut, 30 open) |
| The humanoid | `parse_character(bytes, 100)` | `c.motion[0..3]` are idle, walk, run, jump; `pose_palette_clip(c, c.motion[k], frame)` |
| Textures | `parse_ltexture(bytes)` | 8 mip levels, 128 x 128 down to 1 x 1, RGBA8 |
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

## Tests

`pixi run -e wasm test-starter-pack` (CI, editor workflow group 1) first runs `gen_starter.py --check`: 30 files
identical, and it fails on any file the script did not make unless that file is listed in `EXTERNAL` and in the
README. Then `tests/starter_pack.mojo` reads every file through app/assets.mojo, 46 checks:

- Props: the triangle counts, the height, standing on y = 0, and each one registered as a static mesh.
- Humanoid: 14 joints and 4 clips with their frame counts.
  - No sole corner goes more than 3 mm below y = 0 in any frame of any clip.
  - Walk frame 0: the left foot is ahead and the right foot behind.
  - Jump: the hips are below 0.75 m at the crouch, above 1.35 m at the top, and at 0.95 m at the end.
- Door: the slab's free edge moves from (0.5, 0) to (-0.5, z 1.0).
- Textures: 8 levels, plus the grid and checker pixel values.
- Sounds: the frame counts.

`convert_glb.py --selftest` on the sources reproduces the rest pose within 4.5e-8 m (humanoid) and 0 (props).

## Not here

- The 2D tileset waits for 2D sprites and tilemaps (#191).
- Materials beyond a base colour wait for #16.
- The pack is not registered in an asset database, which waits for #12. A game names the files itself.
