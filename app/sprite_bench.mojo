"""2D draw cost at scale (#191): draw calls and frame time of SpritePass for 10,000 moving sprites and a 256 x 256
tilemap, at 1920 x 1080, natively (app/sprite_bench_main.mojo) and in the web app (app_sprite_bench_start).

Scenes (`SPRITE_BENCH_SCENES`):
  0  10,000 sprites from one atlas on the y-sorted world layer, every sprite moved each frame
  1  the same 10,000 sprites alternating between two atlases, so the y sort interleaves them (the worst case for batching)
  2  a 256 x 256 tilemap at one texel per pixel (ppu 16), the camera scrolling across it
  3  the same tilemap zoomed out so all 65,536 cells are in view

`start` renders `frames` frames back to back into an offscreen RGBA8 target, then reads the last frame back; `poll`
returns the results once the read-back finished. Per frame it times `update` (moving the sprites or the camera) and
`draw` (SceneRendererOf.draw: build_scene, sort, pack, upload, encode, submit) on the CPU. `wall` runs from the first
frame's update to the moment the read-back of the last frame is seen complete, so wall / frames is the frame time with
the GPU included (the GPU works on frame k while the CPU encodes frame k + 1). Results (`SPRITE_BENCH_FIELDS` UInt64):
frames, draw calls, triangles, records drawn, update ns (sum), draw ns (sum), wall ns, sprites dropped, build ns (sum).
`build` is the CPU part of `draw` that does not touch the device (`build_scene`: cull, sort, pack), timed in a second
pass over the same frames on a scratch batch after the read-back, so draw - build is upload, encode and submit."""
from std.time import perf_counter_ns
from game.camera_view import View
from game.sprites import DrawLayers, Sprite, SpriteBatch
from game.tilemap import Tile, TileLayer, TileMap, TileSet, build_scene
from geometry.vec import Real, Vec3
from geometry.quat import Quat
from procedural.camera_math import CameraPose
from hud import Hud
from ui.draw import DrawList
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.buffer import MapRequest
from wgpu.capture import FrameCapture
from wgpu.device import Device
from wgpu.texture import Texture
from app.render3d import SceneRendererOf
from app.sprite_frame import sprite_frame_atlas
from app.sprite_pass import SpritePass

comptime SPRITE_BENCH_W: UInt32 = 1920
comptime SPRITE_BENCH_H: UInt32 = 1080
comptime SPRITE_BENCH_PPU = 16.0
comptime SPRITE_BENCH_SPRITES = 10_000
comptime SPRITE_BENCH_MAP = 256
comptime SPRITE_BENCH_SCENES = 4
comptime SPRITE_BENCH_FIELDS = 9


def sprite_bench_scene_name(scene: Int) -> String:
    if scene == 0:
        return "10k sprites, 1 atlas"
    if scene == 1:
        return "10k sprites, 2 atlases interleaved"
    if scene == 2:
        return "256x256 tilemap, 1:1, scrolling"
    return "256x256 tilemap, whole map in view"


def _view() -> View:
    var aspect = Real(Float32(SPRITE_BENCH_W) / Float32(SPRITE_BENCH_H))
    return View(CameraPose(Vec3(0.0, 0.0, 10.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 0.9, aspect, 0.1, 100.0), aspect)


struct SpriteBench(Movable):
    var renderer: SceneRendererOf[SpritePass]
    var target: Texture
    var capture: FrameCapture
    var hud: Hud
    var req: Optional[MapRequest]
    var scene: Int
    var frames: Int
    var results: List[UInt64]
    var t0: Int
    var done: Bool

    def __init__(out self, device: Device) raises:
        var format = WGPUTextureFormat.RGBA8Unorm
        self.renderer = SceneRendererOf[SpritePass](device, format, _view())
        self.target = device.create_texture(
            SPRITE_BENCH_W, SPRITE_BENCH_H, 1, format,
            WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="sprite_bench_target",
        )
        self.capture = FrameCapture(device, SPRITE_BENCH_W, SPRITE_BENCH_H)
        self.hud = Hud(device, format)
        var dl = DrawList()
        self.hud.set(dl, Float32(SPRITE_BENCH_W), Float32(SPRITE_BENCH_H))
        self.req = None
        self.scene = 0
        self.frames = 0
        self.results = List[UInt64](length=SPRITE_BENCH_FIELDS, fill=0)
        self.t0 = 0
        self.done = False
        _ = self.renderer.passes.add_atlas(device, sprite_frame_atlas(False))
        _ = self.renderer.passes.add_atlas(device, sprite_frame_atlas(False))

    def __init__(out self, *, deinit move: Self):
        self.renderer = move.renderer^
        self.target = move.target^
        self.capture = move.capture^
        self.hud = move.hud^
        self.req = move.req^
        self.scene = move.scene
        self.frames = move.frames
        self.results = move.results^
        self.t0 = move.t0
        self.done = move.done

    def _setup(mut self, scene: Int) raises:
        ref p = self.renderer.passes
        p.ppu = SPRITE_BENCH_PPU
        p.snap = False
        p.cam_x = 0.0
        p.cam_y = 0.0
        p.half_height = Float64(SPRITE_BENCH_H) / (2.0 * SPRITE_BENCH_PPU)
        p.lights.enabled = False
        var layers = DrawLayers.standard()
        var world = layers.index("world")
        p.layers = layers.copy()
        p.sprites.clear()
        p.maps.clear()
        if scene <= 1:
            var hw = p.half_height * Float64(SPRITE_BENCH_W) / Float64(SPRITE_BENCH_H)
            for i in range(SPRITE_BENCH_SPRITES):
                # a fixed scatter over the view (a 32-bit LCG, the same on every target)
                var u = Float64((i * 1103515245 + 12345) % 2147483648) / 2147483648.0
                var v = Float64((i * 214013 + 2531011) % 2147483648) / 2147483648.0
                var atlas = (i % 2) if scene == 1 else 0
                p.sprites.append(Sprite(i + 1, (2.0 * u - 1.0) * hw, (2.0 * v - 1.0) * p.half_height, world, atlas, 1))
        else:
            var ts = TileSet(16, 16)
            _ = ts.add(Tile("ground"))
            _ = ts.add(Tile("sky"))
            ts.bind(0, p.atlases[0])
            var m = TileMap(ts^)
            var ground = TileLayer("ground", SPRITE_BENCH_MAP, SPRITE_BENCH_MAP, world)
            ground.origin_x = -Float64(SPRITE_BENCH_MAP) / 2.0
            ground.origin_y = Float64(SPRITE_BENCH_MAP) / 2.0
            for r in range(SPRITE_BENCH_MAP):
                for c in range(SPRITE_BENCH_MAP):
                    ground.set(c, r, (c + r) % 2)
            m.layers.append(ground^)
            p.maps.append(m^)
            if scene == 3:
                p.half_height = Float64(SPRITE_BENCH_MAP) / 2.0

    def _update(mut self, k: Int):
        ref p = self.renderer.passes
        if self.scene <= 1:
            var d = 0.01 if k % 2 == 0 else -0.01  # every sprite moves; positions return every two frames
            for i in range(len(p.sprites)):
                p.sprites[i].x += d
                p.sprites[i].y -= d
        elif self.scene == 2:
            p.cam_x = -60.0 + 0.25 * Float64(k % 480)  # across the map, 4 px per frame
            p.cam_y = 40.0 - 0.125 * Float64(k % 480)

    def start(mut self, device: Device, scene: Int, frames: Int) raises:
        self.scene = scene
        self.frames = max(frames, 1)
        self.done = False
        for i in range(SPRITE_BENCH_FIELDS):
            self.results[i] = 0
        self._setup(scene)
        # one frame first, untimed: pipelines and buffers are created and the first upload is done
        self.renderer.begin(_view())
        self.renderer.draw(device, self.target.handle().raw, SPRITE_BENCH_W, SPRITE_BENCH_H, self.hud)
        var update_ns = 0
        var draw_ns = 0
        self.t0 = perf_counter_ns()
        for k in range(self.frames):
            var a = perf_counter_ns()
            self._update(k)
            var b = perf_counter_ns()
            self.renderer.begin(_view())
            self.renderer.draw(device, self.target.handle().raw, SPRITE_BENCH_W, SPRITE_BENCH_H, self.hud)
            var c = perf_counter_ns()
            update_ns += b - a
            draw_ns += c - b
        self.req = self.capture.capture(device, self.target.handle().raw)
        self.results[0] = UInt64(self.frames)
        self.results[1] = UInt64(self.renderer.counts.draws)
        self.results[2] = UInt64(self.renderer.counts.triangles)
        self.results[3] = UInt64(min(self.renderer.passes.batch.record_count(), 65536))
        self.results[4] = UInt64(update_ns)
        self.results[5] = UInt64(draw_ns)
        self.results[7] = UInt64(self.renderer.passes.dropped_render)
        # the same frames again, build_scene only
        self._setup(scene)
        ref p = self.renderer.passes
        var scratch = SpriteBatch()
        var hh = p.half_height
        var hw = hh * Float64(SPRITE_BENCH_W) / Float64(SPRITE_BENCH_H)
        var build_ns = 0
        for k in range(self.frames):
            self._update(k)
            var a = perf_counter_ns()
            build_scene(scratch, p.sprites, p.maps, p.layers, p.atlases, p.cam_x, p.cam_y, p.ppu, p.snap, hw, hh, p.meshes)
            build_ns += perf_counter_ns() - a
        self.results[8] = UInt64(build_ns)

    def poll(mut self) raises -> Bool:
        """True once the last frame's read-back finished (the results are then complete)."""
        if self.done:
            return True
        if self.req and self.req.value().ready():
            self.results[6] = UInt64(perf_counter_ns() - self.t0)
            var req = self.req.take()
            _ = req.take()
            self.capture.unmap()
            self.done = True
        return self.done

    def results_ptr(self) -> UInt64:
        return UInt64(Int(self.results.unsafe_ptr()))
