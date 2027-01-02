# Models from Blender, and FBX

Issue #153. Two ways in: the add-on, which checks a model by the project's rules before it writes it, or an `.fbx` from any
tool, which `ludens import` and the editor take as it is.

## The Blender add-on

```sh
pixi run -e wasm build-blender-addon        # build/ludens_export.zip
```

Install the `.zip` in Blender 4.2 or later: Edit > Preferences > Get Extensions > the arrow at the top right > Install from Disk.
Then File > Export > Ludens, into the project's `assets/`:

| Setting | Choices |
|---|---|
| Objects | the scene (what is visible), the active collection, or the selection with its children |
| Files | one file, placed as in the scene, or one per object without a parent, each at the origin |
| Clip Rate | samples per second of a character's clips (30) |

What it writes:

- objects: `<name>.glb`, modifiers applied, and `<name>.glb.import` with `nodes = apply`, so that the importer places them as in
  the scene. Lines already in that file stay;
- every armature that moves a mesh: `<armature>.lcharacter` with one clip per action. A character is one mesh: join them first.

Before anything is written, every file goes through the `asset_rules.toml` of the project ([asset-rules.md](asset-rules.md);
the defaults when there is none). One broken rule stops the whole export and leaves the old files:

```
Rig.lcharacter: mesh `Strip` has 96 triangles, rule mesh.max_triangles = 50
1 broken rules, nothing written (rules: game/asset_rules.toml)
```

Without a window, for a build script (exit status 1 when a rule is broken):

```sh
blender level.blend --command ludens_export game/assets [--name level] [--split object] [--fps 30]
```

Lights, cameras and shape keys are not exported, and a picture travels in the `.glb` but `ludens import` keeps only the mesh.
The add-on's `validate.py` and `convert_glb.py` are this repository's (`scripts/assets/`), packed in by
`scripts/blender/build_addon.py`: build the `.zip` again after moving to another engine version.

## FBX

`ludens import` turns an `.fbx` (binary or text) into an `.lmesh`, and `scripts/assets/convert_glb.py in.fbx out.lcharacter`
makes a character of its first skinned mesh. Everything is turned to metres with Y up, whatever the file says of its unit and axes,
and placed by the nodes; `nodes = ignore` is refused. `ludens-core gltf-expand in.fbx out.glb` shows what was read.

Read: nodes with pivots, pre- and post-rotation, all rotation orders and geometric offsets; polygons of any size;
normals, the first uv set, several materials on a mesh; skins (the 4 largest weights of a vertex); every take, sampled at the
file's frame rate and starting at 0; material names; embedded PNG and JPEG pictures.
Not read: the values of materials and which picture belongs to which, shape keys, NURBS, further uv sets, pictures in other formats.

| The same Blender scene, `.fbx` against `.glb` (largest difference over 6 export settings) | |
|---|---:|
| position | 0.0000010 m |
| normal | 0.00011 |
| uv | 0 |
| posed character | 0.0000012 m |
| 24 hand-written transforms against the FBX SDK's formula | 0.0000001 m |

A grid of 100,352 triangles takes 0.62 s through `ludens import` as `.fbx` and 0.43 s as `.glb` (median of 5 processes, 4 shared
cores). A flat-shaded one comes out with more vertices than from `.glb` (291,801 against 123,865): Blender's glTF exporter rounds normals to
4 digits, which makes corners of nearly level faces equal, and an `.fbx` keeps them as they are. Smooth-shaded, both have 50,625.
The reader adds 395,777 bytes to the editor module (15,194,817 before); a game's module has none of it.

## Tests

`pixi run -e wasm test-fbx` holds every `.fbx` of `tests/data/fbx` against the `.glb` of the same scene
(`scripts/assets/mesh_compare.py`; the files are made by `scripts/assets/gen_fbx_fixtures.py`), reads the text form, and puts damaged
copies through the importer and, with the address and undefined-behaviour sanitizers, through the C reader. Where the two exporters
cut polygons along different diagonals the corners and the areas are compared, otherwise the triangles. `fbx-same` checks that native
and wasm64 import the same bytes. `test-blender-export -- --blender <python with bpy>` installs the add-on in a real Blender
and compares what it writes with Blender's own `.glb`.
