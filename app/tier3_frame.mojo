"""The rendering tier 3 frames (#141) as one module that runs natively (app/tier3_pixels.mojo) and in the web app
(app_tier3_request): the reference images in both, the native-against-browser pixel rows, and the frame times.

A request names a scene, a size and a frame count: the scene is drawn `frames` times at that size, then the last frame
is read back. The caller times the request from its start to the read-back's completion (natively with
perf_counter_ns, in a browser with performance.now), so both sides measure the same thing: CPU encoding plus GPU work
of `frames` frames and one read-back. The scenes are the ones of tests/mesh_lod_native.mojo,
tests/volumetric_native.mojo and tests/probes_native.mojo:

  0 lod_full      600 spheres of 6144 triangles in 30 rows from 4 m to 120 m, the full mesh everywhere
  1 lod_picked    the same with the level LodChain.pick chose (1 pixel of error); the states start fresh per request
  2 vol_off       a roof over the left half and a floor, the sun and its shadow, no fog (the baseline of 3 and 4)
  3 vol_shafts    the same with the froxel fog (density 0.03): the roof's shadow cuts the fog
  4 vol_lights    the fog with 8 spot and 4 point lights, all with shadows, no sun, and a dark block that casts
  5 gi_env        a room with a red and a green wall, lit by the sun and a sky environment
  6 gi_probes     the same with a 3 x 2 x 5 grid of irradiance probes, baked on the GPU once (app/probe_gpu.mojo)
  7 gi_bake       the 30 probes baked again on the GPU, then one frame: the bake's cost
  8 gi_dynamic    the room with DynamicProbes stepping 4 probes a frame (after a full bake at the first request)
  9 sky           the sky from 100 m up, looking 17 degrees up, the sun ahead and to the right (the baseline of 10)
 10 clouds        the same with the cloud layer (app/clouds.mojo): 1500 .. 3500 m, coverage 0.5, as tests/clouds_native.mojo
"""
from std.math import pi
from game.camera_view import View
from game.draw_item import DrawItem, MAT_COLOR
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from hud import Hud
from ui.draw import DrawList
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.buffer import MapRequest
from wgpu.capture import FrameCapture
from wgpu.device import Device
from wgpu.texture import Texture
from app.render3d import SceneRendererOf, DefaultPasses
from app.render_pass import Then
from app.render_res import PointLight
from app.shadow_pass import ShadowPass
from app.lights import SpotLight, sky_environment, sun_shadow_vp
from app.volumetric import VolumetricFog
from app.clouds import Clouds
from app.mesh_pass import unit_sphere_arrays
from app.mesh_lod import LodChain, LodState
from app.irradiance import ProbeGrid
from app.probe_gpu import ProbeProjector, DynamicProbes

comptime T3_W: UInt32 = 320  # the reference images and the pixel rows
comptime T3_H: UInt32 = 180
comptime T3_SCENES = 11
comptime T3_LIT = Then[ShadowPass, DefaultPasses]
comptime LOD_ROWS = 30
comptime LOD_COLS = 20


def tier3_name(scene: Int) -> String:
    var names = ["lod_full", "lod_picked", "vol_off", "vol_shafts", "vol_lights", "gi_env", "gi_probes", "gi_bake", "gi_dynamic", "sky", "clouds"]
    return String(names[scene]) if scene >= 0 and scene < T3_SCENES else String("?")


def _v(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def _look(eye: Vec3, fwd: Vec3, w: UInt32, h: UInt32, far: Float64 = 200.0) -> View:
    var aspect = Real(Float32(w) / Float32(h))
    return View(CameraPose(eye, look_rotation(fwd, _v(0, 1, 0)), 0.9, aspect, 0.1, Real(far)), aspect)


def lod_view(w: UInt32, h: UInt32) -> View:
    return _look(_v(0, 2.0, 0), _v(0, -0.12, -1), w, h, 300.0)


def fog_view(w: UInt32, h: UInt32) -> View:
    return _look(_v(0, 1, 0), _v(0, 0, -1), w, h)


def room_view(w: UInt32, h: UInt32) -> View:
    return _look(_v(0.0, 1.6, -1.0), _v(0.0, -0.25, -1.0), w, h)


def sky_view(w: UInt32, h: UInt32) -> View:
    return _look(_v(0.0, 100.0, 0.0), _v(0.0, 0.3, -1.0), w, h)


def lod_sphere_pos(i: Int) -> Vec3:
    var row = i // LOD_COLS
    var col = i % LOD_COLS
    return _v((Float64(col) - 9.5) * (1.2 + 0.1 * Float64(row)), 0.5, -4.0 - 4.0 * Float64(row))


def _box(pos: Vec3, size: Vec3, colour: Vec3, mesh: Int) -> DrawItem:
    return DrawItem(0, pos, 0.0, 0.0, 0.0, 1.0, size, colour, mesh, -1, MAT_COLOR)


def room_items(cube: Int) -> List[DrawItem]:
    var items = List[DrawItem]()
    items.append(_box(_v(0.0, -0.25, -8.0), _v(6.0, 0.5, 12.0), _v(0.8, 0.8, 0.8), cube))  # floor
    items.append(_box(_v(-3.25, 1.5, -8.0), _v(0.5, 3.5, 12.0), _v(0.85, 0.1, 0.1), cube))  # red wall
    items.append(_box(_v(3.25, 1.5, -8.0), _v(0.5, 3.5, 12.0), _v(0.1, 0.75, 0.1), cube))  # green wall
    items.append(_box(_v(0.0, 1.5, -14.25), _v(7.0, 3.5, 0.5), _v(0.8, 0.8, 0.8), cube))  # back wall
    items.append(_box(_v(-1.0, 0.5, -9.0), _v(1.0, 1.0, 1.0), _v(0.9, 0.9, 0.9), cube))  # two white boxes
    items.append(_box(_v(1.2, 0.75, -10.0), _v(1.0, 1.5, 1.0), _v(0.9, 0.9, 0.9), cube))
    return items^


def room_grid() raises -> ProbeGrid:
    return ProbeGrid(_v(-2.0, 1.0, -12.0), _v(2.0, 1.0, 2.0), 3, 2, 5)


def _set_fog(mut r: SceneRendererOf[T3_LIT, VolumetricFog]):
    r.vol_density = 0.03
    r.vol_anisotropy = 0.2
    r.vol_falloff = 0.0
    r.vol_base = 0.0
    r.vol_albedo = 0.9
    r.vol_far = 40.0
    r.vol_ambient = 0.3


struct Tier3Frames(Movable):
    var lod: SceneRendererOf[DefaultPasses]
    var plain: SceneRendererOf[T3_LIT]  # vol_off
    var fog: SceneRendererOf[T3_LIT, VolumetricFog]  # vol_shafts
    var lights: SceneRendererOf[T3_LIT, VolumetricFog]  # vol_lights
    var gi_env: SceneRendererOf[T3_LIT]
    var gi: SceneRendererOf[T3_LIT]  # gi_probes, gi_bake
    var dyn_r: SceneRendererOf[T3_LIT]  # gi_dynamic
    var sky: SceneRendererOf[DefaultPasses]  # sky
    var clouds: SceneRendererOf[DefaultPasses, Clouds]  # clouds
    var chain: LodChain
    var proj: ProbeProjector
    var dyn: DynamicProbes
    var baked: Bool  # gi's grid baked once
    var dyn_started: Bool
    var format: UInt32
    var w: UInt32
    var h: UInt32
    var target: Texture
    var capture: FrameCapture
    var hud: Hud
    var req: Optional[MapRequest]

    def __init__(out self, device: Device) raises:
        var format = WGPUTextureFormat.RGBA8Unorm  # pinned, so both sides produce the same bytes
        self.format = format
        self.lod = SceneRendererOf[DefaultPasses](device, format, lod_view(T3_W, T3_H))
        self.lod.cull = True
        var c = unit_sphere_arrays(64, 48)
        var sphere = self.lod.meshes.add_static(c[0].copy(), c[1].copy(), c[2].copy(), c[3].copy())
        self.chain = LodChain.build(self.lod.meshes, sphere, [1.0, 0.5, 0.25, 0.125, 0.0625])
        var to_sun = _v(0.15, 1.0, 0.1)
        var sun_vp = sun_shadow_vp(to_sun, _v(0.0, 3.0, -20.0), 40.0, 60.0)
        self.plain = SceneRendererOf[T3_LIT](device, format, fog_view(T3_W, T3_H))
        self.plain.set_sun(device, to_sun, _v(1.0, 0.95, 0.85), 3.0)
        self.plain.set_shadow(device, sun_vp, True)
        self.fog = SceneRendererOf[T3_LIT, VolumetricFog](device, format, fog_view(T3_W, T3_H))
        self.fog.set_sun(device, to_sun, _v(1.0, 0.95, 0.85), 3.0)
        self.fog.set_shadow(device, sun_vp, True)
        _set_fog(self.fog)
        self.lights = SceneRendererOf[T3_LIT, VolumetricFog](device, format, fog_view(T3_W, T3_H))
        _set_fog(self.lights)
        self.lights.vol_anisotropy = 0.0
        self.lights.set_sun(device, _v(0.0, 1.0, 0.0), _v(1.0, 1.0, 1.0), 0.0)  # no sun: the local lights only
        var spots = List[SpotLight]()
        for k in range(8):
            spots.append(SpotLight(_v(-6.0 + 1.7 * Float64(k), 3.0, -8.0 - 2.0 * Float64(k)), _v(0.0, -1.0, 0.0), 10.0, 0.4, 0.7, _v(1.0, 0.8, 0.5), 8.0, True))
        var points = List[PointLight]()
        for k in range(4):
            points.append(PointLight(_v(-4.0 + 2.5 * Float64(k), 1.5, -6.0 - 3.0 * Float64(k)), 8.0, _v(0.6, 0.8, 1.0), 8.0, shadow=True))
        self.lights.set_spot_lights(device, spots)
        self.lights.set_lights(device, points)
        var env = sky_environment(_v(0.35, 0.5, 0.8), _v(0.7, 0.75, 0.8), _v(0.3, 0.28, 0.25))
        var room_sun = _v(0.5, 1.0, 0.3)
        var room_vp = sun_shadow_vp(room_sun, _v(0.0, 0.0, -8.0), 12.0, 30.0)
        self.gi_env = SceneRendererOf[T3_LIT](device, format, room_view(T3_W, T3_H))
        self.gi = SceneRendererOf[T3_LIT](device, format, room_view(T3_W, T3_H))
        self.dyn_r = SceneRendererOf[T3_LIT](device, format, room_view(T3_W, T3_H))
        self.gi_env.set_sun(device, room_sun, _v(1.0, 0.95, 0.9), 1.0)
        self.gi_env.set_shadow(device, room_vp, True)
        self.gi_env.set_environment(device, env)
        self.gi.set_sun(device, room_sun, _v(1.0, 0.95, 0.9), 1.0)
        self.gi.set_shadow(device, room_vp, True)
        self.gi.set_environment(device, env)
        self.dyn_r.set_sun(device, room_sun, _v(1.0, 0.95, 0.9), 1.0)
        self.dyn_r.set_shadow(device, room_vp, True)
        self.dyn_r.set_environment(device, env)
        self.sky = SceneRendererOf[DefaultPasses](device, format, sky_view(T3_W, T3_H))
        self.clouds = SceneRendererOf[DefaultPasses, Clouds](device, format, sky_view(T3_W, T3_H))
        var cloud_sun = _v(0.4, 0.45, -1.0)
        self.sky.set_sun(device, cloud_sun, _v(1.0, 0.97, 0.9), 1.0)
        self.clouds.set_sun(device, cloud_sun, _v(1.0, 0.97, 0.9), 1.0)
        self.clouds.cloud_coverage = 0.5
        self.proj = ProbeProjector(device, format)
        self.dyn = DynamicProbes(device, format, room_grid(), 4, 0.5)
        self.baked = False
        self.dyn_started = False
        self.w = T3_W
        self.h = T3_H
        self.target = device.create_texture(T3_W, T3_H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="tier3_target")
        self.capture = FrameCapture(device, T3_W, T3_H)
        self.hud = Hud(device, format)
        var dl = DrawList()
        self.hud.set(dl, Float32(T3_W), Float32(T3_H))
        self.req = None

    def __init__(out self, *, deinit move: Self):
        self.lod = move.lod^
        self.plain = move.plain^
        self.fog = move.fog^
        self.lights = move.lights^
        self.gi_env = move.gi_env^
        self.gi = move.gi^
        self.dyn_r = move.dyn_r^
        self.sky = move.sky^
        self.clouds = move.clouds^
        self.chain = move.chain^
        self.proj = move.proj^
        self.dyn = move.dyn^
        self.baked = move.baked
        self.dyn_started = move.dyn_started
        self.format = move.format
        self.w = move.w
        self.h = move.h
        self.target = move.target^
        self.capture = move.capture^
        self.hud = move.hud^
        self.req = move.req^

    def _size(mut self, device: Device, w: UInt32, h: UInt32) raises:
        if w == self.w and h == self.h:
            return
        self.w = w
        self.h = h
        self.target = device.create_texture(w, h, 1, self.format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="tier3_target")
        self.capture = FrameCapture(device, w, h)
        self.hud = Hud(device, self.format)
        var dl = DrawList()
        self.hud.set(dl, Float32(w), Float32(h))

    def _lod_frame(mut self, device: Device, picked: Bool, mut states: List[LodState]) raises:
        var v = lod_view(self.w, self.h)
        self.lod.begin(v.copy())
        self.lod.push(DrawItem(0, _v(0.0, -0.5, -60.0), 0.0, 0.0, 0.0, 1.0, _v(200.0, 1.0, 200.0), _v(0.35, 0.4, 0.3), self.lod.cube, -1, MAT_COLOR))
        for i in range(LOD_ROWS * LOD_COLS):
            var p = lod_sphere_pos(i)
            var id = self.chain.ids[0]
            if picked:
                id = self.chain.pick(states[i], p, 1.0, v, Float64(self.h), 1.0)
            var c = 0.3 + 0.05 * Float64(i % 7)
            self.lod.push(DrawItem(1, p, 0.0, 0.0, 0.0, 1.0, _v(1.0, 1.0, 1.0), _v(c, 0.5, 0.8 - c), id, -1, MAT_COLOR))
        self.lod.draw(device, self.target.handle().raw, self.w, self.h, self.hud)

    def _roof(self, cube: Int, block: Bool) -> List[DrawItem]:
        var items = List[DrawItem]()
        items.append(DrawItem(0, _v(-40.0, 7.0, -40.0), 0.0, 0.0, 0.0, 1.0, _v(80.0, 2.0, 120.0), _v(0.2, 0.2, 0.2), cube, -1, MAT_COLOR))
        items.append(DrawItem(0, _v(0.0, -1.0, -40.0), 0.0, 0.0, 0.0, 1.0, _v(160.0, 1.0, 160.0), _v(0.3, 0.3, 0.3), cube, -1, MAT_COLOR))
        if block:  # the lights' shadow caster: a dark block between the lights and the camera
            items.append(DrawItem(0, _v(0.0, 1.0, -6.0), 0.0, 0.0, 0.0, 1.0, _v(2.0, 4.0, 1.0), _v(0.05, 0.05, 0.06), cube, -1, MAT_COLOR))
        return items^

    def render(mut self, device: Device, scene: Int, w: UInt32, h: UInt32, frames: Int) raises:
        """Draw `scene` `frames` times at w x h, then start reading the last frame back (poll for it)."""
        if scene < 0 or scene >= T3_SCENES:
            raise Error("tier3: scene " + String(scene) + " is not 0 .. " + String(T3_SCENES - 1))
        if frames < 1 or w < 8 or h < 8 or w > 4096 or h > 4096:
            raise Error("tier3: at least one frame, 8 .. 4096 pixels across")
        self._size(device, w, h)
        if scene <= 1:
            var states = List[LodState]()
            for _ in range(LOD_ROWS * LOD_COLS):
                states.append(LodState())
            for _ in range(frames):
                self._lod_frame(device, scene == 1, states)
        elif scene <= 4:
            var items = self._roof(self.plain.cube, scene == 4)
            for _ in range(frames):
                if scene == 2:
                    self.plain.begin(fog_view(w, h))
                    for it in items:
                        self.plain.push(it.copy())
                    self.plain.draw(device, self.target.handle().raw, w, h, self.hud)
                elif scene == 3:
                    self.fog.begin(fog_view(w, h))
                    for it in items:
                        self.fog.push(it.copy())
                    self.fog.draw(device, self.target.handle().raw, w, h, self.hud)
                else:
                    self.lights.begin(fog_view(w, h))
                    for it in items:
                        self.lights.push(it.copy())
                    self.lights.draw(device, self.target.handle().raw, w, h, self.hud)
        elif scene == 5:
            var items = room_items(self.gi_env.cube)
            for _ in range(frames):
                self.gi_env.begin(room_view(w, h))
                for it in items:
                    self.gi_env.push(it.copy())
                self.gi_env.draw(device, self.target.handle().raw, w, h, self.hud)
        elif scene <= 7:
            var items = room_items(self.gi.cube)
            if not self.baked:
                self.proj.bake(device, self.gi, room_grid(), items)
                self.baked = True
            for _ in range(frames):
                if scene == 7:
                    self.gi.clear_probes(device)
                    self.proj.bake(device, self.gi, room_grid(), items)
                self.gi.begin(room_view(w, h))
                for it in items:
                    self.gi.push(it.copy())
                self.gi.draw(device, self.target.handle().raw, w, h, self.hud)
        elif scene == 9:
            for _ in range(frames):
                self.sky.begin(sky_view(w, h))
                self.sky.draw(device, self.target.handle().raw, w, h, self.hud)
        elif scene == 10:
            for _ in range(frames):
                self.clouds.begin(sky_view(w, h))
                self.clouds.draw(device, self.target.handle().raw, w, h, self.hud)
        else:
            var items = room_items(self.dyn_r.cube)
            if not self.dyn_started:
                self.dyn.start(device, self.dyn_r, items)
                self.dyn_started = True
            for _ in range(frames):
                _ = self.dyn.step(device, self.dyn_r, items)
                self.dyn_r.begin(room_view(w, h))
                for it in items:
                    self.dyn_r.push(it.copy())
                self.dyn_r.draw(device, self.target.handle().raw, w, h, self.hud)
        self.req = self.capture.capture(device, self.target.handle().raw)

    def poll(mut self) raises -> UInt64:
        """Address of the mapped pixels once the read-back finished, else 0."""
        if self.req and self.req.value().ready():
            var req = self.req.take()
            return UInt64(Int(req.take()))
        return 0

    def release(mut self):
        self.capture.unmap()

    def pitch(self) -> UInt32:
        return self.capture.row_pitch()
