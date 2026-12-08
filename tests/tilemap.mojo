"""Tilemaps (#191): autotiling, collision rectangles and their bodies in ludens-core, tile layers in the draw order, view
culling, and the .ltilemap reader against the converter's output (game/tilemap.mojo). Native: `pixi run -e wasm test-2d`."""
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from game.sprite_atlas import AtlasFrame, SpriteAtlas, parse_latlas
from game.sprites import DrawLayers, Sprite, SpriteBatch
from game.tilemap import (
    AUTOTILE_4, AUTOTILE_BLOB, EMPTY, FLIP_X, TILE_MASK, Tile, TileLayer, TileMap, TileRect, TileSet, add_to_world,
    autotile, blob_reduce, build_scene, parse_ltilemap, solid_rects,
)


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def tiles_atlas(n: Int) -> SpriteAtlas:
    var a = SpriteAtlas(8 * n, 8)
    for i in range(n):
        _ = a.add_frame("t/" + String(i), AtlasFrame(8 * i, 0, 8, 8, 4, 4, 100))
    return a^


def full_tile(name: String) -> Tile:
    var t = Tile(name)
    t.rects.append(TileRect(0.0, 0.0, 8.0, 8.0))
    return t^


def main() raises:
    var c = Check()

    # --- blob masks: 256 raw masks reduce to 47 ---
    var seen = List[Bool](length=256, fill=False)
    var distinct = 0
    for m in range(256):
        var r = blob_reduce(m)
        if not seen[r]:
            seen[r] = True
            distinct += 1
    c.ok(distinct == 47, "blob: 256 neighbour masks reduce to 47 (" + String(distinct) + ")")
    c.ok(blob_reduce(2) == 0 and blob_reduce(1 | 2 | 4) == 7, "blob: a corner counts only with both of its edges")

    # --- autotile, 4-neighbour: a plus sign of terrain 1 in a 3 x 3 grid ---
    var ts = TileSet(8, 8)
    for m in range(16):
        _ = ts.add(Tile("t/" + String(m), 1, AUTOTILE_4, m))
    var plus = TileLayer("plus", 3, 3, 1)
    var terrain = List[Int](length=9, fill=0)
    for i in [1, 3, 4, 5, 7]:
        terrain[i] = 1
    autotile(plus, terrain, ts)
    # centre: all four neighbours -> 15; top arm: the map edge above counts as same terrain (1), below the centre (4) -> 5
    c.ok(plus.get(1, 1) == 15, "autotile 4: the centre of a plus sees N E S W (mask 15)")
    c.ok(plus.get(1, 0) == 5, "autotile 4: the top arm sees the edge above and the centre below (mask 5): " + String(plus.get(1, 0)))
    c.ok(plus.get(0, 1) == 2 | 8 or plus.get(0, 1) == 10, "autotile 4: the left arm sees the edge and the centre (mask 10): " + String(plus.get(0, 1)))
    c.ok(plus.get(0, 0) == EMPTY, "autotile: terrain 0 leaves the cell empty")
    var blobset = TileSet(8, 8)
    _ = blobset.add(Tile("t/0", 2, AUTOTILE_BLOB, 0))
    _ = blobset.add(Tile("t/1", 2, AUTOTILE_BLOB, 255))
    var solid = TileLayer("solid", 3, 3, 1)
    var t2 = List[Int](length=9, fill=2)
    autotile(solid, t2, blobset)
    c.ok(solid.get(1, 1) == 1, "autotile blob: a filled 3 x 3 is all mask 255")
    t2[0] = 0
    autotile(solid, t2, blobset)
    c.ok(solid.get(1, 1) == 0, "autotile blob: a mask with no tile falls back to the terrain's mask-0 tile")

    # --- collision rectangles ---
    var cs = TileSet(8, 8)
    _ = cs.add(full_tile("t/0"))
    var half = Tile("t/1")
    half.rects.append(TileRect(0.0, 4.0, 8.0, 8.0))  # the lower half, y down
    _ = cs.add(half^)
    _ = cs.add(Tile("t/2"))  # no collision
    var ground = TileLayer("ground", 10, 4, 1)
    ground.origin_y = 2.0  # 16 ppu: tiles are 0.5 units, the map spans y 0 .. 2
    for x in range(10):
        ground.set(x, 3, 0)
    for y in range(1, 3):
        ground.set(0, y, 0)  # a wall on the left, rows 1 and 2
    ground.set(5, 2, 1 | FLIP_X)
    ground.set(6, 2, 2)
    var rects = solid_rects(ground, cs, 16.0)
    var full_area = 0.0
    for i in range(len(rects)):
        full_area += (rects[i].x1 - rects[i].x0) * (rects[i].y1 - rects[i].y0)
    c.ok(len(rects) == 3, "an L of 12 full tiles + one half tile: 2 merged rectangles + 1 (" + String(len(rects)) + ")")
    c.ok(abs(full_area - (12.0 * 0.25 + 0.125)) < 1e-12, "the rectangles cover 12 tiles and a half tile of area (" + String(full_area) + ")")
    var floor_ok = False
    var half_ok = False
    for i in range(len(rects)):
        var q = rects[i]
        if q.x0 == 0.0 and q.x1 == 5.0 and q.y0 == 0.0 and q.y1 == 0.5:
            floor_ok = True
        if q.x0 == 2.5 and q.x1 == 3.0 and q.y0 == 0.5 and q.y1 == 0.75:
            half_ok = True
    c.ok(floor_ok, "the bottom row is one rectangle x 0 .. 5, y 0 .. 0.5")
    c.ok(half_ok, "the half tile at (5, 2) is its lower half: x 2.5 .. 3, y 0.5 .. 0.75")

    var world = EmbedWorld(1.0 / 60.0, Vec3(Real(0.0), Real(-9.81), Real(0.0), Real(0.0)))
    var bodies = add_to_world(world, rects, 1.0, UInt32(2), UInt32(0xFFFFFFFF))
    var ball = world.add_sphere(Vec3(Real(4.0), Real(2.0), Real(0.0), Real(0.0)), Real(0.2), Real(1.0), False)
    for _ in range(180):
        world.physics_tick()
    var p = world.state(ball).pos
    c.ok(len(bodies) == 3, "3 static boxes added to an EmbedWorld")
    var ball2 = world.add_sphere(Vec3(Real(2.75), Real(2.0), Real(0.0), Real(0.0)), Real(0.1), Real(1.0), False)
    for _ in range(180):
        world.physics_tick()
    c.ok(abs(Float64(world.state(ball2).pos[1]) - 0.85) < 0.02, "a ball dropped on the half tile rests on its top, y 0.75 + 0.1 (" + String(world.state(ball2).pos[1]) + ")")
    c.ok(abs(Float64(p[1]) - 0.7) < 0.02, "a ball dropped at x 4 rests on the floor tiles at y 0.5 + 0.2 (" + String(p[1]) + ")")

    # --- draw order and culling ---
    var layers = DrawLayers.standard()
    var world_l = layers.index("world")
    var atlases = List[SpriteAtlas]()
    atlases.append(tiles_atlas(3))
    var map = TileMap(cs.copy())
    map.tileset.bind(0, atlases[0])
    var back = TileLayer("back", 4, 1, layers.index("background"))
    for x in range(4):
        back.set(x, 0, 2)
    map.layers.append(back^)
    var front = TileLayer("front", 2, 1, world_l, 1)
    front.set(0, 0, 0)
    front.set(1, 0, 0)
    map.layers.append(front^)
    var maps = List[TileMap]()
    maps.append(map^)
    var sp = List[Sprite]()
    sp.append(Sprite(7, 0.0, 0.0, world_l, 0, 0, 1))  # same layer and order as `front`: after it
    sp.append(Sprite(8, 0.0, 0.0, world_l, 0, 0, 0))  # order 0: before `front`
    var batch = SpriteBatch()
    build_scene(batch, sp, maps, layers, atlases, 0.0, 0.0, 16.0)
    var seq = String()
    for i in range(len(batch.ids)):
        seq += String(batch.ids[i]) + " "
    c.ok(seq == "-1 -1 -1 -1 8 -1 -1 7 ", "order: background tiles, sprite order 0, world tiles order 1, then the sprite with order 1: " + seq)
    c.ok(len(batch.draws) == 1, "tiles and sprites of one atlas: 1 draw")

    var big = TileMap(cs.copy())
    big.tileset.bind(0, atlases[0])
    var grid = TileLayer("big", 256, 256, world_l)
    for i in range(256 * 256):
        grid.cells[i] = i % 3
    big.layers.append(grid^)
    var bigs = List[TileMap]()
    bigs.append(big^)
    var none = List[Sprite]()
    build_scene(batch, none, bigs, layers, atlases, 64.0, -64.0, 16.0, False, 0.0, 0.0)
    c.ok(batch.sprite_count() == 65536, "256 x 256 tilemap without culling: 65536 records")
    build_scene(batch, none, bigs, layers, atlases, 64.0, -64.0, 16.0, False, 15.0, 8.4375)
    var n = batch.sprite_count()
    c.ok(n > 60 * 34 and n <= 64 * 38, "culled to a 30 x 16.9 unit view: about 60 x 34 tiles plus a margin (" + String(n) + ")")

    # --- the converter's output ---
    var tm: List[UInt8]
    with open("build/tilemap_selftest/level.ltilemap", "r") as f:
        tm = f.read_bytes()
    var at: List[UInt8]
    with open("build/tilemap_selftest/tiles.latlas", "r") as f:
        at = f.read_bytes()
    var lm = parse_ltilemap(tm, layers, 16.0)
    var la = parse_latlas(at)
    lm.tileset.bind(0, la)
    c.ok(len(lm.tileset.tiles) == 8 and len(lm.layers) == 2, "converter output: 8 tiles, 2 layers")
    c.ok(lm.layers[0].layer == layers.index("background") and lm.layers[1].layer == world_l, "converter output: sort layers by name")
    var fl = lm.layer_index("floor")
    c.ok(lm.layers[fl].origin_y == -0.5, "converter output: offsety 8 px moves the floor down half a unit")
    c.ok(lm.layers[fl].get(0, 3) == 1 and lm.layers[fl].get(5, 2) == (2 | FLIP_X), "converter output: cells and the flip bit")
    c.ok(lm.tileset.tiles[2].terrain == 1 and lm.tileset.tiles[2].rule == AUTOTILE_4 and lm.tileset.tiles[2].mask == 5, "converter output: autotile properties")
    c.ok(lm.tileset.is_full(1) and len(lm.tileset.tiles[2].rects) == 1 and lm.tileset.tiles[2].rects[0].y0 == 4.0, "converter output: collision rectangles")
    var f2 = la.frames[lm.tileset.tiles[2].frame]
    var o = 4 * (f2.y * la.width + f2.x)
    c.ok(la.pixels[o] == 60 and la.pixels[o + 1] == 195, "converter output: tile 2's texels in the packed atlas")
    c.ok((lm.layers[fl].get(5, 2) & TILE_MASK) == 2, "TILE_MASK strips the flip bits")

    print("tilemap:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("tilemap: " + String(c.failed) + " checks failed")
