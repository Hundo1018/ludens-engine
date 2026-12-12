# Materials in the editor and the scene file (#16)

The renderer already shades each item by a material: `game/draw_item.mojo` `DrawItem` carries `material` (the shading
model), `color`, `roughness`, `metallic` and `layer` (a layer of the texture array), and `app/material.mojo` has the WGSL
of each model. #16 adds the part an editor edits and a scene keeps: named materials as scene data, commands that change
them, the inspector that sends those commands, and the measurements #16 asks for.

## In a scene file

A material is five rows, and the bodies that use it one more (`editor/materials.mojo`):

```
material.brick.kind = uv            # color | uv | triplanar | pbr
material.brick.color = 0.8 0.3 0.2  # 0..1, multiplied with the texture
material.brick.roughness = 0.5      # 0..1, read by pbr
material.brick.metallic = 0.0       # 0..1, read by pbr
material.brick.layer = 1            # texture array layer for uv and triplanar (0 white, 1 the checker)
material.brick.bodies = 0 3         # the scene's bodies, numbered as the `body.<i>` rows number them
```

- Materials are written sorted by name. The same table therefore always gives the same text.
- A body with no material is drawn as before: the editor's own colours, colour-only shading.
- `ludens-core` loads and saves these rows (`load`, `reload`, `save`). `scene_rows_from_text` leaves them out of the
  world's rows, like the sheet, curve and graph rows.

The shading models are the built-in ones:

| kind | what it does |
|---|---|
| `color` | the colour, lit by the sun and the lights |
| `uv` | the texture layer at the mesh's texture coordinates |
| `triplanar` | the texture layer projected along the world axes |
| `pbr` | metallic-roughness |

## Commands

The commands are in `editor/builtin_material.mojo` and registered in `plugins.toml`. The GUI and `ludens script` share
them.

```
material_new <name> [color|uv|triplanar|pbr]        grey 0.8, roughness 0.5, metallic 0, layer 1
material_set <name> kind <k> | color <r> <g> <b> | roughness <x> | metallic <x> | layer <n>
material_delete <name>                              its bodies go back to no material
body_material <handle> <name|none>
```

- **Undo.** Each command is one step in the editor's single undo history (`Editor.material_commit`, a snapshot of the
  table). A drag in the inspector sends one line per frame, but the whole drag is one step.
- **Refused lines.** A bad name, an unknown kind or field, a value outside 0..1, a layer outside 0..255, an unknown
  material or a body that is not alive is refused. A refused line changes nothing.

## In the editor GUI

Under the selected body, the inspector has a Material section:

- `<` and `>` step through none and every material. New makes a `pbr` material `mat<N>` for this body.
- The kind button steps color → uv → triplanar → pbr.
- Three colour fields, then roughness and metallic, then the layer.
- Each field is dragged or clicked and typed, as the position fields are.

`?scene=materials-<n>` (1..100) opens `n` static boxes, each with its own material. The four kinds take turns, and the
colours and roughness are spread over their range (`editor/demo_scene.mojo` `material_grid`).

![100 materials](images/materials-100.png)

In this picture:

- The checkered boxes are `uv` and `triplanar` on the checker layer, tinted by their colour.
- The black boxes are `pbr` with metallic 1. With no environment set, a metal reflects nothing, so it comes out black.

## Measured

`pixi run -e wasm material-calls` (`scripts/material_calls.py`) runs the editor page in Chrome 158 in a real
1280×720 window under Xvfb, WebGPU on SwiftShader. It uses the `?countcalls` counters of `shell/web/app.ts`, the same
counters as `?selftest`. These are the counts of one frame:

| materials | `wgpu*` imports | WebGPU calls | draws | pipelines set | buffer writes | fps | main-thread ms |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 0 | 25 | 21 | 3 | 3 | 5 | 2371.2 | 0.314 |
| 1 | 25 | 21 | 3 | 3 | 5 | 2430.8 | 0.305 |
| 10 | 34 | 30 | 4 | 4 | 6 | 2328.2 | 0.339 |
| 100 | 34 | 30 | 4 | 4 | 6 | 1618.0 | 0.515 |

What the counts show:

- The number of calls does not grow with the number of materials.
- A material is per-item data in the item buffer, not its own pipeline or bind group.
- The 9 extra calls at 10 materials come from the first textured items (`uv`, `triplanar`). All textured boxes go
  through the mesh path as one indexed draw: a pipeline, a bind group, four vertex buffers, an index buffer and one
  buffer write.
- With 1 material (a `color` one) there is no textured item, so the count is the same as with no material.
- The game's own frame is 15 imports (B3). The editor frame has more because its panels are a second and third draw.

Other checks:

- **Native tests.** `tests/editor_gui.mojo` (82 checks; `materials()`) clicks New, the kind button, a colour drag and a
  roughness drag (kept at 1), Undo and Redo, and `<` / `>`. The journal replayed through the CLI entry gives the same
  material rows. The saved scene loads back with the same rows, 10 bad lines are refused, and `materials-100` draws 25
  items of each kind.
- **Browser check.** `editor-web-check` does New, kind and a red drag in Chrome with real pointer events. It compares
  three sets of material rows: those in the file the page saved, those from the native `ludens-core script` replay of
  the journal, and those from that file loaded natively. All three are the same, 6 rows.
- **Texture import.** `scripts/assets/convert_texture.py` reads PNG and JPEG (Pillow), resizes with Lanczos and builds
  the full mip chain (`.ltexture`). Run twice on the same input, it writes the same bytes: PNG and JPEG at 64×64,
  21,876 bytes each (`scripts/test_asset_formats.py`). The output is only stable for the Pillow version pinned in
  `pixi.toml`.

### Native against the browser, pixel by pixel

`pixi run -e wasm material-pixels` (`scripts/material_pixels.py`) draws the `materials-100` scene at 960×540 three
times:

- **Native.** The same `build/editor.wasm` through wasm2c and wgpu-native, on lavapipe (Mesa 25.2.8). This is
  `scripts/w2c_host.py`'s GPU build. `shell/native/w2c_host.c` takes the scene and canvas size from `W2C_SCENE`,
  `W2C_WIDTH` and `W2C_HEIGHT`.
- **Chrome 158** (SwiftShader) and **Firefox 162** (lavapipe), each with `?offscreen` in a real window under Xvfb.

Every frame is the shell's own RGBA8 texture read back through its capture, with the HUD font loaded. Each browser
frame is compared with the native one:

| browser | largest channel difference | pixels over 8 | pixels over 32 | limit in `pixel_tolerance.json` "materials" |
|---|---:|---:|---:|---|
| Firefox | 0 | 0 | 0 | 2 / 0 / 0 |
| Chrome | 168 | 1,955 (0.38 %) | 233 (0.045 %) | 192 / 0.005 / 0.001 |

- The numbers were the same in three runs.
- Firefox draws on the same lavapipe as the native build, and its frame is the same byte for byte.
- Every Chrome difference is in the checker texels of the textured boxes. SwiftShader filters the texture differently
  from lavapipe. The panels and the untextured boxes have no difference over 8.

## Not done yet

- **KTX2 and compressed textures.** Textures are RGBA8 with mips. A compressed format would need, per platform:
  - BC7 on desktop, ETC2 or ASTC on Android.
  - WebGPU's `texture-compression-bc` / `-etc2` / `-astc` features, asked for at device creation.
  - A KTX2 / Basis transcoder in the module.

  Each costs module size and a build step that is not in the toolchain. They wait until a game's texture memory needs
  them (`docs/memory.md` reports bytes per asset kind).
- **Editing textures in the GUI.** A material names a layer by number. Loading an image file into a layer from the GUI
  needs the open dialog of #334, the same as opening a scene.
