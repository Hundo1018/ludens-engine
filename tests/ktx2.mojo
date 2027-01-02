# tier: unit
"""Compressed textures on the CPU (#312): game/ktx2.mojo with game/uastc.mojo, game/etc1s.mojo and game/zstd.mojo.

The checksums are FNV-1a over every level of a file, one after another, in RGBA8, ASTC, BC7 and ETC2. For the `_u` and `_n` files
(UASTC) all four, and for the `_e` files (ETC1S) RGBA8 and, where the picture is opaque, ETC2, are those of Basis Universal's own
transcoder (v1_60), compared bit for bit when they were taken. ETC1S to ASTC and BC7 has no one right answer: those are this
engine's, and only say that they changed."""
from harness.runner import Suite
from app.gpu_bytes import texture_bytes
from app.textures import box_levels, checker_base, gpu_format
from game.ktx2 import Ktx2, TextureFormat, flat_blocks, is_ktx2, parse_ktx2
from game.look import Look


def formats() -> List[TextureFormat]:
    return [TextureFormat.rgba8, TextureFormat.astc, TextureFormat.bc7, TextureFormat.etc2]


def data(name: String) raises -> List[UInt8]:
    with open("tests/data/ktx2/" + name + ".ktx2", "r") as h:
        return h.read_bytes()


def fnv(levels: List[List[UInt8]]) -> UInt64:
    var h: UInt64 = 0xCBF29CE484222325
    for l in levels:
        for b in l:
            h = (h ^ UInt64(b)) * 0x100000001B3
    return h


def _files(mut s: Suite, name: String, width: Int, height: Int, want: List[UInt64]) raises:
    var k = parse_ktx2(data(name))
    s.check(k.width == width and k.height == height and k.converts(), name + ": " + String(k.width) + " x " + String(k.height))
    var n = 1
    while max(width, height) >> n > 0:
        n += 1
    s.eqi(k.level_count(), n, name + ": its levels")
    for i in range(4):
        var f = formats()[i]
        var got = k.levels_as(f)
        var sizes = len(got) == n
        for l in range(len(got)):
            sizes = sizes and len(got[l]) == f.level_bytes(max(width >> l, 1), max(height >> l, 1))
        s.check(sizes and fnv(got) == want[i], name + " as " + f.word() + ": " + hex(fnv(got)))


def test_files(mut s: Suite) raises:
    _files(s, "cut_e", 256, 256, [0xbec86d9f7a0f4dda, 0x4025e4a692858f35, 0x2c2ae37def8f7792, 0xd361c02929a753db])
    _files(s, "cut_u", 256, 256, [0x06095d3f53bf0bcc, 0x48a6b6a016fa5513, 0x25dd0444f90b5cd7, 0xbe37235bc86ae526])
    _files(s, "fade_e", 256, 256, [0xe43e94343df9eab2, 0xce7f8fdfb2c92e1c, 0x345496e7809c4d7a, 0xe387927ef3fd9741])
    _files(s, "fade_u", 256, 256, [0x170d5c52444ee044, 0xe493c19689983773, 0x8b7dbbd66fe65ef8, 0x140d9df32f1b5236])
    _files(s, "line_e", 1, 300, [0x152f152d010ef783, 0x0494d531d1ceccea, 0xd2535a2f0efeadca, 0x8e9807f5e61af79f])
    _files(s, "line_n", 1, 300, [0x41b649883c45e7d7, 0xf85a5d082066f00c, 0x336eeba89e0e8a43, 0xc816eebb94b6a8ad])
    _files(s, "line_u", 1, 300, [0x41b649883c45e7d7, 0xf85a5d082066f00c, 0x336eeba89e0e8a43, 0xc816eebb94b6a8ad])
    _files(s, "noise_e", 64, 64, [0xb65de9a125d21997, 0x00534ec46cc48664, 0xadc46b85370e732e, 0xb0e8ecc8b8718ebf])
    _files(s, "noise_u", 64, 64, [0xd0dc945c1cc1f678, 0x3463c432c01b28f2, 0x1c1081d579ad1858, 0x25f1e950f7c9aa0f])
    _files(s, "odd_e", 255, 129, [0x493d3cc784a04c9a, 0x9348f48bc7fdbff9, 0x23907562e33f80d3, 0x8910e41ca52b0d08])
    _files(s, "odd_u", 255, 129, [0x38acd5748e4eb10f, 0x066a960d7d4d5a3d, 0xab80786eb6f592a8, 0xbf3b7674ee117695])
    _files(s, "one_e", 1, 1, [0x142d1a95fa265d26, 0x57741158c85c1cb6, 0xf3526b2ffb4daee3, 0x43aa644924a0ca67])
    _files(s, "one_u", 1, 1, [0xcfba6302b31c1a7a, 0x00d6b9e6d0c3276a, 0x706e08e95895e095, 0x838a47c3134cd320])
    _files(s, "paint_e", 256, 256, [0x6664a146414770f3, 0xddde14e7b3fdbdce, 0x848122f4d140d02a, 0x9d3e786279b0d3b7])
    _files(s, "paint_u", 256, 256, [0x540ec91f338f0627, 0x7b4376b2f8f96a72, 0xb0c0378cdc392cbb, 0x73db0edf0b9faff8])
    _files(s, "tiny_e", 5, 3, [0xd76d45f83be8e5ed, 0x888acd0105e5c98e, 0xd55fdd836099ff79, 0x8b00cbdf36b1e818])
    _files(s, "tiny_u", 5, 3, [0x9516966fcb305b47, 0x479426d8f513d67a, 0x7abf060258987460, 0x68e35d2bd047a01e])
    _files(s, "two_e", 2, 2, [0xa7284e8da3d2c97a, 0xc77e8b2ec5cb493b, 0x5252fb78b28728af, 0xfb44681fd235a846])
    _files(s, "two_u", 2, 2, [0x63d8d6fbc4b92326, 0x56d10458ce604e27, 0x960edfcae42483f2, 0xc99915a66358e1fe])


def refused(d: List[UInt8]) -> String:
    """What the reader says, or nothing when it takes the file."""
    try:
        var k = parse_ktx2(d)
        for f in formats():
            _ = k.levels_as(f)
        return ""
    except e:
        return String(e)


def with_int(d: List[UInt8], at: Int, v: Int, n: Int = 4) -> List[UInt8]:
    var out = d.copy()
    for k in range(n):
        out[at + k] = UInt8((v >> (8 * k)) & 255)
    return out^


def test_refused(mut s: Suite) raises:
    var d = data("odd_u")
    s.check(is_ktx2(d) and not is_ktx2(List[UInt8](d[1:])) and not is_ktx2(List[UInt8]()), "the first twelve bytes")
    var bad: List[Tuple[String, List[UInt8]]] = [
        ("nothing", List[UInt8]()), ("another file", List[UInt8](length=500, fill=7)), ("a header alone", List[UInt8](d[:80])),
        ("cut in the last level", List[UInt8](d[: len(d) - 5])), ("no width", with_int(d, 20, 0)), ("2^32 - 1 wide", with_int(d, 20, 0xFFFFFFFF)),
        ("no height (one dimension)", with_int(d, 24, 0)), ("a volume", with_int(d, 28, 4)), ("an array", with_int(d, 32, 3)), ("a cube", with_int(d, 36, 6)),
        ("40 levels", with_int(d, 40, 40)), ("an unknown packing", with_int(d, 44, 9)), ("a level past the end", with_int(d, 80, 1 << 40, 8)),
        ("a level of 2^56 bytes", with_int(d, 88, 1 << 55, 8)), ("another size unpacked", with_int(d, 96, 17, 8)),
    ]
    for b in bad:
        var why = refused(b[1])
        s.check(why.startswith("ktx2") or why.startswith("zstd"), b[0] + " is refused: " + why)


def test_damaged(mut s: Suite) raises:
    """Files with changed bytes: read or refused, never a fault (the suite runs with bounds checks)."""
    var x: UInt64 = 0x9E3779B97F4A7C15
    var took = 0
    var said = 0
    var names: List[String] = ["tiny_u", "line_u", "line_n", "noise_u", "one_e", "tiny_e", "line_e", "noise_e"]
    for name in names:
        var src = data(name)
        for round in range(300):
            var d = src.copy()
            x ^= x << 13
            x ^= x >> 7
            x ^= x << 17
            for k in range(1 + Int(x % 3)):
                var at = Int((x >> UInt64(8 + 9 * k)) % UInt64(len(d) if x & 4 else min(len(d), 400)))
                d[at] = UInt8((x >> UInt64(20 + 11 * k)) & 255)
            if round % 11 == 0:
                d.resize(Int((x >> 20) % UInt64(len(d))), 0)
            try:
                var k = parse_ktx2(d)
                if k.width * k.height <= 1 << 16:
                    _ = k.levels_as(formats()[round % 4])
                took += 1
            except e:
                said += 1
    s.check(took > 100 and said > 1000, "2,400 damaged files: " + String(took) + " read, " + String(said) + " refused")


def ready(vk: Int, side: Int) raises -> List[UInt8]:
    """A .ktx2 that holds finished blocks of Vulkan format `vk`, one level."""
    var d = List[UInt8](data("line_n")[:12])
    d.resize(148, 0)
    d.resize(148 + side * side, 0xAB)
    d = with_int(with_int(with_int(with_int(d, 12, vk), 16, 1), 20, side), 24, side)
    d = with_int(with_int(with_int(with_int(d, 36, 1), 40, 1), 48, 104), 52, 44)  # one face, one level, an empty format descriptor
    return with_int(with_int(with_int(d, 80, 148, 8), 88, side * side, 8), 96, side * side, 8)


def test_ready(mut s: Suite) raises:
    """Blocks made by another tool go to their own format and to no other."""
    var vk: List[Int] = [157, 145, 151]
    for i in range(3):
        var k = parse_ktx2(ready(vk[i], 8))
        s.check(k.format == formats()[i + 1] and not k.converts(), "finished " + k.format.word())
        for f in formats():
            s.check(k.gives(f) == (f == k.format), "gives " + f.word())
            try:
                s.check(len(k.levels_as(f)[0]) == 64 and f == k.format, "its own blocks")
            except e:
                s.check(f != k.format and "only a Basis Universal file converts" in String(e), String(e))
    s.check("ktx2" in refused(ready(37, 8)), "RGBA8 in a .ktx2 is refused: " + refused(ready(37, 8)))


def test_flat(mut s: Suite) raises:
    """The renderer's own two pictures: every block one colour, white exactly white (read back on a device: tests/ktx2_native.mojo)."""
    var levels = box_levels(checker_base())
    for f in formats():
        for l in range(9):
            s.eqi(len(flat_blocks(levels[l], 256 >> l, f)), f.level_bytes(256 >> l, 256 >> l), f.word() + " level " + String(l))
    # the ETC2 colours read here: one base of five bits a channel, no second base, one step (-8, -2, 2 or 8) for all 16 pixels
    for want in [(255, 255, 255, 255), (0, 0, 0, 255), (200, 30, 30, 255), (30, 30, 200, 255), (17, 130, 201, 90), (128, 127, 3, 0)]:
        var px = List[UInt8]()
        for _ in range(16):
            px.append(UInt8(want[0]))
            px.append(UInt8(want[1]))
            px.append(UInt8(want[2]))
            px.append(UInt8(want[3]))
        var d = flat_blocks(px, 4, TextureFormat.etc2)
        var step = [2, 8, -2, -8][(Int(d[12]) & 1) * 2 + (Int(d[14]) & 1)]
        var off = abs(Int(d[0]) - want[3])
        for c in range(3):
            var v = Int(d[8 + c]) >> 3
            off = max(off, abs(min(max(((v << 3) | (v >> 2)) + step, 0), 255) - [want[0], want[1], want[2]][c]))
        s.check(off <= (0 if want[0] == want[1] and want[1] == want[2] else 4) and Int(d[11]) == 2, "ETC2 of " + String(want[0]) + " " + String(want[1]) + " " + String(want[2]) + ": off by " + String(off))
    s.check(flat_blocks(levels[0], 256, TextureFormat.rgba8) == levels[0], "RGBA8 stays as it is")
    s.eqi(texture_bytes(256, 256, 1, 9, gpu_format(TextureFormat.rgba8)), 349524, "nine RGBA8 levels")
    for i in range(1, 4):
        s.eqi(texture_bytes(256, 256, 1, 9, gpu_format(formats()[i])), 87408, "nine compressed levels: 5,463 blocks")


def look_says(mut look: Look, layer: Int, name: String) raises -> String:
    try:
        look.set_texture(layer, parse_ktx2(data(name)))
        return ""
    except e:
        return String(e)


def test_look(mut s: Suite) raises:
    """Which format a game's textures end up in."""
    var look = Look()
    for f in formats():
        s.check(look.texture_format(f) == TextureFormat.rgba8, "no textures: RGBA8, as before")
    s.check("256 x 256" in look_says(look, 2, "odd_u") and "256 x 256" in look_says(look, 2, "noise_e"), "another size is refused")
    s.check("layer" in look_says(look, 0, "paint_u") and "layer" in look_says(look, 9999, "paint_u"), "and a layer that is none")
    s.eqi(len(look.textures), 0, "and leaves nothing behind")
    s.check(look_says(look, 2, "paint_u") == "" and look_says(look, 3, "paint_e") == "", "two of them")
    for f in formats():
        s.check(look.texture_format(f) == f, "only compressed textures: " + f.word())
    look.set_texture(4, box_levels(checker_base()))
    for f in formats():
        s.check(look.texture_format(f) == TextureFormat.rgba8, "one RGBA8 among them: RGBA8")
    s.check(look_says(look, 4, "fade_e") == "" and len(look.textures) == 3, "the layer set again")
    s.check(look.texture_format(TextureFormat.etc2) == TextureFormat.etc2, "compressed once more")
    s.check(fnv(look.textures[0].levels_as(TextureFormat.bc7)) == fnv(parse_ktx2(data("paint_u")).levels_as(TextureFormat.bc7)), "a layer's levels")
    # finished blocks: fine where the device samples them, a clear no elsewhere
    var k = Ktx2(256, 256, False, TextureFormat.bc7, parse_ktx2(ready(145, 8))._payload)
    for l in range(9):
        k._levels.append(List[UInt8](length=TextureFormat.bc7.level_bytes(256 >> l, 256 >> l), fill=0))
    look.set_texture(5, k^)
    s.check(look.texture_format(TextureFormat.bc7) == TextureFormat.bc7, "BC7 blocks on a device that samples BC7")
    for f in [TextureFormat.astc, TextureFormat.rgba8]:
        try:
            _ = look.texture_format(f)
            s.check(False, "BC7 blocks on a device without")
        except e:
            s.check("layer 5 holds BC7" in String(e), String(e))


def main() raises:
    var s = Suite("ktx2")
    test_files(s)
    test_refused(s)
    test_damaged(s)
    test_ready(s)
    test_flat(s)
    test_look(s)
    s.finish()
