"""A game's `Look` (game/look.mojo) onto a renderer (#321). One `LookApplied` belongs to one renderer and remembers what that
renderer already holds, so a table or a texture is uploaded when it changed or when the renderer is new, and a game that
never touches its `Look` causes no upload at all."""
from wgpu.device import Device
from app.lights import DirLight, sun_shadow_vp
from app.post import PostEffect
from app.render3d import SceneRendererOf
from app.render_pass import AuxTarget, RenderPass
from app.render_res import RenderCaps
from game.look import Cascades, ContactShadow, Look, PostLook
from geometry.vec import Real, Vec3
from game.camera_view import View


def look_caps(look: Look) -> RenderCaps:
    var caps = RenderCaps.default()
    caps.samples = look.samples
    return caps


def look_fits[P: RenderPass, F: PostEffect, A: AuxTarget](r: SceneRendererOf[P, F, A], look: Look) -> Bool:
    """False: the renderer was built with fewer texture layers or another sample count, and must be built again."""
    return r.samples == look.samples and Int(r.textures.layers) >= look.texture_layers()


struct LookApplied(Movable):
    var rev: Int  # the newest revision already uploaded
    var lit: Bool  # the renderer holds local lights
    var sun: Bool  # the renderer holds the look's sun
    var shadow: Bool
    var cascades: Optional[Cascades]
    var contact: Optional[ContactShadow]
    var atlas: Int
    var uploads: Int  # tables, textures and light lists sent, for the tests

    def __init__(out self):
        self.rev = 0
        self.lit = False
        self.sun = False
        self.shadow = False
        self.cascades = None
        self.contact = None
        self.atlas = 0
        self.uploads = 0

    def apply[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, mut r: SceneRendererOf[P, F, A], device: Device, look: Look,
    ) raises:
        """Before the frame's draw. Not the four `post_user` numbers and not the particles: the host has a say in both."""
        apply_post(r, look.post)
        if look.camera_exposure:
            r.set_exposure(device, look.camera_exposure.value())
        if look.rev > self.rev:
            for t in look.textures:
                if t.rev > self.rev:
                    r.textures.load_layer(device, UInt32(t.layer), t.levels)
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
        if self.sun and not look.sun:
            r.res.reset_sun(device)
            self.sun = False
        if look.atmosphere:
            var a = look.atmosphere.value()
            r.set_atmosphere(device, a.top, a.horizon, a.fog_density, a.exposure, a.fog_density > 0, a.linear, a.curve)
        if look.shadow_atlas > 0 and look.shadow_atlas != self.atlas:
            r.set_shadow_atlas(device, look.shadow_atlas)
            self.atlas = look.shadow_atlas
        self._lights(r, device, look)
        self._shadow(r, device, look)

    def _lights[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, mut r: SceneRendererOf[P, F, A], device: Device, look: Look,
    ) raises:
        """Each list only when it holds a light or the renderer's still does: four lists are four uploads of 11 KB."""
        if len(look.points) + len(r.res.points) > 0:
            r.set_lights(device, look.points)
            self.uploads += 1
        if len(look.spots) + len(r.res.spots) > 0:
            r.set_spot_lights(device, look.spots)
            self.uploads += 1
        if len(look.dirs) + len(r.res.dirs) > 0:
            r.set_dir_lights(device, look.dirs)
            self.uploads += 1
        if len(look.areas) + len(r.res.areas) > 0:
            r.set_area_lights(device, look.areas)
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


def apply_post[P: RenderPass, F: PostEffect, A: AuxTarget](mut r: SceneRendererOf[P, F, A], p: PostLook):
    r.bloom_threshold = p.bloom_threshold
    r.bloom_intensity = p.bloom_intensity
    r.lut_amount = p.lut_amount
    r.fxaa_strength = p.fxaa_strength
    r.vol_density = p.vol_density
    r.vol_anisotropy = p.vol_anisotropy
    r.vol_falloff = p.vol_falloff
    r.vol_base = p.vol_base
    r.vol_albedo = p.vol_albedo
    r.vol_far = p.vol_far
    r.vol_ambient = p.vol_ambient
    r.vol_sun_scale = p.vol_sun_scale
    r.cloud_coverage = p.cloud_coverage
    r.cloud_base = p.cloud_base
    r.cloud_top = p.cloud_top
    r.cloud_density = p.cloud_density
    r.cloud_scale = p.cloud_scale
    r.cloud_wind = p.cloud_wind
    r.cloud_far = p.cloud_far
    r.lens_focus = p.lens_focus
    r.lens_fstop = p.lens_fstop
    r.lens_sensor = p.lens_sensor
    r.lens_max_coc = p.lens_max_coc
    r.shutter = p.shutter
    r.exposure_ev = p.exposure_ev
    r.bokeh_blades = p.bokeh_blades
    r.bokeh_rotation = p.bokeh_rotation
    r.bokeh_roundness = p.bokeh_roundness
    r.bokeh_squeeze = p.bokeh_squeeze
    r.bokeh_gain = p.bokeh_gain
    r.bokeh_threshold = p.bokeh_threshold
    r.streak_intensity = p.streak_intensity
    r.streak_threshold = p.streak_threshold
    r.streak_length = p.streak_length
    r.streak_tint = p.streak_tint
    r.ao_radius = p.ao_radius
    r.ao_intensity = p.ao_intensity
    r.ao_temporal = p.ao_temporal
    r.ssr_intensity = p.ssr_intensity
    r.ssr_max_distance = p.ssr_max_distance
    r.ssr_thickness = p.ssr_thickness
    r.ssr_max_roughness = p.ssr_max_roughness
    r.post_time = p.time


def step_particles(mut look: Look, view: View):
    """Advance the game's particles by what it asked for this frame, seen from `view` (the emission LOD)."""
    if look.particles_dt > 0:
        look.particles.step(min(look.particles_dt, 0.1), Float64(view.eye[0]), Float64(view.eye[1]), Float64(view.eye[2]))
        look.particles_dt = 0.0
