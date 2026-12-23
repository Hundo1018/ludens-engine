# Lights and camera

What the renderer (`SceneRendererOf`, app/render3d.mojo) offers for lighting a scene and for looking at it. Every
number below is printed by a test: `pixi run -e wasm test-lights-camera` (tests/lights_native.mojo, camera_native.mojo,
lens_native.mojo, env_probe_native.mojo, motion_native.mojo), on lavapipe.

With nothing set the renderer is as it was: a fixed white sun toward (0.4, 1.0, 0.6) at 0.6 on a 0.4 ambient, a
perspective view, no culling. `tests/scene_frame_native.mojo` prints the same frame hash (6884648193079427197) before
and after this file's features were added.

## Lights

| light | call | limit | shadow |
|---|---|---:|---|
| the sun | `set_sun(device, to_sun, color, intensity)`; `set_sun_cascades(device, count, distance)`, or one fixed box: `set_shadow(device, sun_shadow_vp(to_sun, centre, half_extent, depth), True)` | 1 | 1 to 4 cascades along the view, 1024 x 1024 each (one fixed box: a 1024 x 1024 map) |
| directional | `set_dir_lights(device, [DirLight(dir, color, intensity, True, centre, half_extent, depth)])` | 4 | one atlas tile (a box) |
| point | `set_lights(device, [PointLight(pos, range, color, intensity, shadow=True)])` | 16 | six atlas tiles (a cube) |
| spot | `set_spot_lights(device, [SpotLight(pos, dir, range, inner, outer, color, intensity, True)])` | 8 | one atlas tile |
| area (rectangle) | `set_area_lights(device, [AreaLight(centre, half_x, half_y, color, intensity, True, range)])` | 4 | one atlas tile, soft |
| environment | `set_environment(device, sky_environment(top, horizon, ground))`, `uniform_environment(color)`, `equirect_environment(pixels, w, h)`; captured from the scene: `EnvProbe` | 1 | - |

Types and helpers are in app/lights.mojo; the shader side is `POINT_LIGHTS_WGSL` in app/wgsl.mojo.

- **Units.** A light's colour times intensity is what a white matte surface facing it reflects: at the light for a point
  or spot light, with the panel filling its view for an area light, anywhere for a directional light.
- **Falloff.** Point and spot lights: `(1 - (d / range)^2)^2`, nothing beyond `range`. A spot is full inside `inner`
  radians of its axis and none beyond `outer` (smoothstep between).
- **Area lights** are nine samples of the rectangle (3 x 3 Gauss-Legendre). Against the closed-form form factor of a
  2 x 2 m panel: 0.17 % off at 2 m, 5.4 % at 1 m, 44 % too dark at 0.5 m. They are accurate from about one panel width.
- **Area light shadows** are soft by the panel's size (percentage-closer soft shadows from one view at the panel's
  centre, 120 degrees across). Over a plate's edge the 10-90 % penumbra is 0.50 m for a 1 m panel (similar triangles
  give 0.53) and 2.0 m for a 3 m panel (1.6). A point outside the 120 degrees is not shadowed.
- **Directional light shadows** cover a box (`centre`, `half_extent`, `depth`), as the sun's; outside it nothing is
  shadowed.
- **Environment.** Its radiance as order-2 spherical harmonics gives the ambient by the surface's normal. For a sky
  gradient the harmonics are within 0.03 of the exact irradiance facing up and facing down. `MatPbr` also reflects it:
  the gradient for a smooth surface, the irradiance for a rough one, through the split-sum fit.
- **Captured environment** (app/env_probe.mojo). `EnvProbe` draws the scene six times from a point into a 128 x 128
  cube map with mips; `MatPbr` then reflects the scene. In a room of six coloured walls a mirror ball at the probe
  shows the wall the law of reflection gives at six points (each within 0.08 of the wall's colour), and the captured
  ambient is within 0.001 of the room's exact irradiance. Limits: one probe; looked up by direction only, so
  reflections shift for surfaces away from the probe; rougher surfaces read box-filtered mips, not a GGX filter;
  nothing recaptures on its own.
- **Sun cascades** (`set_sun_cascades(device, count=4, distance=100, split_lambda=0.75, blend=0.1, reach=50,
  resolution=1024)`). The view from its near plane to `distance` (or its far plane) is cut into `count` depth ranges by
  the practical split scheme (`split_lambda` of the logarithmic split plus the rest of the even one: 0.1, 6.7, 14.9, 32.1,
  100 m for the defaults). Each range gets the smallest sphere around it on the view's axis; its square in the sun's map
  is that sphere, so a cascade's size does not change as the camera turns, and its centre is moved to a whole number of
  texels so the shadow's edges stay still as the camera moves (over 19 small moves a fixed point moved by at most
  4.6e-5 of a texel). A pixel reads the cascade its view depth falls in, blended into the next over the last `blend` of
  the range; the last cascade fades to lit. Casters up to `reach` metres toward the sun beyond the sphere are drawn.
  Four cascades take a 2048 x 2048 map (16 MB; the fixed box keeps 1024 x 1024, 4 MB). `tests/shadows_native.mojo`:
  a wall's shadow edge is where similar triangles put it at every depth from 4 to 85 m (82 of 82 depths); a pole 0.1 m
  across 6 m away casts a shadow 0.12 m wide at the shadowed level, where a fixed 140 m box (0.14 m texels) loses it
  (darkest 0.91 of 0.91 lit). The renderer recomputes the cascades every draw from its view (`RenderResources.frame_shadows`).
- **Shadow atlas.** 2048 x 2048 by default (`set_shadow_atlas(device, size)`, 1024 .. 8192). Tiles are square, a
  power of two from 64 to 512 texels; a point light takes six, a spot, directional or area light one; at most 112 tiles
  (every light of every kind with a shadow). Every frame each light asks for 512; while the tiles cover more than the
  atlas, the largest tile of the light farthest from the camera (distance over range) is halved, so all come down to
  256 before any goes to 128. Tiles are placed largest first along the Morton order, which never overlaps and leaves no
  gap. With up to 16 tiles at 512 nothing changes from the fixed 4 x 4 grid of before (the 44 checks of
  `lights_native` print the same numbers). Each tile and cascade draws only the casters whose bounding sphere is inside
  its view (skinned casters, which have no bound, are drawn into every view). A pipeline needs `ShadowPass` in its pass
  list (as for the sun). Only items with a mesh cast, and primitives do not receive shadows, as for the sun.
- **Cost** (`pixi run -e wasm python3 scripts/native_shots.py shadows_native --cost`; 1920 x 1080, lavapipe, a CPU
  rasteriser, so these are not GPU times; a street of 78 items, median of 11 frames):

  | sun / lights | ms / frame |
  |---|---:|
  | shadow off | 54.2 |
  | fixed box, 1024 over 120 m | 62.0 |
  | 4 cascades of 1024 | 75.3 |
  | 24 lights with shadows (104 atlas tiles) | 189.3 |
  | the same 24 lights without shadows | 135.3 |
  | contact shadows only (16 steps, 0.6 m) | 188.2 |
  | 4 cascades + contact shadows | 186.2 |

  The contact shadows add about 110 to 130 ms here because lavapipe runs the compute pass, 16 depth reads per pixel,
  on the CPU; the numbers say nothing about a GPU's cost.

  Before the casters were sorted into views, the 104 tiles cost 716 ms on the same scene.
  Pictures (`scripts/native_shots.py shadows_native 960x540 --docs images/shadows`): `docs/images/shadows/town_before.png`
  (the fixed box), `town_after.png` (four cascades), `town_night.png` (24 shadowed lights).
- **Contact shadows** (`set_contact_shadows(device, on, distance=0.6, steps=16, thickness=0.3, strength=1.0)`;
  app/contact_shadows.mojo). The sun's map has texels of centimetres, so a crate on the floor shows a light gap where it
  touches. With the effect on, the frame's meshes (the shadow pass's casters, static and skinned) are first drawn from the
  camera into a single-sample Depth32Float of the scene's size (`RenderResources.scene_depth`); a compute pass then
  marches `steps` samples from each pixel toward the sun over `distance` metres. A sample behind the stored depth by more
  than a bias (0.01 m + 0.3 % of the depth) and less than `thickness` hides the pixel; the shadow fades over the last third
  of the ray, and `strength` is its darkness. The result is `RenderResources.screen_mask` (RGBA8: R the contact shadow,
  G reserved for screen-space ambient occlusion and written as 1, B and A 1), read in the mesh pass (binding 15) and
  the skinned pass (binding 14) as a factor on the sun's shadow (`contact_shadow(@builtin(position).xy)`;
  `screen_ao` reads G). `RenderResources.screen_users` (bit 0 contact shadows, bit 1 ambient occlusion) says which
  effects need the textures: with none, the mask is 1 x 1 and no depth texture exists, so the default memory and colour
  are unchanged; while it is on they take 8 bytes a pixel (1,843,200 bytes at 640 x 360, checked). Needs `ShadowPass` in
  the list; not drawn with Stereo. Limits: a ray that leaves the screen or passes behind a surface thicker than
  `thickness` finds nothing; occluders are the shadow casters (primitives that are not meshes are not); a material's
  vertex hook (wind, waves) is not in the depth pass. `tests/shadows_native.mojo`: `camera_vp` equals `View.project`
  (perspective and parallel, relative difference 1.4e-7); a 1 m cube with the sun 2 : 1 up shadows the floor 0.05 and
  0.12 m beside it (0.200 of 0.200), leaves 0.4 m beside it and the floor in front lit (0.914 of 0.915), and 19 plain
  floor points differ from the effect-off colour by at most 0.0018; turning it off returns the texture memory. Pictures:
  `docs/images/shadows/contact_off.png` and `contact_on.png` (a coarse 0.14 m sun map; 2,883 of 518,400 pixels
  change by more than 8 of 255).
- **What the sun's shadow darkens.** Until an environment is set, the fixed 0.4 ambient and the point lights are inside
  the sun's shadow factor, as before. After `set_environment` the factor applies to the sun's light only. Spot,
  directional and area lights are never inside it.
- **Custom materials.** `Surface` has a new field `extra` (light outside the sun's shadow factor). The built-in
  materials add it; a material that reads only `s.lit` shows the sun and, before an environment is set, the point
  lights.

## Colour temperature, photometric units, IES profiles, cookies

CPU side in app/photometry.mojo, the fields on each light type in app/lights.mojo, the shader side in app/wgsl.mojo
(`point_scale`, `spot_atten`, `ies_dir`, `LIGHT_TEX_WGSL`). Tests: tests/photometry.mojo (no GPU) and
tests/light_profiles_native.mojo (lavapipe), both in `pixi run -e wasm test-lights-camera`.

```mojo
r.set_exposure(device, Exposure(16.0, 1.0 / 100.0, 100.0))           # f/16, 1/100 s, ISO 100: EV100 14.64
r.set_sun(device, to_sun, white, 100000.0, kelvin=5800.0, units=LightUnit.lux)
r.set_ies(device, 0, IesProfile.parse(open("assets/lights/downlight_cos8.ies", "r").read()))
r.set_cookie(device, 0, rgba)                                        # 256 x 256 sRGB rgba8
r.set_lights(device, [PointLight(pos, 12.0, white, 800.0, kelvin=2700.0, units=LightUnit.lumen, ies=0)])
r.set_spot_lights(device, [SpotLight(pos, dir, 20.0, 0.3, 0.4, white, 1000.0, units=LightUnit.candela, cookie=0)])
r.set_sun_light(device, DirLight(to_sun, white, 0.8, cookie=1, cookie_size=40.0, cookie_u=t * 0.01))  # cloud shadows
```

Before (left) and after (right), `pixi run -e wasm light-profiles-shots --docs`, lavapipe:

Four spot lights, all white, then 1900, 2700, 4000 and 8000 K:
![](images/light_profiles/kelvin.png)

Three point lights 0.4 m from a wall, no profile, then the downlight profile twice and the street-light profile (its
street side toward the room):
![](images/light_profiles/ies.png)

A spot light through a window cookie and the sun through a cloud cookie:
![](images/light_profiles/cookie.png)

- **Colour temperature.** `kelvin` on every light and on `set_sun` (1667 .. 25000 K; 0 leaves the colour as given)
  multiplies the colour by `kelvin_rgb`: the black body's chromaticity from the cubic splines of Kim et al. (2002),
  turned into linear Rec. 709 at luminance 1, so the temperature changes the hue and not the brightness. Against
  Planck's law integrated with the CIE 1931 observer (Wyman et al. 2013 fit) the splines are within 0.0027 in x and y
  from 2000 to 15000 K (0.0033 at 1800 K); 2856 K is CIE illuminant A within 0.0005. 6504 K gives rgb
  (1.042, 0.984, 1.036), not exactly white, because D65 lies off the black-body curve. It is done on the CPU: the
  shaders see the tinted colour.
- **Units.** `units` on every light: `LightUnit.relative` (as before: colour times intensity is what a white matte
  surface facing the light reflects), `LightUnit.candela` and `LightUnit.lumen` (point and spot), `LightUnit.lux` (directional
  and the sun), `LightUnit.nit` and `LightUnit.lumen` (area). The renderer turns them into its value through the camera's
  exposure (`set_exposure`, default f/16 1/100 s ISO 100): display = luminance / (1.2 * 2^EV100) (Lagarde and
  de Rousiers 2014). A point light sends lm / 4 pi cd; a spot light sends its flux into its cone only, whose solid
  angle with the smoothstep edge is 2 pi (1 - (cos inner + cos outer) / 2) (checked against the integral to 1e-10);
  an area light of A m^2 has lm / (pi A) nit. Measured on the floor of tests/light_profiles_native.mojo (8-bit
  target): a 1000 cd spot 4 m up at EV100 5 shows 0.518 (0.516 worked out), 2 m off its axis 0.369 (0.369), the same
  light given in lumens, and a point light of 12 566 lm, the same pixel; one EV more halves it (0.259); the sun at
  100 000 lx and 30 degrees shows 0.518 (0.518) at the default exposure. A light type given units it does not have
  raises.
- **Falloff.** Photometric point and spot lights fall off by the inverse square, brought to 0 at `range` by
  (1 - (d / range)^4)^2. `inverse_square=True` does the same for a light in relative units (its intensity is then
  the value at 1 m). Relative lights keep (1 - (d / range)^2)^2.
- **IES profiles** (`IesProfile.parse`: LM-63-1995 and -2002, TILT=NONE, type C photometry; others raise). Up to 8
  profiles (`set_ies`), each baked into 128 vertical x 32 horizontal samples of a 128 x 256 R32Float table (128 KB),
  read with two or four `textureLoad` and filtered in the shader. A point light's profile points along `axis`
  (default straight down), a spot light's along its direction; `spin` turns the horizontal angles. With a profile
  the intensity is the light's at the profile's peak; in lumens the peak is lm * peak / the file's own flux. The
  table follows the profile within 0.15 % of the peak for the sample downlight and 4.2 % for the narrow street-light
  lobe (32 horizontal rows). On the GPU, five angles of the downlight are within 0.007 of the CPU value, the street
  light's two sides within 0.007, a spot light with a profile and MatPbr (ratio 0.317 against 0.317) too. A profile
  the same all round skips the horizontal angle (one row read). Two sample files are in assets/lights/
  (scripts/assets/gen_light_profiles.py writes them from formulas; they are not measured luminaires).
- **Cookies.** Up to 8 pictures of 256 x 256 (`set_cookie`, sRGB rgba8; a 2 MB texture array). A spot light's is
  projected along its cone, the picture's edges at `outer`; a directional light's and the sun's repeat every
  `cookie_size` metres across the light, shifted by `cookie_u`, `cookie_v` (move them each frame for drifting
  clouds). The light is multiplied by the picture's colour. One level, linear filtering: a cookie repeated small on
  a far floor shimmers. Point lights have no cookie (it would need a cube).
- **Where they apply.** Meshes, skinned meshes and primitives (bindings 12-14, 11-13 and 2-4). The volumetric fog
  (app/volumetric.mojo) has the falloff but not the profiles or cookies (`NO_LIGHT_TEX_WGSL`).
- **Nothing set, nothing changed.** With no light naming a profile or a cookie the frame is the same pixel for pixel
  (checked after loading a profile and three cookies), and tests/scene_frame_native.mojo's hash did not move. The
  renderer's textures grow by 2,228,224 bytes (the table and the cookie array; budgets.toml raised to 30 MB).
- **Cost** (`pixi run -e wasm light-profiles-shots --cost`, 1920 x 1080, 8 spot and 16 point lights all reaching most
  of the floor, no shadows; lavapipe is a CPU rasteriser on 4 cores, so these are not GPU times, and two runs differ
  by about 30 ms): plain 289 and 320 ms; with an IES profile on every light 388 and 415 ms; with a cookie on every
  spot too 382 and 395 ms. The profile is looked up only where the light reaches.

## Camera

| feature | how |
|---|---|
| perspective | `View(pose, aspect)` |
| orthographic | `View.orthographic(pose, half_height, aspect)` |
| frustum culling | `r.cull = True`; `r.culled` is the number dropped by the latest draw |
| viewports | `SplitScreen(device, format, w, h, split_rects(n, w, h))`, `draw` into `split.target(i)`, `split.compose(device, frame, hud)` |
| focal length, zoom | `ZoomLens` (game/zoom_lens.mojo): `zoom_to(mm)`, `step(dt)`, `fov_y()` into `CameraPose.fov_y` |
| depth of field | `Stage[DepthOfField]` in the stage graph; `r.lens_focus`, `r.lens_fstop`, `r.lens_sensor`, `r.lens_max_coc` |
| motion blur, camera | `Stage[MotionBlur]`; `r.shutter` (0 .. 1) |
| motion blur, bodies too | `Stage[ObjectMotionBlur]` with `Aux[VelocityPass]` as the aux target; `r.shutter` |
| two eyes | `Stereo[...]`, `r.eye_sep` (docs/PIPELINES.md) |
| fixed raster size | `SceneSize[...]` (docs/PIPELINES.md) |

Pose helpers (springs, shake, framing, rails, the simulation's frustum tests) are in ludens-core's
`procedural/camera_math.mojo`.

- **Orthographic.** A 2 m box is 67 pixels wide at 5 m and at 25 m (the scale gives 68); in perspective 170 and 1.
  Shadows, point lights and the stages' `world_at` work in it. Depth of field does nothing in a parallel view.
- **Culling** drops an item whose bounding sphere is outside the view (app/cull.mojo). It keeps one whose sun shadow,
  followed `cull_shadow_reach` metres (100 by default), crosses the view, and one within range of a shadow-casting
  spot or point light. Measured: 209 of 305 items dropped in a perspective view and 279 in a parallel one, 0 pixels
  changed. Skinned items are never dropped.
- **Viewports.** Each view is drawn into a texture of its rectangle's size and copied texel for texel: 2 and 4 views
  composed differ from the views drawn alone in 0 pixels. At most four; a pipeline with `History` needs a renderer per
  view.
- **Depth of field** is the thin lens: disc diameter `f^2 / (N (zf - f)) * |1 - zf / z|` on the sensor. Focused at
  8 m: a box at 3 m (disc 17.6 px) has an edge 9 px wide, one at 25 m (7.2 px) 5 px, the one in focus 0 px. One gather
  pass of 48 samples; discs are flat and round, and no larger than twice the disc of a point at infinity.
- **Focal length and zoom.** `fov_from_focal(mm)` is `2 atan(24 / 2 / mm)` and `focal_from_fov` its inverse, on the
  same 24 mm sensor as `r.lens_sensor`, so the depth of field's f is the focal length set. `ZoomLens.step(dt)` moves
  toward the target on a log scale, 63 % of the remaining ratio per `zoom_time` (0.25 s): measured in tests/console.mojo,
  24 -> 96 mm stepped at 60 Hz is at 57.6 mm after 0.25 s (24 x 4^0.632) and stops at 96 mm after 109 frames (1.8 s). Photo mode uses it
  (docs/console.md); a game's own camera can hold one the same way.
- **MotionBlur** follows the camera only: the camera turned 0.05 rad moves the picture 19 px, and a vertical edge is
  16 px wide (a 19 px ramp measures 15.2); the edge along the motion stays 1 px.
- **ObjectMotionBlur** also blurs bodies that move (app/velocity.mojo): `VelocityPass` draws every rigid item with
  this frame's and the previous frame's transform and stores each pixel's move on screen. A box that moved 24.0 px
  is stored as 24.6 px (steps of 0.6 px at this width) and its edge is 22 px wide (a 24 px ramp measures 19.2); a
  standing box's edge stays 0 px; a turning box's upper and lower halves hold opposite moves. Items are matched to
  the previous frame by mesh, size and nearest position within 64 places of the list. Skinned items are not drawn
  into the velocity target; moves beyond an eighth of the frame are clipped.

## Planned: water, reflections, ray tracing (issue #138)

Not built. Decided 2026-11-23: on the roadmap now, built later.

1. **Water surface.**
   - A heightfield mesh from ludens-core's FFT ocean or shallow water (core ROADMAP 17.60).
   - A Fresnel term.
   - Refraction from a copy of the scene's colour and depth, offset by depth.
   - Foam.
2. **Water reflections.** Two candidates, compared on cost and image:
   - **Planar reflection:** the scene drawn again, mirrored at the water plane, through the existing passes. Exact,
     but it costs a second scene draw each frame.
   - **Screen-space reflection (SSR):** reflects only what is on screen, and the probe fills in what is not.
3. **Probes.** Parallax correction, several probes blended by position, and recapture when the surroundings change.
4. **Compute ray tracing.**
   - `app/rt_gpu.mojo` extended from AABBs to a triangle BVH.
   - Ray-traced shadows, reflections or AO.
   - WebGPU has no hardware ray-tracing API, so this runs in compute shaders. Its cost decides whether it is a
     default or a high-end option.

Every phase reports the frame time it adds at 1080p, natively and in a browser, and keeps a reference image per
pipeline.


- Reflection parallax, several reflection probes, dynamic global illumination. Baked irradiance probes, which also light
  moving bodies, are in `docs/rendering-tier3.md`.
- Per-bone velocity for skinned meshes; bokeh shapes.
- Cookies on point lights (a cube map), mips for cookies, IES type A and B photometry and TILT=INCLUDE.
- All of this has run on lavapipe only (native wgpu); none of it has been run in a browser.
