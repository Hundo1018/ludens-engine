# Asset import rules and per-platform variants

Issue #153. `scripts/assets/validate.py` checks assets against rules kept as data, and writes per-target copies. The
same command runs at import and in CI, so a broken asset fails in both places with the same line.

## Rules

A game puts `asset_rules.toml` at its root; a key it leaves out keeps the default.

```toml
[mesh]
max_triangles = 50000   # per glTF mesh, all primitives; default 100000
max_bones = 64          # joints per skin; default 128
max_materials = 4       # distinct materials per mesh; default 8

[texture]
max_size = 2048         # larger side in pixels, for images inside a .glb and .png / .jpg files; default 4096
power_of_two = true     # default true
multiple_of = 4         # both sides multiples of 4 (BC / ETC2 blocks); default 0 = off (#310)
require_alpha = true    # an alpha channel with at least one pixel below 255; default false (#310)
max_colors = 32         # distinct RGBA colours, for pixel art; default 0 = off (#310)

[name]
pattern = "[a-z0-9_]+(\\.[a-z0-9]+)*"   # whole-match regex for file, mesh, node and material names; default [A-Za-z0-9_.\-]+

[variant.mobile]
texture_scale = 0.5     # each side times this, never below texture_min
texture_min = 64
max_lods = 2            # keeps name_lod0 and name_lod1, leaves name_lod2 and up out
```

```sh
pixi run -e wasm python3 scripts/assets/validate.py check assets/props/*.glb assets/tex/*.png
```

One line per broken rule, exit status 1 if any:

```
big rock.glb: file `big rock` breaks rule name.pattern = '[A-Za-z0-9_.\-]+'
big rock.glb: mesh `Rock` has 1500 triangles, rule mesh.max_triangles = 1000
big rock.glb: mesh `Rock` has 9 materials, rule mesh.max_materials = 8
big rock.glb: skin `rig` has 200 bones, rule mesh.max_bones = 128
big rock.glb: image `img0` is 300 x 200, rule texture.power_of_two = true
```

(Output of the self-test's broken file with `max_triangles = 1000`.)

The three pixel rules (#310) come from 2D art made by tools, generated art in particular: a "transparent" sprite that has
a painted checkerboard or a flat backdrop is opaque everywhere (`require_alpha`), pixel art drifts into hundreds of
near-duplicate colours (`max_colors`), and block-compressed formats pad or refuse sizes that are not multiples of 4
(`multiple_of`). They are off unless a rules file sets them, so a project can turn them on for its sprite folder only
(`--rules sprites/asset_rules.toml`). From the self-test:

```
backdrop.png is opaque in every pixel, rule texture.require_alpha = true
flat.png has no alpha channel (RGB), rule texture.require_alpha = true
over.png has 17 colours, rule texture.max_colors = 16
odd.png is 30 x 32, rule texture.multiple_of = 4
```

Counting colours stops at the limit, so a 256 x 256 image with 65 536 colours is refused in about 14 ms.

## Variants

```sh
pixi run -e wasm python3 scripts/assets/validate.py variants assets build/variants --target mobile
```

writes `build/variants/mobile/` (textures scaled with Lanczos, the LODs past `max_lods` left out, every other file
copied) and `build/variants/variants.json`, which maps each source file to the file the target uses, or `null` when the
target drops it. Packing for a target (#15) reads that listing.

## Tests

`pixi run -e wasm test-asset-rules` (CI, editor workflow group 3) builds a glTF binary and PNG files in memory and
checks: a file within the rules has no line; a broken file names each of the five rules it breaks; on `mobile` a
512 x 256 texture becomes 256 x 128, a 64 x 64 one stays 64 x 64, and of the four files rock_lod0 .. rock_lod3 only the first two
are kept.

## Not done

- FBX import. The converters in `scripts/assets/` read glTF; FBX goes through Blender or `FBX2glTF` first.
- A Blender exporter add-on that writes the engine's formats and runs these rules on export.

The issue stays open for those two.
