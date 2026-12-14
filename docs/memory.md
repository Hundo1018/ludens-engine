# Memory report

`app/memory_report.mojo` (issue #219) shows how big the wasm module's linear memory is and what the assets in it take.

- The web shell reads `memory.buffer.byteLength / 65536` once a frame and passes it with `app_memory_pages(app, pages, grows)`;
  `grows` counts the frames the size went up in (two `memory.grow` calls in one frame count once). Linear memory never
  shrinks, so the size is also the peak; `peak_pages` is kept separately for hosts that report less often.
- Categories are counted where the data is held: `font` (the `.lfont` bytes, `app_load_font`), `audio` (the mixer's
  clips as interleaved stereo f32, so a mono `.lsound` of n samples is 8 n bytes), `mesh` (the packed meshes of
  `app_load_mesh`: the `.lmesh` arrays as kept, 4 bytes per float and 8 per index, plus the draw arrays each renderer holding
  them keeps), "texture_gpu" (textures on the GPU, listed beside linear memory, not in it: the game renderer's `texture
  bytes` counter, which includes the sprite atlas pages a game loads with `GameMode.sprite_atlases` (width x height x 4,
  twice that with a normal map), the photo-mode renderer's while it exists, and the HUD's image page from
  `GameMode.hud_images`). `other` is linear memory minus font, audio and mesh.
- F3 shows two rows under the counters: `memory MiB 31.3 peak 44.9 grows 3` and `font 6.2 audio 1.6 mesh 2.5 gpu tex 3.0`.
- `app_memory_report(app)` writes the same as JSON (`pages`, `peak_pages`, `grows`, `linear_bytes`, `font`, `audio`,
  `mesh`, "texture_gpu", `other`); `window.game.memory()` returns it as an object and reads the memory size itself, so it works
  headless.

A game's own meshes (built in code) and its data are in `other`; only the packed meshes the shell loaded count as `mesh`.

## Measured

- `tests/test_memory.mjs` (`test-memory`, wasm64 under node): 8 checks. After start the module has 267 pages (17,498,112
  bytes, equal to the buffer). Loading `assets/audio/calm_pad.lsound` (192,000 frames) raises `audio` by 1,536,000 bytes
  (192,000 x 8); loading the 6,516,944-byte HUD font makes `font` 6,516,944; memory is then 719 pages and grew in 3 of the
  reads.
- `tests/frame_counters_native.mojo` (`test-frame-counters`, native wgpu on lavapipe), loaded textures: a 100 x 60
  atlas page adds 24,000 bytes to the renderer's texture bytes, a 37 x 19 page with a normal map 5,624, a 1 x 1 page 4,
  a 2048 x 1024 page 8,388,608; a page whose pixels do not match its size is refused and adds nothing; a resize keeps
  the atlases counted; a renderer without a sprite pass counts none; a 48 x 30 HUD image page is 5,760 bytes. Before
  this check (PR #292) atlases and HUD images were uploaded but not counted. The sum the app reports is
  `app/main.mojo` `_count_memory`; node has no WebGPU, so `test_memory.mjs` reads 0 there.
- `tests/frame_stats.mojo` (`test-frame-stats`): no rows before a size is reported, the row text, the peak kept when the
  size drops, two rows added to the overlay.

# Aseprite import

`scripts/assets/convert_aseprite.py` turns Aseprite's JSON export (array or hash) and its sheet PNG, or a `.aseprite` file
when the Aseprite command line is on `PATH`, into the input of the atlas packer (#191, `scripts/assets/pack_atlas.py
--manifest`): `<name>.png` with every frame at full size in one row, and `<name>.toml` with the frame grid, a pivot (a
slice named `pivot` with a pivot point, else `--pivot`, else the centre), each frame's duration and one `[[anim]]` per tag
(`forward` loops, `reverse` reverses the frames, `pingpong` is `ping_pong`, a tag with `repeat` 1 plays once). Trimmed
frames are put back at their offset; rotated frames are refused.

`pixi run -e wasm test-aseprite`: a generated export of six 8x8 frames, two of them trimmed, with three tags and a pivot
slice gives the expected manifest from both the array and the hash export, the same PNG bytes on a second run (sha256
`292698d04ac18dbe...`), and a repeated tag name is refused. Packing that manifest with #191's packer gave 6 frames on a
32 x 32 page (4,432 bytes).
