# tier: integration
# The sprite pass (#191) on native wgpu (lavapipe in CI), 480 x 270, read back. Ordering, batching and records are tested
# without a GPU in tests/sprites.mojo; here the checks are about what reaches the frame. The camera shows one atlas texel
# per frame pixel (half_height = 270 / (2 * 16), 16 pixels per unit), so expected pixels are exact:
#   - an 8 x 8 frame at the origin covers exactly 8 x 8 pixels at the centre, with the atlas's texels
#   - flip_x mirrors it; the tint multiplies it; alpha 0.5 blends it over the clear colour
#   - two overlapping sprites: z does not change the frame, `order` and the sort layer do; a y-sorted layer puts the
#     lower sprite on top
#   - a hidden layer draws nothing; parallax 0.5 moves a sprite half as many pixels as the camera
#   - additive sprites brighten; one atlas is one draw, two interleaved atlases are more
#   - a mesh sprite (#218): two triangles over a frame give the same bytes as the frame's quad; it keeps its draw order
#   - the same scene twice is the same bytes; frame hash printed for the web comparison
#   - tile layers: a tile lands on its cell's pixels, a background tile layer with parallax 0.5 moves half as far,
#     a sprite on the same layer and order draws over the tiles
#   - the cost of a frame with 1k / 10k sprites and with a 256 x 256 tilemap (printed; lavapipe is a CPU rasteriser, so these are not GPU times)
from std.time import perf_counter_ns
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.device import Device
from game.camera_view import View
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import BLEND_ADD, DrawLayers, Sprite, SpriteMeshes
from game.tilemap import Tile, TileLayer, TileMap, TileSet
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from geometry.quat import Quat
from hud import Hud
from ui.draw import DrawList
from app.render3d import SceneRendererOf
from app.sprite_pass import SpritePass

comptime W: UInt32 = 480
comptime H: UInt32 = 270
comptime PPU = 16.0


def view() -> View:
    var aspect = Real(Float32(W) / Float32(H))
    return View(CameraPose(Vec3(0.0, 0.0, 10.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 0.9, aspect, 0.1, 100.0), aspect)


def rgb(r: Int, g: Int, b: Int) -> Int:
    return (r << 16) | (g << 8) | b


def atlas() -> SpriteAtlas:
    """A 32 x 8 page with four 8 x 8 frames, pivot at the centre: 0 = left half red, right half green;
    1 = solid blue; 2 = solid white; 3 = solid (64, 32, 16)."""
    var a = SpriteAtlas(32, 8)
    for f in range(4):
        _ = a.add_frame("f" + String(f), AtlasFrame(8 * f, 0, 8, 8, 4, 4, 100))
    for y in range(8):
        for x in range(32):
            var o = (y * 32 + x) * 4
            var f = x // 8
            var c = rgb(64, 32, 16)
            if f == 0:
                c = rgb(255, 0, 0) if x < 4 else rgb(0, 255, 0)
            elif f == 1:
                c = rgb(0, 0, 255)
            elif f == 2:
                c = rgb(255, 255, 255)
            a.pixels[o] = UInt8(c >> 16)
            a.pixels[o + 1] = UInt8((c >> 8) & 255)
            a.pixels[o + 2] = UInt8(c & 255)
            a.pixels[o + 3] = 255
    return a^


def read_back(device: Device, mut cap: FrameCapture, target: Texture) raises -> List[UInt8]:
    var req = cap.capture(device, target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var out = List[UInt8]()
    for y in range(Int(H)):
        for x in range(Int(W) * 4):
            out.append(px[unsafe_offset=y * pitch + x])
    cap.unmap()
    return out^


def tile_map(a: SpriteAtlas, atlas_index: Int, layers: DrawLayers, cols: Int, rows: Int) raises -> TileMap:
    """Frames f0..f3 as tiles 0..3. Layer "sky" (background): row 0 all white. Layer "ground" (world): the bottom row
    blue. The top-left corner is at (-cols / 4, rows / 4): tiles are half a unit, so the map is centred on the origin."""
    var ts = TileSet(8, 8)
    for f in range(4):
        _ = ts.add(Tile("f" + String(f)))
    ts.bind(atlas_index, a)
    var m = TileMap(ts^)
    var sky = TileLayer("sky", cols, rows, layers.index("background"))
    var ground = TileLayer("ground", cols, rows, layers.index("world"))
    for l in [0, 1]:
        var ox = -Float64(cols) / 4.0
        var oy = Float64(rows) / 4.0
        if l == 0:
            sky.origin_x = ox
            sky.origin_y = oy
        else:
            ground.origin_x = ox
            ground.origin_y = oy
    for c in range(cols):
        sky.set(c, 0, 2)
        ground.set(c, rows - 1, 1)
    m.layers.append(sky^)
    m.layers.append(ground^)
    return m^


def frame(device: Device, mut cap: FrameCapture, target: Texture, hud: Hud, mut r: SceneRendererOf[SpritePass], sprites: List[Sprite], layers: DrawLayers, cam_x: Float64 = 0.0, meshes: SpriteMeshes = SpriteMeshes()) raises -> List[UInt8]:
    r.passes.sprites = sprites.copy()
    r.passes.meshes = meshes.copy()
    r.passes.layers = layers.copy()
    r.passes.cam_x = cam_x
    r.begin(view())
    r.draw(device, target.handle().raw, W, H, hud)
    return read_back(device, cap, target)


def px(a: List[UInt8], x: Int, y: Int) -> Int:
    """The pixel's colour as 0xRRGGBB."""
    var o = (y * Int(W) + x) * 4
    return rgb(Int(a[o]), Int(a[o + 1]), Int(a[o + 2]))


def same(a: Int, b: Int) -> Bool:
    return a == b


def equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def differs(a: List[UInt8], b: List[UInt8]) -> Int:
    var n = 0
    for i in range(0, len(a), 4):
        if a[i] != b[i] or a[i + 1] != b[i + 1] or a[i + 2] != b[i + 2]:
            n += 1
    return n


def bytes_hash(a: List[UInt8]) -> UInt64:
    var h = UInt64(0xCBF29CE484222325)
    for i in range(len(a)):
        h = (h ^ UInt64(a[i])) * UInt64(0x100000001B3)
    return h


def main() raises:
    var s = Suite("sprites_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var target = device.create_texture(W, H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="sprites")
    var hud = Hud(device, format)
    var dl = DrawList()
    hud.set(dl, Float32(W), Float32(H))
    var cap = FrameCapture(device, W, H)
    var rig = SceneRendererOf[SpritePass](device, WGPUTextureFormat.RGBA8Unorm, view())
    var a0 = rig.passes.add_atlas(device, atlas())
    var a1 = rig.passes.add_atlas(device, atlas())
    rig.passes.half_height = Float64(H) / (2.0 * PPU)
    rig.passes.ppu = PPU
    var layers = DrawLayers.standard()
    var bg = layers.index("background")
    var world = layers.index("world")
    var fx = layers.index("fx")

    var none = frame(device, cap, target, hud, rig, List[Sprite](), layers)
    var clear = px(none, 10, 10)
    print("clear colour", clear >> 16, (clear >> 8) & 255, clear & 255)

    # one frame at the origin: pixels 236..243 x 131..138
    var one = List[Sprite]()
    one.append(Sprite(1, 0.0, 0.0, world, a0, 0))
    var f1 = frame(device, cap, target, hud, rig, one, layers)
    s.eqi(differs(f1, none), 64, "an 8 x 8 frame at 16 px per unit covers exactly 64 pixels")
    s.check(same(px(f1, 236, 131), rgb(255, 0, 0)) and same(px(f1, 239, 138), rgb(255, 0, 0)), "its left half is the atlas's red")
    s.check(same(px(f1, 240, 131), rgb(0, 255, 0)) and same(px(f1, 243, 138), rgb(0, 255, 0)), "its right half is the atlas's green")
    s.check(same(px(f1, 235, 134), clear) and same(px(f1, 244, 134), clear) and same(px(f1, 240, 130), clear) and same(px(f1, 240, 139), clear), "nothing outside 236..243 x 131..138")
    s.check(equal(f1, frame(device, cap, target, hud, rig, one, layers)), "the same sprite twice: the same bytes")

    var flip = one.copy()
    flip[0].flip_x = True
    var ff = frame(device, cap, target, hud, rig, flip, layers)
    s.check(same(px(ff, 236, 134), rgb(0, 255, 0)) and same(px(ff, 243, 134), rgb(255, 0, 0)), "flip_x mirrors the frame: green left, red right")
    var tint = one.copy()
    tint[0].g = 0.5
    tint[0].frame = 2
    var ft = frame(device, cap, target, hud, rig, tint, layers)
    var tg = (px(ft, 238, 134) >> 8) & 255
    s.check(px(ft, 238, 134) >> 16 == 255 and (tg == 127 or tg == 128) and px(ft, 238, 134) & 255 == 255, "a tint of (1, 0.5, 1) on white: (255, 128, 255), got g " + String(tg))
    var half = one.copy()
    half[0].frame = 2
    half[0].a = 0.5
    var fh = frame(device, cap, target, hud, rig, half, layers)
    var hr = px(fh, 238, 134) >> 16
    s.check(abs(hr - (255 + (clear >> 16)) // 2) <= 1, "alpha 0.5 white over the clear colour: halfway (" + String(hr) + ")")

    # ordering: blue at (0, 0), white at (0.25, 0) overlapping columns 240..243
    var pair = List[Sprite]()
    pair.append(Sprite(1, 0.0, 0.0, world, a0, 1))
    pair.append(Sprite(2, 0.25, 0.0, world, a0, 2))
    var fp = frame(device, cap, target, hud, rig, pair, layers)
    s.check(same(px(fp, 241, 134), rgb(255, 255, 255)), "same layer, order and y: the larger id (white) is on top")
    var pz = pair.copy()
    pz[0].z = 5.0
    pz[1].z = -5.0
    s.check(equal(fp, frame(device, cap, target, hud, rig, pz, layers)), "changing z does not change the frame")
    var po = pair.copy()
    po[0].order = 1
    s.check(same(px(frame(device, cap, target, hud, rig, po, layers), 241, 134), rgb(0, 0, 255)), "a larger order puts blue on top")
    var pl = pair.copy()
    pl[0].layer = fx
    s.check(same(px(frame(device, cap, target, hud, rig, pl, layers), 241, 134), rgb(0, 0, 255)), "a later sort layer puts blue on top")
    var py = pair.copy()
    py[0].y = -0.125  # blue two pixels lower: in the y-sorted world layer it is in front
    s.check(same(px(frame(device, cap, target, hud, rig, py, layers), 241, 134), rgb(0, 0, 255)), "y sort: the lower sprite is on top")
    var hl = layers.copy()
    hl.set_visible(world, False)
    s.check(equal(frame(device, cap, target, hud, rig, pair, hl), none), "a hidden layer draws nothing")

    # parallax: the background at 0.5, the camera 2 units (32 px) to the right
    var pa = List[Sprite]()
    pa.append(Sprite(1, 0.0, 0.0, bg, a0, 2))
    pa.append(Sprite(2, 0.0, 2.0, world, a0, 1))
    var lp = layers.copy()
    lp.set_parallax(bg, 0.5, 0.5)
    var fpa = frame(device, cap, target, hud, rig, pa, lp, 2.0)
    s.check(same(px(fpa, 220, 134), rgb(255, 255, 255)) and same(px(fpa, 219, 134), clear) and same(px(fpa, 228, 134), clear), "parallax 0.5: the camera moves 32 px, the background 16 px (220..227)")
    s.check(same(px(fpa, 204, 99), rgb(0, 0, 255)) and same(px(fpa, 203, 99), clear), "parallax 1: the world sprite moves the full 32 px (204..211)")

    # meshes: the 8 x 8 frame 0 as two triangles at the origin
    var sq = SpriteMeshes()
    var m0 = sq.begin()
    var cx = List[Float64]()
    var cy = List[Float64]()
    var cu = List[Float32]()
    var cv = List[Float32]()
    for k in [0, 1, 2, 2, 3, 0]:  # corners: top-left, top-right, bottom-right, bottom-left
        var right = k == 1 or k == 2
        var bottom = k == 2 or k == 3
        sq.add(0.25 if right else -0.25, -0.25 if bottom else 0.25, Float32(8.0 / 32.0) if right else Float32(0.0), Float32(1.0) if bottom else Float32(0.0))
    var ms = List[Sprite]()
    ms.append(Sprite(1, 0.0, 0.0, world, a0, 0))
    ms[0].mesh = m0
    var fm = frame(device, cap, target, hud, rig, ms, layers, 0.0, sq)
    s.check(equal(fm, f1), "a mesh of two triangles over frame 0: the same bytes as its quad")
    s.eqi(rig.passes.counts(rig.meshes).triangles, 2, "one mesh draw, two triangles")
    var mo = List[Sprite]()
    mo.append(Sprite(1, 0.0, 0.0, world, a0, 1, 0))  # blue quad first
    mo.append(Sprite(2, 0.0, 0.0, world, a0, 0, 1))  # then the mesh
    mo[1].mesh = m0
    var fmo = frame(device, cap, target, hud, rig, mo, layers, 0.0, sq)
    mo[0].order = 2
    var fmo2 = frame(device, cap, target, hud, rig, mo, layers, 0.0, sq)
    s.check(same(px(fmo, 238, 134), rgb(255, 0, 0)) and same(px(fmo2, 238, 134), rgb(0, 0, 255)), "a mesh keeps its draw order against a quad (order 1 over 0, then under 2)")
    s.eqi(rig.passes.counts(rig.meshes).draws, 2, "a quad and a mesh: two draws")
    var bent = sq.copy()
    bent.verts[4 * 1] = Float32(0.5)  # top-right corner pulled 4 px right
    bent.verts[4 * 5] = Float32(0.5)
    var fb = frame(device, cap, target, hud, rig, ms, layers, 0.0, bent)
    s.check(not equal(fb, f1) and same(px(fb, 245, 131), rgb(0, 255, 0)), "a moved vertex stretches the image: green reaches column 245 on the top row")
    print("frame hash, mesh:", bytes_hash(fm))

    # additive and draw counts
    var ad = List[Sprite]()
    ad.append(Sprite(1, 0.0, 0.0, world, a0, 3))
    ad.append(Sprite(2, 0.0, 0.0, fx, a0, 3))
    ad[1].blend = BLEND_ADD
    var fad = frame(device, cap, target, hud, rig, ad, layers)
    s.check(same(px(fad, 238, 134), rgb(128, 64, 32)), "an additive copy over (64, 32, 16) doubles it")
    s.eqi(rig.passes.counts(rig.meshes).draws, 2, "an alpha and an additive sprite: two draws")
    var many = List[Sprite]()
    for i in range(100):
        many.append(Sprite(i, Float64(i % 10) - 5.0, Float64(i // 10) - 5.0, world, a0, i % 4))
    _ = frame(device, cap, target, hud, rig, many, layers)
    s.eqi(rig.passes.counts(rig.meshes).draws, 1, "100 sprites of one atlas: one draw")
    for i in range(0, 100, 2):
        many[i].atlas = a1
    var fmany = frame(device, cap, target, hud, rig, many, layers)
    var nd = rig.passes.counts(rig.meshes).draws
    print("100 sprites, every other one from a second atlas:", nd, "draws")
    s.check(nd > 1, "two interleaved atlases: more than one draw")
    print("frame hash, 100 sprites:", bytes_hash(fmany))

    # tile layers: an 8 x 6 map centred on the origin: x -2 .. 2, y -1.5 .. 1.5; sky row 0 = y 1 .. 1.5 (pixels 111..118
    # from the top), ground row 5 = y -1.5 .. -1 (pixels 151..158); columns 0..7 = pixels 208..271
    var tl = layers.copy()
    tl.set_parallax(bg, 0.5, 0.5)
    rig.passes.maps.append(tile_map(atlas(), a0, tl, 8, 6))
    var ft0 = frame(device, cap, target, hud, rig, List[Sprite](), tl)
    s.check(same(px(ft0, 208, 151), rgb(0, 0, 255)) and same(px(ft0, 271, 158), rgb(0, 0, 255)) and same(px(ft0, 207, 155), clear) and same(px(ft0, 240, 150), clear), "the ground row covers pixels 208..271 x 151..158 in blue")
    s.check(same(px(ft0, 208, 111), rgb(255, 255, 255)) and same(px(ft0, 271, 118), rgb(255, 255, 255)) and same(px(ft0, 240, 119), clear), "the sky row covers 208..271 x 111..118 in white")
    var ft1 = frame(device, cap, target, hud, rig, List[Sprite](), tl, 2.0)
    s.check(same(px(ft1, 176, 155), rgb(0, 0, 255)) and same(px(ft1, 175, 155), clear) and same(px(ft1, 239, 155), rgb(0, 0, 255)) and same(px(ft1, 240, 155), clear), "camera 2 units right: the ground moves 32 px (176..239)")
    s.check(same(px(ft1, 192, 115), rgb(255, 255, 255)) and same(px(ft1, 191, 115), clear) and same(px(ft1, 255, 115), rgb(255, 255, 255)), "the sky at parallax 0.5 moves 16 px (192..255)")
    var on = List[Sprite]()
    on.append(Sprite(1, 0.0, -1.25, world, a0, 3))  # on the ground row, same sort layer and order 0
    var ft2 = frame(device, cap, target, hud, rig, on, tl)
    s.check(same(px(ft2, 238, 155), rgb(64, 32, 16)) and same(px(ft2, 230, 155), rgb(0, 0, 255)), "a sprite on the ground row draws over the tiles")
    print("frame hash, two tile layers + parallax + sprite:", bytes_hash(ft2))
    _ = rig.passes.maps.pop()

    # cost
    for n in range(1000, 10001, 9000):
        var big = List[Sprite]()
        var st = UInt64(99)
        for i in range(n):
            st = st * UInt64(6364136223846793005) + UInt64(1442695040888963407)
            var r = Int(st >> 33)
            big.append(Sprite(i, Float64(r % 961) / 64.0 - 7.5, Float64((r >> 10) % 541) / 64.0 - 4.2, r % 3, a0, r % 4))
        var times = List[Int]()
        for _ in range(5):
            var t0 = perf_counter_ns()
            _ = frame(device, cap, target, hud, rig, big, layers)
            times.append(Int(perf_counter_ns() - t0))
        var lo = times[0]
        for k in range(len(times)):
            lo = min(lo, times[k])
        print("frame cost,", n, "sprites:", Float64(lo) / 1e6, "ms draw + readback (fastest of 5);", rig.passes.counts(rig.meshes).draws, "draws")
    rig.passes.maps.append(tile_map(atlas(), a0, layers, 256, 256))
    for c in range(256):
        for r in range(256):
            rig.passes.maps[0].layers[1].set(c, r, (c + r) % 4)
    var times = List[Int]()
    for _ in range(5):
        var t0 = perf_counter_ns()
        _ = frame(device, cap, target, hud, rig, List[Sprite](), layers)
        times.append(Int(perf_counter_ns() - t0))
    var lo = times[0]
    for k in range(len(times)):
        lo = min(lo, times[k])
    print("frame cost, 256 x 256 tilemap (two layers):", Float64(lo) / 1e6, "ms draw + readback (fastest of 5);", rig.passes.batch.sprite_count(), "tiles drawn,", rig.passes.counts(rig.meshes).draws, "draws")
    s.check(rig.passes.batch.sprite_count() < 4000, "a 256 x 256 map draws only the cells in view")
    s.finish()
