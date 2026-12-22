# Draw materials in the editor and the scene file (#16, editor step 6b)

The renderer shades each item by a material: `game/draw_item.mojo` `DrawItem` carries `material` (the shading model),
`color`, `roughness`, `metallic` and `layer` (a layer of the texture array), and `app/material.mojo` has the WGSL of
each model. The editor names materials, keeps them in the scene file and gives bodies one (`editor/materials.mojo`,
`editor/builtin_material.mojo`).

## In a scene file

A material is five rows, and the bodies that use it one more:

```
draw_material.brick.kind = uv            # color | uv | triplanar | pbr
draw_material.brick.color = 0.8 0.3 0.2  # 0..1, multiplied with the texture
draw_material.brick.roughness = 0.5      # 0..1, read by pbr
draw_material.brick.metallic = 0.0       # 0..1, read by pbr
draw_material.brick.layer = 1            # texture array layer for uv and triplanar (0 white, 1 the checker), 0..255
draw_material.brick.bodies = 0 3         # the scene's bodies, numbered as the `body.<i>` rows number them
```

- The prefix is `draw_material.`, not `material.`: ludens-core writes its surface table (friction, softness) as
  `material.<k>.*` rows, and a scene can have both.
- Materials are written sorted by name, so the same table always gives the same text. At most 256 materials; a name
  is 1 to 32 letters, digits, `_` or `-`, and `none` is taken.
- A body with no material is drawn as before (the editor's own colours, colour-only shading).
- `ludens-core` loads and saves these rows (`load`, `reload`, `save`); a damaged row is refused naming its line.

## Commands

```
material_new <name> [<kind> [<handle>...]]     grey 0.8, roughness 0.5, metallic 0, layer 1; the bodies named get it
material_set <name> kind <k> | color <r> <g> <b> | roughness <x> | metallic <x> | layer <n>
material_delete <name>                         its bodies go back to no material
body_material <name|none> <handle>...          the bodies named get the material (or none)
```

- Each line is one undo step. A line that changes nothing, a bad name, kind, field or value, a body that is not alive
  and any line while playing are refused, and a refused line changes nothing.
- A handle list may be the word `selection`: the editor's selection, journaled by `select` / `select_many`. The panel
  sends it, because a box selection of 10000 bodies does not fit one 4096-byte line of handles.
- `duplicate_body` gives the copy the original's material.

## In the editor

The 屬性 tab has a 材質 group under the body's fields:

- `<` and `>` step the whole selection through none and every material (`body_material <name> selection`); the name
  shows — when the selection has different ones.
- 新增 makes `mat<N>`, a pbr material, for the selection in one step.
- When the selection shares one material: 種類 steps color → uv → triplanar → pbr; 紅, 綠, 藍, 粗糙度, 金屬度 and 貼圖層
  are cells, and the chosen one is changed by the − / ＋ at the foot of the page (steps of 0.1, 0.05 or 0.01, 1 for the layer); the
  number of bodies that share it; a bin button deletes it.
- A selected body keeps its material, tinted toward the selection colour.

Measured: README "Editor module", step 6b.
