"""A texture file with its mip levels (`.ltexture`, written by `scripts/assets/convert_texture.py`): the reader that the shell, a
game's `on_asset` and `ludens import` share."""

comptime MAX_TEXTURE_SIDE = 16384


def _u32(b: List[UInt8], off: Int) -> Int:
    return Int(b[off]) | (Int(b[off + 1]) << 8) | (Int(b[off + 2]) << 16) | (Int(b[off + 3]) << 24)


def parse_ltexture(b: List[UInt8]) raises -> List[List[UInt8]]:
    """The mip levels of an LTEX v1 file, each rgba8, level 0 first."""
    if len(b) < 20 or b[0] != UInt8(76) or b[1] != UInt8(84) or b[2] != UInt8(69) or b[3] != UInt8(88):
        raise Error("ltexture: bad magic (want LTEX)")
    var w = _u32(b, 8)
    var h = _u32(b, 12)
    var n = _u32(b, 16)
    if w < 1 or h < 1 or w > MAX_TEXTURE_SIDE or h > MAX_TEXTURE_SIDE or n < 1 or n > 15:
        raise Error("ltexture: " + String(w) + " x " + String(h) + " with " + String(n) + " levels is not a texture (at most " + String(MAX_TEXTURE_SIDE) + " a side, 1 to 15 levels)")
    var levels = List[List[UInt8]]()
    var pos = 20
    for level in range(n):
        pos = (pos + 15) & ~15
        var nbytes = max(w >> level, 1) * max(h >> level, 1) * 4
        if pos + nbytes > len(b):
            raise Error("ltexture: a level runs past the end")
        var lvl = List[UInt8](length=nbytes, fill=0)
        for i in range(nbytes):
            lvl[i] = b[pos + i]
        levels.append(lvl^)
        pos += nbytes
    return levels^
