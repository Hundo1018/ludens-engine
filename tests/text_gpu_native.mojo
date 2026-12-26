# tier: integration
# HUD text on the GPU (lavapipe) against the CPU rasteriser of ui/sdf_font.mojo (ludens-engine #198): plain text, the same text
# with a 1.5 px outline, with a shadow, with kerning and tabular digits, drawn by app/hud.mojo's glyph pass over a cleared frame.
# The CPU model takes `append_text`'s quads in order (shadow, outline, text), computes each pixel's coverage with
# `sample` / `coverage` (the arithmetic of `render_text` and the fragment shader) and alpha-blends the quad's colour onto the
# frame without text, quad by quad as the GPU does.
# Prints the largest channel difference and how many channel values are off by more than 2 of 255.
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage, WGPUTextureHandle
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.device import Device
from game.camera_view import View
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from hud import Hud
from ui.draw import Color, DrawList, TextStyle
from ui.geom import Rect
from ui.sdf_font import GLYPH_QUAD_VERTS, GLYPH_VERT_FLOATS, SdfFont, append_text, coverage, sample
from app.render3d import SceneRendererOf, DefaultPasses

comptime W: UInt32 = 256
comptime H: UInt32 = 64
comptime TEXT = "AVATAR 1188 To 永遠"
comptime SIZE = Float32(24)


def _v(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def read(device: Device, mut cap: FrameCapture, tex: WGPUTextureHandle) raises -> List[UInt8]:
    var req = cap.capture(device, tex)
    req.wait()
    var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var out = List[UInt8]()
    for y in range(Int(H)):
        for x in range(Int(W) * 4):
            out.append(p.unsafe_offset(y * pitch + x)[])
    cap.unmap()
    return out^


def font_bytes() raises -> List[UInt8]:
    var bytes: List[UInt8]
    with open("assets/fonts/NotoSansTC-Regular-24.lfont", "r") as f:
        bytes = f.read_bytes()
    return bytes^


def _floor(v: Float32) -> Int:
    var i = Int(v)
    return i - 1 if Float32(i) > v else i


def blend_quads(mut model: List[Float32], font: SdfFont, verts: List[Float32]):
    """Each glyph quad rasterised at pixel centres and blended onto `model` (RGB, 0..1) in order."""
    var f = GLYPH_VERT_FLOATS
    for q in range(len(verts) // (f * GLYPH_QUAD_VERTS)):
        var o = q * f * GLYPH_QUAD_VERTS
        var x0 = verts[o]
        var y0 = verts[o + 1]
        var u0 = verts[o + 2]
        var v0 = verts[o + 3]
        var r = verts[o + 4]
        var g = verts[o + 5]
        var b = verts[o + 6]
        var a = verts[o + 7]
        var bias = verts[o + 8]
        var x1 = verts[o + 4 * f]
        var y1 = verts[o + 4 * f + 1]
        var u1 = verts[o + 4 * f + 2]
        var v1 = verts[o + 4 * f + 3]
        var tpp = (u1 - u0) / (x1 - x0)
        for py in range(max(0, _floor(y0)), min(Int(H) - 1, _floor(y1)) + 1):
            for px in range(max(0, _floor(x0)), min(Int(W) - 1, _floor(x1)) + 1):
                var cx = Float32(px) + 0.5
                var cy = Float32(py) + 0.5
                if cx < x0 or cx >= x1 or cy < y0 or cy >= y1:
                    continue
                var u = u0 + (cx - x0) * (u1 - u0) / (x1 - x0)
                var v = v0 + (cy - y0) * (v1 - v0) / (y1 - y0)
                var k = a * coverage(sample(font, u, v), tpp, bias)
                var i = 3 * (py * Int(W) + px)
                model[i] = model[i] * (1 - k) + r * k
                model[i + 1] = model[i + 1] * (1 - k) + g * k
                model[i + 2] = model[i + 2] * (1 - k) + b * k


def compare(mut s: Suite, label: String, got: List[UInt8], model: List[Float32], base: List[UInt8]):
    var worst = 0
    var over = 0
    var changed = 0
    for i in range(Int(W) * Int(H)):
        var moved = False
        for ch in range(3):
            var want = Int(model[3 * i + ch] * 255.0 + 0.5)
            var d = abs(Int(got[4 * i + ch]) - want)
            worst = max(worst, d)
            if d > 2:
                over += 1
            if got[4 * i + ch] != base[4 * i + ch]:
                moved = True
        if moved:
            changed += 1
    print(label, ": pixels with text", changed, "; largest difference from the CPU model", worst, "of 255 ;", over, "channel values off by more than 2")
    s.check(changed > 300, label + ": the text is drawn (" + String(changed) + " pixels)")
    s.check(worst <= 2, label + ": every channel within 2 of 255 of the CPU model")


def main() raises:
    var s = Suite("text_gpu_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var target = device.create_texture(W, H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="text")
    var hud = Hud(device, format)
    hud.set_font(device, font_bytes())
    var cap = FrameCapture(device, W, H)
    var aspect = Real(Float32(W) / Float32(H))
    var view = View(CameraPose(_v(0, 0, 0), look_rotation(_v(0, 0, -1), _v(0, 1, 0)), 0.9, aspect, 0.1, 200.0), aspect)
    var r = SceneRendererOf[DefaultPasses](device, format, view)
    var font = SdfFont(font_bytes())

    var empty = DrawList()
    hud.set(empty, Float32(W), Float32(H))
    r.begin(view.copy())
    r.draw(device, target.handle().raw, W, H, hud)
    var base = read(device, cap, target.handle().raw)
    var white = Color.rgb(1, 1, 1)
    var dark = Color(0.0, 0.0, 0.0, 1.0)

    var names = ["plain", "outline 1.5 px", "shadow 2,2 and outline 1 px", "kerning and tabular digits"]
    for kase in range(4):
        var st = TextStyle()
        if kase == 1:
            st.outline_px = 1.5
            st.outline_color = dark
        elif kase == 2:
            st.outline_px = 1
            st.outline_color = dark
            st.shadow_dx = 2
            st.shadow_dy = 2
            st.shadow_color = Color(0.1, 0.2, 0.9, 0.8)
        elif kase == 3:
            st.kerning = True
            st.tabular_digits = True
        var dl = DrawList()
        dl.text_styled(Rect(0, 0, 0, 0), TEXT, white, SIZE, st)
        hud.set(dl, Float32(W), Float32(H))
        r.begin(view.copy())
        r.draw(device, target.handle().raw, W, H, hud)
        var got = read(device, cap, target.handle().raw)
        var model = List[Float32]()
        for i in range(Int(W) * Int(H)):
            for ch in range(3):
                model.append(Float32(Int(base[4 * i + ch])) / 255.0)
        var verts = List[Float32]()
        append_text(verts, font, Rect(0, 0, 0, 0), TEXT, white, SIZE, Rect(0, 0, 0, 0), False, st)
        blend_quads(model, font, verts)
        compare(s, names[kase], got, model, base)
    s.finish()
