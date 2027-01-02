# tier: integration
"""The starter asset pack (assets/starter/, scripts/assets/gen_starter.py, docs/starter-pack.md; issue #155) read
through app/assets.mojo the way a game reads its own converted assets.

Props become static meshes in a MeshRegistry; the humanoid's clips move the joints the way their names say (walk:
left foot ahead at frame 0; jump: hips up at the top; the door's slab turns 90 degrees); the textures have full mip
chains; the sounds have the lengths the script asks for. The 2D tiles meet without a gap in any terrain, hold bodies up at
the height they are drawn, and every file of the pack that is damaged is refused or still safe to read."""
from app.assets import check_lcharacter, parse_character, parse_ltexture, parse_static_mesh, pose_palette_clip
from app.mesh_data import MeshRegistry
from editor.importers import check_lsound
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from game.sprite_atlas import SpriteAtlas, parse_latlas
from game.sprites import DrawLayers
from game.tilemap import EMPTY, FLIP_X, FLIP_Y, TILE_MASK, AutoTile, TileLayer, TileMap, TileRect, add_to_world, autotile, check_ltilemap, parse_ltilemap, solid_rects


struct Check:
    var passed: Int
    var total: Int

    def __init__(out self):
        self.passed = 0
        self.total = 0

    def ok(mut self, cond: Bool, label: String):
        self.total += 1
        if cond:
            self.passed += 1
        else:
            print("  FAIL", label)


def _read(name: String) raises -> List[UInt8]:
    with open("assets/starter/" + name, "r") as f:
        return f.read_bytes()


def _apply(pal: List[Float32], joint: Int, x: Float32, y: Float32, z: Float32) -> List[Float32]:
    """The joint's palette matrix (16 floats, column-major) applied to (x, y, z, 1)."""
    var out = List[Float32]()
    var o = 16 * joint
    for r in range(3):
        out.append(pal[o + r] * x + pal[o + 4 + r] * y + pal[o + 8 + r] * z + pal[o + 12 + r])
    return out^


def _lsound_frames(b: List[UInt8]) -> Int:
    var hlen = Int(b[8]) | (Int(b[9]) << 8) | (Int(b[10]) << 16) | (Int(b[11]) << 24)
    return (len(b) - 12 - hlen) // 2


def _ymax(positions: List[Float32]) -> Float32:
    var m = Float32(-1e9)
    for i in range(1, len(positions), 3):
        m = max(m, positions[i])
    return m


def _ymin(positions: List[Float32]) -> Float32:
    var m = Float32(1e9)
    for i in range(1, len(positions), 3):
        m = min(m, positions[i])
    return m


struct Rand:
    var s: UInt64

    def __init__(out self, seed: Int):
        self.s = UInt64(seed)

    def below(mut self, n: Int) -> Int:
        self.s = self.s * 6364136223846793005 + 1442695040888963407
        return Int((self.s >> 33) % UInt64(n))


def _pixel(a: SpriteAtlas, map: TileMap, cell: Int, x: Int, y: Int) -> Tuple[UInt8, UInt8]:
    """(red, alpha) of a tile's pixel: the red channel tells the ground's colours apart."""
    var f = a.frames[map.tileset.tiles[cell & TILE_MASK].frame]
    var i = ((f.y + y) * a.width + f.x + x) * 4
    return (a.pixels[i], a.pixels[i + 3])


def _seams(a: SpriteAtlas, map: TileMap, grid: List[Int], n: Int) raises -> String:
    """What is wrong with the picture of an n x n terrain, or nothing. Ground that touches open air is outlined (or is the
    pixel cut off a corner), an outline is never further than the cap's 5 pixels from open air, the cap runs along every
    open top and nowhere else."""
    var l = TileLayer("g", n, n, 0)
    autotile(l, grid, map.tileset)
    var size = 16 * n

    def open(x: Int, y: Int) {imm grid, imm n, imm size} -> Bool:
        return 0 <= x < size and 0 <= y < size and grid[(y // 16) * n + x // 16] == 0

    for y in range(size):
        for x in range(size):
            var c = l.get(x // 16, y // 16)
            if grid[(y // 16) * n + x // 16] == 0:
                if c != EMPTY:
                    return "a tile in open air"
                continue
            if c == EMPTY:
                return "no tile for a terrain cell"
            var p = _pixel(a, map, c, x % 16, y % 16)
            var line = p[1] == 0 or p[0] == 28
            var cap = p[1] != 0 and (p[0] == 250 or p[0] == 230 or p[0] == 164)
            var at = " at " + String(x) + "," + String(y)
            if (open(x - 1, y) or open(x + 1, y) or open(x, y - 1) or open(x, y + 1)) and not line:
                return "no outline" + at
            if line:
                var near = False
                for d in range(1, 6):
                    for s in [(d, 0), (-d, 0), (0, d), (0, -d), (1, -d), (-1, -d), (1, 1), (-1, 1)]:
                        near = near or open(x + s[0], y + s[1])
                if not near:
                    return "a stray outline" + at
            var top = open(x, y - y % 16 - 1)
            if cap and not (top and 1 <= y % 16 <= 4):
                return "a cap without open air above" + at
            if top and 1 <= y % 16 <= 4 and not (cap or line):
                return "a hole in the cap" + at
    return ""


def tiles_2d(mut c: Check) raises:
    var a = parse_latlas(_read("tiles.latlas"))
    var layers = DrawLayers.standard()
    var map = parse_ltilemap(_read("room.ltilemap"), layers, 16.0)
    map.tileset.bind(0, a)
    c.ok(len(map.tileset.tiles) == 96 and map.tileset.tile_w == 16, "96 tiles of 16 pixels")
    var cols = map.layers[0].cols
    var rows = map.layers[0].rows

    # the room was tiled in Python (starter_tiles.py); the engine's autotiling gives the same cells
    var ground = map.layer_index("ground")
    var back = map.layer_index("back")
    var g1 = List[Int]()
    var g2 = List[Int]()
    for i in range(cols * rows):
        var solid = map.layers[ground].cells[i] != EMPTY
        g1.append(1 if solid else 0)
        g2.append(2 if solid or map.layers[back].cells[i] != EMPTY else 0)
    var l1 = TileLayer("g", cols, rows, 0)
    autotile(l1, g1, map.tileset)
    var l2 = TileLayer("b", cols, rows, 0)
    autotile(l2, g2, map.tileset)
    var same = 0
    for i in range(cols * rows):
        same += 1 if l1.cells[i] == map.layers[ground].cells[i] and (g1[i] == 1 or l2.cells[i] == map.layers[back].cells[i]) else 0
    c.ok(same == cols * rows, "the room's ground and back wall as `autotile` makes them, " + String(same) + " of " + String(cols * rows) + " cells")

    # every terrain: full, one cell, a diagonal, a checkerboard, a frame, then 60 random ones from sparse to dense
    var n = 12
    var worst = String()
    var used = List[Bool](length=47, fill=False)
    var rnd = Rand(155)
    for k in range(65):
        var g = List[Int]()
        for i in range(n * n):
            var x = i % n
            var y = i // n
            var on = True
            if k == 1:
                on = i == 5 * n + 5
            elif k == 2:
                on = x == y
            elif k == 3:
                on = (x + y) % 2 == 0
            elif k == 4:
                on = x == 0 or y == 0 or x == n - 1 or y == n - 1
            elif k > 4:
                on = rnd.below(100) < 15 + k
            g.append(1 if on else 0)
        var bad = _seams(a, map, g, n)
        if bad != "" and worst == "":
            worst = "terrain " + String(k) + ": " + bad
        var l = TileLayer("g", n, n, 0)
        autotile(l, g, map.tileset)
        for cell in l.cells:
            if cell != EMPTY:
                used[cell] = True
    var kinds = 0
    for u in used:
        kinds += 1 if u else 0
    c.ok(worst == "", "65 terrains without a gap " + worst)
    c.ok(kinds == 47, "they use all 47 ground tiles, " + String(kinds))

    # bodies rest where the tiles are drawn: y is up, one unit a tile, the room's top edge is y = 0
    var world = EmbedWorld(1.0 / 60.0, Vec3(Real(0.0), Real(-9.81), Real(0.0), Real(0.0)))
    var count = 0
    for name in ["ground", "blocks", "platforms", "hazards"]:
        var li = map.layer_index(name)
        count += len(add_to_world(world, solid_rects(map.layers[li], map.tileset, 16.0), 1.0))
    c.ok(0 < count < 120, "the room's collision is " + String(count) + " boxes")
    # (what, x, dropped from y, the top it lands on)
    var drops: List[Tuple[String, Float64, Float64, Float64]] = [
        ("the floor of the top room", 16.5, -5.5, -7.0), ("a platform in the sky", 9.0, -2.0, -4.0), ("a bonus block", 18.5, -1.0, -4.0),
        ("half a block", 22.0, -12.5, -14.5), ("bricks", 15.5, -12.5, -14.0), ("a crate", 34.5, -12.5, -14.0),
        ("the spikes", 24.5, -14.5, -16.5625), ("the top of a ladder", 12.5, -5.5, -7.0), ("the spring", 3.5, -17.0, -18.375), ("the bottom of the pool", 9.5, -16.5, -18.0),
    ]
    var ids = List[Int64]()
    for d in drops:
        ids.append(world.add_sphere(Vec3(Real(d[1]), Real(d[2]), Real(0.0), Real(0.0)), Real(0.2), Real(1.0), False))
    for _ in range(240):
        world.physics_tick()
    for i in range(len(drops)):
        var y = Float64(world.state(ids[i]).pos[1]) - 0.2
        c.ok(abs(y - drops[i][3]) < 0.02, "a ball dropped on " + drops[i][0] + " rests at y " + String(drops[i][3]) + ", got " + String(y))


def damaged(mut c: Check) raises:
    """Every prefix length of a kind and 3000 files with one to four bytes changed: refused, or read without a crash."""
    for name in ["tiles.latlas", "room.ltilemap", "door.lcharacter", "click.lsound"]:
        var b = _read(name)
        var rnd = Rand(len(b))
        var cut = 0
        var tried = 0
        for k in range(200):
            var n = k if k < 100 else rnd.below(len(b) - 1)
            var short = List[UInt8](b[:n])
            tried += 1
            cut += 1 if _refused(name, short) else 0
        c.ok(cut == tried, name + " cut short is refused, " + String(cut) + " of " + String(tried))
        var head = min(len(b), 2000)
        var refused = 0
        for _ in range(750):
            var x = b.copy()
            for _ in range(1 + rnd.below(4)):
                x[rnd.below(head)] = UInt8(rnd.below(256))
            refused += 1 if _refused(name, x) else 0
        c.ok(refused > 0, name + ": 750 with changed bytes, " + String(refused) + " refused, the rest read")


    # by hand: what random bytes do not find
    var d = _read("door.lcharacter")
    var at = 12 + 12 * Int(d[8])
    var long = d.copy()
    for k in range(4):
        long[at + k] = UInt8(127 if k == 3 else 255)
    c.ok(_refused("x.lcharacter", long), "a header of 2^31 - 1 bytes is refused")
    var m = _read("room.ltilemap")
    var l = _first_layer(m)
    for size in [(255, 255), (0, 255), (255, 0), (0, 0)]:
        var x = m.copy()
        for k in range(4):
            x[l + k] = UInt8(size[0])
            x[l + 4 + k] = UInt8(size[1])
        c.ok(_refused("x.ltilemap", x), "a layer of " + String(size[0]) + " by " + String(size[1]) + " in every byte is refused")


def _first_layer(b: List[UInt8]) -> Int:
    """Where the first layer's columns are: after the tiles and the layer's two names."""
    def u(at: Int) {imm b} -> Int:
        return Int(b[at]) | (Int(b[at + 1]) << 8) | (Int(b[at + 2]) << 16)

    var pos = 24
    for _ in range(u(8)):
        pos += 4 + u(pos)
        pos += 16 + 16 * u(pos + 12)
    pos += 4 + u(pos)
    pos += 4 + u(pos)
    return pos + 12


def _refused(name: String, b: List[UInt8]) -> Bool:
    try:
        if name.endswith(".latlas"):
            _ = parse_latlas(b)
        elif name.endswith(".ltilemap"):
            check_ltilemap(b)
        elif name.endswith(".lcharacter"):
            check_lcharacter(b)
            var h = parse_character(b, 100)
            _ = pose_palette_clip(h, h.clip, h.frames - 1)
        else:
            check_lsound(b)
        return False
    except:
        return True


def main() raises:
    var c = Check()
    var reg = MeshRegistry()
    var props = ["block_1m", "block_2x1", "wall_4x3", "floor_10x10", "ramp_1x2", "stairs_4", "door"]
    var tris = [12, 12, 12, 12, 8, 48, 48]
    var heights: List[Float32] = [1.0, 1.0, 3.0, 0.1, 1.0, 1.0, 2.2]
    for i in range(len(props)):
        var m = parse_static_mesh(_read(props[i] + ".lcharacter"))
        c.ok(len(m.indices) == 3 * tris[i], props[i] + ": " + String(tris[i]) + " triangles, got " + String(len(m.indices) // 3))
        c.ok(abs(_ymin(m.positions)) < 1e-6 and abs(_ymax(m.positions) - heights[i]) < 1e-5,
             props[i] + ": stands on y = 0, height " + String(heights[i]) + ", got " + String(_ymax(m.positions)))
        var id = reg.add_static(m.positions.copy(), m.normals.copy(), m.uv.copy(), m.indices.copy())
        c.ok(id == i, props[i] + ": registered as static mesh " + String(i))

    var h = parse_character(_read("humanoid.lcharacter"), 100)
    c.ok(h.joint_count == 14, "humanoid: 14 joints, got " + String(h.joint_count))
    c.ok(len(h.motion) == 4, "humanoid: idle, walk, run and jump after rest, got " + String(len(h.motion)))
    var frames = [61, 31, 16, 31]
    for k in range(min(4, len(h.motion))):
        c.ok(len(h.motion[k]) == frames[k] * 14 * 10, "clip " + String(101 + k) + ": " + String(frames[k]) + " frames")
    c.ok(abs(_ymax(h.positions) - 1.84) < 1e-4 and abs(_ymin(h.positions)) < 1e-6,
         "humanoid: 1.84 m tall, feet on y = 0, got " + String(_ymax(h.positions)))
    # walk frame 0: left foot (foot_l, joint 12) ahead (+z), right (foot_r, joint 13) behind; a point 0.05 m ahead of the ankle.
    var walk = pose_palette_clip(h, h.motion[1], 0)
    var fl = _apply(walk, 12, 0.10, 0.03, 0.05)
    var fr = _apply(walk, 13, -0.10, 0.03, 0.05)
    c.ok(fl[2] > 0.2 and fr[2] < -0.1, "walk frame 0: left foot ahead, right behind: z " + String(fl[2]) + ", " + String(fr[2]))
    # no clip pushes a foot into the ground: the lowest of the four sole corners over every frame of every clip
    var lowest = Float32(1e9)
    for k in range(len(h.motion)):
        var n = len(h.motion[k]) // (10 * h.joint_count)
        for f in range(n):
            var pal = pose_palette_clip(h, h.motion[k], f)
            for j in range(12, 14):
                var x = Float32(0.10) if j == 12 else Float32(-0.10)
                for zc in range(2):
                    var z = Float32(-0.06) if zc == 0 else Float32(0.16)
                    lowest = min(lowest, _apply(pal, j, x, 0.0, z)[1])
    c.ok(lowest > -0.003, "feet never more than 3 mm under y = 0 in any clip, lowest " + String(lowest))
    # jump: the hips (joint 0, bind y 0.95) are lower than rest at the crouch (frame 6) and 0.5 m up at the top (frame 15)
    var jump = h.motion[3].copy()
    var crouch = _apply(pose_palette_clip(h, jump, 6), 0, 0.0, 0.95, 0.0)
    var top = _apply(pose_palette_clip(h, jump, 15), 0, 0.0, 0.95, 0.0)
    c.ok(crouch[1] < 0.75, "jump frame 6: hips crouched below 0.75 m, got " + String(crouch[1]))
    c.ok(top[1] > 1.35, "jump frame 15: hips above 1.35 m, got " + String(top[1]))
    var last = _apply(pose_palette_clip(h, jump, 30), 0, 0.0, 0.95, 0.0)
    c.ok(abs(last[1] - 0.95) < 1e-4, "jump ends standing, hips at 0.95, got " + String(last[1]))

    var d = parse_character(_read("door.lcharacter"), 100)
    var shut = _apply(pose_palette_clip(d, d.clip, 0), 1, 0.5, 1.0, 0.0)
    var open_ = _apply(pose_palette_clip(d, d.clip, d.frames - 1), 1, 0.5, 1.0, 0.0)
    c.ok(abs(shut[0] - 0.5) < 1e-5 and abs(shut[2]) < 1e-5, "door: slab edge at x 0.5 when shut")
    c.ok(abs(open_[0] + 0.5) < 1e-4 and abs(open_[2] - 1.0) < 1e-4,
         "door open: slab edge swings to (-0.5, z 1.0), got " + String(open_[0]) + ", " + String(open_[2]))

    for t in ["grid_light", "grid_dark", "grid_orange", "checker"]:
        var lv = parse_ltexture(_read(t + ".ltexture"))
        c.ok(len(lv) == 8 and len(lv[0]) == 128 * 128 * 4 and len(lv[7]) == 4, t + ": 128 x 128 with 8 levels")
    var g = parse_ltexture(_read("grid_light.ltexture"))
    c.ok(g[0][0] == 90 and g[0][4 * 64] == 90 and g[0][4 * (128 * 5 + 5)] == 205, "grid_light: border line 90, cell 205")
    var ck = parse_ltexture(_read("checker.ltexture"))
    c.ok(ck[0][0] == 220 and ck[0][4 * 16] == 40, "checker: 16-pixel cells, 220 then 40")

    var snd = ["jump", "land", "footstep", "pickup", "hit", "click"]
    var lens = [8640, 12000, 3840, 9120, 7200, 1200]
    for i in range(len(snd)):
        var n = _lsound_frames(_read(snd[i] + ".lsound"))
        c.ok(n == lens[i], snd[i] + ".lsound: " + String(lens[i]) + " frames at 48 kHz, got " + String(n))
    tiles_2d(c)
    damaged(c)
    print("starter_pack:", c.passed, "/", c.total, "checks")
    if c.passed != c.total:
        raise Error("starter_pack failed")
