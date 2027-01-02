#!/usr/bin/env python3
"""The .ktx2 files of tests/data/ktx2/ (ludens-engine #312): small drawn pictures, encoded by Basis Universal's own tool.

    python3 scripts/assets/gen_ktx2_fixtures.py <basisu> [--out tests/data/ktx2]

`basisu` is built from https://github.com/BinomialLLC/basis_universal (v1_60 wrote the committed files). `_u` is UASTC with Zstandard,
`_n` UASTC without, `_e` ETC1S; all have their mip levels. The sizes are the awkward ones: 1 x 1, 2 x 2, 5 x 3, 1 x 300, 255 x 129.
tests/ktx2.mojo holds the checksums of what the official transcoder makes of these files: encode them again only together."""
import argparse
import math
import random
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


def paint(x: int, y: int) -> tuple[int, int, int, int]:
    """A landscape: sky, a sun with a hard edge, hills, grain on the ground."""
    if (x - 180) ** 2 + (y - 60) ** 2 < 900:
        return 255, 240, 190, 255
    hill = 130 + 25 * math.sin(x / 31) + 9 * math.sin(x / 7)
    if y < hill:
        return 90 + y // 2, 140 + y // 3, 230 - y // 4, 255
    grain = (x * 7919 + y * 104729 ^ x * y) % 31
    return 60 + grain + (y - int(hill)) // 2, 120 - (y - int(hill)) // 3 + grain, 40 + grain // 2, 255


def pictures() -> dict[str, Image.Image]:
    rnd = random.Random(7)
    out = {}

    def add(name, w, h, f):
        out[name] = Image.new("RGBA", (w, h))
        out[name].putdata([f(x, y) for y in range(h) for x in range(w)])

    add("paint", 256, 256, paint)
    add("fade", 256, 256, lambda x, y: (*paint(x, y)[:3], x))
    add("cut", 256, 256, lambda x, y: (40, 160, 60, 255 if (x // 7 + y // 5) % 3 else 0))
    add("odd", 255, 129, lambda x, y: paint(x, y + 60))
    add("line", 1, 300, lambda x, y: (y % 256, 255 - y % 256, 0, 255))
    add("tiny", 5, 3, lambda x, y: (x * 50, y * 80, 128, 255 - x * 60))
    add("two", 2, 2, lambda x, y: (x * 255, y * 255, 90, 255))
    add("one", 1, 1, lambda x, y: (200, 30, 7, 90))
    add("noise", 64, 64, lambda x, y: tuple(rnd.randrange(256) for _ in range(4)))
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("basisu")
    ap.add_argument("--out", type=Path, default=ROOT / "tests/data/ktx2")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for name, image in pictures().items():
            png = Path(tmp) / f"{name}.png"
            image.save(png)
            kinds = {"u": ["-uastc"], "e": []}
            if name == "line":
                kinds["n"] = ["-uastc", "-ktx2_no_zstandard"]
            for kind, args in kinds.items():
                subprocess.run([a.basisu, "-ktx2", "-linear", "-mipmap", *args, "-file", str(png), "-output_file", str(a.out / f"{name}_{kind}.ktx2")],
                               check=True, stdout=subprocess.DEVNULL)
    print(sum(f.stat().st_size for f in a.out.glob("*.ktx2")), "bytes in", a.out)


if __name__ == "__main__":
    main()
