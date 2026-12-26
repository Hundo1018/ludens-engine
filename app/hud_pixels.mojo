"""Native side of the HUD image pixel parity (#210): render app/hud_frame.mojo (images, nine-slice panels, progress bars,
image buttons over a 3D scene) with wgpu-native, headless, and write the raw RGBA bytes (480 x 270, tightly packed, no
row padding).   hud_pixels <out.rgba>"""
from hud_frame import HudImageReference, HUD_FRAME_W, HUD_FRAME_H
from std.sys import argv
from wgpu.instance import Instance


def main() raises:
    var path = String(argv()[1])
    var device = Instance().request_adapter().request_device()
    var reference = HudImageReference(device)
    reference.start(device)
    var polls = 0
    var ptr = reference.poll()
    while ptr == 0:
        polls += 1
        if polls > 100_000_000:
            raise Error("HUD frame capture never completed")
        ptr = reference.poll()
    var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var pitch = Int(reference.pitch())
    var out = List[UInt8](capacity=Int(HUD_FRAME_W) * Int(HUD_FRAME_H) * 4)
    for y in range(Int(HUD_FRAME_H)):
        for x in range(Int(HUD_FRAME_W) * 4):
            out.append(src.unsafe_offset(y * pitch + x)[])
    reference.release()
    with open(path, "w") as f:
        f.write_bytes(out)
    print("wrote", path, len(out), "bytes")
