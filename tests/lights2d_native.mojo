# tier: integration
# 2D lights (#218) in the sprite pass on native wgpu (lavapipe in CI), 480 x 270, read back:
#   - off is off: a lit layer with lights disabled is the same bytes as the layer unlit
#   - lights on: every 15th pixel of a full-screen white sprite against the CPU reference light_at (game/lights2d.mojo)
#     at the pixel centre's world point, within 2 of 255
#   - an unlit layer over it does not change; an additive lit sprite is lit too
#   - the cost of 10 000 lit sprites under 64 lights (printed; lavapipe is a CPU rasteriser)
from std.time import perf_counter_ns
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.device import Device
from game.camera_view import View
from game.lights2d import Light2D, light_at
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import BLEND_ADD, DrawLayers, Sprite
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from geometry.quat import Quat
from hud import Hud
from ui.draw import DrawList
from app.render3d import SceneRendererOf
from app.sprite_pass import SpritePass

comptime W: UInt32 = 480
comptime H: UInt32 = 270
comptime PPU = 16.0


def view() -> View:
    var aspect = Real(Float32(W) / Float32(H))
    return View(CameraPose(Vec3(0.0, 0.0, 10.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 0.9, aspect, 0.1, 100.0), aspect)


def atlas() -> SpriteAtlas:
    """8 x 8 white frame 0, 8 x 8 mid grey (128) frame 1, pivot at the centre."""
    var a = SpriteAtlas(16, 8)
    _ = a.add_frame("white", AtlasFrame(0, 0, 8, 8, 4, 4, 100))
    _ = a.add_frame("grey", AtlasFrame(8, 0, 8, 8, 4, 4, 100))
    for y in range(8):
        for x in range(16):
            var o = (y * 16 + x) * 4
            var v = UInt8(255) if x < 8 else UInt8(128)
            a.pixels[o] = v
            a.pixels[o + 1] = v
            a.pixels[o + 2] = v
            a.pixels[o + 3] = 255
    return a^


def read_back(device: Device, mut cap: FrameCapture, target: Texture) raises -> List[UInt8]:
    var req = cap.capture(device, target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var out = List[UInt8]()
    for y in range(Int(H)):
        for x in range(Int(W) * 4):
            out.append(px[unsafe_offset=y * pitch + x])
    cap.unmap()
    return out^


def frame(device: Device, mut cap: FrameCapture, target: Texture, hud: Hud, mut r: SceneRendererOf[SpritePass], sprites: List[Sprite], layers: DrawLayers) raises -> List[UInt8]:
    r.passes.sprites = sprites.copy()
    r.passes.layers = layers.copy()
    r.begin(view())
    r.draw(device, target.handle().raw, W, H, hud)
    return read_back(device, cap, target)


def equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def expect(v: Float32) -> Int:
    var c = Float64(v)
    c = 0.0 if c < 0.0 else (1.0 if c > 1.0 else c)
    return Int(c * 255.0 + 0.5)


def main() raises:
    var s = Suite("lights2d_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var target = device.create_texture(W, H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="lights")
    var hud = Hud(device, format)
    var dl = DrawList()
    hud.set(dl, Float32(W), Float32(H))
    var cap = FrameCapture(device, W, H)
    var rig = SceneRendererOf[SpritePass](device, WGPUTextureFormat.RGBA8Unorm, view())
    var a0 = rig.passes.add_atlas(device, atlas())
    var half_h = Float64(H) / (2.0 * PPU)
    var half_w = half_h * Float64(W) / Float64(H)
    rig.passes.half_height = half_h
    rig.passes.ppu = PPU
    var layers = DrawLayers.standard()
    var world = layers.index("world")
    var ui = layers.index("ui")
    var full = List[Sprite]()
    var bg = Sprite(1, 0.0, 0.0, world, a0, 0)
    bg.scale_x = Float64(W) / 8.0
    bg.scale_y = Float64(H) / 8.0
    full.append(bg)

    var unlit = frame(device, cap, target, hud, rig, full, layers)
    var lit_layers = layers.copy()
    lit_layers.set_lit(world, True)
    var off = frame(device, cap, target, hud, rig, full, lit_layers)
    s.check(equal(unlit, off), "lights disabled on a lit layer: the same bytes as the layer unlit")

    ref L = rig.passes.lights
    L.enabled = True
    L.set_ambient(0.15, 0.1, 0.2)
    L.lights.append(Light2D(3.0, 2.0, 9.0, 1.0, 0.6, 0.3, 1.2))
    var spot = Light2D(-12.0, -6.0, 20.0, 0.3, 0.5, 1.0, 1.5)
    spot.spot(0.35, 0.15, 0.45)
    L.lights.append(spot)
    var on = frame(device, cap, target, hud, rig, full, lit_layers)
    var worst = 0
    var n = 0
    for py in range(7, Int(H), 15):
        for px in range(7, Int(W), 15):
            var wx = ((Float64(px) + 0.5) / Float64(W) * 2.0 - 1.0) * half_w
            var wy = (1.0 - (Float64(py) + 0.5) / Float64(H) * 2.0) * half_h
            var c = light_at(rig.passes.lights, wx, wy)
            var o = (py * Int(W) + px) * 4
            worst = max(worst, abs(Int(on[o]) - expect(c[0])))
            worst = max(worst, abs(Int(on[o + 1]) - expect(c[1])))
            worst = max(worst, abs(Int(on[o + 2]) - expect(c[2])))
            n += 1
    print("lit frame against light_at:", n, "pixels, worst channel difference", worst, "of 255")
    s.check(worst <= 2, "lit pixels match the CPU reference within 2 / 255 (" + String(worst) + ")")
    var centre = (135 * Int(W) + 240) * 4
    s.check(Int(on[centre]) != Int(unlit[centre]), "lights change the lit layer")

    var with_ui = full.copy()
    var badge = Sprite(2, 0.0, 0.0, ui, a0, 1)
    badge.scale_x = 4.0
    badge.scale_y = 4.0
    with_ui.append(badge)
    var fu = frame(device, cap, target, hud, rig, with_ui, lit_layers)
    s.check(Int(fu[centre]) == 128 and Int(fu[centre + 1]) == 128 and Int(fu[centre + 2]) == 128, "an unlit layer (ui) over it keeps its texels (128)")

    var add = full.copy()
    var glow = Sprite(3, 3.0, 2.0, world, a0, 1)
    glow.blend = BLEND_ADD
    glow.order = 1
    add.append(glow)
    var fa = frame(device, cap, target, hud, rig, add, lit_layers)
    var gx = 240 + 48
    var gy = 135 - 32
    var go = (gy * Int(W) + gx) * 4
    var c = light_at(rig.passes.lights, 3.0 + 0.5 / PPU, 2.0 - 0.5 / PPU)
    print("additive lit sprite at the light: ", Int(fa[go]), "expected at least", expect(c[0]))
    s.check(Int(fa[go]) >= Int(on[go]) and Int(fa[go]) == 255, "an additive lit sprite adds on top (saturates to 255 at the light)")

    # cost: 10 000 small lit sprites, 64 lights
    for i in range(62):
        L.lights.append(Light2D(Float64(i % 16) * 2.0 - 15.0, Float64(i // 16) * 2.0 - 4.0, 3.0, 0.5, 0.5, 0.5, 0.5))
    var many = List[Sprite]()
    for i in range(10000):
        many.append(Sprite(10 + i, Float64(i % 100) * 0.3 - 15.0, Float64(i // 100) * 0.08 - 4.0, world, a0, i % 2))
    _ = frame(device, cap, target, hud, rig, many, lit_layers)
    var t0 = perf_counter_ns()
    for _ in range(5):
        _ = frame(device, cap, target, hud, rig, many, lit_layers)
    var lit_ms = Float64(perf_counter_ns() - t0) / 5e6
    t0 = perf_counter_ns()
    for _ in range(5):
        _ = frame(device, cap, target, hud, rig, many, layers)
    var unlit_ms = Float64(perf_counter_ns() - t0) / 5e6
    print("10k sprites, 64 lights, lavapipe frame + read-back: lit", lit_ms, "ms, unlit", unlit_ms, "ms")
    s.check(rig.passes.lights.dropped == 0, "64 lights: none dropped")
    s.finish()
