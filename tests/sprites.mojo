"""2D sprites (#191): draw order, batching, parallax, pixel snapping (game/sprites.mojo), flipbooks (game/flipbook.mojo)
and the .latlas reader (game/sprite_atlas.mojo). Native: `pixi run -e wasm test-2d`; the same order and records on
wasm64: `pixi run -e wasm sprites-same`."""
from game.flipbook import Flipbook
from game.sprite_atlas import ANIM_LOOP, ANIM_ONCE, ANIM_PING_PONG, AtlasAnim, AtlasFrame, SpriteAtlas, parse_latlas
from game.sprites import BLEND_ADD, DrawLayers, PixelGrid, Sprite, SpriteBatch, SpriteMeshes, draw_order, ids_hash, snap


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


def ids_of(sprites: List[Sprite], order: List[Int]) -> String:
    var s = String()
    for i in range(len(order)):
        if i > 0:
            s += " "
        s += String(sprites[order[i]].id)
    return s^


def atlas4() -> SpriteAtlas:
    """A 64 x 32 page with four 16 x 16 frames in a row (pivot at the bottom centre), 100, 100, 200, 100 ms."""
    var a = SpriteAtlas(64, 32)
    _ = a.add_frame("a", AtlasFrame(0, 0, 16, 16, 8, 16, 100))
    _ = a.add_frame("b", AtlasFrame(16, 0, 16, 16, 8, 16, 100))
    _ = a.add_frame("c", AtlasFrame(32, 0, 16, 16, 8, 16, 200))
    _ = a.add_frame("d", AtlasFrame(48, 0, 16, 16, 8, 16, 100))
    var fr = List[Int]()
    for i in range(4):
        fr.append(i)
    a.anims.append(AtlasAnim("walk", ANIM_LOOP, fr.copy()))
    a.anims.append(AtlasAnim("die", ANIM_ONCE, fr.copy()))
    a.anims.append(AtlasAnim("idle", ANIM_PING_PONG, fr^))
    return a^


def put_u32(mut b: List[UInt8], v: Int):
    for k in range(4):
        b.append(UInt8((v >> (8 * k)) & 255))


def put_name(mut b: List[UInt8], s: String):
    var bytes = s.as_bytes()
    put_u32(b, len(bytes))
    for i in range(len(bytes)):
        b.append(bytes[i])


def latlas_bytes() -> List[UInt8]:
    """A 4 x 2 page, two 2 x 2 frames, one animation; the page's texel i holds (i, 2i, 3i, 255)."""
    var b = List[UInt8]()
    for c in "LATL".as_bytes():
        b.append(c)
    put_u32(b, 1)
    put_u32(b, 4)
    put_u32(b, 2)
    put_u32(b, 2)
    put_u32(b, 1)
    put_name(b, "hero/0")
    for v in [0, 0, 2, 2, 1, 2, 80]:
        put_u32(b, v)
    put_name(b, "hero/1")
    for v in [2, 0, 2, 2, 1, 2, 120]:
        put_u32(b, v)
    put_name(b, "hero")
    put_u32(b, ANIM_LOOP)
    put_u32(b, 2)
    put_u32(b, 0)
    put_u32(b, 1)
    while len(b) % 16 != 0:
        b.append(0)
    for i in range(8):
        b.append(UInt8(i))
        b.append(UInt8(2 * i))
        b.append(UInt8(3 * i))
        b.append(255)
    return b^


def main() raises:
    var c = Check()
    var layers = DrawLayers.standard()
    var bg = layers.index("background")
    var world = layers.index("world")
    var fx = layers.index("fx")

    # --- draw order ---
    var sp = List[Sprite]()
    sp.append(Sprite(5, 0.0, 3.0, world, 0, 0))
    sp.append(Sprite(2, 1.0, 1.0, world, 0, 0))
    sp.append(Sprite(9, 0.0, 0.0, bg, 0, 0))
    sp.append(Sprite(7, 2.0, 1.0, world, 0, 0))  # same y as id 2: the id decides
    sp.append(Sprite(1, 0.0, 9.0, fx, 0, 0))
    var base = ids_of(sp, draw_order(sp, layers))
    c.ok(base == "9 5 2 7 1", "layer, then y (higher first) in the y-sorted world layer, then id: " + base)
    var zs = sp.copy()
    zs[0].z = 100.0
    zs[1].z = -100.0
    zs[2].z = 50.0
    c.ok(ids_of(zs, draw_order(zs, layers)) == base, "changing z does not change the order")
    var rev = List[Sprite]()
    for i in range(len(sp) - 1, -1, -1):
        rev.append(sp[i])
    c.ok(ids_of(rev, draw_order(rev, layers)) == base, "the input order does not change the order")
    var ord = sp.copy()
    ord[0].order = 1  # id 5 moves in front of the rest of its layer
    c.ok(ids_of(ord, draw_order(ord, layers)) == "9 2 7 5 1", "a larger order draws later: " + ids_of(ord, draw_order(ord, layers)))
    var lay = sp.copy()
    lay[2].layer = fx  # the background sprite moves to fx
    c.ok(ids_of(lay, draw_order(lay, layers)) == "5 2 7 1 9", "moving a sprite to a later layer draws it later, ties by id: " + ids_of(lay, draw_order(lay, layers)))
    var noy = layers.copy()
    noy.set_y_sort(world, False)
    c.ok(ids_of(sp, draw_order(sp, noy)) == "9 2 5 7 1", "without y sort the world layer falls back to the id: " + ids_of(sp, draw_order(sp, noy)))
    var hid = layers.copy()
    hid.set_visible(bg, False)
    var hs = sp.copy()
    hs[4].visible = False
    c.ok(ids_of(hs, draw_order(hs, hid)) == "5 2 7", "a hidden layer and a hidden sprite are left out")

    # 1000 sprites in a scrambled input order: same order as sorted input, and consistent with the comparison
    var many = List[Sprite]()
    for i in range(1000):
        var k = (i * 7919) % 1000
        var s = Sprite(k, Float64(k % 13), Float64((k * 31) % 17), k % 4, 0, 0, (k * 3) % 5)
        many.append(s)
    var mo = draw_order(many, layers)
    var sorted_ok = len(mo) == 1000
    for i in range(1, len(mo)):
        var a = many[mo[i - 1]]
        var b = many[mo[i]]
        var ok = a.layer < b.layer or (a.layer == b.layer and (a.order < b.order or (a.order == b.order and ((layers.y_sort[a.layer] and a.y > b.y) or ((not layers.y_sort[a.layer] or a.y == b.y) and a.id < b.id)))))
        if not ok:
            sorted_ok = False
    c.ok(sorted_ok, "1000 sprites: every neighbour pair is in (layer, order, y, id) order")
    var many2 = List[Sprite]()
    for i in range(999, -1, -1):
        many2.append(many[i])
    c.ok(ids_hash(order_ids(many, layers)) == ids_hash(order_ids(many2, layers)), "1000 sprites: reversed input, same id sequence")

    # --- batching ---
    var atlases = List[SpriteAtlas]()
    atlases.append(atlas4())
    atlases.append(atlas4())
    var bs = List[Sprite]()
    for i in range(10):
        bs.append(Sprite(i, Float64(i), 0.0, bg, 0, i % 4))
    var batch = SpriteBatch()
    batch.build(bs, layers, atlases, 0.0, 0.0, 16.0)
    c.ok(len(batch.draws) == 1 and batch.draws[0].count == 10, "10 sprites of one atlas on one layer: 1 draw")
    bs[4].atlas = 1
    batch.build(bs, layers, atlases, 0.0, 0.0, 16.0)
    c.ok(len(batch.draws) == 3, "one sprite of a second atlas in the middle: 3 draws (" + String(len(batch.draws)) + ")")
    bs[4].atlas = 0
    bs[9].blend = BLEND_ADD
    batch.build(bs, layers, atlases, 0.0, 0.0, 16.0)
    c.ok(len(batch.draws) == 2 and batch.draws[1].blend == BLEND_ADD and batch.draws[1].first == 9, "an additive sprite at the end: its own draw")
    c.ok(len(batch.records) == 16 * 10, "16 floats per record")

    # record contents: frame b of a 64 x 32 page, pivot bottom centre, 16 ppu -> 1 x 1 world units
    var one = List[Sprite]()
    one.append(Sprite(1, 2.0, 3.0, world, 0, 1))
    batch.build(one, layers, atlases, 0.0, 0.0, 16.0)
    var r = batch.records.copy()
    c.ok(r[0] == 2.0 and r[1] == 3.0 and r[2] == 0.5 and r[3] == 0.5, "pivot (2, 3), half size 0.5 x 0.5")
    c.ok(r[4] == 0.25 and r[5] == 0.0 and r[6] == 0.5 and r[7] == 0.5, "uv of frame b: (0.25, 0) .. (0.5, 0.5)")
    c.ok(r[12] == 0.0 and r[13] == 0.5, "the quad centre is half a unit above a bottom-centre pivot")
    one[0].flip_x = True
    batch.build(one, layers, atlases, 0.0, 0.0, 16.0)
    c.ok(batch.records[4] == 0.5 and batch.records[6] == 0.25, "flip_x swaps u0 and u1")

    # parallax: a layer at 0.5 moves half as far as the camera; the ui layer (0) stays on screen
    layers.set_parallax(bg, 0.5, 0.5)
    var px = List[Sprite]()
    px.append(Sprite(1, 0.0, 0.0, bg, 0, 0))
    px.append(Sprite(2, 0.0, 0.0, layers.index("ui"), 0, 0))
    px.append(Sprite(3, 0.0, 0.0, world, 0, 0))
    batch.build(px, layers, atlases, 10.0, 4.0, 16.0)
    c.ok(batch.records[0] == 5.0 and batch.records[1] == 2.0, "parallax 0.5, camera at (10, 4): drawn at (5, 2)")
    c.ok(batch.records[16] == 0.0 and batch.records[17] == 0.0, "parallax 1 (world): drawn where it is")
    c.ok(batch.records[32] == 10.0 and batch.records[33] == 4.0, "parallax 0 (ui): follows the camera")

    # --- pixel snapping ---
    c.ok(snap(1.03, 16.0) == 1.0 and snap(1.04, 16.0) == 1.0625, "snap to 1/16: 1.03 -> 1, 1.04 -> 1.0625")
    var sn = List[Sprite]()
    sn.append(Sprite(1, 1.04, -0.02, world, 0, 0))
    layers.set_parallax(bg, 1.0, 1.0)
    batch.build(sn, layers, atlases, 0.0, 0.0, 16.0, snap_pixels=True)
    c.ok(batch.records[0] == 1.0625 and batch.records[1] == 0.0, "snap_pixels rounds the pivot to whole pixels")
    var g = PixelGrid.fit(320, 180, 1920, 1080)
    c.ok(g.scale == 6 and g.x == 0 and g.y == 0, "320 x 180 in 1920 x 1080: scale 6, no bars")
    var g2 = PixelGrid.fit(320, 180, 1366, 768)
    c.ok(g2.scale == 4 and g2.w == 1280 and g2.x == 43 and g2.y == 24, "320 x 180 in 1366 x 768: scale 4, bars 43 and 24")
    c.ok(PixelGrid.fit(320, 180, 200, 100).scale == 1, "a window smaller than the virtual size: scale 1")

    # --- flipbooks: 100, 100, 200, 100 ms at 60 ticks/s ---
    var at = atlas4()
    var fb = Flipbook(at.anims[at.anim_index("walk")].copy(), at, 60)
    var seq = String()
    for t in [0, 5, 6, 11, 12, 23, 24, 29, 30, 36]:
        fb.ticks = t
        seq += String(fb.frame())
    c.ok(seq == "0011223301", "loop: frame changes at ticks 6, 12, 24, wraps to 0 at 30 (500 ms), 1 at 36: " + seq)
    var once = Flipbook(at.anims[at.anim_index("die")].copy(), at, 60)
    once.ticks = 29
    var a29 = once.frame()
    once.ticks = 30
    var d30 = once.done()
    once.ticks = 1000
    c.ok(a29 == 3 and d30 and once.frame() == 3, "once: stops on the last frame, done from tick 30")
    var pp = Flipbook(at.anims[at.anim_index("idle")].copy(), at, 60)
    var pps = String()
    for t in [0, 6, 12, 24, 30, 42, 48, 54]:
        pp.ticks = t
        pps += String(pp.frame())
    c.ok(pps == "01232101", "ping-pong: 0 1 2 3 2 1 then 0 again: " + pps)
    var fast = Flipbook(at.anims[at.anim_index("walk")].copy(), at, 60)
    fast.set_speed(2, 1)
    fast.ticks = 3
    c.ok(fast.frame() == 1, "speed 2: frame 1 from tick 3")
    var fb144 = Flipbook(at.anims[at.anim_index("walk")].copy(), at, 144)
    fb144.ticks = 144 * 3600 + 15  # an hour in, then 104 ms
    c.ok(fb144.frame() == 1, "144 Hz, one hour plus 104 ms: frame 1, no drift")

    # --- .latlas ---
    var la = parse_latlas(latlas_bytes())
    c.ok(la.width == 4 and la.height == 2 and len(la.frames) == 2 and la.frame_index("hero/1") == 1, "latlas: page 4 x 2, 2 frames, names")
    c.ok(la.frames[1].x == 2 and la.frames[1].pivot_y == 2 and la.frames[1].duration_ms == 120, "latlas: frame rectangle, pivot, duration")
    c.ok(la.anims[0].name == "hero" and len(la.anims[0].frames) == 2, "latlas: animation")
    c.ok(la.pixels[4 * 5 + 1] == 10 and la.pixels[4 * 7 + 2] == 21, "latlas: page texels")
    var bad = latlas_bytes()
    bad[0] = 0
    var raised = False
    try:
        _ = parse_latlas(bad)
    except:
        raised = True
    c.ok(raised, "latlas: bad magic raises")
    var short = latlas_bytes()
    _ = short.pop()
    raised = False
    try:
        _ = parse_latlas(short)
    except:
        raised = True
    c.ok(raised, "latlas: a truncated page raises")

    # the packer's own output (scripts/assets/pack_atlas.py --selftest --keep build/sprites_selftest.latlas)
    var packed: List[UInt8]
    with open("build/sprites_selftest.latlas", "r") as f:
        packed = f.read_bytes()
    var pa = parse_latlas(packed)
    var h2 = pa.frames[pa.frame_index("hero/2")]
    c.ok(len(pa.frames) == 12 and pa.width == 128 and pa.height == 64, "packer output: 12 frames on a 128 x 64 page")
    c.ok(h2.w == 16 and h2.h == 16 and h2.pivot_x == 8 and h2.pivot_y == 16 and h2.duration_ms == 160, "packer output: hero/2 is 16 x 16, pivot (8, 16), 160 ms")
    var t0 = 4 * (h2.y * pa.width + h2.x)
    c.ok(pa.pixels[t0] == 120 and pa.pixels[t0 + 1] == 0 and pa.pixels[t0 + 3] == 255, "packer output: hero/2's first texel is the sheet's (120, 0, 7)")
    var walk = pa.anims[pa.anim_index("walk")].copy()
    c.ok(walk.mode == ANIM_LOOP and len(walk.frames) == 4 and pa.names[walk.frames[2]] == "hero/2", "packer output: the walk animation names hero/0 .. hero/3")

    # a mesh sprite between two quads of the same atlas splits their run and keeps its place
    var ms = SpriteMeshes()
    var m0 = ms.begin()
    for k in range(3):
        ms.add(Float64(k), 0.0, Float32(0.0), Float32(0.0))
    var mixed = List[Sprite]()
    mixed.append(Sprite(1, 0.0, 0.0, 0, 0, 0, 0))
    var msprite = Sprite(2, 0.0, 0.0, 0, 0, 0, 1)
    msprite.mesh = m0
    mixed.append(msprite)
    mixed.append(Sprite(3, 0.0, 0.0, 0, 0, 0, 2))
    var mb = SpriteBatch()
    var one_atlas = List[SpriteAtlas]()
    one_atlas.append(atlas4())
    mb.build(mixed, DrawLayers.standard(), one_atlas, 0.0, 0.0, 16.0, False, ms)
    c.ok(len(mb.draws) == 3 and mb.draws[1].mesh and mb.draws[2].first == 1 and mb.record_count() == 2 and mb.ids[1] == 2, "quad, mesh, quad: three draws; the second quad is record 1")
    var mbad = List[Sprite]()
    var mbs = Sprite(9, 0.0, 0.0, 0, 0, 0, 0)
    mbs.mesh = 5
    mbad.append(mbs)
    var mraised = False
    try:
        mb.build(mbad, DrawLayers.standard(), one_atlas, 0.0, 0.0, 16.0, False, ms)
    except:
        mraised = True
    c.ok(mraised, "a sprite naming a missing mesh raises")

    print("sprites:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("sprites: " + String(c.failed) + " checks failed")


def order_ids(sprites: List[Sprite], layers: DrawLayers) -> List[Int]:
    var o = draw_order(sprites, layers)
    var ids = List[Int]()
    for i in range(len(o)):
        ids.append(sprites[o[i]].id)
    return ids^
