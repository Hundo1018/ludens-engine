"""Native side of the 2D draw-cost bench (#191): run each scene of app/sprite_bench.mojo with wgpu-native, headless,
and print one line per scene. sprite_bench_main <frames>"""
from sprite_bench import SpriteBench, SPRITE_BENCH_SCENES, sprite_bench_scene_name
from std.sys import argv
from wgpu.instance import Instance


def main() raises:
    var frames = Int(String(argv()[1]))
    var device = Instance().request_adapter().request_device()
    var bench = SpriteBench(device)
    for scene in range(SPRITE_BENCH_SCENES):
        bench.start(device, scene, frames)
        var polls = 0
        while not bench.poll():
            polls += 1
            if polls > 1_000_000_000:
                raise Error("sprite bench read-back never completed")
        var r = bench.results.copy()
        print("scene", scene, "frames", r[0], "draws", r[1], "triangles", r[2], "records", r[3], "update_ns", r[4],
              "draw_ns", r[5], "wall_ns", r[6], "dropped", r[7], "build_ns", r[8], "|", sprite_bench_scene_name(scene))
