# ufbx and its shim

Reads `.fbx` for `editor/importer_fbx.mojo` (#153). Only the editor module and `ludens-core` link it (`wasm.toml`).

| File | From |
|---|---|
| `ufbx/ufbx.c`, `ufbx/ufbx.h` | ufbx 0.25.0, unchanged, out of `ufbx-0.11.8.crate` on crates.io (sha256 `57c3d27f38be3c988016adb527b782f326ec92aa528fbc1c730412cf64ea21db`); https://github.com/ufbx/ufbx |
| `ufbx/LICENSE` | the MIT text; the crate says "MIT OR Unlicense" and holds no licence file |
| `fbx_config.h` | which parts of ufbx are compiled |
| `fbx_shim.c` | one call: the bytes of a file in, one buffer of nodes, meshes, skins, clips and pictures out |
| `fbx_libc.c` | the C library functions ufbx needs, one version for native and wasm64, so both import the same bytes |

To move to a newer ufbx: replace the two files and the hash above, then run `test-fbx` and `fbx-same`.
