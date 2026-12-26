# tier: integration
# HUD images and nine-slice panels (#210) on native wgpu (lavapipe in CI), 320 x 240, read back. The batches are tested
# without a GPU in tests/ui_image.mojo; here:
#   - a HUD without image commands draws the same bytes with and without an image atlas set
#   - an image at 1:1 with nearest sampling shows the atlas's texels exactly
#   - a nine-slice panel at three sizes: its four 8 x 8 corners are the same pixels each time
#   - painter order: a fill after an image covers it; text-free image button and progress bar draw where expected
#   - translucent fills are blended in draw order (#320): alpha 0.4 black darkens by 40 %, alpha 0 leaves the frame as
#     it was, alpha 1 is solid, and a translucent fill over the 3D scene keeps the scene visible under it
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.device import Device
from game.camera_view import View
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from geometry.vec import Real, Vec3
from geometry.quat import Quat
from procedural.camera_math import CameraPose
from hud import Hud
from ui.draw import Color, DrawList
from ui.geom import Insets, Rect
from ui.immediate import Theme, Ui
from app.render3d import SceneRendererOf, DefaultPasses
from app.ui_images import image_atlas_of

comptime W: UInt32 = 320
comptime H: UInt32 = 240


def view() -> View:
    var aspect = Real(Float32(W) / Float32(H))
    return View(CameraPose(Vec3(0.0, 0.0, 10.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 0.9, aspect, 0.1, 100.0), aspect)


def atlas() -> SpriteAtlas:
    """A 32 x 24 page. Frame "panel": 24 x 24 at (0, 0), texel (x, y) = (x * 10, y * 10, region * 60 + 15) where region
    is 0..8 of the 8-pixel grid (corners 0, 2, 6, 8). Frame "icon": 8 x 8 at (24, 0), solid (250, 200, 0)."""
    var a = SpriteAtlas(32, 24)
    _ = a.add_frame("panel", AtlasFrame(0, 0, 24, 24, 0, 0, 100))
    _ = a.add_frame("icon", AtlasFrame(24, 0, 8, 8, 0, 0, 100))
    for y in range(24):
        for x in range(32):
            var o = (y * 32 + x) * 4
            if x < 24:
                a.pixels[o] = UInt8(x * 10)
                a.pixels[o + 1] = UInt8(y * 10)
                a.pixels[o + 2] = UInt8(((y // 8) * 3 + x // 8) * 60 % 240 + 15)
            elif y < 8:
                a.pixels[o] = 250
                a.pixels[o + 1] = 200
                a.pixels[o + 2] = 0
            a.pixels[o + 3] = 255
    return a^


def read_back(device: Device, mut cap: FrameCapture, target: Texture) raises -> List[UInt8]:
    var req = cap.capture(device, target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var out = List[UInt8]()
    for y in range(Int(H)):
        for x in range(Int(W) * 4):
            out.append(px.unsafe_offset(y * pitch + x)[])
    cap.unmap()
    return out^


def frame(device: Device, mut cap: FrameCapture, target: Texture, mut hud: Hud, list: DrawList) raises -> List[UInt8]:
    var r = SceneRendererOf[DefaultPasses](device, WGPUTextureFormat.RGBA8Unorm, view())
    hud.set(list, Float32(W), Float32(H))
    r.begin(view())
    r.draw(device, target.handle().raw, W, H, hud)
    return read_back(device, cap, target)


def rgb(a: List[UInt8], x: Int, y: Int) -> Int:
    var o = (y * Int(W) + x) * 4
    return (Int(a[o]) << 16) | (Int(a[o + 1]) << 8) | Int(a[o + 2])


def block_equal(a: List[UInt8], ax: Int, ay: Int, b: List[UInt8], bx: Int, by: Int, n: Int) -> Bool:
    for y in range(n):
        for x in range(n):
            if rgb(a, ax + x, ay + y) != rgb(b, bx + x, by + y):
                return False
    return True


def equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def main() raises:
    var s = Suite("hud_images_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var target = device.create_texture(W, H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="hud_images")
    var cap = FrameCapture(device, W, H)
    var a = atlas()
    var panel = a.frame_index("panel")
    var icon = a.frame_index("icon")
    var plain = Hud(device, format)
    var with_images = Hud(device, format)
    with_images.set_images(device, image_atlas_of(a), a.pixels)

    var old = DrawList()
    old.fill(Rect(10, 10, 100, 40), Color.rgb(0.2, 0.3, 0.4))
    old.stroke(Rect(10, 10, 100, 40), Color.rgb(1, 1, 1), 2)
    old.fill(Rect(40, 20, 30, 10), Color(1, 0, 0, 1))
    var f_plain = frame(device, cap, target, plain, old)
    var f_img = frame(device, cap, target, with_images, old)
    s.check(equal(f_plain, f_img), "a HUD without image commands: the same bytes with and without an image atlas")
    s.eqi(with_images.draws(), 1, "and one draw call")

    # #320: rectangles blend by their alpha.
    var base = DrawList()
    base.fill(Rect(0, 0, Float32(W), Float32(H)), Color.rgb(0.8, 0.4, 0.2))
    var f_base = frame(device, cap, target, plain, base)
    var dim = DrawList()
    dim.fill(Rect(0, 0, Float32(W), Float32(H)), Color.rgb(0.8, 0.4, 0.2))
    dim.fill(Rect(0, 0, Float32(W), Float32(H)), Color(0, 0, 0, 0.4))
    var f_dim = frame(device, cap, target, plain, dim)
    var o = (120 * Int(W) + 160) * 4
    print("hud blend: base", Int(f_base[o]), Int(f_base[o + 1]), Int(f_base[o + 2]), "dimmed", Int(f_dim[o]), Int(f_dim[o + 1]), Int(f_dim[o + 2]))
    s.check(Int(f_base[o]) == 204 and Int(f_base[o + 1]) == 102 and Int(f_base[o + 2]) == 51, "an opaque fill writes its colour (204, 102, 51)")
    var near = True
    var want = [122, 61, 31]
    for c in range(3):
        if abs(Int(f_dim[o + c]) - want[c]) > 1:
            near = False
    s.check(near, "alpha 0.4 black over it: 60 % of each channel, (122, 61, 31) within 1")
    var clear = DrawList()
    clear.fill(Rect(0, 0, Float32(W), Float32(H)), Color.rgb(0.8, 0.4, 0.2))
    clear.fill(Rect(0, 0, Float32(W), Float32(H)), Color(1, 1, 1, 0))
    s.check(equal(frame(device, cap, target, plain, clear), f_base), "alpha 0 changes no byte")
    var solid = DrawList()
    solid.fill(Rect(0, 0, Float32(W), Float32(H)), Color.rgb(0.8, 0.4, 0.2))
    solid.fill(Rect(0, 0, Float32(W), Float32(H)), Color(0.8, 0.4, 0.2, 0.4))
    s.check(equal(frame(device, cap, target, plain, solid), f_base), "a translucent fill of the same colour changes no byte")
    var empty = DrawList()
    var f_scene = frame(device, cap, target, plain, empty)
    var veil = DrawList()
    veil.fill(Rect(0, 0, Float32(W), Float32(H)), Color(0, 0, 0, 0.4))
    var f_veil = frame(device, cap, target, plain, veil)
    var darker = 0
    var black = 0
    for i in range(0, len(f_scene), 4):
        if Int(f_veil[i]) + Int(f_veil[i + 1]) + Int(f_veil[i + 2]) < Int(f_scene[i]) + Int(f_scene[i + 1]) + Int(f_scene[i + 2]):
            darker += 1
        if Int(f_veil[i]) + Int(f_veil[i + 1]) + Int(f_veil[i + 2]) == 0 and Int(f_scene[i]) + Int(f_scene[i + 1]) + Int(f_scene[i + 2]) > 0:
            black += 1
    print("hud blend: veil over the scene, darker pixels", darker, "of", Int(W * H), "turned black", black)
    s.check(darker > Int(W * H) // 2 and black == 0, "a 0.4 black veil over the 3D scene darkens it and turns no lit pixel black")

    var one = DrawList()
    one.image(Rect(100, 100, 24, 24), panel)
    var f1 = frame(device, cap, target, with_images, one)
    s.check(rgb(f1, 100, 100) == (0 << 16 | 0 << 8 | 15) and rgb(f1, 123, 123) == (230 << 16 | 230 << 8 | 15), "an image at 1:1 shows the atlas texels: (0, 0, 15) at its top-left, (230, 230, 15) at its bottom-right")
    s.check(rgb(f1, 112, 105) == (120 << 16 | 50 << 8 | 75), "and (120, 50, 75) at texel (12, 5)")

    # nine-slice at three sizes, corners compared pixel by pixel against the 1:1 image's corners
    var rects = [Rect(10, 10, 40, 30), Rect(60, 10, 200, 120), Rect(10, 140, 24, 90)]
    var corners_ok = True
    for i in range(3):
        var l = DrawList()
        l.nine_slice(rects[i], panel, Insets(8, 8, 8, 8))
        var f = frame(device, cap, target, with_images, l)
        var r = rects[i]
        var x0 = Int(r.x)
        var y0 = Int(r.y)
        var x1 = Int(r.x + r.w) - 8
        var y1 = Int(r.y + r.h) - 8
        if not (block_equal(f, x0, y0, f1, 100, 100, 8) and block_equal(f, x1, y0, f1, 116, 100, 8) and block_equal(f, x0, y1, f1, 100, 116, 8) and block_equal(f, x1, y1, f1, 116, 116, 8)):
            corners_ok = False
            print("corners differ at size", r.w, "x", r.h)
    s.check(corners_ok, "nine-slice at 40 x 30, 200 x 120 and 24 x 90: all four 8 x 8 corners equal the image's own corners")

    var ord = DrawList()
    ord.image(Rect(10, 10, 16, 16), icon)
    ord.fill(Rect(14, 14, 4, 4), Color.rgb(0, 1, 0))
    var fo = frame(device, cap, target, with_images, ord)
    s.check(rgb(fo, 12, 12) == (250 << 16 | 200 << 8) and rgb(fo, 15, 15) == (0 << 16 | 255 << 8 | 0), "a fill after an image covers it (painter order)")
    s.eqi(with_images.draws(), 2, "image then fill: two draws")

    var ui = Ui(Theme.dark())
    ui.begin_frame(0, 0, False, None)
    ui.progress_bar(Rect(20, 200, 200, 24), 0.5, 0, 1, panel, icon, Insets(2, 2, 2, 2))
    _ = ui.image_button(Rect(250, 200, 24, 24), icon)
    var fu = frame(device, cap, target, with_images, ui.list)
    s.check(rgb(fu, 110, 212) == (250 << 16 | 200 << 8) and rgb(fu, 130, 212) != (250 << 16 | 200 << 8), "progress bar at 0.5: the fill panel ends at x 120")
    s.check(rgb(fu, 262, 212) == (250 << 16 | 200 << 8), "the image button shows its image")
    s.finish()
