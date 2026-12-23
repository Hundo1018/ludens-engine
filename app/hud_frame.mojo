"""A reproducible HUD frame (#210) for the native/web pixel parity: a lit floor and a cube under a HUD that uses every
image command at once. It holds nine-slice panels (stretched and tiled, from 12 x 12 with squashed corners up to
200 x 96), images at 1:1, scaled 3 times, tinted, half transparent and cut to a part of the source, an image cut by a
clip, five image progress bars (0, 0.33, 0.71, 1 and past the top) and one theme bar, image buttons (enabled and
disabled), and translucent fills between them. Everything is drawn by SceneRendererOf[DefaultPasses] into a 480 x 270
RGBA8Unorm target and read back through FrameCapture, with the atlas built in code and sampled linearly. The same code runs natively
(app/hud_pixels.mojo) and in the web app (app_hud_request)."""
from game.camera_view import View
from game.draw_item import DrawItem, MAT_COLOR, MAT_SKY
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from hud import Hud
from ui.draw import Color, DrawList
from ui.geom import Insets, Rect
from ui.draw import NineFill
from ui.immediate import Theme, Ui
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.buffer import MapRequest
from wgpu.capture import FrameCapture
from wgpu.device import Device
from wgpu.texture import Texture
from app.render3d import SceneRendererOf, DefaultPasses
from app.ui_images import image_atlas_of

comptime HUD_FRAME_W: UInt32 = 480
comptime HUD_FRAME_H: UInt32 = 270


def _v(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def hud_frame_view() -> View:
    var aspect = Real(Float32(HUD_FRAME_W) / Float32(HUD_FRAME_H))
    var eye = _v(0, 2.5, 7)
    return View(CameraPose(eye, look_rotation(_v(0, 0.8, 0) - eye, _v(0, 1, 0)), 0.9, aspect, 0.1, 500.0), aspect)


def _put(mut a: SpriteAtlas, x: Int, y: Int, r: Int, g: Int, b: Int, al: Int = 255):
    var o = (y * a.width + x) * 4
    a.pixels[o] = UInt8(r)
    a.pixels[o + 1] = UInt8(g)
    a.pixels[o + 2] = UInt8(b)
    a.pixels[o + 3] = UInt8(al)


def hud_frame_atlas() -> SpriteAtlas:
    """64 x 32. "panel" (0, 0) 24 x 24: texel (x, y) = (x * 10, y * 10, region * 60 + 15), regions of the 8-pixel grid
    (the pattern of tests/hud_images_native.mojo). "icon" (24, 0) 8 x 8 solid gold (250, 200, 0). "gem" (32, 0)
    16 x 16: a blue diamond on transparent texels. "bar_back" (48, 0) 12 x 12: a dark slot with a light 2-pixel rim.
    "bar_fill" (48, 12) 12 x 12: green with a lighter top row."""
    var a = SpriteAtlas(64, 32)
    _ = a.add_frame("panel", AtlasFrame(0, 0, 24, 24, 0, 0, 100))
    _ = a.add_frame("icon", AtlasFrame(24, 0, 8, 8, 0, 0, 100))
    _ = a.add_frame("gem", AtlasFrame(32, 0, 16, 16, 0, 0, 100))
    _ = a.add_frame("bar_back", AtlasFrame(48, 0, 12, 12, 0, 0, 100))
    _ = a.add_frame("bar_fill", AtlasFrame(48, 12, 12, 12, 0, 0, 100))
    for y in range(24):
        for x in range(24):
            _put(a, x, y, x * 10, y * 10, ((y // 8) * 3 + x // 8) * 60 % 240 + 15)
    for y in range(8):
        for x in range(8):
            _put(a, 24 + x, y, 250, 200, 0)
    for y in range(16):
        for x in range(16):
            var d = abs(x * 2 - 15) + abs(y * 2 - 15)
            if d <= 15:
                _put(a, 32 + x, y, 40 + d * 4, 90 + d * 6, 240)
            else:
                _put(a, 32 + x, y, 0, 0, 0, 0)
    for y in range(12):
        for x in range(12):
            var rim = x < 2 or y < 2 or x >= 10 or y >= 10
            if rim:
                _put(a, 48 + x, y, 200, 200, 210)
            else:
                _put(a, 48 + x, y, 30, 30, 40)
            _put(a, 48 + x, 12 + y, 120 if y == 0 else 40, 230 if y == 0 else 180, 90 if y == 0 else 60)
    return a^


def hud_frame_list(a: SpriteAtlas) raises -> DrawList:
    """The HUD of the frame; see the module docstring."""
    var panel = a.frame_index("panel")
    var icon = a.frame_index("icon")
    var gem = a.frame_index("gem")
    var back = a.frame_index("bar_back")
    var fill = a.frame_index("bar_fill")
    var ui = Ui(Theme.dark())
    ui.begin_frame(0, 0, False, None)
    var l = DrawList()
    # top-left: a stretched panel with a row of icons and gems
    l.fill(Rect(0, 0, 480, 22), Color(0, 0, 0, 0.45))
    l.nine_slice(Rect(6, 26, 200, 96), panel, Insets(8, 8, 8, 8))
    for i in range(5):
        l.image(Rect(Float32(16 + i * 12), 36, 8, 8), icon)
    for i in range(4):
        var tint = Color(1, 1, 1, 1) if i == 0 else (Color(1, 0.5, 0.5, 1) if i == 1 else (Color(0.5, 1, 0.5, 1) if i == 2 else Color(1, 1, 1, 0.5)))
        l.image(Rect(Float32(16 + i * 50), 52, 48, 48), gem, tint)
    # top-right: a tiled panel, a squashed one, part of an image, an image cut by a clip
    l.nine_slice(Rect(262, 26, 150, 100), panel, Insets(8, 8, 8, 8), Color(1, 1, 1, 1), NineFill.tile)
    l.nine_slice(Rect(420, 26, 12, 12), panel, Insets(8, 8, 8, 8))
    l.nine_slice(Rect(420, 44, 50, 12), panel, Insets(8, 8, 8, 8))
    l.image(Rect(420, 62, 48, 48), panel, Color(1, 1, 1, 1), Rect(0.5, 0.5, 0.5, 0.5))
    l.push_clip(Rect(290, 50, 40, 30))
    l.image(Rect(280, 40, 64, 64), gem)
    l.pop_clip()
    l.fill(Rect(270, 90, 120, 20), Color(0.1, 0.2, 0.6, 0.5))
    # bottom: progress bars and image buttons, through `Ui`
    ui.list = l^
    var values = [Float32(0), Float32(0.33), Float32(0.71), Float32(1), Float32(1.4)]
    for i in range(5):
        ui.progress_bar(Rect(10, Float32(140 + i * 22), 220, 16), values[i], 0, 1, back, fill, Insets(3, 3, 3, 3))
    ui.progress_bar(Rect(250, 140, 200, 12), 0.5, 0, 1)
    _ = ui.image_button(Rect(250, 170, 40, 40), gem)
    _ = ui.image_button(Rect(300, 170, 40, 40), gem, False)
    _ = ui.image_button(Rect(350, 170, 24, 24), icon)
    ui.list.fill(Rect(250, 220, 220, 40), Color(1, 1, 1, 0.15))
    ui.list.image(Rect(260, 228, 24, 24), panel)
    ui.list.nine_slice(Rect(292, 226, 170, 28), back, Insets(3, 3, 3, 3), Color(1, 0.9, 0.8, 0.9))
    var out = DrawList()
    out.extend(ui.list)
    return out^


struct HudImageReference(Movable):
    var renderer: SceneRendererOf[DefaultPasses]
    var target: Texture
    var capture: FrameCapture
    var hud: Hud
    var req: Optional[MapRequest]

    def __init__(out self, device: Device) raises:
        var format = WGPUTextureFormat.RGBA8Unorm  # pinned, so both sides produce the same bytes
        self.renderer = SceneRendererOf[DefaultPasses](device, format, hud_frame_view())
        self.target = device.create_texture(
            HUD_FRAME_W, HUD_FRAME_H, 1, format,
            WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="hud_reference_target",
        )
        self.capture = FrameCapture(device, HUD_FRAME_W, HUD_FRAME_H)
        self.hud = Hud(device, format)
        var a = hud_frame_atlas()
        # linear sampling: with nearest, a pixel centre that falls exactly on a texel edge (a corner squashed from 8 to
        # 6 pixels, an image scaled 2.5 times) takes the texel on either side, and lavapipe and SwiftShader choose
        # differently (435 pixels off by 10 when this frame sampled nearest). Bilinear has no such edge.
        self.hud.set_images(device, image_atlas_of(a, linear=True), a.pixels)
        self.hud.set(hud_frame_list(a), Float32(HUD_FRAME_W), Float32(HUD_FRAME_H))
        self.req = None

    def __init__(out self, *, deinit move: Self):
        self.renderer = move.renderer^
        self.target = move.target^
        self.capture = move.capture^
        self.hud = move.hud^
        self.req = move.req^

    def start(mut self, device: Device) raises:
        self.renderer.begin(hud_frame_view())
        self.renderer.push(DrawItem(0, _v(0, -0.25, 0), 0.0, 0.0, 0.0, 1.0, _v(16, 0.5, 16), _v(0.6, 0.65, 0.55), self.renderer.cube, -1, MAT_COLOR))
        self.renderer.push(DrawItem(0, _v(-1.5, 1.0, 0), 0.0, 0.0, 0.0, 1.0, _v(1.2, 2.0, 1.2), _v(0.85, 0.3, 0.25), self.renderer.cube, -1, MAT_COLOR))
        self.renderer.push(DrawItem(1, _v(0, 3, 9), 0.0, 0.0, 0.0, 1.0, _v(190, 190, 190), _v(1, 1, 1), self.renderer.sphere, -1, MAT_SKY))
        self.renderer.draw(device, self.target.handle().raw, HUD_FRAME_W, HUD_FRAME_H, self.hud)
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
