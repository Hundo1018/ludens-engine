"""A game that streams its textures while it runs (ludens-engine #154): the example of docs/streaming.md, and what
scripts/stream_scene.py measures. A camera flies over 64 x 64 tiles, each with a picture of its own in the pack
(`t<n>.ltexture`, and `t<n>_s.ltexture` to stand in for it). 63 of the 4096 are in view; the renderer has 64 texture layers, so
a tile gets a layer when it comes into view and gives it back when it leaves.

`GameMode.on_listed` names the files, `StreamSet` decides, `asset_requests` / `asset_result` load, `look` uploads at most
UPLOADS pictures a frame. A tile without a picture yet is drawn grey.

Scenes: `fly` (the default), `fast` (three times the speed), `flat` (the same flight with every tile white: nothing is loaded,
the picture to compare frame times with). `hash` covers the camera and the ticks only: what has loaded is not part of the game."""
from std.math import pi
from app.assets import parse_ltexture
from app.lights import DirLight
from game.asset_files import AssetRequest, AssetResult
from game.draw_item import DrawItem, MAT_COLOR, MAT_UV
from game.intent import Intent
from game.look import LOOK_TEXTURE_LAYERS, Look
from game.mode import GameMode
from game.streaming import StreamLevel, StreamSet
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from ui.draw import DrawList

comptime N = 64  # tiles a side
comptime WIDE = 4  # tiles in view left and right of the camera
comptime DEEP = 3  # and before and behind the point it looks at
comptime AHEAD = 2  # tiles around the view that are loaded too
comptime UPLOADS = 7  # pictures a frame: a whole column of the view
comptime CUBE = 0


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def _list(v: List[Int]) -> String:
    var out = String("[")
    for i in range(len(v)):
        out += ("," if i > 0 else "") + String(v[i])
    return out + "]"


struct StreamMode(GameMode):
    var ticks: Int
    var clock: Int  # ticks since the game was made, which a reset leaves alone: the set's time
    var speed: Float64  # tiles a second
    var flat: Bool
    var x: Float64  # the point looked at, in tiles
    var z: Float64
    var set: StreamSet
    var low: List[Tuple[String, Int]]  # the files listed, by tile; a size of 0: not in the pack
    var full: List[Tuple[String, Int]]
    var ids: List[Int]  # tile -> the set's id, -1 before the first tick or for a tile without files
    var out: List[AssetRequest]
    var layer: List[Int]  # tile -> its texture layer, 0 = none
    var shown: List[StreamLevel]  # tile -> the level in that layer
    var free: List[Int]
    # measurements: frames are display frames, counted from 0
    var frame: Int
    var asked: List[Int]  # per tile and level (2 * tile + 1 for the full one): the frame it was asked for in
    var ready: List[Int]  # and the frame it was applied in
    var had: List[StreamLevel]  # per tile: the level in the set after the last tick it was wanted in
    var seen: List[Int]  # per tile: the frame it came into view in, -1 while it is not
    var low_times: List[Int]  # fours: asked, applied, tile in view, drawn
    var full_times: List[Int]
    var resident: List[Int]  # bytes, every 30 frames
    var blank: Int  # tiles in view drawn grey, summed over the frames after the first 60
    var refused: Int

    @staticmethod
    def create() raises -> Self:
        return Self()

    def __init__(out self):
        self.ticks = 0
        self.clock = 0
        self.speed = 4.0
        self.flat = False
        self.x = 6.0
        self.z = 5.0
        self.set = StreamSet(inflight_cap=2 << 20, apply_cap=512 << 10, memory_cap=16 << 20)
        self.low = List[Tuple[String, Int]](length=N * N, fill=(String(), 0))
        self.full = List[Tuple[String, Int]](length=N * N, fill=(String(), 0))
        self.ids = List[Int]()
        self.out = List[AssetRequest]()
        self.layer = List[Int](length=N * N, fill=0)
        self.shown = List[StreamLevel](length=N * N, fill=StreamLevel.none)
        self.free = List[Int]()
        for l in range(1, LOOK_TEXTURE_LAYERS):
            self.free.append(l)
        self.frame = -1
        self.asked = List[Int](length=2 * N * N, fill=0)
        self.ready = List[Int](length=2 * N * N, fill=0)
        self.had = List[StreamLevel](length=N * N, fill=StreamLevel.none)
        self.seen = List[Int](length=N * N, fill=-1)
        self.low_times = List[Int]()
        self.full_times = List[Int]()
        self.resident = List[Int]()
        self.blank = 0
        self.refused = 0

    # ---- loading ----------------------------------------------------------------------------------------------------

    def on_listed(mut self, name: String, size: Int) raises:
        if not name.startswith("t") or not name.endswith(".ltexture"):
            return
        var stem = String(name[byte=1 : name.byte_length() - 9])
        var small = stem.endswith("_s")
        if small:
            var number = String(stem[byte=0 : stem.byte_length() - 2])
            stem = number^
        var i = Int(stem)
        if i < 0 or i >= N * N:
            return
        if small:
            self.low[i] = (name, size)
        else:
            self.full[i] = (name, size)

    def asset_requests(mut self) -> List[AssetRequest]:
        var out = List[AssetRequest]()
        swap(out, self.out)
        return out^

    def asset_result(mut self, var result: AssetResult) raises:
        self.set.deliver_file(result^)

    def _stream(mut self) raises:
        if len(self.ids) == 0:
            for i in range(N * N):
                if self.low[i][1] > 0 and self.full[i][1] >= self.low[i][1]:
                    self.ids.append(self.set.add_files(self.low[i][0], self.low[i][1], self.full[i][0], self.full[i][1], full_within=WIDE + AHEAD))
                else:
                    self.ids.append(-1)
        self.set.apply(self.clock)
        var cx = Int(self.x)
        var cz = Int(self.z)
        for z in range(max(0, cz - DEEP - AHEAD), min(N, cz + DEEP + AHEAD + 1)):
            for x in range(max(0, cx - WIDE - AHEAD), min(N, cx + WIDE + AHEAD + 1)):
                var id = self.ids[z * N + x]
                if id >= 0:
                    var i = z * N + x
                    var level = self.set.level(id)
                    if level != self.had[i]:
                        self.had[i] = level
                        self.ready[2 * i + (1 if level == .full else 0)] = self.frame
                    self.set.want(id, max(abs(x - cx), abs(z - cz)), self._in_view(x, z))
        var reqs = self.set.plan_files()
        for r in reqs:
            self.asked[2 * self._tile_of(r.name) + (0 if r.name.endswith("_s.ltexture") else 1)] = self.frame
        self.out.extend(reqs^)

    def _tile_of(self, name: String) raises -> Int:
        var end = name.byte_length() - (11 if name.endswith("_s.ltexture") else 9)
        return Int(String(name[byte=1:end]))

    def _in_view(self, x: Int, z: Int) -> Bool:
        return abs(x - Int(self.x)) <= WIDE and abs(z - Int(self.z)) <= DEEP

    # ---- the game: a flight in rows ---------------------------------------------------------------------------------

    def tick_dt(self) -> Float64:
        return 1.0 / 60.0

    def begin_frame(mut self, intent: Intent, frame_dt: Float64) raises -> Bool:
        if frame_dt > 0.0:  # scripts/stream_web.mjs waits for its picture with frames of no time
            self.frame += 1
        return True

    def fixed_tick(mut self, intent: Intent) raises:
        self.ticks += 1
        self.clock += 1
        comptime ROW = Float64(N - 2 * 6)
        var far = Float64(self.ticks) * self.speed / 60.0
        var row = Int(far / (ROW + 8.0))  # along a row, then 8 tiles to the next
        var at = far - Float64(row) * (ROW + 8.0)
        var along = min(at, ROW)
        self.x = 6.0 + (along if row % 2 == 0 else ROW - along)
        self.z = 5.0 + Float64((row * 8) % (N - 10)) + max(0.0, at - ROW)
        self.z = min(self.z, Float64(N - 4))
        if not self.flat:
            self._stream()

    # ---- what the frame looks like ----------------------------------------------------------------------------------

    def look(mut self, mut out: Look) raises:
        if out.fresh:
            out.set_sun(DirLight(v3(0.3, 0.9, 0.3), v3(1, 1, 1), 1.0))
            out.set_texture(LOOK_TEXTURE_LAYERS - 1, [List[UInt8](length=4, fill=255)])  # the highest layer first
        if self.frame % 30 == 0:
            self.resident.append(self.set.resident)
        for i in range(N * N):
            var inside = self._in_view(i % N, i // N)
            if inside and self.seen[i] < 0:
                self.seen[i] = self.frame
            elif not inside:
                self.seen[i] = -1
            if self.layer[i] > 0 and not inside:
                self.free.append(self.layer[i])
                self.layer[i] = 0
                self.shown[i] = .none
        var left = UPLOADS
        var want_level: List[StreamLevel] = [StreamLevel.low, StreamLevel.full]
        for level in want_level:  # every tile's stand-in before any full picture
            for z in range(max(0, Int(self.z) - DEEP), min(N, Int(self.z) + DEEP + 1)):
                for x in range(max(0, Int(self.x) - WIDE), min(N, Int(self.x) + WIDE + 1)):
                    var i = z * N + x
                    if left == 0 or len(self.ids) == 0 or self.ids[i] < 0:
                        continue
                    var have = self.set.level(self.ids[i])
                    if have == .none or have == self.shown[i] or (level == .low and self.shown[i] != .none):
                        continue
                    if self.layer[i] == 0:
                        self.layer[i] = self.free.pop()
                    try:
                        out.set_texture(self.layer[i], parse_ltexture(self.set.data(self.ids[i])))
                    except:
                        self.refused += 1
                    self.shown[i] = have
                    left -= 1
                    var k = 2 * i + (0 if have == .low else 1)
                    var times: List[Int] = [self.asked[k], self.ready[k], self.seen[i], self.frame]
                    if have == .low:
                        self.low_times.extend(times^)
                    else:
                        self.full_times.extend(times^)

    def scene(mut self) raises -> List[DrawItem]:
        var out = List[DrawItem]()
        for z in range(max(0, Int(self.z) - DEEP), min(N, Int(self.z) + DEEP + 1)):
            for x in range(max(0, Int(self.x) - WIDE), min(N, Int(self.x) + WIDE + 1)):
                var i = z * N + x
                var layer = self.layer[i]
                var grey = layer == 0 and not self.flat
                if grey and self.frame > 60:
                    self.blank += 1
                out.append(DrawItem(
                    0, v3(Float64(x) * 2.0, 0.0, Float64(z) * 2.0), 0.0, 0.0, 0.0, 1.0, v3(1.9, 0.4, 1.9),
                    v3(0.35, 0.35, 0.35) if grey else v3(1, 1, 1), CUBE, material=MAT_COLOR if grey else MAT_UV, layer=max(layer, 0),
                ))
        return out^

    def camera(self) -> CameraPose:
        var at = v3(self.x * 2.0, 0.0, self.z * 2.0)
        var eye = at + v3(0.0, 11.0, 9.0)
        return CameraPose(eye, look_rotation(at - eye, v3(0, 1, 0)), 0.9, 1.34, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        """Back to the start of the flight; what has loaded stays loaded. The measurements start over."""
        if scene != "" and scene != "fly" and scene != "fast" and scene != "flat":
            raise Error("stream: a scene is fly, fast or flat")
        self.speed = 12.0 if scene == "fast" else 4.0
        self.flat = scene == "flat"
        self.ticks = 0
        self.x = 6.0
        self.z = 5.0
        self.frame = -1
        self.seen = List[Int](length=N * N, fill=-1)
        self.low_times = List[Int]()
        self.full_times = List[Int]()
        self.resident = List[Int]()
        self.blank = 0
        return True

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return (UInt64(self.ticks) * 0x9E3779B97F4A7C15 ^ UInt64(self.x.to_bits())) * 0x100000001B3 ^ UInt64(self.z.to_bits())

    def state(self) -> String:
        ref s = self.set.stats
        return (
            String('{"ticks":') + String(self.ticks) + ',"frames":' + String(self.frame + 1) + ',"requests":' + String(s.requests) + ',"applied":' + String(s.applied)
            + ',"failed":' + String(s.failed) + ',"evicted":' + String(s.evicted_full + s.evicted_low) + ',"maxResident":' + String(s.max_resident)
            + ',"blank":' + String(self.blank) + ',"refused":' + String(self.refused) + ',"low":' + _list(self.low_times) + ',"full":' + _list(self.full_times)
            + ',"resident":' + _list(self.resident) + "}"
        )
