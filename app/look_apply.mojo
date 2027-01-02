"""A game's `Look` (game/look.mojo) onto a renderer (#321). One `LookApplied` belongs to one renderer and remembers what that
renderer already holds, so a table or a texture is uploaded when it changed or when the renderer is new, and a game that
never touches its `Look` causes no upload at all."""
from wgpu.device import Device
from std.math import isfinite
from app.lights import AreaLight, DirLight, PointLight, SpotLight, sun_shadow_vp
from app.post import PostEffect
from app.render3d import SceneRendererOf
from app.render_pass import AuxTarget, RenderPass
from app.render_res import RenderCaps
from game.look import Cascades, ContactShadow, Look, PostLook
from geometry.vec import Real, Vec3
from game.camera_view import View
from game.ktx2 import TextureFormat


def look_caps(look: Look) -> RenderCaps:
    var caps = RenderCaps.default()
    caps.samples = look.samples
    return caps


def look_fits[P: RenderPass, F: PostEffect, A: AuxTarget](r: SceneRendererOf[P, F, A], look: Look, held: LookApplied, offers: TextureFormat = TextureFormat.rgba8) raises -> Bool:
    """False: the renderer was built with fewer texture layers or another sample count or texture format (`offers`: the
    compressed one the device samples), or holds something the look no longer has and that only a new renderer is without (a sky, a
    LUT). It must be built again."""
    if r.samples != look.samples or Int(r.textures.layers) < look.texture_layers() or r.textures.format != look.texture_format(offers):
        return False
    return not (
        (held.atmosphere and not look.atmosphere) or (held.environment and not look.environment) or (held.lut and look.lut_size == 0)
        or (held.exposure and not look.camera_exposure) or (held.atlas > 0 and look.shadow_atlas == 0)
        or held.textures > len(look.textures) or held.cookies > len(look.cookies) or held.ies > len(look.ies)
    )


struct LookApplied(Movable):
    var rev: Int  # the newest revision already uploaded
    var lit: Bool  # the renderer holds local lights
    var sun: Bool  # the renderer holds the look's sun
    var shadow: Bool
    var cascades: Optional[Cascades]
    var contact: Optional[ContactShadow]
    var atlas: Int
    var atmosphere: Bool
    var environment: Bool
    var lut: Bool
    var exposure: Bool
    var textures: Int
    var cookies: Int
    var ies: Int
    var told: Bool  # that a shadow was asked for and no pass draws one
    var uploads: Int  # tables, textures and light lists sent, for the tests

    def __init__(out self):
        self.rev = 0
        self.lit = False
        self.sun = False
        self.shadow = False
        self.cascades = None
        self.contact = None
        self.atlas = 0
        self.atmosphere = False
        self.environment = False
        self.lut = False
        self.exposure = False
        self.textures = 0
        self.cookies = 0
        self.ies = 0
        self.told = False
        self.uploads = 0

    def apply[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, mut r: SceneRendererOf[P, F, A], device: Device, look: Look,
    ) raises:
        """Before the frame's draw. Not the four `post_user` numbers and not the particles: the host has a say in both."""
        apply_post(r, look.post)
        if look.camera_exposure:
            self.exposure = True
            r.set_exposure(device, look.camera_exposure.value())
        if look.rev > self.rev:
            for t in look.textures:
                if t.rev > self.rev:
                    r.textures.load_layer(device, UInt32(t.layer), t.levels_as(r.textures.format))
                    self.uploads += 1
            for c in look.cookies:
                if c.rev > self.rev:
                    r.set_cookie(device, c.layer, c.rgba)
                    self.uploads += 1
            for p in look.ies:
                if p.rev > self.rev:
                    r.set_ies(device, p.slot, p.profile)
                    self.uploads += 1
            if look.environment and look.environment_rev > self.rev:
                if look.env_map:
                    r.set_env_map(device, look.env_map.value())
                else:
                    r.set_environment(device, look.environment.value())
                self.uploads += 1
            if look.lut_size > 0 and look.lut_rev > self.rev:
                r.set_lut(device, look.lut_size, look.lut)
                self.uploads += 1
            if look.sun and look.sun_rev > self.rev:
                r.set_sun_light(device, look.sun.value())
                self.sun = True
                self.uploads += 1
            self.rev = look.rev
            self.textures = len(look.textures)
            self.cookies = len(look.cookies)
            self.ies = len(look.ies)
            self.environment = Bool(look.environment)
            self.lut = look.lut_size > 0
        if self.sun and not look.sun:
            r.res.reset_sun(device)
            self.sun = False
        if look.atmosphere:
            self.atmosphere = True
            var a = look.atmosphere.value()
            r.set_atmosphere(device, a.top, a.horizon, a.fog_density, a.exposure, a.fog_density > 0, a.linear, a.curve)
        if look.shadow_atlas > 0 and look.shadow_atlas != self.atlas:
            r.set_shadow_atlas(device, look.shadow_atlas)
            self.atlas = look.shadow_atlas
        comptime if P.SHADOW:
            self._lights(r, device, look.points, look.spots, look.dirs, look.areas)
            self._shadow(r, device, look)
        else:
            self._no_shadow(r, device, look)

    def _no_shadow[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, mut r: SceneRendererOf[P, F, A], device: Device, look: Look,
    ) raises:
        """No pass of `P` draws the shadow maps: the lights shine without them (a map nobody drew would put everything in shadow)."""
        var asked = Bool(look.contact) or Bool(look.shadow.box) or Bool(look.shadow.cascades)
        var points = look.points.copy()
        for i in range(len(points)):
            asked = asked or points[i].shadow
            points[i].shadow = False
        var spots = look.spots.copy()
        for i in range(len(spots)):
            asked = asked or spots[i].shadow
            spots[i].shadow = False
        var dirs = look.dirs.copy()
        for i in range(len(dirs)):
            asked = asked or dirs[i].shadow
            dirs[i].shadow = False
        var areas = look.areas.copy()
        for i in range(len(areas)):
            asked = asked or areas[i].shadow
            areas[i].shadow = False
        self._lights(r, device, points, spots, dirs, areas)
        if asked and not self.told:
            self.told = True
            print("look: a shadow is asked for, but ShellPasses has no ShadowPass: drawn without shadows (docs/game-look.md)")

    def _lights[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, mut r: SceneRendererOf[P, F, A], device: Device,
        points: List[PointLight], spots: List[SpotLight], dirs: List[DirLight], areas: List[AreaLight],
    ) raises:
        """Each list only when it holds a light or the renderer's still does: four lists are four uploads of 11 KB."""
        if len(points) + len(r.res.points) > 0:
            r.set_lights(device, points)
            self.uploads += 1
        if len(spots) + len(r.res.spots) > 0:
            r.set_spot_lights(device, spots)
            self.uploads += 1
        if len(dirs) + len(r.res.dirs) > 0:
            r.set_dir_lights(device, dirs)
            self.uploads += 1
        if len(areas) + len(r.res.areas) > 0:
            r.set_area_lights(device, areas)
            self.uploads += 1

    def _shadow[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, mut r: SceneRendererOf[P, F, A], device: Device, look: Look,
    ) raises:
        if look.contact != self.contact:
            var c = look.contact.value() if look.contact else ContactShadow()
            r.set_contact_shadows(device, Bool(look.contact), c.distance, c.steps, c.thickness, c.strength)
            self.contact = look.contact
        if look.shadow.cascades:
            if look.shadow.cascades != self.cascades:
                var c = look.shadow.cascades.value()
                r.set_sun_cascades(device, c.count, c.distance, c.split_lambda, c.blend, c.reach, c.resolution)
                self.cascades = c
                self.shadow = True
        elif look.shadow.box:
            var b = look.shadow.box.value()
            var to_sun = look.sun.value().dir if look.sun else Vec3(Real(0.4), Real(1.0), Real(0.6), Real(0.0))
            r.set_shadow(device, sun_shadow_vp(to_sun, b.centre, b.half_extent, b.depth), True)
            self.cascades = None
            self.shadow = True
        elif self.shadow:
            r.set_shadow(device, List[Float32](length=16, fill=0.0), False)
            self.cascades = None
            self.shadow = False


def _take(mut to: Float32, v: Float32):
    if isfinite(v):
        to = v


def _take(mut to: SIMD[DType.float32, 2], v: SIMD[DType.float32, 2]):
    if isfinite(v[0]) and isfinite(v[1]):
        to = v


def _take(mut to: Vec3, v: Vec3):
    if isfinite(v[0]) and isfinite(v[1]) and isfinite(v[2]):
        to = v


def apply_post[P: RenderPass, F: PostEffect, A: AuxTarget](mut r: SceneRendererOf[P, F, A], p: PostLook):
    """The numbers of the stages; one that is not finite is not taken, the renderer keeps the last good one."""
    _take(r.bloom_threshold, p.bloom_threshold)
    _take(r.bloom_intensity, p.bloom_intensity)
    _take(r.lut_amount, p.lut_amount)
    _take(r.fxaa_strength, p.fxaa_strength)
    _take(r.vol_density, p.vol_density)
    _take(r.vol_anisotropy, p.vol_anisotropy)
    _take(r.vol_falloff, p.vol_falloff)
    _take(r.vol_base, p.vol_base)
    _take(r.vol_albedo, p.vol_albedo)
    _take(r.vol_far, p.vol_far)
    _take(r.vol_ambient, p.vol_ambient)
    _take(r.vol_sun_scale, p.vol_sun_scale)
    _take(r.cloud_coverage, p.cloud_coverage)
    _take(r.cloud_base, p.cloud_base)
    _take(r.cloud_top, p.cloud_top)
    _take(r.cloud_density, p.cloud_density)
    _take(r.cloud_scale, p.cloud_scale)
    _take(r.cloud_wind, p.cloud_wind)
    _take(r.cloud_far, p.cloud_far)
    _take(r.lens_focus, p.lens_focus)
    _take(r.lens_fstop, p.lens_fstop)
    _take(r.lens_sensor, p.lens_sensor)
    _take(r.lens_max_coc, p.lens_max_coc)
    _take(r.shutter, p.shutter)
    _take(r.exposure_ev, p.exposure_ev)
    r.bokeh_blades = p.bokeh_blades
    _take(r.bokeh_rotation, p.bokeh_rotation)
    _take(r.bokeh_roundness, p.bokeh_roundness)
    _take(r.bokeh_squeeze, p.bokeh_squeeze)
    _take(r.bokeh_gain, p.bokeh_gain)
    _take(r.bokeh_threshold, p.bokeh_threshold)
    _take(r.streak_intensity, p.streak_intensity)
    _take(r.streak_threshold, p.streak_threshold)
    _take(r.streak_length, p.streak_length)
    _take(r.streak_tint, p.streak_tint)
    _take(r.ao_radius, p.ao_radius)
    _take(r.ao_intensity, p.ao_intensity)
    _take(r.ao_temporal, p.ao_temporal)
    _take(r.ssr_intensity, p.ssr_intensity)
    _take(r.ssr_max_distance, p.ssr_max_distance)
    _take(r.ssr_thickness, p.ssr_thickness)
    _take(r.ssr_max_roughness, p.ssr_max_roughness)
    _take(r.post_time, p.time)


def step_particles(mut look: Look, view: View):
    """Advance the game's particles by what it asked for this frame, seen from `view` (the emission LOD)."""
    if look.particles_dt > 0:
        look.particles.step(min(look.particles_dt, 0.1), Float64(view.eye[0]), Float64(view.eye[1]), Float64(view.eye[2]))
        look.particles_dt = 0.0
