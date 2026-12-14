# Rendering tier 3: mesh LOD, volumetric fog, clouds, irradiance probes (#141)

| feature | how | file | test |
|---|---|---|---|
| mesh LOD | chains made offline by edge collapse (quadric error metric); a level per instance from its error in pixels, with hysteresis | `app/mesh_lod.mojo` | `tests/mesh_lod.mojo` (CPU), `tests/mesh_lod_native.mojo` (dense scene) |
| volumetric fog | a froxel grid, 160 x 90 x 64, filled and integrated by two compute passes, read by one full-screen stage | `app/volumetric.mojo` | `tests/volumetric_native.mojo` |
| global illumination | a grid of irradiance probes (order-2 spherical harmonics), baked by rendering six faces per probe, blended per pixel by the mesh and skinned passes | `app/irradiance.mojo` | `tests/probes_native.mojo` |

| clouds | a layer between two heights, ray marched per pixel: value-noise density with Schneider's coverage remap, light marched toward the sun, three scattering octaves | `app/clouds.mojo` | `tests/clouds_native.mojo` |
| GPU probe bake, dynamic probes | each face projected onto the harmonics by a compute pass, nothing read back; `DynamicProbes` recaptures a few probes a frame | `app/probe_gpu.mojo` | `tests/probes_native.mojo` |
| the same frames natively and in a browser | nine scenes drawn by one module on both sides, compared per scene, timed per scene | `app/tier3_frame.mojo`, `app/tier3_pixels.mojo`, `shell/web/app.ts` | `scripts/parity_pixels_native.py` + `pixi run -e wasm test-web`, `scripts/tier3_web.py` |

`pixi run -e wasm test-tier3` runs the five tests (the parity workflow runs it in CI); `pixi run -e wasm tier3-shots`
writes the reference images to `build/shots/tier3/` (`--docs` copies them to `docs/images/tier3/`). See "Left open"
below.

All numbers below are from lavapipe (Mesa's CPU Vulkan driver) on a 4-core container, measured with the commands named.
Frame times there are CPU rasteriser times: they rank the features against each other and against the frame without
them, but they are not GPU times.

## Mesh LOD

```mojo
var chain = LodChain.build(r.meshes, mesh_id, [1.0, 0.5, 0.25, 0.125, 0.0625])
var states = List[LodState]()            # one per instance, kept between frames
var id = chain.pick(states[i], centre, scale, view, Float64(height_px))   # tol_px = 1.0 by default
r.push(DrawItem(..., id, ...))
```

Simplification is edge collapse ordered by the quadric error metric (Garland and Heckbert 1997). The kept vertex is one
of the edge's two ends, so a level only reuses vertices of the full mesh (positions, normals, uv unchanged). Vertices at
one position (uv seams, the poles of a sphere) are welded for the topology, so a seam does not open; a collapse that
would turn a neighbouring triangle over is refused; open borders get penalty planes and keep their outline.

Each level stores its error: the symmetric Hausdorff distance to the full mesh, measured at the vertices of both. `pick`
projects that error to pixels at the instance's distance and takes the coarsest level within `tol_px`. Hysteresis: a
change to a coarser level needs the error under `tol_px * (1 - 0.15)`, a change back needs the current level's error
over `tol_px * (1 + 0.15)`.

`tests/mesh_lod.mojo`, a sphere of 64 x 48 segments (radius 0.5):

| level | triangles | error (object units) |
|---:|---:|---:|
| 0 | 6144 | 0 |
| 1 | 3072 | 0.0024 |
| 2 | 1536 | 0.0064 |
| 3 | 768 | 0.0128 |
| 4 | 384 | 0.0206 |

At 1080 pixels high and 60 degrees across: level 0 up to 1.5 m, level 1 at 3 and 6 m, level 2 at 12 m, level 4 from
24 m. A distance that wobbles by 5 % around the 0 to 1 switch (2.75 m) for 120 frames: 0 switches with the band, 26
without it. A flat 32 x 32 grid goes from 2048 to 256 triangles with error 6e-17 and keeps its four corners. Two builds
are bit for bit equal.

Dense scene, `tests/mesh_lod_native.mojo`: 600 of those spheres in 30 rows from 4 m to 120 m, at 1920 x 1080.

| | triangles drawn | ms, run 1 | ms, run 2 |
|---|---:|---:|---:|
| full mesh everywhere | 3 538 956 | 764 | 595 |
| LOD, 1 pixel of error | 290 316 | 101 | 72 |

The triangle counts are the renderer's counter (`r.counts.triangles`, the floor included). The levels used: 0 instances at
level 0, 20 at level 1, 40 at level 2, 40 at level 3, 500 at level 4. The LOD frame against the full one: mean
difference 0.12 levels, 2915 pixels (0.14 %) off by more than 16 levels, at the silhouettes of the far spheres. Building
the chain (four levels and their errors) took 573 ms on the CPU.

## Volumetric fog

```mojo
var r = SceneRendererOf[Then[ShadowPass, DefaultPasses], VolumetricFog](device, format, view)
r.vol_density = 0.03       # extinction per metre at vol_base; 0 returns the input unchanged
r.vol_anisotropy = 0.6     # Henyey-Greenstein g
r.vol_falloff = 0.1        # per metre above vol_base
r.vol_albedo = 0.9
r.vol_far = 64.0           # metres: the far end of the grid
r.vol_ambient = 0.3
r.vol_sun_scale = 1.0   # the sun's in-scatter only; raise it for shafts in thin fog seen from far away (#323)
```

1. **inject** (compute): at each froxel's centre, the extinction and the light scattered toward the eye. The sun is
   the renderer's (`set_sun`) and is cut by its shadow map (`set_shadow`; the map is drawn when a `ShadowPass` is in the
   pass list), which makes the light shafts. Point lights add with the passes' range falloff, without shadows. An
   ambient share of the environment's mean radiance is added evenly.
2. **integrate** (compute): front to back along each column, Hillaire's energy-conserving step
   (SIGGRAPH 2015): `S += T * L * (1 - exp(-sigma dl)) / sigma; T *= exp(-sigma dl)`.
3. **composite** (fragment): the grid read at the pixel's depth with trilinear filtering; `colour * T + S`.

The renderer hands the effect its lights uniform, its shadow uniform and its shadow map through `PostInputs`
(`with_lights`). The buffers go as handles, not shared `Buffer`s: `wgpuBufferAddRef` traps on the web host.

`tests/volumetric_native.mojo`, 320 x 180:

| check | measured |
|---|---|
| density 0 | the frame without the effect, 0 pixels differ |
| uniform fog against `colour * T + L / sigma * (1 - T)` at a sky pixel, densities 0.01, 0.03, 0.08 | largest difference 0.46 levels |
| height falloff 0.3 / m, looking up 0.4 rad: change of the top 20 rows | 28.4 levels, against 148.2 with no falloff |
| roof over the left half, sun shadow on: light the fog adds below the horizon | under the roof 2.2 levels (10.2 with the shadow off); in the open 11.06 with and without |
| point light (intensity 20, range 5 m) 8 m ahead | +27.7 levels at the centre, 0 at the corner |

Cost, `volumetric_native --cost`, 1920 x 1080, two runs:

| frame | ms |
|---|---:|
| no stage | 28.8 to 29.8 |
| one copy stage (the offscreen scene target every stage needs) | 35.3 to 36.6 |
| volumetric fog | 68.1 to 71.8 |
| added by the fog over the copy stage | 32.9 to 35.2 |

The two froxel textures are RGBA16Float, 14.7 MB together (counted by `target_bytes`). Not handled: temporal
reprojection (every frame is computed from scratch).

### Lights in the fog

Point, spot, directional and area lights all scatter in the fog (`inject`), with the shadows they have in the atlas
(the inject pass binds the renderer's atlas and a comparison sampler; `PostInputs.with_lights` carries the atlas view).
A light's contribution at a froxel is its colour times intensity, its range falloff and cone, the Henyey-Greenstein
phase at the direction to the light, and its shadow. The shadow lookup is moved toward the light, which stops a point of
air from shadowing itself. A directional light has no range, so it lights the whole grid; an area light follows its form
factor (nine taps, one shadow lookup from its centre) and has no range either, so it lights the far corners too, only
less (5.4 against 29.3 levels at the centre in the test). `tests/volumetric_native.mojo` (320 x 180, lavapipe):

| check | measured |
|---|---|
| a spot light aimed along +x, fog's added light on the axis / behind it | 22.4 / 0.0 levels |
| a directional light from above | 36.4 levels |
| an area light facing the camera, at its centre / at the corner | 29.3 / 5.4 levels |
| a point light behind a 2 x 4 x 1 m block, beside the block, shadow off / on | 69.8 / 45.6 levels |
| an area light behind the block, shadow off / on | 8.2 / 3.9 levels |
| a directional light's shadow under a roof, shadow off / on; in the open, off / on | 12.8 / 2.5; 12.8 / 12.8 levels |

Frame time at 1920 x 1080 on lavapipe (a CPU rasteriser; wall clock with the read-back; not GPU times):

| | ms |
|---|---:|
| the fog, no lights | 92.2 |
| the fog with 8 spot and 4 point lights, no shadows | 169.7 |
| the same lights with shadows | 200.8 |

## Clouds

```mojo
var r = SceneRendererOf[DefaultPasses, Clouds](device, format, view)
r.cloud_coverage = 0.5      # 0 .. 1; 0 returns the input unchanged
r.cloud_base = 1500.0       # metres
r.cloud_top = 3500.0
r.cloud_density = 0.004     # extinction per metre in a full cloud
r.cloud_scale = 4000.0      # metres: the largest shapes
r.cloud_wind = SIMD[DType.float32, 2](12.0, 4.0)   # m/s along x and z, with post_time
r.cloud_far = 40000.0       # metres along the ray; the last 30 % fades out
```

One full-screen stage. Per pixel the camera ray's part inside the layer, cut at the scene's depth and at `cloud_far`,
gets 48 samples (offset by a 4 x 4 ordered dither). Density: four octaves of 3D value noise whose cell corners are
hashed with PCG3D (Jarzynski and Olano 2020: integer arithmetic, so every GPU and the CPU get the same corners), a
height profile that rounds the bottom and top, and the coverage remap of Schneider (The Real-time Volumetric
Cloudscapes of Horizon Zero Dawn, SIGGRAPH 2015). Light: 6 samples toward the sun give the optical depth; three
scattering octaves (Wrenninge 2013; Hillaire 2016) with a two-lobe Henyey-Greenstein phase (g 0.8 and -0.3) times
4 pi, so an even phase gives the sun's own colour (the scene is display colour, as for the fog); ambient from the
environment's mean radiance, more toward the top. Integration as the fog's. When the first octave cannot reach the
coverage even with the other three at their largest, the sample is empty air and the other three are not computed
(the output is the same; 12 % less time at 1920 x 1080 on lavapipe).

`tests/clouds_native.mojo` (21 / 21, lavapipe, 320 x 180), against `cloud_pixel`, the same march on the CPU in Float32:

| check | measured |
|---|---|
| coverage 0, density 0, top = base | the frame without the stage, 0 pixels differ (each) |
| GPU against the CPU, 1 pixel in 25 (2304), from below looking up / inside looking level (rays parallel to the layer on the middle row) / inside looking up / above looking down / on the ground at the horizon | largest difference 0 / 0 / 0 / 0 / 1 level |
| coverage 0.2 / 0.5 / 0.8: pixels changed; CPU share of covered points at 2200 m | 124 / 23 116 / 43 911; 0.001 / 0.409 / 0.999 |
| a wall 30 m away in front of the clouds | 18 476 wall pixels, 0 changed |
| time 10 s at wind (100, 0) m/s against the eye 1000 m along x | largest difference 0 levels |
| the clouds toward the sun against away from it (mean of the changed pixels) | 234.0 against 119.2 |

Cost, `clouds_native --cost`, 1920 x 1080, lavapipe: no clouds 9.1 ms, clouds 1359.9 ms, so 1350.8 ms added. Every pixel
is marched in full every frame: 48 samples, each with up to 6 more toward the sun, each of those four octaves of
8 hashed corners. Schneider's renderer marches a quarter of the pixels a frame and reprojects the rest, and reads the
noise from small 3D textures; neither is done here, and both are the next step once a GPU number exists.

## Baked irradiance probes

```mojo
var grid = ProbeGrid(origin, cell, nx, ny, nz)                 # up to MAX_PROBES = 2048
var sh = bake_probes(device, r, format, grid, items)            # 6 renders of 32 x 32 per probe
r.set_probes(device, grid.origin, grid.cell, grid.nx, grid.ny, grid.nz, sh)
r.clear_probes(device)                                          # back to the environment's harmonics
```

A probe is what `EnvProbe` captures, without the cube map: six faces read back and projected onto the nine harmonics
(`cube_environment`). The engine already had the harmonics for one environment (`Lights.sh`, `sh_lit`); the probes put
a grid of them in a storage buffer (288 KB, always bound) and `sh_lit_at(wpos, n)` blends the eight around a surface
point by trilinear weights. So moving bodies get the light of where they are. Primitives (items with no mesh) keep the
environment's ambient. The renderer's ambient at baking time lights the faces, so baking again with the grid set adds a
second bounce.

`tests/probes_native.mojo`:

| check | measured |
|---|---|
| a grid whose light changes along one axis; a box face at one value of that axis against one environment of the blended harmonics (`probe_sh_at`), for x, y and z | 0 levels apart on all three |
| `clear_probes` | the environment's frame, 0 pixels differ |
| room, red wall left, green wall right; irradiance facing the wall at the probe beside it | red 0.79 / green 0.26 by the red wall; green 0.41 / red 0.11 by the green wall |
| pixels the baked probes change in the room's frame | 34479 of 57600 |
| bake | 30 probes in 245 ms, 8.2 ms per probe |

Cost, `probes_native --cost`, 1920 x 1080 (the room): environment only 45.7 ms, with the 3 x 2 x 5 grid 89.2 ms, so
43.5 ms added. The lookup reads 8 probes of 9 coefficients per pixel (72 storage reads); blending the coefficients
before evaluating, or a 3D texture with hardware filtering, would cut that and is the next step if a GPU measurement
shows the same share.

Leaks: a probe on one side of a thin wall lights the other side. Keep walls a cell thick or split the grid. A probe
inside a solid box sees the room through it (the box's faces are back faces from inside, and are culled): in the test,
its constant term is 2.16 / 2.27 / 2.46 against 2.61 / 2.41 / 2.51 with the box gone. DDGI moves such probes out of
geometry or turns them off by the share of back faces they see; neither is done here.

### Baking on the GPU

`bake_probes` reads six faces back per probe and projects them on the CPU; a browser cannot wait for a read-back inside
a frame, so `ProbeProjector` (`app/probe_gpu.mojo`) projects each face with a compute pass (one workgroup of 256
threads, a tree reduction over the 6 x 32 x 32 texels, the same solid-angle weights as `cube_environment`) and writes the
nine coefficients into the renderer's probe buffer. `set_probe_grid` places the grid without uploading harmonics.

```mojo
var proj = ProbeProjector(device, format)
proj.bake(device, r, grid, items)        # into r.res.probes; nothing comes back to the CPU
```

`tests/probes_native.mojo`, the room's 30 probes: the GPU coefficients against the CPU bake differ by at most 2.38e-7 (the
largest coefficient is 2.547); the frame lit by either bake is the same, 0 pixels differ. Time on lavapipe: CPU bake
743 ms (24.8 ms per probe), GPU bake 722 ms with one read-back for the check.

### Dynamic probes

```mojo
var dyn = DynamicProbes(device, format, grid, per_frame=4, keep=0.5)
dyn.start(device, r, items)              # one full bake
# every frame, before drawing:
_ = dyn.step(device, r, items)           # recapture the next 4 probes, round robin, new = captured * (1 - keep) + old * keep
```

Each recapture is lit by the probes as they are, so the light bounces once more every time a probe comes round again
(DDGI, Majercik et al. 2019, keeps probes current the same way; it traces rays where this rasterises six faces). Checks
in `tests/probes_native.mojo` (30 / 30 pass, lavapipe):

| check | measured |
|---|---|
| refused: 0 probes a frame; keep 1, -0.01, NaN; grids of 0 and 2049 probes | all refused; a grid of 2048 is taken |
| the change per round (8 frames for 30 probes), rounds 1 to 6 | 0.218, 0.120, 0.067, 0.039, 0.036, 0.0077 (largest coefficient change) |
| settled against the one-bounce bake | largest coefficient 0.488 apart: the extra bounces |
| the red wall turns blue: frames until the probe beside it sees more blue than red | 4 with keep 0.5, 4 with keep 0 (the probe's turn in the round) |
| a grid of one probe, 4 a frame asked | 1 recaptured each frame, the round robin stays at 0 |
| a 16 x 16 x 8 grid (2048 probes), starting at probe 2046 | 2046, 2047, 0, 1 recaptured and lit, probe 2 untouched, next is 2; 55 ms for the step |
| step time, 30-probe grid, 4 a frame | 96.6 ms a frame on lavapipe (24 captures of 32 x 32) |

## Reference images

`pixi run -e wasm tier3-shots -- --docs` (lavapipe, 320 x 180), in `docs/images/tier3/`:

| file | what |
|---|---|
| `lod_full.png`, `lod_picked.png` | the dense scene with the full mesh and with the picked levels |
| `vol_off.png`, `vol_wall.png` | a wall and a pillar, without and with fog |
| `vol_uniform.png` | uniform fog, density 0.03, over the sky |
| `vol_shafts.png` | the roof's shadow in the fog: dark under the roof, lit in the open |
| `vol_point.png` | a point light in the fog |
| `vol_point_shadow.png` | a point light behind a block: the shadow cuts the fog around it |
| `vol_spot.png`, `vol_dir.png`, `vol_area.png` | a spot light's cone, a directional light, an area light in the fog |
| `vol_dir_shadow.png`, `vol_area_shadow.png` | the roof's shadow of a directional light; an area light behind a block |
| `gi_environment.png`, `gi_probes.png` | the red and green room with the sky's ambient, then with the baked probes |
| `cloud_below_looking_up.png`, `cloud_inside_level.png`, `cloud_inside_looking_up.png`, `cloud_above_looking_down.png`, `cloud_on_the_ground_the_horizon.png` | the cloud layer (coverage 0.5) from the five cameras of the test |
| `cloud_sun_toward.png`, `cloud_sun_away.png` | coverage 0.7 looking toward the sun and away from it |

## In a browser

`app/tier3_frame.mojo` draws eleven scenes, the same on both sides: `lod_full`, `lod_picked` (600 spheres), `vol_off`,
`vol_shafts` (a roof's shadow in the fog), `vol_lights` (8 spot and 4 point lights with shadows in the fog), `gi_env`,
`gi_probes` (the room lit by a GPU bake), `gi_bake` (the bake redone every frame), `gi_dynamic` (`DynamicProbes`, 4 a
frame), `sky` and `clouds` (the cloud layer from 100 m up, coverage 0.5, the sun ahead). Natively
`app/tier3_pixels.mojo` writes them (`scripts/parity_pixels_native.py` runs it into
`build/tier3_native/`); in the page `?selftest=parity` draws each through `app_tier3_request` and compares.

The comparison splits each frame: an edge pixel (a luma step over 8 in the 3 x 3 around it in the native frame) meets
the `rasterEdge` row of `shell/web/pixel_tolerance.json` as a share of the edge pixels; every other pixel meets the
browser's row. Which pixels a triangle or a shadow-map texel covers along an edge is the rasteriser's choice, and on a
320 x 180 frame of 600 spheres the edges are a quarter of the picture. So that a frame without the feature cannot pass,
the browser's own frames must also differ where the feature is (pixels over 8 apart): LOD picks against full detail
over 100, fog with shafts and with lights against no fog over 10 000 and 20 000, probes against the flat ambient over
10 000, clouds against the bare sky over 10 000; and the bake redone every frame must equal the one-time bake (0 pixels
over 2).

Headless Chrome 158 (SwiftShader) against lavapipe, `pixi run -e wasm test-web`, then `pixi run -e wasm tier3-web`:

| scene | edge pixels | edge over 8 | edge over 32 | edge largest | other pixels over 8 | other largest |
|---|---:|---:|---:|---:|---:|---:|
| lod_full | 14617 | 78 | 40 | 104 | 1 | 17 |
| lod_picked | 14367 | 62 | 40 | 100 | 0 | 2 |
| vol_off | 2795 | 82 | 40 | 255 | 0 | 5 |
| vol_shafts | 3914 | 82 | 35 | 127 | 0 | 4 |
| vol_lights | 6553 | 42 | 9 | 50 | 0 | 8 |
| gi_env | 2884 | 65 | 50 | 201 | 0 | 0 |
| gi_probes, gi_bake, gi_dynamic | 2815 | 59 | 30 | 200 | 0 | 1 |
| sky | 0 | 0 | 0 | 0 | 0 | 0 |
| clouds | 7287 | 0 | 0 | 1 | 0 | 0 |

The browser's frames: LOD 325 pixels, shafts 36 904, lights 57 549, probes 32 927, clouds 23 195, the rebake 0
(natively 299, 29 932, 50 630, 32 902, 23 195, 0). The browser's pictures and the differences: `docs/images/tier3/web/` (columns of
`sheet_chrome.png`: native, Chrome, pixels over 8 in yellow and over 32 in red). The CI's Firefox and Chrome pictures are
the `tier3-web` artifact of the parity workflow.

### Frame times

`index.html?selftest=tier3-bench&size=1920x1080&frames=20` draws each scene 2 frames to warm up, then requests of 2 and
of 2 + `frames` frames, each timed from the request to the read-back; the difference divided by `frames` is the time
of a frame (it takes off the wait for the page's next frame before drawing and after it). It prints
`bench <scene> <ms per frame>` with the adapter's name; `&scenes=0,3` picks scenes. On GitHub Pages the same page is
`https://hundo1018.github.io/ludens-engine/index.html?selftest=tier3-bench`. `pixi run -e wasm python3
scripts/tier3_web.py --native-bench 1920 1080 5` times the same scenes natively (one request of `frames` frames).

| scene | lavapipe 1920 x 1080 | lavapipe 640 x 360 | headless Chrome 158, SwiftShader, 640 x 360 |
|---|---:|---:|---:|
| lod_full | 538.1 | 691.3 | 2746.8 |
| lod_picked | 83.4 | 55.0 | 1402.9 |
| vol_off | 38.4 | 10.2 | 476.7 |
| vol_shafts | 82.4 | 46.6 | 823.4 |
| vol_lights | 197.3 | 96.5 | 2186.5 |
| gi_env | 57.6 | 9.3 | 646.6 |
| gi_probes | 91.7 | 14.9 | 697.1 |
| gi_bake | 408.7 | 352.8 | 1760.0 |
| gi_dynamic | 148.7 | 58.8 | 993.3 |
| sky | 1.9 | 0.6 | 0.2 |
| clouds | 1466.4 | 161.1 | 2686.7 |

ms per frame, 5 frames; all three are CPU rasterisers on a 4-core container. In the browser at 640 x 360 the features
add: LOD saves 1343.9 ms, the shafts add 346.7, the 12 lights another 1363.1, the probes 50.5, four dynamic probes a
frame 296.2 over the static probes, a full rebake of 30 probes 1062.9, the clouds 2686.5. These show that every scene runs through WebGPU
in a browser and how the features rank there; they are not what a GPU spends. A GPU number needs the bench page on a
machine with a GPU.

## Left open

- **Fast clouds.** Quarter-resolution marching with reprojection and noise read from 3D textures (Schneider 2015);
  the clouds' detail erosion (Worley noise) and the atmosphere between the eye and the clouds.
- **Frame times on a GPU.** The bench page exists; it has run only on SwiftShader and lavapipe.
- **Temporal reprojection of the froxels; moving probes out of geometry.**
