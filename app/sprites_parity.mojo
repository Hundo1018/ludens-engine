"""Native / wasm64 parity probe for 2D sprites (#191): 10 000 sprites on four layers (one y-sorted, one with parallax),
two atlases, flipbook frames, flips, rotation and pixel snapping, plus a 128 x 64 autotiled tile layer and a parallax
tile layer culled to the view, ordered and batched over 120 fixed ticks while the camera scrolls. Returns the hash of the final draw order's ids, the hash of every tick's records, the draw count and
the sprite count. Same functions as game/sprites.mojo; `main` prints for native (and the CPU time of one build),
`sprites_parity_run` is exported for wasm64."""
from std.time import perf_counter_ns

from game.flipbook import Flipbook
from game.particles import float_hash
from game.sprite_atlas import ANIM_LOOP, ANIM_PING_PONG, AtlasAnim, AtlasFrame, SpriteAtlas
from game.sprites import BLEND_ADD, DrawLayers, Sprite, SpriteBatch, ids_hash
from game.tilemap import AUTOTILE_4, Tile, TileLayer, TileMap, TileSet, autotile, build_scene

comptime N = 10000


def atlas(cells: Int, size: Int) -> SpriteAtlas:
    var a = SpriteAtlas(cells * size, size)
    var fr = List[Int]()
    for i in range(cells):
        fr.append(a.add_frame("f" + String(i), AtlasFrame(i * size, 0, size, size, size // 2, size, 50 + 25 * (i % 3))))
    a.anims.append(AtlasAnim("loop", ANIM_LOOP, fr.copy()))
    a.anims.append(AtlasAnim("pp", ANIM_PING_PONG, fr^))
    return a^


def scene() -> List[Sprite]:
    var sp = List[Sprite]()
    var s = UInt64(12345)
    for i in range(N):
        s = s * UInt64(6364136223846793005) + UInt64(1442695040888963407)
        var r = Int(s >> 33)
        var layer = r % 4
        var x = Float64(r % 4001) / 25.0 - 80.0
        var y = Float64((r >> 12) % 2251) / 25.0 - 45.0
        var sp_i = Sprite((i * 7919) % N, x, y, layer, (r >> 7) % 2, 0, (r >> 9) % 3)
        sp_i.flip_x = (r >> 3) % 2 == 1
        sp_i.angle = Float64((r >> 5) % 8) * 0.25
        sp_i.blend = BLEND_ADD if layer == 2 and (r >> 11) % 2 == 1 else 0
        sp_i.a = Float32((r >> 13) % 256) / 255.0
        sp.append(sp_i)
    return sp^


def tiles(a: SpriteAtlas, layers: DrawLayers) raises -> TileMap:
    """Frames f0..f7 as 16-mask autotiles of terrain 1 (masks 0..7, then 8..15 reuse f0..f7)."""
    var ts = TileSet(16, 16)
    for m in range(16):
        _ = ts.add(Tile("f" + String(m % 8), 1, AUTOTILE_4, m))
    ts.bind(0, a)
    var map = TileMap(ts^)
    var ground = TileLayer("ground", 128, 64, layers.index("world"), 0)
    ground.origin_x = -64.0
    ground.origin_y = 20.0
    var terrain = List[Int](length=128 * 64, fill=0)
    var s = UInt64(777)
    for i in range(128 * 64):
        s = s * UInt64(6364136223846793005) + UInt64(1442695040888963407)
        terrain[i] = 1 if (s >> 40) % 3 != 0 else 0
    autotile(ground, terrain, map.tileset)
    var far = TileLayer("far", 64, 8, layers.index("background"), 0)
    far.origin_x = -32.0
    far.origin_y = 10.0
    for i in range(64 * 8):
        far.cells[i] = i % 16
    map.layers.append(ground^)
    map.layers.append(far^)
    return map^


def run(mut build_ns: Int) raises -> Tuple[UInt64, UInt64, UInt64, UInt64]:
    var layers = DrawLayers.standard()
    layers.set_parallax(0, 0.25, 0.5)
    var atlases = List[SpriteAtlas]()
    atlases.append(atlas(8, 16))
    atlases.append(atlas(6, 32))
    var books = List[Flipbook]()
    for a in range(2):
        books.append(Flipbook(atlases[a].anims[0].copy(), atlases[a], 60))
        books.append(Flipbook(atlases[a].anims[1].copy(), atlases[a], 60))
    var sp = scene()
    var maps = List[TileMap]()
    maps.append(tiles(atlases[0], layers))
    var batch = SpriteBatch()
    var h = UInt64(0xCBF29CE484222325)
    build_ns = 0
    for t in range(120):
        for b in range(len(books)):
            books[b].tick()
        for i in range(len(sp)):
            sp[i].frame = books[2 * sp[i].atlas + i % 2].frame()
        var t0 = perf_counter_ns()
        build_scene(batch, sp, maps, layers, atlases, Float64(t) * 0.37, Float64(t) * -0.11, 16.0, True, 30.0, 16.875)
        build_ns += Int(perf_counter_ns() - t0)
        h = (h ^ float_hash(batch.records)) * UInt64(0x100000001B3)
    return (ids_hash(batch.ids), h, UInt64(len(batch.draws)), UInt64(batch.sprite_count()))


@export
def sprites_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes [order hash, record hash, draws, sprites] to out_ptr (4 x u64). 0 = ok."""
    try:
        var ns = 0
        var r = run(ns)
        var out = Pointer[UInt64, MutUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        out[0] = r[0]
        out[1] = r[1]
        out[2] = r[2]
        out[3] = r[3]
        return 0
    except e:
        print("sprites_parity_run:", e)
        return -1


def main() raises:
    var ns = 0
    var r = run(ns)
    print("order", r[0], "records", r[1], "draws", r[2], "sprites", r[3])
    print("build_us_per_frame", ns // 120 // 1000)
