"""Native side of the 2D pixel parity (#191, #218): render app/sprite_frame.mojo (sprites, tilemap, mesh, lights, normal
map, shadows) with wgpu-native, headless, and write the raw RGBA bytes (480 x 270, tightly packed, no row padding).
sprite_pixels <out.rgba>"""
from sprite_frame import SpriteReference, SPRITE_FRAME_W, SPRITE_FRAME_H
from std.sys import argv
from wgpu.instance import Instance


def main() raises:
    var path = String(argv()[1])
    var device = Instance().request_adapter().request_device()
    var reference = SpriteReference(device)
    reference.start(device)
    var polls = 0
    var ptr = reference.poll()
    while ptr == 0:
        polls += 1
        if polls > 100_000_000:
            raise Error("sprite frame capture never completed")
        ptr = reference.poll()
    var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
    var pitch = Int(reference.pitch())
    var out = List[UInt8](capacity=Int(SPRITE_FRAME_W) * Int(SPRITE_FRAME_H) * 4)
    for y in range(Int(SPRITE_FRAME_H)):
        for x in range(Int(SPRITE_FRAME_W) * 4):
            out.append(src.unsafe_offset(y * pitch + x)[])
    reference.release()
    with open(path, "w") as f:
        f.write_bytes(out)
    print("wrote", path, len(out), "bytes")
