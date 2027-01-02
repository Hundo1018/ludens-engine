"""How a game's scene is lit and finished: lights, sky, shadows, post-processing, textures and particles (#321).

The host keeps one `Look` and calls `GameMode.look(out)` once per drawn frame; what the game writes into it is applied to
the renderer the frame is drawn with (app/look_apply.mojo), the photo mode's too. A game never holds the renderer.

    def look(mut self, mut out: Look) raises:
        if out.fresh:                                    # the first frame, and after a restart; these stay until changed
            out.set_sun(DirLight(v3(0.3, 0.8, 0.5), v3(1, 0.9, 0.8), 3.0))
            out.set_atmosphere(Atmosphere(top, horizon, fog_density=0.004))
            out.set_environment(sky_environment(top, horizon, ground))
            out.post.bloom_intensity = 1.1
        out.shadow_box(self.player, 26.0, 44.0)          # follows the player
        for t in self.torches:
            out.points.append(PointLight(t, 9.0, v3(1, 0.6, 0.3), 2.0))   # lights are listed again every frame

What lasts:
- `points`, `spots`, `dirs`, `areas` and `particles_dt` are empty (0) at the start of every frame.
- everything else keeps its value until the game changes it, through a resize, a renderer built again and photo mode.
- a restart (`GameMode.reset`) or an opened bug report begins with an empty `Look` whose `fresh` is True; only the textures
  and the environment photo stay after a restart, because the files they came from are handed over once. `fresh` is what a game asks before it sets
  what lasts.
- a game that never writes to it is drawn exactly as without it.

What is refused: a setter raises for a value that no renderer can draw (a wrong LUT size, a texture level of the wrong
length, a negative fog density), and then keeps what it had. The lights come from the simulation, so a bad one does not
stop the game: a light that is not finite, has no range, names a cookie or profile that was not set, or is past the renderer's limit (16 point, 8 spot, 4 directional,
4 area lights; the first ones in the list are kept) is left out and counted in `dropped`.

Which passes and stages draw all this is the build's choice (`ShellPasses`, `ShellPost`, docs/game-look.md): shadows need a
`ShadowPass` (without one the lights shine without shadows), particles a `ParticlePass`, bloom a `Bloom` stage, the LUT a `Grade` stage."""
from std.math import isfinite
from app.lights import (
    AreaLight, DirLight, Environment, MAX_AREA_LIGHTS, MAX_CASCADES, MAX_DIR_LIGHTS, MAX_POINT_LIGHTS, MAX_SPOT_LIGHTS,
    PointLight, SpotLight,
)
from app.photometry import Exposure, IesProfile, LightUnit, MAX_IES_PROFILES
from game.env_map import EnvMap, env_levels
from game.ktx2 import Ktx2, TextureFormat
from game.particles import ParticleSystem
from geometry.vec import Real, Vec3

comptime LOOK_PARTICLES = 131072  # live particles at once, app/particle_pass.mojo PARTICLE_CAP
comptime LOOK_TEXTURE_LAYERS = 64  # the most texture layers a game can ask for: 64 x 349524 B = 22 MB of GPU memory
comptime LOOK_COOKIES = 8  # app/render_res.mojo MAX_COOKIES
comptime TEXTURE_LEVELS = 9  # 256 x 256 down to 1 x 1, RGBA8 (app/textures.mojo)


struct Atmosphere(Copyable, ImplicitlyCopyable, Movable):
    """The sky's two colours (sRGB, as a DrawItem's), fog toward the horizon colour, and the tone mapping."""

    var top: Vec3
    var horizon: Vec3
    var fog_density: Float32  # per metre; 0 draws no fog
    var exposure: Float32  # of the linear workflow
    var linear: Bool  # light in linear space with ACES tone mapping
    var curve: Float32  # the sky's gradient: below 1 the colour leaves the horizon sooner

    def __init__(
        out self, top: Vec3, horizon: Vec3, fog_density: Float32 = 0.0, exposure: Float32 = 1.0, linear: Bool = True,
        curve: Float32 = 0.5,
    ):
        self.top = top
        self.horizon = horizon
        self.fog_density = fog_density
        self.exposure = exposure
        self.linear = linear
        self.curve = curve


@fieldwise_init
struct ShadowBox(Copyable, ImplicitlyCopyable, Movable):
    """The sun's shadow in one box: `2 * half_extent` metres across around `centre`, seen from `depth` metres sunward."""

    var centre: Vec3
    var half_extent: Float64
    var depth: Float64


@fieldwise_init
struct Cascades(Copyable, Equatable, ImplicitlyCopyable, Movable):
    """The sun's shadow in 1 to 4 maps along the view (RenderResources.set_sun_cascades says what each number does)."""

    var count: Int
    var distance: Float64
    var split_lambda: Float64
    var blend: Float64
    var reach: Float64
    var resolution: Int


struct SunShadow(Copyable, ImplicitlyCopyable, Movable):
    """Which shadow the sun casts: none, `box` or `cascades`."""

    var box: Optional[ShadowBox]
    var cascades: Optional[Cascades]

    def __init__(out self):
        self.box = None
        self.cascades = None


struct PostLook(Copyable, ImplicitlyCopyable, Movable):
    """The numbers the post-processing stages read. Each is the renderer's field of the same name (app/render3d.mojo says
    what it does) and starts at the renderer's own value; a number whose stage is not in the build does nothing."""

    var bloom_threshold: Float32
    var bloom_intensity: Float32
    var lut_amount: Float32
    var fxaa_strength: Float32
    var vol_density: Float32
    var vol_anisotropy: Float32
    var vol_falloff: Float32
    var vol_base: Float32
    var vol_albedo: Float32
    var vol_far: Float32
    var vol_ambient: Float32
    var vol_sun_scale: Float32
    var cloud_coverage: Float32
    var cloud_base: Float32
    var cloud_top: Float32
    var cloud_density: Float32
    var cloud_scale: Float32
    var cloud_wind: SIMD[DType.float32, 2]
    var cloud_far: Float32
    var lens_focus: Float32
    var lens_fstop: Float32
    var lens_sensor: Float32
    var lens_max_coc: Float32
    var shutter: Float32
    var exposure_ev: Float32
    var bokeh_blades: Int
    var bokeh_rotation: Float32
    var bokeh_roundness: Float32
    var bokeh_squeeze: Float32
    var bokeh_gain: Float32
    var bokeh_threshold: Float32
    var streak_intensity: Float32
    var streak_threshold: Float32
    var streak_length: Float32
    var streak_tint: Vec3
    var ao_radius: Float32
    var ao_intensity: Float32
    var ao_temporal: Float32
    var ssr_intensity: Float32
    var ssr_max_distance: Float32
    var ssr_thickness: Float32
    var ssr_max_roughness: Float32
    var time: Float32  # seconds, for the stages that move (clouds, grain): the renderer's `post_time`

    def __init__(out self):
        self.bloom_threshold = 0.8
        self.bloom_intensity = 0.6
        self.lut_amount = 1.0
        self.fxaa_strength = 1.0
        self.vol_density = 0.0
        self.vol_anisotropy = 0.6
        self.vol_falloff = 0.0
        self.vol_base = 0.0
        self.vol_albedo = 0.9
        self.vol_far = 64.0
        self.vol_ambient = 0.3
        self.vol_sun_scale = 1.0
        self.cloud_coverage = 0.0
        self.cloud_base = 1500.0
        self.cloud_top = 3500.0
        self.cloud_density = 0.004
        self.cloud_scale = 4000.0
        self.cloud_wind = SIMD[DType.float32, 2](0.0, 0.0)
        self.cloud_far = 40000.0
        self.lens_focus = 5.0
        self.lens_fstop = 0.0
        self.lens_sensor = 0.024
        self.lens_max_coc = 24.0
        self.shutter = 0.0
        self.exposure_ev = 0.0
        self.bokeh_blades = 0
        self.bokeh_rotation = 0.0
        self.bokeh_roundness = 0.0
        self.bokeh_squeeze = 1.0
        self.bokeh_gain = 0.0
        self.bokeh_threshold = 0.8
        self.streak_intensity = 0.0
        self.streak_threshold = 0.85
        self.streak_length = 1.0
        self.streak_tint = Vec3(Real(0.45), Real(0.6), Real(1.0), Real(0.0))
        self.ao_radius = 0.5
        self.ao_intensity = 0.0
        self.ao_temporal = 0.0
        self.ssr_intensity = 0.0
        self.ssr_max_distance = 20.0
        self.ssr_thickness = 0.3
        self.ssr_max_roughness = 0.6
        self.time = 0.0


struct TextureLayer(Copyable, Movable):
    var layer: Int
    var levels: List[List[UInt8]]  # RGBA8; empty when `packed` holds the picture
    var packed: Optional[Ktx2]
    var rev: Int

    def __init__(out self, layer: Int, var levels: List[List[UInt8]], rev: Int):
        self.layer = layer
        self.levels = levels^
        self.packed = None
        self.rev = rev

    def __init__(out self, layer: Int, var packed: Ktx2, rev: Int):
        self.layer = layer
        self.levels = List[List[UInt8]]()
        self.packed = packed^
        self.rev = rev

    def levels_as(self, format: TextureFormat) raises -> List[List[UInt8]]:
        """The nine levels in the format the renderer's array has (`Look.texture_format`)."""
        if self.packed:
            return self.packed.value().levels_as(format)
        return self.levels.copy()


struct CookieLayer(Copyable, Movable):
    var layer: Int
    var rgba: List[UInt8]
    var rev: Int

    def __init__(out self, layer: Int, var rgba: List[UInt8], rev: Int):
        self.layer = layer
        self.rgba = rgba^
        self.rev = rev


struct IesSlot(Copyable, Movable):
    var slot: Int
    var profile: IesProfile
    var rev: Int

    def __init__(out self, slot: Int, var profile: IesProfile, rev: Int):
        self.slot = slot
        self.profile = profile^
        self.rev = rev


struct ContactShadow(Copyable, Equatable, ImplicitlyCopyable, Movable):
    """RenderResources.set_contact_shadows: how far a ray goes (m), its steps, how thick a surface is (m), 0 .. 1."""

    var distance: Float64
    var steps: Int
    var thickness: Float64
    var strength: Float64

    def __init__(out self, distance: Float64 = 0.6, steps: Int = 16, thickness: Float64 = 0.3, strength: Float64 = 1.0):
        self.distance = distance
        self.steps = steps
        self.thickness = thickness
        self.strength = strength


def _fin(v: Vec3) -> Bool:
    return isfinite(v[0]) and isfinite(v[1]) and isfinite(v[2])


def _dir(v: Vec3) -> Bool:
    """Finite and long enough to be a direction."""
    var n = Float64(v[0]) * Float64(v[0]) + Float64(v[1]) * Float64(v[1]) + Float64(v[2]) * Float64(v[2])
    return isfinite(n) and n > 1e-12


def _light(color: Vec3, intensity: Float32, kelvin: Float32) -> Bool:
    return _fin(color) and isfinite(intensity) and intensity >= 0 and (kelvin == 0 or (kelvin >= 1667 and kelvin <= 25000))


def _far(range: Float32) -> Bool:
    return isfinite(range) and range > 0


def _lamp_unit(u: LightUnit) -> Bool:
    return u == LightUnit.relative or u == LightUnit.candela or u == LightUnit.lumen


def _twice(px: List[UInt8], side: Int) raises -> List[UInt8]:
    """A `side` x `side` RGBA8 picture with every texel repeated twice each way."""
    if len(px) != side * side * 4:
        raise Error("look: a texture's first level of " + String(side) + " x " + String(side) + " has " + String(side * side * 4) + " bytes, got " + String(len(px)))
    var out = List[UInt8](capacity=len(px) * 4)
    for y in range(side * 2):
        for x in range(side * 2):
            var at = ((y // 2) * side + x // 2) * 4
            for c in range(4):
                out.append(px[at + c])
    return out^


struct Look(Movable):
    # listed again every frame
    var points: List[PointLight]
    var spots: List[SpotLight]
    var dirs: List[DirLight]
    var areas: List[AreaLight]
    var particles_dt: Float64  # seconds to advance `particles` before this frame is drawn; 0 holds them still
    # kept until changed
    var post: PostLook
    var post_user: Optional[SIMD[DType.float32, 4]]  # the four numbers of the game's own stage (Frame.user); None: the accessibility stages' numbers
    var particles: ParticleSystem  # the game adds the emitters, moves them and calls `burst`
    # set through the methods below
    var samples: Int
    var sun: Optional[DirLight]
    var sun_rev: Int
    var atmosphere: Optional[Atmosphere]
    var environment: Optional[Environment]
    var environment_rev: Int
    var env_map: Optional[EnvMap]  # the photo `environment` came from (set_env_map); None: colours only
    var shadow: SunShadow
    var shadow_atlas: Int  # texels across; 0: the renderer's own
    var lut: List[UInt8]
    var lut_size: Int
    var lut_rev: Int
    var textures: List[TextureLayer]
    var contact: Optional[ContactShadow]  # the sun's short shadows from the frame's depth; None: off
    var camera_exposure: Optional[Exposure]  # what lights in photometric units are seen through; None: the renderer's own
    var cookies: List[CookieLayer]  # pictures that `cookie` of a spot, directional light or the sun names
    var ies: List[IesSlot]  # profiles that `ies` of a point or spot light names
    var fresh: Bool  # True in the first `look` of an empty Look: set here what lasts
    var rev: Int  # the last revision given out
    var dropped: Int  # lights left out of the latest frame (`check_lights`)

    def __init__(out self):
        self.contact = None
        self.camera_exposure = None
        self.cookies = List[CookieLayer]()
        self.ies = List[IesSlot]()
        self.points = List[PointLight]()
        self.spots = List[SpotLight]()
        self.dirs = List[DirLight]()
        self.areas = List[AreaLight]()
        self.particles_dt = 0.0
        self.post = PostLook()
        self.post_user = None
        self.particles = ParticleSystem(LOOK_PARTICLES)
        self.samples = 1
        self.sun = None
        self.sun_rev = 0
        self.atmosphere = None
        self.environment = None
        self.environment_rev = 0
        self.env_map = None
        self.shadow = SunShadow()
        self.shadow_atlas = 0
        self.lut = List[UInt8]()
        self.lut_size = 0
        self.lut_rev = 0
        self.textures = List[TextureLayer]()
        self.fresh = True
        self.rev = 0
        self.dropped = 0

    def begin_frame(mut self):
        self.points.clear()
        self.spots.clear()
        self.dirs.clear()
        self.areas.clear()
        self.particles_dt = 0.0
        self.dropped = 0

    def restart(mut self):
        """The game starts over: as a new `Look`, but for the textures and the environment photo."""
        var next = Look()
        next.rev = self.rev
        swap(next.textures, self.textures)
        if self.env_map:
            swap(next.env_map, self.env_map)
            swap(next.environment, self.environment)
            next.environment_rev = self.environment_rev
        self = next^

    def after(mut self, rev: Int):
        """This Look was made inside `GameMode.look` (`out = Look()`), after one that had given out `rev` revisions: its own come
        after those, so that a renderer sees them as new."""
        self.rev += rev
        self.sun_rev += rev
        self.environment_rev += rev
        self.lut_rev += rev
        for i in range(len(self.textures)):
            self.textures[i].rev += rev
        for i in range(len(self.cookies)):
            self.cookies[i].rev += rev
        for i in range(len(self.ies)):
            self.ies[i].rev += rev

    def _next(mut self) -> Int:
        self.rev += 1
        return self.rev

    # ---- sky and sun ---------------------------------------------------------------------------------------------

    def set_sun(mut self, sun: DirLight) raises:
        """The sun: direction toward it, colour, intensity, and a DirLight's other numbers but its shadow fields
        (`shadow_box` / `shadow_cascades` are the sun's shadow)."""
        if not self._has_cookie(sun.cookie) or not (sun.units == LightUnit.relative or sun.units == LightUnit.lux):
            raise Error("look: the sun's cookie must be set first, and its units are relative or lux")
        if not _dir(sun.dir) or not _light(sun.color, sun.intensity, sun.kelvin) or not _far(sun.cookie_size):
            raise Error("look: the sun needs a direction, a finite colour, intensity >= 0 and cookie_size > 0")
        self.sun = sun
        self.sun_rev = self._next()

    def set_atmosphere(mut self, a: Atmosphere) raises:
        if not _fin(a.top) or not _fin(a.horizon) or not isfinite(a.fog_density) or a.fog_density < 0:
            raise Error("look: the atmosphere needs finite colours and a fog density >= 0")
        if not _far(a.exposure) or not _far(a.curve):
            raise Error("look: the atmosphere's exposure and curve must be > 0")
        self.atmosphere = a

    def set_environment(mut self, var env: Environment) raises:
        """The ambient light and what smooth surfaces reflect (app/lights.mojo sky_environment, equirect_environment).
        Uploaded when set, so set it when it changes, not every frame."""
        if len(env.sh) != 27:
            raise Error("look: an environment has 27 spherical-harmonic floats, got " + String(len(env.sh)))
        for x in env.sh:
            if not isfinite(x):
                raise Error("look: an environment's numbers must be finite")
        if not _fin(env.top) or not _fin(env.horizon) or not _fin(env.ground):
            raise Error("look: an environment's colours must be finite")
        self.environment = env^
        self.env_map = None
        self.environment_rev = self._next()

    def set_env_map(mut self, var map: EnvMap) raises:
        """A photo of the surroundings (game/env_map.mojo `parse_lenv` of what `ludens import` makes from a `.hdr`): the sky behind
        MAT_SKY items, the ambient light, and what smooth and rough surfaces reflect. It needs the linear workflow
        (`set_atmosphere`, whose `exposure` is the photo's too) to be more than a picture cut at white. Replaces
        `set_environment` and is replaced by it; a restart keeps it, as the textures."""
        if len(map.levels) != env_levels(map.size):
            raise Error("look: an environment map of " + String(map.size) + " texels has " + String(env_levels(map.size)) + " levels, got " + String(len(map.levels)))
        for m in range(len(map.levels)):
            if len(map.levels[m]) != 24 * (map.size >> m) * (map.size >> m):
                raise Error("look: level " + String(m) + " of the environment map has " + String(len(map.levels[m])) + " bytes")
        self.set_environment(map.env.copy())
        self.env_map = map^

    # ---- shadows ---------------------------------------------------------------------------------------------------

    def shadow_box(mut self, centre: Vec3, half_extent: Float64, depth: Float64) raises:
        """The sun's shadow in one box around `centre` (ShadowBox); replaces cascades."""
        if not _fin(centre) or not isfinite(half_extent) or half_extent <= 0 or not isfinite(depth) or depth <= 0:
            raise Error("look: a shadow box needs a finite centre, half_extent > 0 and depth > 0")
        self.shadow.box = ShadowBox(centre, half_extent, depth)
        self.shadow.cascades = None

    def shadow_cascades(
        mut self, count: Int = 4, distance: Float64 = 100.0, split_lambda: Float64 = 0.75, blend: Float64 = 0.1,
        reach: Float64 = 50.0, resolution: Int = 1024,
    ) raises:
        """The sun's shadow in cascades along the view (RenderResources.set_sun_cascades); replaces a box."""
        if count < 1 or count > MAX_CASCADES:
            raise Error("look: the sun has 1 .. " + String(MAX_CASCADES) + " cascades")
        if not (isfinite(distance) and distance > 0 and split_lambda >= 0 and split_lambda <= 1 and blend >= 0 and blend < 0.5):
            raise Error("look: cascades need distance > 0, 0 <= split_lambda <= 1 and 0 <= blend < 0.5")
        if not (isfinite(reach) and reach >= 0) or resolution < 256 or resolution > 4096 or resolution & (resolution - 1) != 0:
            raise Error("look: cascades need reach >= 0 and a resolution that is a power of two from 256 to 4096")
        self.shadow.cascades = Cascades(count, distance, split_lambda, blend, reach, resolution)
        self.shadow.box = None

    def no_sun_shadow(mut self):
        self.shadow = SunShadow()

    def set_shadow_atlas(mut self, size: Int) raises:
        """The local lights' shadow atlas, texels across: a power of two, 1024 .. 8192 (2048 without this)."""
        if size < 1024 or size > 8192 or size & (size - 1) != 0:
            raise Error("look: the shadow atlas is a power of two from 1024 to 8192 texels")
        self.shadow_atlas = size

    def set_contact_shadow(mut self, c: Optional[ContactShadow]) raises:
        """The sun's shadow over the first `distance` metres from the frame's own depth, for the gap a shadow map leaves under
        small things; None turns it off. Needs a ShadowPass."""
        if c:
            var v = c.value()
            if not (isfinite(v.distance) and v.distance > 0 and isfinite(v.thickness) and v.thickness > 0) or v.steps < 1 or v.steps > 64:
                raise Error("look: contact shadows need distance > 0, thickness > 0 and 1 .. 64 steps")
            if not (v.strength >= 0 and v.strength <= 1):
                raise Error("look: a contact shadow's strength is 0 .. 1")
        self.contact = c

    # ---- pictures --------------------------------------------------------------------------------------------------

    def set_lut(mut self, size: Int, var rgba: List[UInt8]) raises:
        """The colour-grading table (`size` ^ 3 RGBA8 texels as a strip, SceneRendererOf.set_lut), for a `Grade` stage."""
        if size < 2 or size > 64:
            raise Error("look: the LUT's size is 2 .. 64, got " + String(size))
        if len(rgba) != size * size * size * 4:
            raise Error("look: a LUT of size " + String(size) + " has " + String(size * size * size * 4) + " bytes, got " + String(len(rgba)))
        self.lut = rgba^
        self.lut_size = size
        self.lut_rev = self._next()

    def set_samples(mut self, samples: Int) raises:
        """1, or 4 for multisampled edges (MSAA). A change builds the renderer again, so set it before the first frame."""
        if samples != 1 and samples != 4:
            raise Error("look: 1 or 4 samples, got " + String(samples))
        self.samples = samples

    def set_cookie(mut self, layer: Int, var rgba: List[UInt8]) raises:
        """The picture (256 x 256 RGBA8, sRGB) a light with `cookie` = `layer` (0 .. 7) shines through."""
        if layer < 0 or layer >= LOOK_COOKIES:
            raise Error("look: a cookie layer is 0 .. " + String(LOOK_COOKIES - 1) + ", got " + String(layer))
        if len(rgba) != 256 * 256 * 4:
            raise Error("look: a cookie has 262144 bytes, got " + String(len(rgba)))
        var rev = self._next()
        for i in range(len(self.cookies)):
            if self.cookies[i].layer == layer:
                self.cookies[i] = CookieLayer(layer, rgba^, rev)
                return
        self.cookies.append(CookieLayer(layer, rgba^, rev))

    def set_ies(mut self, slot: Int, var profile: IesProfile) raises:
        """The lamp profile (app/photometry.mojo) a light with `ies` = `slot` (0 .. 7) has."""
        if slot < 0 or slot >= MAX_IES_PROFILES:
            raise Error("look: an IES slot is 0 .. " + String(MAX_IES_PROFILES - 1) + ", got " + String(slot))
        if not (profile.peak() > 0.0):
            raise Error("look: an IES profile that sends no light")
        var rev = self._next()
        for i in range(len(self.ies)):
            if self.ies[i].slot == slot:
                self.ies[i] = IesSlot(slot, profile^, rev)
                return
        self.ies.append(IesSlot(slot, profile^, rev))

    def set_exposure(mut self, e: Exposure) raises:
        """The camera exposure that lights in photometric units (candela, lumen, lux, nit) are seen through."""
        e.check()
        self.camera_exposure = e

    def set_texture(mut self, layer: Int, var levels: List[List[UInt8]]) raises:
        """The picture a textured item with `DrawItem.layer` = `layer` is drawn with: nine RGBA8 levels, 256 x 256 down to 1 x 1, or
        the shorter chain of a smaller square picture (128 x 128 in eight, as the starter pack's), whose texels are repeated
        (app/assets.mojo parse_ltexture reads a `.ltexture`, app/textures.mojo box_levels makes them from the first). Layer 0
        is white and cannot be replaced. The renderer is built with as many layers as the highest one set: set the
        highest layer first, or all before the first frame, since a higher one later builds it again."""
        if layer < 1 or layer >= LOOK_TEXTURE_LAYERS:
            raise Error("look: a texture layer is 1 .. " + String(LOOK_TEXTURE_LAYERS - 1) + ", got " + String(layer))
        if len(levels) < 1 or len(levels) > TEXTURE_LEVELS:
            raise Error("look: a texture has at most nine levels (256 x 256), got " + String(len(levels)))
        while len(levels) < TEXTURE_LEVELS:
            levels.insert(0, _twice(levels[0], 256 >> (TEXTURE_LEVELS - len(levels))))
        for k in range(TEXTURE_LEVELS):
            var s = 256 >> k
            if len(levels[k]) != s * s * 4:
                raise Error("look: texture level " + String(k) + " has " + String(s * s * 4) + " bytes, got " + String(len(levels[k])))
        self._put_texture(TextureLayer(layer, levels^, self._next()))

    def set_texture(mut self, layer: Int, var packed: Ktx2) raises:
        """The same for a `.ktx2` file (game/ktx2.mojo parse_ktx2): 256 x 256 with all nine levels (`basisu -ktx2 -uastc -mipmap`).
        While every texture of the look is one, they stay compressed on the GPU, in a quarter of the memory, where the device
        can (ASTC, BC7 or ETC2, whichever it samples); beside an RGBA8 texture, or on a device that samples none, they become
        RGBA8."""
        if layer < 1 or layer >= LOOK_TEXTURE_LAYERS:
            raise Error("look: a texture layer is 1 .. " + String(LOOK_TEXTURE_LAYERS - 1) + ", got " + String(layer))
        if packed.width != 256 or packed.height != 256 or packed.level_count() != TEXTURE_LEVELS:
            raise Error("look: a .ktx2 texture is 256 x 256 with nine levels (basisu -mipmap), got " + String(packed.width) + " x "
                        + String(packed.height) + " with " + String(packed.level_count()))
        self._put_texture(TextureLayer(layer, packed^, self._next()))

    def _put_texture(mut self, var t: TextureLayer):
        for i in range(len(self.textures)):
            if self.textures[i].layer == t.layer:
                self.textures[i] = t^
                return
        self.textures.append(t^)

    def texture_format(self, offers: TextureFormat) raises -> TextureFormat:
        """What the renderer's texture array is made in on a device that samples `offers` compressed (`rgba8`: none)."""
        var keep = offers != TextureFormat.rgba8 and len(self.textures) > 0
        for t in self.textures:
            keep = keep and Bool(t.packed) and t.packed.value().gives(offers)
        if keep:
            return offers
        for t in self.textures:
            if t.packed and not t.packed.value().converts():
                raise Error("look: texture layer " + String(t.layer) + " holds " + t.packed.value().format.word()
                            + " blocks, which this device or the other textures do not allow; a UASTC or ETC1S .ktx2 works everywhere")
        return TextureFormat.rgba8

    def texture_layers(self) -> Int:
        """The layers the renderer needs: two of its own, or up to the highest one set."""
        var n = 2
        for t in self.textures:
            n = max(n, t.layer + 1)
        return n

    # ---- lights ----------------------------------------------------------------------------------------------------

    def _has_cookie(self, layer: Int) -> Bool:
        if layer == -1:
            return True
        for c in self.cookies:
            if c.layer == layer:
                return True
        return False

    def _has_ies(self, slot: Int) -> Bool:
        if slot == -1:
            return True
        for p in self.ies:
            if p.slot == slot:
                return True
        return False

    def check_lights(mut self):
        """Leave out the lights that cannot be drawn and those past the limits, keeping the order; `dropped` counts them."""
        var points = List[PointLight]()
        for l in self.points:
            if not _lamp_unit(l.units) or not self._has_ies(l.ies):
                continue
            if len(points) < MAX_POINT_LIGHTS and _fin(l.pos) and _far(l.range) and _light(l.color, l.intensity, l.kelvin) and _dir(l.axis) and isfinite(l.spin):
                points.append(l)
        var spots = List[SpotLight]()
        for l in self.spots:
            if not _lamp_unit(l.units) or not self._has_ies(l.ies) or not self._has_cookie(l.cookie):
                continue
            var cone = l.inner >= 0 and l.outer > l.inner and l.outer < 1.5
            if len(spots) < MAX_SPOT_LIGHTS and cone and _fin(l.pos) and _dir(l.dir) and isfinite(l.spin) and _far(l.range) and _light(l.color, l.intensity, l.kelvin):
                spots.append(l)
        var dirs = List[DirLight]()
        for l in self.dirs:
            if not (l.units == LightUnit.relative or l.units == LightUnit.lux) or not self._has_cookie(l.cookie):
                continue
            var box = _fin(l.centre) and _far(l.half_extent) and _far(l.depth) and isfinite(l.cookie_u) and isfinite(l.cookie_v)
            if len(dirs) < MAX_DIR_LIGHTS and box and _dir(l.dir) and _far(l.cookie_size) and _light(l.color, l.intensity, l.kelvin):
                dirs.append(l)
        var areas = List[AreaLight]()
        for l in self.areas:
            if not (l.units == LightUnit.relative or l.units == LightUnit.nit or l.units == LightUnit.lumen):
                continue
            if len(areas) < MAX_AREA_LIGHTS and _fin(l.pos) and _dir(l.ex) and _dir(l.ey) and l.shadow_range > 0.1 and isfinite(l.shadow_range) and _light(l.color, l.intensity, l.kelvin):
                areas.append(l)
        self.dropped = len(self.points) + len(self.spots) + len(self.dirs) + len(self.areas)
        self.dropped -= len(points) + len(spots) + len(dirs) + len(areas)
        self.points = points^
        self.spots = spots^
        self.dirs = dirs^
        self.areas = areas^
