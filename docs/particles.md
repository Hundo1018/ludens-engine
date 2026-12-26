# Particles and effects (#121)

Emitters are rows of a data table (`docs/data-tables.md`). The CPU runs them with a seeded generator, the renderer draws
the live particles as camera-facing quads in one instanced draw per blend mode. Hit sparks, dust, smoke and UI
feedback use the same path.

Code: `game/particles.mojo` (simulation, packing), `game/data/particles.schema` and `particles.table` (the emitter
fields and three sample emitters), `game/particles_table.mojo` (generated accessors), `app/particle_pass.mojo` (the
`RenderPass`). Tests: `pixi run -e wasm test-particles`, `test-particles-native`, `particles-same`, and the particle row of `web-check` (below).

## Emitter fields

One row of the `particles` table is one emitter asset. Units are metres, seconds and degrees.

| field | meaning |
|---|---|
| `rate` | particles per second while playing |
| `burst_count`, `burst_every` | `burst_count` particles at time 0, again every `burst_every` seconds (0: once) |
| `lifetime_min`, `lifetime_max` | life of each particle, uniform between |
| `speed_min`, `speed_max` | initial speed, uniform between |
| `direction`, `cone_deg` | axis and half angle of the velocity cone. Directions are uniform over the cone's solid angle |
| `gravity`, `drag` | acceleration, and the divisor `1 + drag * dt` applied to the velocity each step |
| `size_curve` | 1 to 16 sizes at equal steps of life, linear between |
| `size_jitter` | each particle's size is scaled by a factor in `1 - jitter .. 1` |
| `color_start`, `color_mid`, `color_end` | r g b a at life 0, 0.5 and 1, linear between |
| `blend` | `alpha` or `add` |
| `layer`, `flipbook_cols`, `flipbook_rows` | texture array layer; the cell shown goes from the first to the last over the life |
| `max_particles` | budget of this emitter |
| `lod_near`, `lod_far`, `lod_min` | emission LOD, below |

`rate` and bursts can be combined. `ludens check` validates a particles table like any other (ranges, `size_curve`
required). `ParticleSystem.add(row, x, y, z, seed)` makes an emitter from a row; `Emitter.burst(n)` queues n more
particles for the next step.

## The scene component

The scene component `particles` (`docs/scene-format.md` §8a) is the same fields as rows `particles.<field>`, plus
`particles.seed` (integer, default 1) and `particles.playing` (`true` / `false`, default `true`). Position comes from
the entity's `transform`. `particles_component(rows)` reads the rows of one entity under the table's schema and raises
an error with the file, the row and the reason (`particles.main.cone_deg: 200 is above the maximum 180`);
`ParticleSystem.add_component` makes the emitter. This repository has no scene loader yet (§8a is a design), so the
function takes the component's rows as text; the loader will call it once per entity.

## Determinism

The step uses `+ - * /` and `sqrt` on `Float64`, which are exactly rounded, and one splitmix64 stream per emitter. It
has no `sin`, `cos`, `exp` or `pow`; the cone's cosine is a Taylor sum. The random draws of a spawn are made even when
the spawn is dropped, so a drop does not shift later particles. The same seed, rows and `step` calls give the same bytes
on native and on wasm64: `pixi run -e wasm particles-same` compares every particle's state and the records the pass
uploads, bit for bit or within `scripts/parity_tol.py`'s tolerance (presentation output, AGENTS.md), and the live and drop counts exactly.

Step order: LOD scale, emission, then every particle ages and moves (velocity += gravity * dt; velocity /= 1 + drag *
dt; position += velocity * dt). A particle spawned in a step moves in that step. A dead particle is replaced by the last
one (swap-remove), which is deterministic and does not preserve order.

## Budgets, cap, LOD

- `max_particles` of an emitter: a spawn past it is dropped and counted in `dropped_budget`.
- `ParticleSystem.cap`, over all emitters: a spawn past it is dropped and counted in `dropped_cap`. Emitters are served
  in the order they were added.
- Distance LOD: the emission rate is multiplied by 1 up to `lod_near` metres from the camera, by `lod_min` from
  `lod_far`, linear between. `lod_far = 0` turns it off. A burst's count is scaled the same way (rounded down). What the
  scale removed is counted in `lod_skipped` (a rate of 600 / s over 60 steps at `lod_min` 0.25: 150 spawned, 450 skipped).
- The pass draws at most `PARTICLE_RECORDS` (131072) per frame; the surplus is counted in `ParticlePass.dropped_render`.

## The render pass

`ParticlePass` is a `RenderPass` (`app/render_pass.mojo`). It owns a `ParticleSystem`; the host calls
`advance(dt, view)` per simulation step. `prepare` packs the live particles for the frame's camera and uploads them
(one storage buffer, 3 vec4 per particle); `record_color` draws them.

```mojo
comptime Passes = Then[DefaultPasses, ParticlePass]
var r = SceneRendererOf[Passes](device, format, view)
_ = r.passes.second.system.add(particles_row(table, "spark"), 0.0, 1.0, 1.0, 7)
r.passes.second.advance(1.0 / 60.0, view)
```

- Alpha-blended particles of all emitters are sorted far to near along the camera's forward axis and drawn first (equal
  depth: by position in the packed list, so the order is total and repeatable). Additive particles follow, unsorted:
  addition does not depend on order.
- Both blend modes test depth against the scene and do not write it. Put the pass after the opaque passes.
- Particles are not lit, fogged, tone mapped or shadowed. Layer 0 (the white layer) draws a soft disc; another layer is
  sampled as it is, times the colour, with the flipbook cell for the particle's age.

## Native against browser

`app/particle_frame.mojo` draws a fixed frame (floor, a cube, the `spark` emitter additive, a burst of `smoke` alpha and
`flip`, an alpha emitter on texture layer 2 with a 4 x 4 flipbook, 20 steps from seeds 7, 11 and 13, 480 x 270,
RGBA8Unorm) with `SceneRendererOf[Then[DefaultPasses, ParticlePass]]`. Each flipbook cell is a disc of its own colour
(`flip_color`), so the frame shows which cell each particle's age picked.
`app/particle_pixels.mojo` writes it natively (`scripts/parity_pixels_native.py`, `build/particles_native.rgba`); the web
app exports it (`app_particles_request`, `app_particles_ptr`, `app_particles_pitch`) and `?selftest=parity` compares the
two with the per-browser limits of `shell/web/pixel_tolerance.json`, the same row as the reference frame, and requires at
least 60 spark-coloured pixels and at least 6 flipbook cell colours of 20 pixels or more, so that a frame without the
burst, with layer 2 unsampled or with one fixed cell cannot pass. `scripts/web_check.py` and
`.github/workflows/parity.yml` run it in Firefox and in headless Chrome.

Measured 2026-12-14 (native: lavapipe; the browser: headless Chrome for Testing 158, SwiftShader WebGPU, in this container):

| | value | limit (chrome row) |
|---|---:|---:|
| largest channel difference | 147 | 160 |
| pixels over 8 levels | 1.0e-4 (13 of 129 600) | 3e-4 |
| pixels over 32 levels | 3.1e-5 (4) | 3e-4 |
| spark pixels | 264 | > 60 |
| flipbook cell colours with 20 pixels or more | 12 of 16 | 6 or more |

The disc rims fade over 10 texels: with hard rims the texture, minified about 2 x, gave 76 pixels over 8 levels
(5.9e-4) in Chrome, past the row.

## Measured

Machine: a shared cloud container (4 cores), Mojo 1.2.0, 2026-11-23, where a table does not say otherwise.

CPU cost of one frame (`step` + sort + pack) for n live alpha particles, native serial against wasm64 under node
(`pixi run -e wasm bench`, medians of 20 frames, 5 at 100 000; measured 2026-12-26 with Mojo 1.3.0, both versions one
after the other). The packed bytes are equal on both.

| live particles | native ms: merge sort | native ms: now | wasm64 ms: merge sort | wasm64 ms: now |
|---:|---:|---:|---:|---:|
| 1 000 | 0.07 | 0.03 | 0.23 | 0.13 |
| 10 000 | 1.10 | 0.39 | 3.02 | 0.89 to 1.44 (two runs) |
| 100 000 | 20.51 | 7.16 | 39.17 | 12.00 |

`far_to_near` sorts fewer than 256 keys with a merge sort and more with a radix sort over the keys' bits (#486): at 100
keys the merge sort took 1.9 us and the radix sort 2.4, at 300 keys 7.0 and 4.5, at 16 000 keys 1626 and 258. The
integration of the step is not vectorised: at 16 000 particles it is 0.06 ms of the frame's 2.4 (before the radix sort),
and SIMD would save 0.03. For many more particles the next step is a GPU sort or an additive-only effect (additive
particles skip the sort).

Whole frame on lavapipe (software Vulkan, a CPU rasteriser: `pixi run -e wasm test-particles-native`, 480 x 270, median
of 5, draw + readback). These are not GPU times; they show that the instanced draw scales with the particle count and
that the upload and sort are a small part at 1k and 10k.

| live particles | draw + readback ms | sort + pack alone ms |
|---:|---:|---:|
| 1 000 | 3.6 | 0.11 |
| 10 000 | 20.6 | 1.5 |
| 100 000 | 154.4 | 38.5 |

## Not done here

- Particle rotation, soft particles (fade against scene depth), collision with the world, trails and sub-emitters.
- GPU simulation. The CPU step is the reference a GPU one would have to match.
- Emission shapes other than a point (box, sphere, mesh surface).
