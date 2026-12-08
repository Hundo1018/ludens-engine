#!/usr/bin/env python3
"""Every icon size the shells need, from one 1024x1024 source image (ludens-engine #215). Standard library only.

    python3 scripts/assets/make_icons.py                 # write every output from assets/icon/icon.png
    python3 scripts/assets/make_icons.py --check         # rebuild in memory, compare with the files on disk (exit 1 on a difference)
    python3 scripts/assets/make_icons.py --make-source   # draw the placeholder source (assets/icon/icon.png) first
    python3 scripts/assets/make_icons.py --source my.png # another 1024x1024 8-bit RGB / RGBA PNG (not interlaced)
    python3 scripts/assets/make_icons.py --selftest

Outputs (paths relative to the repo):

    shell/web/icons/icon-{16,32,48,180,192,512}.png, icon-maskable-512.png, favicon.ico (16, 32, 48)
    shell/web/manifest.webmanifest
    assets/icon/app.ico                               Windows: 16, 24, 32, 48, 64, 128, 256
    shell/android/app/src/main/res/mipmap-{m,h,xh,xxh,xxxh}dpi/ic_launcher.png         48 .. 192 px, the whole icon
    shell/android/app/src/main/res/mipmap-{...}/ic_launcher_foreground.png             108 dp adaptive foreground
    shell/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml, values/ic_launcher_background.xml

Shrinking is a box average over each target pixel's source area in linear light (sRGB decoded, averaged, encoded), alpha
premultiplied, rounded half up: no library and no floating-point order that differs between machines. PNGs are written
with filter 0 and zlib level 9, chunks in a fixed order and no time stamp, so the bytes depend only on the source and the
zlib build (`--check` names the first file that differs and both hashes). The maskable and adaptive foreground images put
the icon in the platform's safe zone (80 % of the side on the web, 66 of 108 dp on Android) on the background colour."""
import argparse
import hashlib
import json
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "assets/icon/icon.png"
BACKGROUND = (0x0D, 0x0F, 0x14)  # the page's background (shell/web/index.html)
ACCENT = (0xE8, 0xA8, 0x3C)
APP_NAME = "Ludens"
WEB_SIZES = (16, 32, 48, 180, 192, 512)
ICO_WEB = (16, 32, 48)
ICO_APP = (16, 24, 32, 48, 64, 128, 256)
ANDROID = (("mdpi", 1.0), ("hdpi", 1.5), ("xhdpi", 2.0), ("xxhdpi", 3.0), ("xxxhdpi", 4.0))
RES = "shell/android/app/src/main/res"


# ---- PNG ------------------------------------------------------------------------------------------------------------

def _chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def png_encode(w: int, h: int, rgba: bytes) -> bytes:
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        raw += rgba[y * w * 4:(y + 1) * w * 4]
    return (b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + _chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + _chunk(b"IEND", b""))


def png_decode(data: bytes) -> tuple[int, int, bytes]:
    """8-bit RGB or RGBA, not interlaced, any filter. Returns (w, h, RGBA bytes)."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, w = 8, bytearray(), 0
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        pos += 12 + n
        if kind == b"IHDR":
            w, h, depth, ctype, _, _, inter = struct.unpack(">IIBBBBB", body)
            if depth != 8 or ctype not in (2, 6) or inter:
                raise ValueError(f"only 8-bit RGB / RGBA, not interlaced (depth {depth}, colour type {ctype}, interlace {inter})")
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
    bpp = 4 if ctype == 6 else 3
    raw = zlib.decompress(bytes(idat))
    stride = w * bpp
    out = bytearray(w * h * 4)
    prev = bytearray(stride)
    for y in range(h):
        f = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if f == 1:
                line[i] = (line[i] + a) & 255
            elif f == 2:
                line[i] = (line[i] + b) & 255
            elif f == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        for x in range(w):
            o = (y * w + x) * 4
            out[o:o + 3] = line[x * bpp:x * bpp + 3]
            out[o + 3] = line[x * bpp + 3] if bpp == 4 else 255
        prev = line
    return w, h, bytes(out)


# ---- resampling, in integers ----------------------------------------------------------------------------------------

_TO_LIN = [round(((v / 255) / 12.92 if v / 255 <= 0.04045 else (((v / 255) + 0.055) / 1.055) ** 2.4) * 65535) for v in range(256)]


def _to_srgb(lin: int) -> int:
    """The 8-bit sRGB value whose linear value (0 .. 65535) is nearest: a search in the table, no pow at run time."""
    lo, hi = 0, 255
    while lo < hi:
        mid = (lo + hi) // 2
        if _TO_LIN[mid] < lin:
            lo = mid + 1
        else:
            hi = mid
    if lo > 0 and lin - _TO_LIN[lo - 1] <= _TO_LIN[lo] - lin:
        return lo - 1
    return lo


def shrink(w: int, h: int, rgba: bytes, tw: int, th: int) -> bytes:
    """Box average of each target pixel's source rectangle (integer bounds), linear light, premultiplied alpha."""
    out = bytearray(tw * th * 4)
    for ty in range(th):
        y0, y1 = ty * h // th, max((ty + 1) * h // th, ty * h // th + 1)
        for tx in range(tw):
            x0, x1 = tx * w // tw, max((tx + 1) * w // tw, tx * w // tw + 1)
            r = g = b = a = 0
            for y in range(y0, y1):
                row = y * w * 4
                for x in range(x0, x1):
                    o = row + x * 4
                    al = rgba[o + 3]
                    r += _TO_LIN[rgba[o]] * al
                    g += _TO_LIN[rgba[o + 1]] * al
                    b += _TO_LIN[rgba[o + 2]] * al
                    a += al
            n = (y1 - y0) * (x1 - x0)
            o = (ty * tw + tx) * 4
            if a:
                out[o] = _to_srgb((r + a // 2) // a)
                out[o + 1] = _to_srgb((g + a // 2) // a)
                out[o + 2] = _to_srgb((b + a // 2) // a)
            out[o + 3] = (a + n // 2) // n
    return bytes(out)


def place(rgba: bytes, w: int, side: int, inner: int, bg: tuple | None) -> bytes:
    """A `side` x `side` image with `rgba` (w x w) shrunk to `inner` x `inner` in the centre, over `bg` (None: transparent)."""
    small = shrink(w, w, rgba, inner, inner)
    out = bytearray(side * side * 4)
    if bg:
        for i in range(side * side):
            out[i * 4:i * 4 + 4] = bytes((*bg, 255))
    off = (side - inner) // 2
    for y in range(inner):
        for x in range(inner):
            s = (y * inner + x) * 4
            d = ((y + off) * side + x + off) * 4
            al = small[s + 3]
            if bg:
                for k in range(3):
                    out[d + k] = (small[s + k] * al + out[d + k] * (255 - al) + 127) // 255
                out[d + 3] = 255
            else:
                out[d:d + 4] = small[s:s + 4]
    return bytes(out)


# ---- the placeholder source -----------------------------------------------------------------------------------------

def make_source(size: int = 1024) -> bytes:
    """A rounded square in the page's background colour with an accent ring and an L inside, 4x4 supersampled. Integer
    geometry only, so it is the same bytes everywhere."""
    out = bytearray(size * size * 4)
    ss = 4
    full = size * ss
    rad = full * 22 // 100  # corner radius
    cx = cy = full // 2
    r_out, r_in = full * 40 // 100, full * 31 // 100
    # the L: a vertical bar and a foot, inside the ring
    bar = (full * 40 // 100, full * 30 // 100, full * 48 // 100, full * 66 // 100)
    foot = (full * 40 // 100, full * 58 // 100, full * 64 // 100, full * 66 // 100)

    def inside_square(x: int, y: int) -> bool:
        qx, qy = min(x, full - 1 - x), min(y, full - 1 - y)
        if qx >= rad or qy >= rad:
            return True
        dx, dy = rad - qx, rad - qy
        return dx * dx + dy * dy <= rad * rad

    for py in range(size):
        for px in range(size):
            cov = ring = ell = 0
            for sy in range(ss):
                y = py * ss + sy
                for sx in range(ss):
                    x = px * ss + sx
                    if not inside_square(x, y):
                        continue
                    cov += 1
                    d2 = (x - cx) * (x - cx) + (y - cy) * (y - cy)
                    if r_in * r_in <= d2 <= r_out * r_out:
                        ring += 1
                    elif bar[0] <= x < bar[2] and bar[1] <= y < bar[3] or foot[0] <= x < foot[2] and foot[1] <= y < foot[3]:
                        ell += 1
            o = (py * size + px) * 4
            if cov:
                acc = ring + ell
                for k in range(3):
                    out[o + k] = (ACCENT[k] * acc + BACKGROUND[k] * (cov - acc) + cov // 2) // cov
            out[o + 3] = (cov * 255 + 8) // 16
    return png_encode(size, size, bytes(out))


# ---- containers -----------------------------------------------------------------------------------------------------

def ico(images: list[tuple[int, bytes]]) -> bytes:
    """An .ico of PNG images (Windows Vista and later, every browser): ICONDIR, one ICONDIRENTRY each, the PNGs."""
    head = struct.pack("<HHH", 0, 1, len(images))
    off = 6 + 16 * len(images)
    entries, blobs = b"", b""
    for size, png in images:
        entries += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png), off + len(blobs))
        blobs += png
    return head + entries + blobs


def manifest() -> bytes:
    m = {
        "name": APP_NAME, "short_name": APP_NAME, "start_url": "./index.html", "display": "fullscreen",
        "background_color": "#%02x%02x%02x" % BACKGROUND, "theme_color": "#%02x%02x%02x" % BACKGROUND,
        "icons": [{"src": f"icons/icon-{s}.png", "sizes": f"{s}x{s}", "type": "image/png"} for s in (192, 512)]
        + [{"src": "icons/icon-maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"}],
    }
    return (json.dumps(m, indent=2) + "\n").encode()


def outputs(src_png: bytes) -> dict[str, bytes]:
    w, h, rgba = png_decode(src_png)
    if w != h or w < 512:
        raise ValueError(f"the source must be square and at least 512 px, it is {w}x{h}")
    files: dict[str, bytes] = {}
    pngs = {s: png_encode(s, s, shrink(w, w, rgba, s, s)) for s in sorted(set(WEB_SIZES + ICO_APP + (96, 144, 72)))}
    for s in WEB_SIZES:
        files[f"shell/web/icons/icon-{s}.png"] = pngs[s]
    files["shell/web/icons/icon-maskable-512.png"] = png_encode(512, 512, place(rgba, w, 512, 410, BACKGROUND))
    files["shell/web/favicon.ico"] = ico([(s, pngs[s]) for s in ICO_WEB])
    files["shell/web/manifest.webmanifest"] = manifest()
    files["assets/icon/app.ico"] = ico([(s, pngs[s]) for s in ICO_APP])
    for name, k in ANDROID:
        legacy = round(48 * k)
        files[f"{RES}/mipmap-{name}/ic_launcher.png"] = pngs[legacy] if legacy in pngs else png_encode(legacy, legacy, shrink(w, w, rgba, legacy, legacy))
        side = round(108 * k)
        files[f"{RES}/mipmap-{name}/ic_launcher_foreground.png"] = png_encode(side, side, place(rgba, w, side, round(66 * k), None))
    files[f"{RES}/mipmap-anydpi-v26/ic_launcher.xml"] = (
        '<?xml version="1.0" encoding="utf-8"?>\n<!-- written by scripts/assets/make_icons.py -->\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n</adaptive-icon>\n').encode()
    files[f"{RES}/values/ic_launcher_background.xml"] = (
        '<?xml version="1.0" encoding="utf-8"?>\n<!-- written by scripts/assets/make_icons.py -->\n<resources>\n'
        '    <color name="ic_launcher_background">#%02X%02X%02X</color>\n</resources>\n' % BACKGROUND).encode()
    return files


def selftest() -> int:
    bad = 0

    def check(ok: bool, label: str):
        nonlocal bad
        bad += 0 if ok else 1
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}")

    img = bytes([10, 20, 30, 255] * 16)
    check(png_decode(png_encode(4, 4, img)) == (4, 4, img), "PNG round trip")
    half = bytes([255, 255, 255, 255, 0, 0, 0, 255] * 1 + [0, 0, 0, 255, 255, 255, 255, 255])
    s = shrink(2, 2, half, 1, 1)
    check(s[0] == 188 and s[3] == 255, f"half white, half black averaged in linear light is sRGB 188, not 128 (got {s[0]})")
    clear = bytes([255, 0, 0, 0, 0, 0, 255, 255])
    s = shrink(2, 1, clear, 1, 1)
    check(s[0] == 0 and s[2] == 255 and s[3] == 128, f"a transparent red pixel adds no red (premultiplied): {list(s)}")
    src = make_source(64)
    a, b = outputs_small(src), outputs_small(src)
    check(a == b, "two builds from one source are the same bytes")
    i = ico([(16, png_encode(16, 16, bytes(16 * 16 * 4)))])
    check(i[:6] == b"\x00\x00\x01\x00\x01\x00" and i[6] == 16, "ICO header and entry")
    print(f"make_icons selftest: {'ok' if bad == 0 else f'{bad} failed'}")
    return 1 if bad else 0


def outputs_small(src: bytes) -> list[bytes]:
    w, _, rgba = png_decode(src)
    return [png_encode(16, 16, shrink(w, w, rgba, 16, 16)), png_encode(32, 32, place(rgba, w, 32, 21, BACKGROUND))]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--source", type=Path, default=SOURCE)
    ap.add_argument("--make-source", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if a.make_source:
        a.source.parent.mkdir(parents=True, exist_ok=True)
        a.source.write_bytes(make_source())
        print(f"make_icons: wrote {a.source.relative_to(ROOT)}")
    files = outputs(a.source.read_bytes())
    if a.check:
        for rel, data in files.items():
            p = ROOT / rel
            have = p.read_bytes() if p.exists() else b""
            if have != data:
                print(f"make_icons: {rel} differs: on disk {hashlib.sha256(have).hexdigest()[:16]}, built {hashlib.sha256(data).hexdigest()[:16]}"
                      f" (zlib {zlib.ZLIB_RUNTIME_VERSION}); run scripts/assets/make_icons.py")
                return 1
        print(f"make_icons: {len(files)} files match")
        return 0
    total = 0
    for rel, data in files.items():
        p = ROOT / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        total += len(data)
    print(f"make_icons: wrote {len(files)} files, {total:,} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
