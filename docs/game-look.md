# Lights, picture, particles and music from a game

What a game sets through `GameMode` instead of writing a host of its own (#321). Four hooks, each with a default that does
nothing, called by the engine's shell (`app/main.mojo` `AppOf`) on every platform:

| hook | when | what the game does |
|---|---|---|
| `look(mut out: Look)` | before each drawn frame, also in photo mode and in a pause, where `step` does not run | writes lights, sky, shadows, post numbers, textures, particles (`game/look.mojo`) |
| `sound(mut out: SoundOut)` | once a game frame, after `cues` | asks for music, streams, bus levels, ducking, reverb (`game/sound_out.mojo`) |
| `wants_asset(name)` | once per packed file that is neither a mesh nor a sound, after `create`; `name` is the scene's name for it with the file's extension (`asset.wall = assets/grid.ltexture` gives `wall.ltexture`) | True: the file is loaded and handed over |
| `on_asset(name, data)` | for each of those | reads the bytes: `parse_ltexture` for a `.ltexture`, `parse_ktx2` for a `.ktx2`, `parse_lenv` for a `.lenv`, anything for the game's own kinds |

The example is a whole small game that uses every item: `app/shell_look/look_mode.mojo`, and `app/shell_look/shell_game.mojo`
for its passes and stages. Build it with `LUDENS_SHELL_GAME=app/shell_look bash scripts/build_wasm.sh build/look.wasm`.

```mojo
def look(mut self, mut out: Look) raises:
    if out.fresh:                      # the first frame, and after a restart; lasts until it is changed
        out.set_sun(DirLight(v3(0.5, 0.6, 0.45), v3(1.0, 0.72, 0.5), 1.1))
        out.set_lut(16, graded_lut(16, 0.4, 1.15, 1.2))
    out.shadow_box(self.player(), 14.0, 30.0)
    out.points.append(PointLight(v3(0, 1.5, 0), 4.0, v3(1.0, 0.5, 0.2), 0.7))   # this frame only
    out.post.bloom_intensity = 1.2
```

The files come from the scene's `asset.<name>` rows (README "Assets"): `ludens import` and `pack` keep `.ltexture` and `.ktx2` textures,
`.latlas` atlases, `.ltilemap` maps, `.lcharacter` characters and a game's own `.bin` files byte for byte.

## What there is

| need | in `look` | lasts |
|---|---|---|
| point, spot, directional and area lights | `out.points`, `spots`, `dirs`, `areas` (16, 8, 4 and 4 at most) | one frame |
| sun: direction, colour, kelvin, cookie | `set_sun`, `out.sun = None` | until changed |
| sky colours, fog, linear light and exposure | `set_atmosphere(Atmosphere(..))` | until changed |
| ambient and reflections | `set_environment(sky_environment(..))` | until changed |
| a photo as sky, ambient and reflections | `set_env_map(parse_lenv(data))` (below) | until changed |
| the sun's shadow | `shadow_box`, `shadow_cascades`, `no_sun_shadow` | until changed |
| contact shadows, the lamps' shadow atlas | `set_contact_shadow`, `set_shadow_atlas` | until changed |
| light cookies, IES profiles | `set_cookie`, `set_ies` | until changed |
| bloom, grading amount, fog volume, clouds, lens, ambient occlusion, reflections, .. | `out.post.<number>` (`PostLook`, the renderer's own numbers) | until changed |
| the grading table | `set_lut` | until changed |
| four numbers for the game's own stage | `out.post_user`; `None`: the accessibility stages have them (docs/accessibility.md), so a pipeline with those leaves it `None` | until changed |
| textures of the game | `set_texture(layer, levels)`, or a compressed one (below), drawn by `DrawItem.layer` with `MAT_UV` or `MAT_TRIPLANAR` | until changed |
| particle systems | `out.particles.add(row, x, y, z, seed)`, then `out.particles_dt` = the seconds to advance, at most 0.1 | until removed |
| MSAA | `set_samples(4)` | until changed |

| need | in `sound` |
|---|---|
| music track, its layers | `play_music("calm")` and `set_layer(1, False)` change on the next bar, `stop_music()` at once. `set_layer` without a track of the game's own is about the one that plays |
| a streamed MP3 or FLAC | `play_stream(name, bus, gain, loop)`, `set_stream_gain`, `stop_stream`, `playing` |
| bus levels | `set_bus(BUS_MUSIC, -14.0)`, `mute_bus` |
| ducking, limiter | `set_ducking`, `set_limiter` |
| reverb | `set_reverb`, `set_reverb_zones`, `set_reverb_send` |

**Which passes and stages run** is a type, not a call, because the renderer chooses them at compile time
(docs/PIPELINES.md). The game's `shell_game.mojo` names them beside `ShellGame`: `ShellPasses`, `ShellPost`, `ShellAux`. A
number in `out.post` does nothing when its stage is not in `ShellPost`, and particles need `ParticlePass` in `ShellPasses`.
Shadows need `ShadowPass`: without it the lights shine without shadows and the log says so once.
Only meshes (`DrawItem.mesh_id` >= 0) cast and receive shadows; the primitive boxes and spheres (`mesh_id` -1) do not.

## A photo of the surroundings

A 360-degree picture brighter than white (`.hdr`, the Radiance format; Poly Haven's are CC0) as the sky, the ambient light and what
smooth and rough surfaces reflect (#313):

```mojo
def wants_asset(self, name: String) -> Bool:
    return name == "sky.lenv"                 # asset.sky = assets/venice.hdr in the scene

def on_asset(mut self, name: String, data: List[UInt8]) raises:
    self.sky = parse_lenv(data)               # game/env_map.mojo; Optional[EnvMap]

def look(mut self, mut out: Look) raises:
    if self.sky:
        out.set_atmosphere(Atmosphere(top, horizon, exposure=0.8))   # linear light; the exposure is the photo's too
        out.set_env_map(self.sky.take())
```

- The sky shows behind items with `MAT_SKY` (a sphere round the camera, as in the example). Without `linear` in the atmosphere the
  photo is cut at white. Fog still ends in the atmosphere's horizon colour.
- `ludens import` makes the `.lenv` from the `.hdr`, with these keys in `<file>.hdr.import`: `size` (texels across a cube face,
  a power of two 64 to 1024; without it a quarter of the picture's width, at most 512), `turn` (degrees about the vertical; at 0 the
  picture's middle is toward -z) and `limit` (the brightest value kept).
- The sun in the photo lights the scene as ambient light and casts no shadow. A game that puts a `set_sun` in its place
  sets `limit` to about the brightness of the sky round it, or the sun is counted twice.
- `set_environment` replaces it. A restart keeps it, as it keeps the textures.
- The styles with a sky of their own (docs/STYLE_PIPELINES.md) do not show it. An `EnvProbe` (a host's, not in `Look`) replaces it.
- `.exr` is not read: save it as `.hdr`.

| picture | face | import, native | `.lenv` and GPU memory | reading it in the game, native |
|---|---:|---:|---:|---:|
| 1024 x 512 | 256 | 1.3 s | 2.1 MB | 1.5 ms |
| 2048 x 1024 | 512 | 6.4 s | 8.4 MB | 4.1 ms |
| 4096 x 2048 | 512 | 6.7 s | 8.4 MB | 4.1 ms |
| 4096 x 2048, `size = 1024` | 1024 | 27 s | 33.6 MB | not measured |

Each smaller level holds the picture blurred for one roughness (GGX, 256 samples a texel and more below); the last one is the
ambient light, the exact cosine integral. Against the full integral over every pixel of a test picture with a small sun, the
three levels of a 128-texel cube are 4.7, 2.9 and 0.4 % off (`tests/env_map.mojo`). On lavapipe the sky, a mirror and a matte
ball are within 2 of 255 of the numbers computed from the photo (`tests/env_map_native.mojo`).

A frame costs the CPU the same with and without a photo (0.27 ms for 101 items, native). The shading was only timed on lavapipe,
which runs shaders on the CPU: 87 ms without and 126 to 136 ms with a photo, 1280 x 720, 4 samples, 100 metal balls. No GPU was measured.

Known differences from the full integral:

- Rough metal: the level is blurred for a view along the normal, so at the rim of a ball the reflection is turned toward the
  normal by the square of the roughness. Under a small sun, gold at roughness 0.5, 0.75 and 1 is on average 15.5, 12.1 and 10.4
  of 255 off (19.4, 23.4 and 34.2 without the turn).
- A mirror (roughness 0) reads the sharpest level at every distance: bright windows show steps on a small ball.

## Compressed textures

A `.ktx2` from Basis Universal's `basisu` is one file for every device (#312): when it is loaded it becomes ASTC, BC7 or ETC2,
whichever the player's GPU samples, and takes a quarter of the memory; on a GPU that samples none of them it becomes RGBA8.

```sh
basisu -ktx2 -linear -mipmap -uastc wall.png      # or without -uastc: ETC1S, smaller and coarser
```

```mojo
def on_asset(mut self, name: String, data: List[UInt8]) raises:
    self.wall = parse_ktx2(data)              # game/ktx2.mojo; asset.wall = assets/wall.ktx2 in the scene

def look(mut self, mut out: Look) raises:
    if self.wall:
        out.set_texture(2, self.wall.take())
```

- The picture is 256 x 256 with all nine levels, as the renderer's texture array needs; another size is refused.
- All textures of a renderer have one format. They stay compressed while every one the game set is a `.ktx2`; one
  `.ltexture` among them makes all of them RGBA8, and the renderer is built again when that changes.
- A `.ktx2` that already holds BC7, ETC2 RGBA or ASTC 4x4 blocks is given to the GPU as it is. Where the device does not sample
  that format the frame ends in an error that names the layer. Other formats, cube maps, arrays and HDR are refused at import.
- Sprite atlases (`.latlas`), the HUD's images and the textures inside a glTF stay RGBA8.

One 256 x 256 picture with its levels (`tests/data/ktx2`), native on one core of a shared cloud machine, 2027-01-02:

| | file | on the GPU (computed) | ready for ASTC | BC7 | ETC2 | RGBA8 |
|---|---:|---:|---:|---:|---:|---:|
| `.ltexture` | 349,548 (gzip 89,512) | 349,524 | | | | no conversion |
| `.ktx2` UASTC | 43,146 | 87,408 | 3.4 ms | 3.5 ms | 5.6 ms | 3.6 ms |
| `.ktx2` ETC1S | 9,624 | 87,408 | 2.6 ms | 2.8 ms | 1.4 ms | 1.5 ms |

The times were not measured in a browser, and no real GPU was measured. A picture of few flat colours gains no download: the
starter pack's four grids are 2.5 KB with gzip and 5.2 KB as `.ktx2`. The converter adds about 60 KB (gzip) to every game's module.

How close the converted picture is to the file, against the official transcoder (v1_60), in dB of PSNR over all levels of the
nine test pictures: UASTC is the official result bit for bit in all four formats (400,000 random blocks and 10 files; ASTC
loses nothing, BC7 49 to 56). ETC1S has RGBA8 and, without alpha, ETC2 bit for bit; its ASTC is between 3.5 below and 2.5 above
the official one on pictures (on a 1 x 300 gradient 61.6 against no loss), its BC7 0.8 to 22 above, and its ETC2 with alpha up to 7
below (54 against 60, 75 against 81).

## Rules

- A setter refuses a wrong value with an error and keeps the old one: a table of the wrong size, a broken texture, NaN, a layer
  that does not exist. An error that leaves `look` or `sound` ends the frame like an error in `step`.
- Lights are not refused: one too many, or one with a number that is not finite, is left out and counted in `Look.dropped`, the
  rest is drawn. No lights at all is a valid frame.
- A post number or `post_user` that is not finite is not used: the last good one stays.
- `play_music` and `play_stream` before the file has arrived wait for it. A name that never arrives stays silent.
- Another sample count, a higher texture layer, or taking back what a renderer cannot forget (atmosphere, environment, LUT,
  exposure, shadow atlas, a cookie, a profile, a texture) builds the renderer again, and everything that lasts is sent again. A
  resize only makes new targets. The engine does not recover from a lost GPU device: the page has to be loaded again.
- Particles move once a game frame: not in photo mode, not while the page is suspended, not for a second picture of one frame.
- `GameMode.reset` (a restart) and an opened bug report begin with an empty `Look` and `SoundOut` whose `fresh` is True. What the
  game changed in the mixer is as it was before, its streams end, and the track that played before the game's own comes back. A
  restart keeps the textures and the photo of the sky, because the files are handed over once.
- `out = Look()` inside `look` is allowed and starts from nothing.
- Nothing here reaches the simulation: `GameMode.hash` is the same with and without it, and native equals wasm64.
- Photo mode uses the game's look. `photo.bloom` and `photo.exposure` come on top of it; the photo's focus and f-number replace
  `out.post.lens_focus` and `lens_fstop` for the photo.
- An opened bug report hands the packed files over again and does what the replayed frames asked of music, levels and looping
  streams; streams that play once are not played again.

## Not covered

- Irradiance probes, the ambient occlusion grid and the renderer's capacities (`RenderCaps` other than `samples`).
- `.music` track lists come from the page's `audio/` directory; `ludens pack` has no such kind yet. The page also starts the
  track `calm` by itself (`?nomusic` stops that).
- Music layers are `.lsound` clips; layers cannot be FLAC or MP3 streams.

## Ember against these hooks

Ember (ludens-playground, `app/ember_host.mojo`, 1094 lines) wrote its own host because of the missing hooks. Read line by
line, not ported: ludens-playground is unchanged.

| lines | what they do | now |
|---|---|---|
| 505-507, 526-532 | MSAA, texture layers, uploads | `set_samples`, `set_texture` in `on_asset` or `look` |
| 508-525, 570-580 | sky, ambient, moon, shadow atlas, LUT, bloom, fog, the moving shadow box, lights, post numbers | `look` |
| 534-556 | the 16 lights that matter most of all in the room | stays in the game: the engine drops the last ones, it does not rank them |
| 100-101 | passes and stages | `ShellPasses`, `ShellPost` |
| 602-611 | the game's particle system in the pass | `out.particles` |
| 654-665 | bus levels, ducking, reverb | `sound` |
| 357-374 | bending peaks under 1 | `set_limiter` (a limiter, not the same curve) |
| 400-448, 453-465 | which track, fades between streams, layers by danger | `play_stream`, `set_stream_gain`, `play_music`, `set_layer`; the fades stay in the game |
| 467-489 | the layered loop from FLAC files | **not possible**: layers are `.lsound` clips |
| 712-790 | loading the atlas, textures, clips and tracks | the shell's pack, `on_asset` for the atlas and the textures |
| 614-652, 667-680, 826-935, 1035-1094 | boot, canvas, capture, clips to cues, input, saves, rumble | the shell had these before #321 |
| 875-880, 894-925, 937-1012 | the bot, room jumps and counters for its checks | console commands and `GameMode.state` |

## Cost

On the CPU, native, a frame (lavapipe; no GPU was measured), measured by `tests/look_native.mojo`:

| part | nothing set | the example (20 lights, every table, 179 particles) |
|---|---|---|
| `LookApplied.apply` | 15 to 16 µs | 63 to 66 µs |
| `GameMode.look` | | 0.4 to 0.6 µs |
| `Look.check_lights` | | 0.4 to 0.5 µs |
| the particles' step | | 1.0 to 1.3 µs |
| `GameMode.sound` | | under 0.1 µs |

The uploads happen once; after the first frame only the light lists that hold a light are sent, 11 KB each. The demo game's module
grew from 10 043 161 to 10 351 061 bytes (3 %).

## Checks

- `test-look`: `tests/look.mojo` (limits, bad values, damaged texture files, a restart) and `tests/look_native.mojo` on lavapipe: each of
  the 20 items changes the picture, an untouched `Look` gives the renderer's own bytes, what is taken back leaves nothing behind.
- `test-sound-out`: `tests/sound_out.mojo`, samples of the mixer.
- `test-look-web`: the example in headless Chrome through the whole shell: picture, photo mode, restart, an opened report, a
  suspended page, music, layers, ducking, reverb; the game's hash there is the native one. It leaves out four items in turn;
  `LOOK_ALL=1` leaves out every one (about 5 minutes more) and is not run by CI.
