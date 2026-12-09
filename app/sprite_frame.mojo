"""A reproducible 2D frame (#191, #218) for the native/web pixel parity: a tilemap (an unlit sky row and a lit ground
row), y-sorted lit sprites (rotated, mirrored, scaled), an additive glow, a warped mesh, a normal-mapped panel, a point
light that casts shadows from a box, a spot light and an unlit HUD badge, drawn by SceneRendererOf[SpritePass] into a
480 x 270 RGBA8Unorm target at one atlas texel per pixel (ppu 16, half height 270 / 32) and read back through
FrameCapture. Everything is built in code (no asset files). The same code runs natively (app/sprite_pixels.mojo) and
in the web app (app_sprites_request)."""
from game.camera_view import View
from game.lights2d import Light2D
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import BLEND_ADD, DrawLayers, Sprite, SpriteMeshes
from game.tilemap import Tile, TileLayer, TileMap, TileSet
from geometry.trig import cos as tcos, sin as tsin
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
from app.sprite_pass import SpritePass

comptime SPRITE_FRAME_W: UInt32 = 480
comptime SPRITE_FRAME_H: UInt32 = 270
comptime SPRITE_FRAME_PPU = 16.0


def sprite_frame_view() -> View:
    var aspect = Real(Float32(SPRITE_FRAME_W) / Float32(SPRITE_FRAME_H))
    return View(CameraPose(Vec3(0.0, 0.0, 10.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 0.9, aspect, 0.1, 100.0), aspect)


def _put(mut a: SpriteAtlas, x: Int, y: Int, r: Int, g: Int, b: Int, al: Int = 255):
    var o = (y * a.width + x) * 4
    a.pixels[o] = UInt8(r)
    a.pixels[o + 1] = UInt8(g)
    a.pixels[o + 2] = UInt8(b)
    a.pixels[o + 3] = UInt8(al)


def sprite_frame_atlas(normals: Bool) -> SpriteAtlas:
    """64 x 32: "ground" (0, 0) a brown checker, "hero" (16, 0) a two-tone figure with a transparent border, "glow"
    (32, 0) 8 x 8 soft yellow, "sky" (40, 0) 8 x 8 pale blue, "panel" (0, 16) 32 x 16 grey stone. With `normals`, the
    normal page gives the panel horizontal ridges and every other texel the flat normal."""
    var a = SpriteAtlas(64, 32)
    _ = a.add_frame("ground", AtlasFrame(0, 0, 16, 16, 8, 8, 100))
    _ = a.add_frame("hero", AtlasFrame(16, 0, 16, 16, 8, 15, 100))
    _ = a.add_frame("glow", AtlasFrame(32, 0, 8, 8, 4, 4, 100))
    _ = a.add_frame("sky", AtlasFrame(40, 0, 8, 8, 4, 4, 100))
    _ = a.add_frame("panel", AtlasFrame(0, 16, 32, 16, 16, 8, 100))
    for y in range(16):
        for x in range(16):
            if ((x // 4) + (y // 4)) % 2 == 0:
                _put(a, x, y, 150, 100, 60)
            else:
                _put(a, x, y, 110, 70, 40)
            if x >= 3 and x < 13 and y >= 1:
                _put(a, 16 + x, y, 40 + 12 * x, 200 - 8 * y, 120)
            else:
                _put(a, 16 + x, y, 0, 0, 0, 0)
    for y in range(8):
        for x in range(8):
            var d = abs(x - 4) + abs(y - 4)
            _put(a, 32 + x, y, 255, 230, 90, max(255 - 50 * d, 0))
            _put(a, 40 + x, y, 170, 200, 240)
    for y in range(16):
        for x in range(32):
            _put(a, x, 16 + y, 150 + (x * 3) % 20, 150, 145)
    if normals:
        a.normals = List[UInt8](length=len(a.pixels), fill=0)
        for i in range(len(a.pixels) // 4):
            a.normals[4 * i] = 128
            a.normals[4 * i + 1] = 128
            a.normals[4 * i + 2] = 255
            a.normals[4 * i + 3] = 255
        for y in range(16):
            # ridges: the normal tilts up on the top half of each 4-texel band and down on the bottom half
            # (0, +-0.5, 0.866) * 0.5 + 0.5 in bytes: y 191 or 64, z 238
            var ny = UInt8(191) if (y % 4) < 2 else UInt8(64)
            for x in range(32):
                var o = ((16 + y) * 64 + x) * 4
                a.normals[o] = 128
                a.normals[o + 1] = ny
                a.normals[o + 2] = 238
    return a^


def sprite_frame_map(a: SpriteAtlas, atlas_index: Int, layers: DrawLayers) raises -> TileMap:
    """32 x 17 cells of 16 px from (-16, 8.5): the top row sky (background, unlit), the bottom three rows ground
    (world, lit)."""
    var ts = TileSet(16, 16)
    _ = ts.add(Tile("ground"))
    ts.bind(atlas_index, a)
    var m = TileMap(ts^)
    var ground = TileLayer("ground", 32, 17, layers.index("world"))
    ground.origin_x = -16.0
    ground.origin_y = 8.5
    for c in range(32):
        for r in range(14, 17):
            ground.set(c, r, 0)
    m.layers.append(ground^)
    return m^


def sprite_frame_setup(mut p: SpritePass, plain: Int, bumpy: Int) raises:
    """The frame's sprites, mesh, map, layers, lights and camera into the pass (atlases `plain` and `bumpy` are the
    atlas without and with a normal map, uploaded already)."""
    p.half_height = Float64(SPRITE_FRAME_H) / (2.0 * SPRITE_FRAME_PPU)
    p.ppu = SPRITE_FRAME_PPU
    p.snap = True
    p.cam_x = 1.0
    p.cam_y = 0.5
    var layers = DrawLayers.standard()
    var bg = layers.index("background")
    var world = layers.index("world")
    var ui = layers.index("ui")
    layers.set_lit(world, True)
    p.layers = layers.copy()
    p.maps.clear()
    p.maps.append(sprite_frame_map(p.atlases[plain], plain, layers))
    p.sprites.clear()
    # the sky: one scaled sprite behind everything, unlit
    var sky = Sprite(1, 1.0, 0.5, bg, plain, 3)
    sky.scale_x = 64.0
    sky.scale_y = 36.0
    sky.r = 0.3
    sky.g = 0.32
    sky.b = 0.45
    p.sprites.append(sky)
    # heroes: y-sorted on the world layer, one mirrored, one turned, one scaled
    for i in range(6):
        var h = Sprite(10 + i, -10.0 + Float64(i) * 3.5, -5.0 + Float64(i % 3) * 0.75, world, plain, 1)
        h.flip_x = i % 2 == 1
        h.angle = 0.3 * Float64(i - 2) if i == 4 else 0.0
        h.scale_x = 3.0 if i == 5 else 2.0
        h.scale_y = 3.0 if i == 5 else 2.0
        p.sprites.append(h)
    # the normal-mapped panel on the wall, and a box that casts a shadow
    var panel = Sprite(30, 6.0, 1.5, world, bumpy, 4)
    panel.scale_x = 2.0
    panel.scale_y = 2.0
    p.sprites.append(panel)
    var crate = Sprite(31, -3.0, -4.5, world, plain, 0)
    crate.order = 1
    p.sprites.append(crate)
    # additive glows
    for i in range(3):
        var g = Sprite(40 + i, -6.0 + Float64(i) * 4.0, 3.0, world, plain, 2)
        g.blend = BLEND_ADD
        g.scale_x = 3.0
        g.scale_y = 3.0
        g.order = 2
        p.sprites.append(g)
    # a warped mesh of the hero frame: 6 x 6 cells, x shifted by a sine of y
    var me = SpriteMeshes()
    var mi = me.begin()
    var fx = 16.0
    for cy in range(6):
        for cx in range(6):
            for k in [0, 1, 2, 2, 1, 3]:
                var gx = cx + (k & 1)
                var gy = cy + (k >> 1)
                var wy = -2.0 + Float64(gy) * 0.5
                var wx = 9.0 + Float64(gx) * 0.5 + 0.4 * Float64(tsin(Float32(gy) * 0.9))
                me.add(wx, wy, Float32((fx + Float64(gx) * 16.0 / 6.0) / 64.0), Float32((16.0 - Float64(gy) * 16.0 / 6.0) / 32.0))
    p.meshes = me^
    var ms = Sprite(50, 9.0, -2.0, world, plain, 1)
    ms.mesh = mi
    p.sprites.append(ms)
    # an unlit HUD badge on top
    var badge = Sprite(60, -12.0, 6.5, ui, plain, 2)
    badge.scale_x = 2.0
    badge.scale_y = 2.0
    p.sprites.append(badge)
    # lights: ambient, a warm point light that casts shadows from the crate, a cool spot from the top right
    p.lights.enabled = True
    p.lights.set_ambient(0.25, 0.22, 0.3)
    p.lights.lights.clear()
    var torch = Light2D(-1.0, -3.5, 14.0, 1.0, 0.75, 0.45, 1.6)
    torch.shadows = True
    torch.height = 2.0
    p.lights.lights.append(torch)
    var spot = Light2D(12.0, 7.0, 22.0, 0.5, 0.7, 1.0, 1.5)
    spot.spot(-2.4, 0.25, 0.55)
    spot.height = 3.0
    p.lights.lights.append(spot)
    p.lights.occluders.clear()
    p.lights.add_box(-3.5, -5.0, -2.5, -4.0)


struct SpriteReference(Movable):
    var renderer: SceneRendererOf[SpritePass]
    var target: Texture
    var capture: FrameCapture
    var hud: Hud
    var req: Optional[MapRequest]

    def __init__(out self, device: Device) raises:
        var format = WGPUTextureFormat.RGBA8Unorm  # pinned, so both sides produce the same bytes
        self.renderer = SceneRendererOf[SpritePass](device, format, sprite_frame_view())
        self.target = device.create_texture(
            SPRITE_FRAME_W, SPRITE_FRAME_H, 1, format,
            WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="sprite_reference_target",
        )
        self.capture = FrameCapture(device, SPRITE_FRAME_W, SPRITE_FRAME_H)
        self.hud = Hud(device, format)
        var dl = DrawList()
        self.hud.set(dl, Float32(SPRITE_FRAME_W), Float32(SPRITE_FRAME_H))
        self.req = None

    def __init__(out self, *, deinit move: Self):
        self.renderer = move.renderer^
        self.target = move.target^
        self.capture = move.capture^
        self.hud = move.hud^
        self.req = move.req^

    def start(mut self, device: Device) raises:
        var plain = self.renderer.passes.add_atlas(device, sprite_frame_atlas(False))
        var bumpy = self.renderer.passes.add_atlas(device, sprite_frame_atlas(True))
        sprite_frame_setup(self.renderer.passes, plain, bumpy)
        self.renderer.begin(sprite_frame_view())
        self.renderer.draw(device, self.target.handle().raw, SPRITE_FRAME_W, SPRITE_FRAME_H, self.hud)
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
