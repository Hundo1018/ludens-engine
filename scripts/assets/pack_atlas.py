#!/usr/bin/env python3
"""Pack PNG sprites and sprite sheets into one atlas page (.latlas v1, or v2 with a normal map page; read by
game/sprite_atlas.mojo; #191, #218).

Usage:
  python3 scripts/assets/pack_atlas.py out.latlas a.png b.png ...        # every png is one frame, pivot at its centre
  python3 scripts/assets/pack_atlas.py out.latlas --manifest atlas.toml   # sheets, pivots, durations, animations
  python3 scripts/assets/pack_atlas.py --selftest [--keep a.latlas]      # packs a generated set twice, checks it

Options: --png preview.png writes the page as a PNG as well; --max 4096 is the largest page side.

Manifest (TOML; paths relative to the manifest):

    [[image]]
    file = "hero.png"
    grid = [4, 2]            # optional: a sheet of 4 columns x 2 rows, frames hero/0 .. hero/7, row by row
    pivot = [8, 16]          # optional: pixels from each frame's top-left; default the centre
    duration_ms = 100        # optional: one number, or one per frame; default 100
    normal = "hero_n.png"    # optional: its normal map, the same size (cut by the same grid); lit layers use it

    [[anim]]
    name = "hero_walk"
    frames = ["hero/0", "hero/1", "hero/2", "hero/3"]
    mode = "loop"            # loop, once or ping_pong

Packing: frames sorted by height, then width, then name (all descending except the name), placed on shelves left to
right. The page is the smallest power-of-two square, or a power-of-two rectangle twice as wide as high, that holds them.
Every frame gets a border of `EXTRUDE` texels copied from its edge, so linear filtering at a frame's edge reads its own
colour, not a neighbour's. When any image has a `normal`, the file is v2: a second page holds the normal maps at the
same rectangles (borders extruded the same way), and frames without one get the flat normal (128, 128, 255). The output
depends only on the inputs: the same files give the same bytes (the selftest
packs twice and compares sha256).

Needs Pillow (pinned in pixi.toml), only to decode and encode PNG."""
import argparse
import hashlib
import pathlib
import struct
import sys
import tempfile
import tomllib

from PIL import Image

MAGIC = b"LATL"
VERSION = 1
VERSION_NORMALS = 2
FLAT = (128, 128, 255, 255)
EXTRUDE = 1
MODES = {"loop": 0, "once": 1, "ping_pong": 2}


class Frame:
    def __init__(self, name: str, img: Image.Image, pivot: tuple[int, int], duration_ms: int,
                 normal: Image.Image | None = None):
        if not name.isascii() or not name:
            raise SystemExit(f"pack_atlas: frame name {name!r} must be non-empty ASCII")
        self.name = name
        self.img = img
        self.pivot = pivot
        self.duration_ms = duration_ms
        self.normal = normal
        self.x = 0
        self.y = 0


def load_frames(images: list[dict], base: pathlib.Path) -> list[Frame]:
    frames: list[Frame] = []
    for spec in images:
        path = base / spec["file"]
        img = Image.open(path).convert("RGBA")
        cols, rows = spec.get("grid", [1, 1])
        if img.width % cols or img.height % rows:
            raise SystemExit(f"pack_atlas: {path} is {img.width} x {img.height}, not a grid of {cols} x {rows}")
        fw, fh = img.width // cols, img.height // rows
        pivot = tuple(spec.get("pivot", [fw // 2, fh // 2]))
        n = cols * rows
        dur = spec.get("duration_ms", 100)
        durs = dur if isinstance(dur, list) else [dur] * n
        if len(durs) != n:
            raise SystemExit(f"pack_atlas: {path}: {len(durs)} durations for {n} frames")
        stem = spec.get("name", path.stem)
        nimg = None
        if spec.get("normal"):
            nimg = Image.open(base / spec["normal"]).convert("RGBA")
            if nimg.size != img.size:
                raise SystemExit(f"pack_atlas: {spec['normal']} is {nimg.width} x {nimg.height}, {path} is {img.width} x {img.height}")
        for i in range(n):
            cx, cy = (i % cols) * fw, (i // cols) * fh
            cell = img.crop((cx, cy, cx + fw, cy + fh))
            ncell = nimg.crop((cx, cy, cx + fw, cy + fh)) if nimg is not None else None
            name = stem if n == 1 else f"{stem}/{i}"
            frames.append(Frame(name, cell, pivot, int(durs[i]), ncell))
    names = [f.name for f in frames]
    if len(set(names)) != len(names):
        raise SystemExit("pack_atlas: two frames have the same name")
    return frames


def shelf(frames: list[Frame], width: int) -> int:
    """Places the frames on shelves of the given width; returns the height used (or a huge number if one is too wide)."""
    x = y = shelf_h = 0
    for f in frames:
        w, h = f.img.width + 2 * EXTRUDE, f.img.height + 2 * EXTRUDE
        if w > width:
            return 1 << 30
        if x + w > width:
            y += shelf_h
            x = shelf_h = 0
        f.x, f.y = x + EXTRUDE, y + EXTRUDE
        x += w
        shelf_h = max(shelf_h, h)
    return y + shelf_h


def pack(frames: list[Frame], max_side: int) -> tuple[int, int]:
    frames.sort(key=lambda f: (-f.img.height, -f.img.width, f.name))
    side = 1
    while side <= max_side:
        for w, h in ((side, side // 2), (side, side)):
            if h and shelf(frames, w) <= h:
                return w, h
        side *= 2
    raise SystemExit(f"pack_atlas: the frames do not fit in {max_side} x {max_side}")


def page_of(frames: list[Frame], w: int, h: int, normals: bool = False) -> Image.Image:
    """The colour page, or with `normals` the normal map page (flat where a frame has none)."""
    page = Image.new("RGBA", (w, h), FLAT if normals else (0, 0, 0, 0))
    for f in frames:
        fw, fh = f.img.width, f.img.height
        src = f.img
        if normals:
            src = f.normal if f.normal is not None else Image.new("RGBA", (fw, fh), FLAT)
        page.paste(src, (f.x, f.y))
        for e in range(1, EXTRUDE + 1):  # extrude the edges, then the corners come from the extruded edges
            page.paste(src.crop((0, 0, fw, 1)), (f.x, f.y - e))
            page.paste(src.crop((0, fh - 1, fw, fh)), (f.x, f.y + fh - 1 + e))
        for e in range(1, EXTRUDE + 1):
            col = page.crop((f.x, f.y - EXTRUDE, f.x + 1, f.y + fh + EXTRUDE))
            page.paste(col, (f.x - e, f.y - EXTRUDE))
            col = page.crop((f.x + fw - 1, f.y - EXTRUDE, f.x + fw, f.y + fh + EXTRUDE))
            page.paste(col, (f.x + fw - 1 + e, f.y - EXTRUDE))
    return page


def encode(frames: list[Frame], anims: list[dict], page: Image.Image, npage: Image.Image | None = None) -> bytes:
    """Frames are written in name order, so a frame's index does not depend on where it was packed."""
    by_name = sorted(frames, key=lambda f: f.name)
    index = {f.name: i for i, f in enumerate(by_name)}
    out = bytearray(MAGIC + struct.pack("<5I", VERSION_NORMALS if npage is not None else VERSION, page.width, page.height, len(by_name), len(anims)))
    for f in by_name:
        nb = f.name.encode()
        out += struct.pack("<I", len(nb)) + nb
        out += struct.pack("<6iI", f.x, f.y, f.img.width, f.img.height, f.pivot[0], f.pivot[1], f.duration_ms)
    for a in anims:
        nb = a["name"].encode()
        if not a["name"].isascii():
            raise SystemExit(f"pack_atlas: animation name {a['name']!r} must be ASCII")
        missing = [n for n in a["frames"] if n not in index]
        if missing:
            raise SystemExit(f"pack_atlas: animation {a['name']} names unknown frames {missing}")
        out += struct.pack("<I", len(nb)) + nb
        out += struct.pack("<2I", MODES[a.get("mode", "loop")], len(a["frames"]))
        out += b"".join(struct.pack("<I", index[n]) for n in a["frames"])
    out += b"\0" * (-len(out) % 16)
    out += page.tobytes()
    if npage is not None:
        out += npage.tobytes()
    return bytes(out)


def build(images: list[dict], anims: list[dict], base: pathlib.Path, max_side: int) -> tuple[bytes, Image.Image, list[Frame]]:
    frames = load_frames(images, base)
    w, h = pack(frames, max_side)
    page = page_of(frames, w, h)
    npage = page_of(frames, w, h, normals=True) if any(f.normal is not None for f in frames) else None
    return encode(frames, anims, page, npage), page, frames


def selftest(keep: str | None = None) -> int:
    with tempfile.TemporaryDirectory() as td:
        d = pathlib.Path(td)
        for i, (w, h) in enumerate([(16, 16), (24, 8), (8, 30), (13, 13)]):
            img = Image.new("RGBA", (w, h))
            img.putdata([((x * 37 + i * 50) % 256, (y * 53) % 256, (x * y + i) % 256, 255) for y in range(h) for x in range(w)])
            img.save(d / f"s{i}.png")
        sheet = Image.new("RGBA", (64, 32))
        sheet.putdata([((x // 16) * 60, (y // 16) * 120, 7, 255) for y in range(32) for x in range(64)])
        sheet.save(d / "hero.png")
        images = [{"file": f"s{i}.png"} for i in range(4)]
        images.append({"file": "hero.png", "grid": [4, 2], "pivot": [8, 16], "duration_ms": [80, 80, 160, 80, 100, 100, 100, 100]})
        anims = [{"name": "walk", "frames": ["hero/0", "hero/1", "hero/2", "hero/3"], "mode": "loop"},
                 {"name": "jump", "frames": ["hero/4", "hero/5"], "mode": "once"}]
        a, page, frames = build(images, anims, d, 4096)
        b, _, _ = build(list(reversed(images)), anims, d, 4096)
        if keep:
            pathlib.Path(keep).write_bytes(a)  # tests/sprites.mojo reads it back with parse_latlas
        ha, hb = hashlib.sha256(a).hexdigest(), hashlib.sha256(b).hexdigest()
        ok = ha == hb
        print(f"  [{'PASS' if ok else 'FAIL'}] packed twice (second time inputs reversed): sha256 {ha[:16]} {hb[:16]}")
        exact = True
        for f in frames:
            if page.crop((f.x, f.y, f.x + f.img.width, f.y + f.img.height)).tobytes() != f.img.tobytes():
                exact = False
            if page.getpixel((f.x - 1, f.y - 1)) != f.img.getpixel((0, 0)):
                exact = False
        print(f"  [{'PASS' if exact else 'FAIL'}] every frame's texels and extruded corner match its source ({len(frames)} frames)")
        overlap = False
        rects = [(f.x - EXTRUDE, f.y - EXTRUDE, f.x + f.img.width + EXTRUDE, f.y + f.img.height + EXTRUDE) for f in frames]
        for i in range(len(rects)):
            for j in range(i + 1, len(rects)):
                p, q = rects[i], rects[j]
                if p[0] < q[2] and q[0] < p[2] and p[1] < q[3] and q[1] < p[3]:
                    overlap = True
        print(f"  [{'PASS' if not overlap else 'FAIL'}] no two frames (with borders) overlap; page {page.width} x {page.height}, {len(a)} bytes")
        # a normal map for one sheet: v2, the normal page at the same rectangles, flat elsewhere
        nmap = Image.new("RGBA", (64, 32))
        nmap.putdata([(200, 128 + (y // 16) * 20, 220, 255) for y in range(32) for x in range(64)])
        nmap.save(d / "hero_n.png")
        nimages = [dict(i) for i in images]
        nimages[-1]["normal"] = "hero_n.png"
        n, _, nframes = build(nimages, anims, d, 4096)
        n2, _, _ = build(list(reversed(nimages)), anims, d, 4096)
        npix = page.width * page.height * 4
        nok = n == n2 and n[4:8] == struct.pack("<I", VERSION_NORMALS) and n[:len(n) - npix] == a[:4] + n[4:8] + a[8:]
        np_ = Image.frombytes("RGBA", (page.width, page.height), n[len(n) - npix:])
        for f in nframes:
            want = f.normal.tobytes() if f.normal is not None else Image.new("RGBA", f.img.size, FLAT).tobytes()
            nok &= np_.crop((f.x, f.y, f.x + f.img.width, f.y + f.img.height)).tobytes() == want
        if keep:
            k = pathlib.Path(keep)
            k.with_name(k.stem + "_normals" + k.suffix).write_bytes(n)  # tests/lights2d_native.mojo reads it back
        print(f"  [{'PASS' if nok else 'FAIL'}] with a normal map: v2, {len(n)} bytes, the colour part unchanged, normals at every frame")
        return 0 if ok and exact and not overlap and nok else 1


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("out", nargs="?")
    ap.add_argument("pngs", nargs="*")
    ap.add_argument("--manifest")
    ap.add_argument("--png")
    ap.add_argument("--max", type=int, default=4096)
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--keep", help="with --selftest: also write the packed atlas here")
    args = ap.parse_args(argv)
    if args.selftest:
        return selftest(args.keep)
    if not args.out:
        ap.error("an output .latlas is required")
    if args.manifest:
        mpath = pathlib.Path(args.manifest)
        m = tomllib.loads(mpath.read_text())
        data, page, frames = build(m.get("image", []), m.get("anim", []), mpath.parent, args.max)
    else:
        data, page, frames = build([{"file": p} for p in args.pngs], [], pathlib.Path("."), args.max)
    pathlib.Path(args.out).write_bytes(data)
    if args.png:
        page.save(args.png, optimize=False)
    print(f"pack_atlas: {len(frames)} frames, page {page.width} x {page.height}, {len(data)} bytes, sha256 {hashlib.sha256(data).hexdigest()[:16]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
