# tier: integration
# The transition stage (app/transition_post.mojo) on the GPU (lavapipe) against its CPU model, game/transition.mojo's
# `transition_pixel`, pixel by pixel (ludens-engine #212): kind 0 leaves the frame as the renderer without the stage draws it;
# fade out and fade in at 0.25 and 0.75; a cross-fade of four frames from scene A to scene B, each frame against the model fed
# with the last frame read back; a straight wipe (left to right, top to bottom) and a circle at 0.5, the old side from the
# frame before. Prints the largest channel difference of each case.
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage, WGPUTextureHandle
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.device import Device
from game.access_filters import Rgb
from game.draw_item import DrawItem, MAT_COLOR
from game.camera_view import View
from game.transition import (
    TRANSITION_CIRCLE, TRANSITION_CROSS, TRANSITION_FADE_IN, TRANSITION_FADE_OUT, TRANSITION_WIPE, Transition, transition_pixel,
)
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from hud import Hud
from ui.draw import DrawList
from app.render3d import SceneRendererOf, DefaultPasses
from app.render_pass import RenderPass, AuxTarget
from app.post import PostEffect
from app.transition_post import TransitionPost

comptime W: UInt32 = 160
comptime H: UInt32 = 90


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
            out.append(p[unsafe_offset=y * pitch + x])
    cap.unmap()
    return out^


def scene[P: RenderPass, F: PostEffect, A: AuxTarget](mut r: SceneRendererOf[P, F, A], which: Int):
    """A: five coloured boxes; B: two large boxes of other colours."""
    if which == 0:
        var colors = [_v(0.85, 0.12, 0.10), _v(0.15, 0.70, 0.15), _v(0.12, 0.25, 0.85), _v(0.90, 0.80, 0.10), _v(0.5, 0.5, 0.5)]
        for i in range(5):
            r.push(DrawItem(0, _v(-4.0 + 2.0 * Float64(i), 0, -6.0), 0.0, 0.0, 0.0, 1.0, _v(1.6, 2.4, 1.0), colors[i], r.cube, -1, MAT_COLOR))
    else:
        r.push(DrawItem(0, _v(-1.5, 0.5, -5.0), 0.0, 0.0, 0.0, 1.0, _v(2.5, 3.0, 1.0), _v(0.95, 0.55, 0.05), r.cube, -1, MAT_COLOR))
        r.push(DrawItem(0, _v(2.0, -0.5, -7.0), 0.3, 0.0, 0.0, 1.0, _v(3.0, 2.0, 1.0), _v(0.10, 0.80, 0.75), r.cube, -1, MAT_COLOR))


def px(buf: List[UInt8], i: Int) -> Rgb:
    return Rgb(Float32(Int(buf[4 * i])) / 255.0, Float32(Int(buf[4 * i + 1])) / 255.0, Float32(Int(buf[4 * i + 2])) / 255.0, 1.0)


def compare(mut s: Suite, label: String, got: List[UInt8], u: SIMD[DType.float32, 8], frame: List[UInt8], prev: List[UInt8], edge_ok: Int):
    """`got` against transition_pixel(u, frame, prev); at most `edge_ok` pixels (on a wipe's edge) may take the other side."""
    var worst = 0
    var off = 0
    for y in range(Int(H)):
        for x in range(Int(W)):
            var i = y * Int(W) + x
            var want = transition_pixel(u, Float32(x) + 0.5, Float32(y) + 0.5, Float32(W), Float32(H), px(frame, i), px(prev, i))
            var d = 0
            for ch in range(3):
                d = max(d, abs(Int(got[4 * i + ch]) - Int(want[ch] * 255.0 + 0.5)))
            if d > 2:
                off += 1
            else:
                worst = max(worst, d)
    print(label, ": largest difference from the CPU model", worst, "of 255 ;", off, "pixels over 2")
    s.check(off <= edge_ok, label + ": every pixel within 2 of 255 of the CPU model (" + String(off) + " over, " + String(edge_ok) + " allowed on an edge)")


def show(mut r: SceneRendererOf[DefaultPasses, TransitionPost], which: Int, u: SIMD[DType.float32, 8], device: Device,
         target: WGPUTextureHandle, hud: Hud, mut cap: FrameCapture, view: View) raises -> List[UInt8]:
    r.post_transition = u
    r.begin(view.copy())
    scene(r, which)
    r.draw(device, target, W, H, hud)
    return read(device, cap, target)


def diff_pixels(a: List[UInt8], b: List[UInt8]) -> Int:
    var n = 0
    for i in range(0, len(a), 4):
        if a[i] != b[i] or a[i + 1] != b[i + 1] or a[i + 2] != b[i + 2]:
            n += 1
    return n


def main() raises:
    var s = Suite("transition_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var target = device.create_texture(W, H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="transition")
    var hud = Hud(device, format)
    var dl = DrawList()
    hud.set(dl, Float32(W), Float32(H))
    var cap = FrameCapture(device, W, H)
    var aspect = Real(Float32(W) / Float32(H))
    var view = View(CameraPose(_v(0, 0, 0), look_rotation(_v(0, 0, -1), _v(0, 1, 0)), 0.9, aspect, 0.1, 200.0), aspect)

    var plain = SceneRendererOf[DefaultPasses](device, format, view)
    var frames = List[List[UInt8]]()
    for which in range(2):
        plain.begin(view.copy())
        scene(plain, which)
        plain.draw(device, target.handle().raw, W, H, hud)
        frames.append(read(device, cap, target.handle().raw))
    s.check(diff_pixels(frames[0], frames[1]) > 3000, "scenes A and B differ (" + String(diff_pixels(frames[0], frames[1])) + " pixels)")

    var r = SceneRendererOf[DefaultPasses, TransitionPost](device, format, view)
    var none = SIMD[DType.float32, 8](0.0)

    var a0 = show(r, 0, none, device, target.handle().raw, hud, cap, view)
    s.eqi(diff_pixels(a0, frames[0]), 0, "kind 0: the frame is the renderer's without the stage, pixel for pixel")

    for k in [TRANSITION_FADE_OUT, TRANSITION_FADE_IN]:
        for p in [Float32(0.25), Float32(0.75)]:
            var u = SIMD[DType.float32, 8](Float32(k), p, 1, 0, 0.05, 0.1, 0.2, 0)
            var got = show(r, 0, u, device, target.handle().raw, hud, cap, view)
            compare(s, ("fade out " if k == TRANSITION_FADE_OUT else "fade in ") + String(p), got, u, frames[0], frames[0], 0)

    # cross-fade A -> B over four frames, each against the model fed with the frame shown before it
    var last = show(r, 0, none, device, target.handle().raw, hud, cap, view)
    var cf = Transition()
    cf.begin(TRANSITION_CROSS, 4 * 1000.0 / 60.0)
    for f in range(4):
        cf.step(1000.0 / 60.0)
        var u = cf.uniforms()
        var got = show(r, 1, u, device, target.handle().raw, hud, cap, view)
        compare(s, "cross-fade frame " + String(f + 1) + " (p " + String(u[1]) + ")", got, u, frames[1], last, 0)
        last = got^
    s.eqi(diff_pixels(last, frames[1]), 0, "the cross-fade ends on scene B, pixel for pixel")

    # wipes and the circle at 0.5, from A (held in prev) to B
    var angles = [Float32(0), Float32(1.5707964)]
    for i in range(3):
        var prev = show(r, 0, none, device, target.handle().raw, hud, cap, view)
        var kind = TRANSITION_CIRCLE if i == 2 else TRANSITION_WIPE
        var u = SIMD[DType.float32, 8](Float32(kind), 0.5, 1, 0, 0, 0, 0, angles[i] if i < 2 else Float32(0))
        var got = show(r, 1, u, device, target.handle().raw, hud, cap, view)
        var name = "circle 0.5" if i == 2 else ("wipe left to right 0.5" if i == 0 else "wipe top to bottom 0.5")
        compare(s, name, got, u, frames[1], prev, Int(H) if i != 2 else 64)
    s.finish()
