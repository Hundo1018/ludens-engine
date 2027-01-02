# tier: integration
# Compressed textures on a real device (#312; game/ktx2.mojo, app/textures.mojo, app/gpu_boot.mojo): lavapipe in CI, read back.
#   - a device is asked for with each format; where the adapter refuses one, the next is asked for
#   - one .ktx2 picture drawn compressed and from RGBA8: the same picture, in a quarter of the memory; the graphics driver
#     decodes the blocks here, so this does not lean on the engine's own reading of them. lavapipe samples BC7 only:
#     scripts/look_web.mjs draws ASTC and ETC2 in Chrome, whose software GPU samples all three
#   - the small levels (a wall far away and at a slant), the two pictures the renderer makes itself
#   - a look with an RGBA8 texture beside it, and a file with blocks the device does not take
from std.collections import Set
from std.math import log10
from harness.runner import Suite
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from app.gpu_boot import EngineBoot
from app.look_apply import LookApplied, look_caps, look_fits
from app.render3d import DefaultPasses, SceneRendererOf
from app.textures import box_levels, checker_base
from game.camera_view import View
from game.draw_item import DrawItem, MAT_UV
from game.ktx2 import Ktx2, TextureFormat, parse_ktx2
from game.look import Look
from geometry.vec import Real, Vec3
from hud import Hud
from procedural.camera_math import CameraPose, look_rotation

comptime W = 256
comptime H = 256
comptime R = SceneRendererOf[DefaultPasses]


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def file(name: String) raises -> Ktx2:
    with open("tests/data/ktx2/" + name + ".ktx2", "r") as h:
        return parse_ktx2(h.read_bytes())


def boot(first: TextureFormat) raises -> EngineBoot:
    var b = EngineBoot("ktx2_test", first)
    for _ in range(1000):
        if b.step():
            return b^
    raise Error("no device after 1000 steps")


def draw(b: EngineBoot, look: Look, layer: Int, far: Bool, offers: TextureFormat) raises -> Tuple[List[UInt8], Int]:
    """A wall with texture `layer`, from the front, or far away and at a slant; and the bytes of the renderer's textures."""
    var eye = v3(1.0, 9.0, 12.0) if far else v3(0, 0, 1.45)
    var view = View(CameraPose(eye, look_rotation(v3(0, 0, 0) - eye, v3(0, 1, 0)), 1.0, 1.0, 0.1, 200.0), W / H)
    ref device = b.device()
    var hud = Hud(device, WGPUTextureFormat.RGBA8Unorm)
    var target = device.create_texture(W, H, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="ktx2_test")
    var r = R(device, WGPUTextureFormat.RGBA8Unorm, view, UInt32(look.texture_layers()), look_caps(look), look.texture_format(offers))
    var on = LookApplied()
    r.begin(view)
    on.apply(r, device, look)
    r.push(DrawItem(0, v3(0, 0, 0), 0.0, 0.0, 0.0, 1.0, v3(24, 0.5, 24) if far else v3(2, 2, 0.5), v3(1, 1, 1), 0, material=MAT_UV, layer=layer))
    r.draw(device, target.handle().raw, W, H, hud)
    var cap = FrameCapture(device, W, H)
    var req = cap.capture(device, target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var out = List[UInt8](capacity=W * H * 4)
    for y in range(H):
        for x in range(W * 4):
            out.append(px.unsafe_offset(y * pitch + x)[])
    cap.unmap()
    _ = target.handle()  # the texture is alive until the copy is done
    return (out^, r.textures.bytes())


def psnr(a: List[UInt8], b: List[UInt8]) -> Float64:
    var sum = 0
    for i in range(len(a)):
        sum += (Int(a[i]) - Int(b[i])) ** 2
    if sum == 0:
        return 99.0
    return 10.0 * log10(255.0 * 255.0 * Float64(len(a)) / Float64(sum))


def colours(px: List[UInt8]) -> Int:
    """How many different colours the picture has (a wall that was not drawn has one)."""
    var seen = Set[Int]()
    for i in range(0, len(px), 4):
        seen.add(Int(px[i]) << 16 | Int(px[i + 1]) << 8 | Int(px[i + 2]))
    return len(seen)


def main() raises:
    var s = Suite("ktx2_native")
    var plain = boot(TextureFormat.rgba8)
    s.check(plain.texture_format == TextureFormat.rgba8, "a device asked for without compressed textures")
    var names: List[String] = ["paint_u", "paint_e", "fade_u", "fade_e"]
    var formats: List[TextureFormat] = [TextureFormat.astc, TextureFormat.bc7, TextureFormat.etc2]
    var want = List[List[UInt8]]()  # per file: near, far
    for n in names:
        var look = Look()
        look.set_texture(2, file(n))
        for far in [False, True]:
            var got = draw(plain, look, 2, far, TextureFormat.rgba8)
            s.check(colours(got[0]) > 20, n + " in RGBA8 is a picture: " + String(colours(got[0])) + " colours")
            s.eqi(got[1], 3 * 349524, "its bytes: three layers of nine levels")
            want.append(got[0].copy())
    var checker = draw(plain, Look(), 1, False, TextureFormat.rgba8)[0].copy()
    for f in formats:
        var b = boot(f)
        if b.texture_format != f:
            print("ktx2_native: this adapter does not sample " + f.word() + ", got " + b.texture_format.word())
            s.check(f != TextureFormat.bc7, "BC7, which lavapipe and every desktop GPU sample")
            continue
        for i in range(len(names)):
            var look = Look()
            look.set_texture(2, file(names[i]))
            s.check(look.texture_format(f) == f, "kept compressed")
            for far in [False, True]:
                var got = draw(b, look, 2, far, f)
                var q = psnr(got[0], want[2 * i + Int(far)])
                s.check(q > 33.0, names[i] + " drawn from " + f.word() + (" far away" if far else "") + ": PSNR " + String(round(q, 1)) + " dB against RGBA8")
                s.eqi(got[1], 3 * 87408, "a quarter of the bytes")
        var look = Look()
        look.set_texture(2, file("paint_u"))
        s.check(psnr(draw(b, look, 1, False, f)[0], checker) > 45.0, "the renderer's own checker")
        # an RGBA8 texture beside it: both in RGBA8, the same bytes as on the device without
        look.set_texture(3, box_levels(checker_base()))
        s.check(look.texture_format(f) == TextureFormat.rgba8, "beside an RGBA8 texture: RGBA8")
        s.check(psnr(draw(b, look, 2, False, f)[0], want[0]) > 98.0, "and the picture of the plain device")
    # when a renderer has to be built again
    var look = Look()
    look.set_texture(2, file("paint_u"))
    var view = View(CameraPose(v3(0, 0, 2), look_rotation(v3(0, 0, -2), v3(0, 1, 0)), 1.0, 1.0, 0.1, 200.0), W / H)
    var r = R(plain.device(), WGPUTextureFormat.RGBA8Unorm, view, UInt32(3), look_caps(look))
    s.check(look_fits(r, look, LookApplied()), "an RGBA8 renderer fits a device that samples nothing compressed")
    s.check(not look_fits(r, look, LookApplied(), TextureFormat.bc7), "and not one that samples BC7")
    s.finish()
