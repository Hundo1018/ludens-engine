"""Native side of the tier 3 frames (#141, app/tier3_frame.mojo) with wgpu-native, headless.

    tier3_pixels <dir>                          every scene at 320 x 180 into <dir>/tier3_<name>.rgba (tightly packed)
    tier3_pixels --bench <w> <h> <frames>       per scene: one warm-up request of 2 frames, then a request of <frames>
                                                frames timed to the read-back; prints one line per scene
                                                `bench <name> <ms per frame>`"""
from std.sys import argv
from std.time import perf_counter_ns
from tier3_frame import Tier3Frames, tier3_name, T3_SCENES, T3_W, T3_H
from wgpu.instance import Instance
from wgpu.device import Device


def wait(mut t: Tier3Frames) raises -> UInt64:
    var polls = 0
    var ptr = t.poll()
    while ptr == 0:
        polls += 1
        if polls > 1_000_000_000:
            raise Error("tier3 frame capture never completed")
        ptr = t.poll()
    return ptr


def main() raises:
    var args = argv()
    var device = Instance().request_adapter().request_device()
    var t = Tier3Frames(device)
    if len(args) > 4 and String(args[1]) == "--bench":
        var w = UInt32(Int(String(args[2])))
        var h = UInt32(Int(String(args[3])))
        var frames = Int(String(args[4]))
        for scene in range(T3_SCENES):
            t.render(device, scene, w, h, 2)
            _ = wait(t)
            t.release()
            var t0 = perf_counter_ns()
            t.render(device, scene, w, h, frames)
            _ = wait(t)
            var ms = Float64(perf_counter_ns() - t0) / 1e6 / Float64(frames)
            t.release()
            print("bench", tier3_name(scene), ms)
        return
    var dir = String(args[1])
    for scene in range(T3_SCENES):
        t.render(device, scene, T3_W, T3_H, 1)
        var ptr = wait(t)
        var src = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(ptr))
        var pitch = Int(t.pitch())
        var out = List[UInt8](capacity=Int(T3_W) * Int(T3_H) * 4)
        for y in range(Int(T3_H)):
            for x in range(Int(T3_W) * 4):
                out.append(src.unsafe_offset(y * pitch + x)[])
        t.release()
        var path = dir + "/tier3_" + tier3_name(scene) + ".rgba"
        with open(path, "w") as f:
            f.write_bytes(out)
        print("wrote", path, len(out), "bytes")
