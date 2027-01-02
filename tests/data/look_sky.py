#!/usr/bin/env python3
"""Write tests/data/look_sky.hdr: a dusk panorama of 128 x 64 pixels for the example game's sky (#313, app/shell_look), painted
here (no license to credit). look_sky.lenv beside it is what `ludens import` makes of it (faces of 64 texels):

    python3 tests/data/look_sky.py && pixi run -e wasm ludens --project <any> import tests/data/look_sky.hdr"""
import math
from pathlib import Path

W, H = 128, 64
SUN = (0.62, 0.42)  # of the width and the height


def light(u: float, v: float) -> tuple[float, float, float]:
    up = 0.5 - v
    if up < 0:
        g = 0.05 + 0.1 * math.exp(up * 12)
        return (g * 1.2, g, g * 0.9)
    t = min(1.0, up * 3.2)
    sky = [a + (b - a) * t ** 0.6 for a, b in ((1.1, 0.08), (0.45, 0.12), (0.2, 0.35))]
    d = math.hypot((u - SUN[0]) * 2.0, v - SUN[1])
    glow = 2.5 * math.exp(-((d / 0.09) ** 2)) + (120.0 if d < 0.016 else 0.0)
    if math.sin(u * 40) * math.sin(u * 17 + 3) > 0.45 and 0.1 < up < 0.17:
        sky = [c * 0.45 for c in sky]  # a band of dark clouds
    return (sky[0] + glow, sky[1] + glow * 0.6, sky[2] + glow * 0.25)


def rgbe(c: tuple[float, float, float]) -> bytes:
    m = max(c)
    if m < 1e-32:
        return bytes(4)
    f, e = math.frexp(m)
    return bytes([*(int(x * f * 256.0 / m) for x in c), e + 128])


def main() -> None:
    out = bytearray(f"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y {H} +X {W}\n".encode())
    for y in range(H):
        for x in range(W):
            out += rgbe(light((x + 0.5) / W, (y + 0.5) / H))
    Path(__file__).with_suffix(".hdr").write_bytes(out)


if __name__ == "__main__":
    main()
