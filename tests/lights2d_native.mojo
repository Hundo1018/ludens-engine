# tier: integration
# 2D lights (#218) in the sprite pass on native wgpu (lavapipe in CI), 480 x 270, read back:
#   - off is off: a lit layer with lights disabled is the same bytes as the layer unlit
#   - lights on: every 15th pixel of a full-screen white sprite against the CPU reference light_at (game/lights2d.mojo)
#     at the pixel centre's world point, within 2 of 255
#   - an unlit layer over it does not change; an additive lit sprite is lit too
#   - a mesh part on the lit layer (two triangles over the frame) against light_at, like the sprite
#   - a normal-mapped atlas (.latlas v2 page): the same frame against light_at with the texel's normal, also turned
#     90 degrees and mirrored on x with the sprite; and the packer's v2 file read back with parse_latlas
#   - shadows: occluders with no light casting shadows leave the frame's bytes alone; with shadows on, every 15th
#     pixel against light_at (which tests the same segments); a pixel behind the box gets only the other lights
#   - the cost of 10 000 lit sprites under 64 lights (printed; lavapipe is a CPU rasteriser)
from std.time import perf_counter_ns
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.device import Device
from game.camera_view import View
from game.lights2d import Light2D, Lights2D, light_at
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprite_atlas import parse_latlas
from game.sprites import BLEND_ADD, DrawLayers, Sprite, SpriteMeshes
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


def normal_atlas() -> SpriteAtlas:
    """atlas() with a normal map page: every texel's normal (0.6, 0, 0.8), stored as (204, 128, 230)."""
    var a = atlas()
    a.normals = List[UInt8](length=len(a.pixels), fill=0)
    for i in range(len(a.pixels) // 4):
        a.normals[4 * i] = 204
        a.normals[4 * i + 1] = 128
        a.normals[4 * i + 2] = 230
        a.normals[4 * i + 3] = 255
    return a^


def decoded() -> Tuple[Float32, Float32, Float32]:
    """The normal the shader gets from (204, 128, 230): byte / 255 * 2 - 1, normalised."""
    var x = Float32(204) / Float32(255) * 2.0 - 1.0
    var y = Float32(128) / Float32(255) * 2.0 - 1.0
    var z = Float32(230) / Float32(255) * 2.0 - 1.0
    var l = (x * x + y * y + z * z) ** 0.5
    return (x / l, y / l, z / l)


def worst_against(px_bytes: List[UInt8], lights: Lights2D, half_w: Float64, half_h: Float64, normals: Bool, nx: Float32, ny: Float32, nz: Float32) -> Int:
    """Worst channel difference, every 15th pixel, between the frame and light_at at the pixel centre."""
    var worst = 0
    for py in range(7, Int(H), 15):
        for px in range(7, Int(W), 15):
            var wx = ((Float64(px) + 0.5) / Float64(W) * 2.0 - 1.0) * half_w
            var wy = (1.0 - (Float64(py) + 0.5) / Float64(H) * 2.0) * half_h
            var c = light_at(lights, wx, wy, nx, ny, nz) if normals else light_at(lights, wx, wy)
            var o = (py * Int(W) + px) * 4
            worst = max(worst, abs(Int(px_bytes[o]) - expect(c[0])))
            worst = max(worst, abs(Int(px_bytes[o + 1]) - expect(c[1])))
            worst = max(worst, abs(Int(px_bytes[o + 2]) - expect(c[2])))
    return worst


def read_back(device: Device, mut cap: FrameCapture, target: Texture) raises -> List[UInt8]:
    var req = cap.capture(device, target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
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

    # a mesh part on the lit layer: two triangles over the whole frame with the white frame's texels
    var mesh_sp = Sprite(4, 0.0, 0.0, world, a0, 0)
    mesh_sp.mesh = 0
    rig.passes.meshes = SpriteMeshes()
    _ = rig.passes.meshes.begin()
    for k in [0, 1, 2, 2, 1, 3]:
        var mx = half_w if k & 1 else -half_w
        var my = half_h if k & 2 else -half_h
        rig.passes.meshes.add(mx, my, Float32(0.375) if k & 1 else Float32(0.125), Float32(0.25) if k & 2 else Float32(0.75))
    var only_mesh = List[Sprite]()
    only_mesh.append(mesh_sp)
    var fm = frame(device, cap, target, hud, rig, only_mesh, lit_layers)
    var wm = worst_against(fm, rig.passes.lights, half_w, half_h, False, 0.0, 0.0, 1.0)
    print("lit mesh against light_at: worst channel difference", wm, "of 255")
    s.check(wm <= 2, "a mesh part on the lit layer is lit like a sprite (" + String(wm) + " / 255)")
    var fmu = frame(device, cap, target, hud, rig, only_mesh, layers)
    s.check(Int(fmu[centre]) == 255, "the same mesh on an unlit layer keeps its white texels")

    # a normal-mapped atlas (normal (0.6, 0, 0.8) everywhere)
    var a1 = rig.passes.add_atlas(device, normal_atlas())
    var nf = List[Sprite]()
    var nbg = Sprite(5, 0.0, 0.0, world, a1, 0)
    nbg.scale_x = Float64(W) / 8.0
    nbg.scale_y = Float64(H) / 8.0
    nf.append(nbg)
    var nn = decoded()
    var fnm = frame(device, cap, target, hud, rig, nf, lit_layers)
    var wn = worst_against(fnm, rig.passes.lights, half_w, half_h, True, nn[0], nn[1], nn[2])
    print("normal-mapped sprite against light_at with its normal: worst", wn, "of 255")
    s.check(wn <= 2, "normal map: the frame matches light_at with the texel's normal (" + String(wn) + " / 255)")
    var wflat = worst_against(fnm, rig.passes.lights, half_w, half_h, False, 0.0, 0.0, 1.0)
    s.check(wflat > 10, "normal map: the frame differs from the same lights without it (" + String(wflat) + " / 255)")
    var rf = List[Sprite]()
    var rbg = Sprite(6, 0.0, 0.0, world, a1, 0)
    rbg.scale_x = Float64(H) / 8.0 + 1.0
    rbg.scale_y = Float64(W) / 8.0 + 1.0
    rbg.angle = 1.5707963267948966
    rf.append(rbg)
    var fr = frame(device, cap, target, hud, rig, rf, lit_layers)
    var wr = worst_against(fr, rig.passes.lights, half_w, half_h, True, -nn[1], nn[0], nn[2])
    s.check(wr <= 2, "normal map on a sprite turned 90 degrees: the normal turns with it (" + String(wr) + " / 255)")
    var xf = List[Sprite]()
    var xbg = nbg
    xbg.flip_x = True
    xf.append(xbg)
    var fx = frame(device, cap, target, hud, rig, xf, lit_layers)
    var wxf = worst_against(fx, rig.passes.lights, half_w, half_h, True, -nn[0], nn[1], nn[2])
    s.check(wxf <= 2, "normal map on a sprite mirrored on x: the normal mirrors (" + String(wxf) + " / 255)")
    var nmesh = mesh_sp
    nmesh.atlas = a1
    var nm_list = List[Sprite]()
    nm_list.append(nmesh)
    var fnmesh = frame(device, cap, target, hud, rig, nm_list, lit_layers)
    var wnm = worst_against(fnmesh, rig.passes.lights, half_w, half_h, True, nn[0], nn[1], nn[2])
    s.check(wnm <= 2, "normal map on a mesh part: shaded with the normal as drawn (" + String(wnm) + " / 255)")
    with open("build/sprites_selftest_normals.latlas", "r") as f:
        var packed = parse_latlas(f.read_bytes())
        s.check(packed.has_normals() and len(packed.normals) == packed.width * packed.height * 4, "pack_atlas's v2 file: parse_latlas reads the normal page")
    rig.passes.meshes = SpriteMeshes()

    # shadows: a box and a wall; first no light casts shadows, then the point light does
    L.add_box(5.0, 0.0, 6.0, 3.0)
    L.add_segment(-4.0, -5.0, -2.0, 4.0)
    var no_cast = frame(device, cap, target, hud, rig, full, lit_layers)
    s.check(equal(no_cast, on), "occluders without a light that casts shadows: the same bytes as without occluders")
    L.lights[0].shadows = True
    L.lights[1].shadows = True
    var shadowed = frame(device, cap, target, hud, rig, full, lit_layers)
    var mism = 0
    var worst_s = 0
    var ns = 0
    for py in range(7, Int(H), 15):
        for px in range(7, Int(W), 15):
            var wx = ((Float64(px) + 0.5) / Float64(W) * 2.0 - 1.0) * half_w
            var wy = (1.0 - (Float64(py) + 0.5) / Float64(H) * 2.0) * half_h
            var c = light_at(rig.passes.lights, wx, wy)
            var o = (py * Int(W) + px) * 4
            var d = max(abs(Int(shadowed[o]) - expect(c[0])), abs(Int(shadowed[o + 1]) - expect(c[1])), abs(Int(shadowed[o + 2]) - expect(c[2])))
            if d > 2:
                mism += 1
            else:
                worst_s = max(worst_s, d)
            ns += 1
    print("shadowed frame against light_at:", ns, "pixels,", mism, "differ by more than 2 (on a shadow edge), worst of the rest", worst_s)
    s.check(mism <= 3 and worst_s <= 2, "shadows match the CPU reference (" + String(mism) + " edge pixels of " + String(ns) + ")")
    # (7.5, 1.5) is behind the box from the point light at (3, 2): only the spot (which also casts) and ambient reach
    var bxp = Int((7.5 / half_w + 1.0) * 0.5 * Float64(W))
    var byp = Int((1.0 - 1.5 / half_h) * 0.5 * Float64(H))
    var bo = (byp * Int(W) + bxp) * 4
    s.check(Int(shadowed[bo]) < Int(on[bo]) - 20, "behind the box the point light is gone (" + String(Int(on[bo])) + " -> " + String(Int(shadowed[bo])) + ")")
    L.lights[0].shadows = False
    L.lights[1].shadows = False
    L.occluders.clear()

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
    for i in range(16):
        L.add_box(Float64(i) * 1.8 - 14.0, -1.0, Float64(i) * 1.8 - 13.5, -0.5)
    for i in range(len(L.lights)):
        L.lights[i].shadows = True
    t0 = perf_counter_ns()
    for _ in range(5):
        _ = frame(device, cap, target, hud, rig, many, lit_layers)
    var shadow_ms = Float64(perf_counter_ns() - t0) / 5e6
    print("the same with 64 segments and every light casting shadows:", shadow_ms, "ms")
    s.check(rig.passes.lights.dropped == 0, "64 lights: none dropped")
    s.finish()
