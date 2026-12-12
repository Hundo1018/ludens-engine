#!/usr/bin/env python3
"""Native / wasm64 comparison with a tolerance for presentation output (ludens-core 17.105, decided 2026-12-12).

Simulation state (physics, game logic, the game loop, saves, replays, netcode) is compared bit for bit: those rows
are `exact` and go through the same equality as `ludens_wasm_rt.parity.compare`. Presentation output (audio samples,
font rasters, UI layout, particles, sprite records, skeleton and camera views, terrain / decal / trail vertices) may
differ in the last bits between builds once a build contracts a*b+c into FMA, so those rows are `stream`: six u64 from
`ui.testing.ParityStream.emit` (hash, count, sum, sum of |v|, min, max; the last four are Float64 bits). A stream row
passes when the hashes are equal, or when the counts are equal and

  |sum_n - sum_w| <= REL * max(sum_abs) + ABS,  |sum_abs_n - sum_abs_w| <= REL * max(sum_abs) + ABS,
  |min_n - min_w| and |max_n - max_w| <= REL * max(|min|, |max|) + ABS.

REL and ABS are the defaults below unless a script passes its own. Measured 2026-12-12 with the native side built for
haswell (FMA) against wasm64 (/mnt/project-files/golden-cost/fma_presentation_probe.py): the worst presentation stream
was 6.1e-8 of its scale (audio, occlusion and reverb zones), so REL = 1e-5 leaves a margin of about 160. The simulation
checks (loop, sheet, game, xfer, world hash) all differed bit for bit under the same build, as expected.

    python3 scripts/parity_tol.py --selftest
"""
import math
import struct
import sys

REL = 1e-5
ABS = 1e-6
STREAM = 6


def f64(bits: int) -> float:
    return struct.unpack("<d", struct.pack("<Q", bits & 0xFFFFFFFFFFFFFFFF))[0]


def bits(x: float) -> int:
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def width(rows: list[tuple[str, str]]) -> int:
    """How many u64 the rows take."""
    return sum(STREAM if kind == "stream" else 1 for _, kind in rows)


def _close(a: float, b: float, scale: float, rel: float, abs_: float) -> bool:
    if math.isnan(a) or math.isnan(b):
        return math.isnan(a) and math.isnan(b)
    if a == b:
        return True
    return abs(a - b) <= rel * scale + abs_


def stream_verdict(n: list[int], w: list[int], rel: float = REL, abs_: float = ABS) -> tuple[bool, str]:
    """(pass, note) for one stream row's six values on each side."""
    if n[0] == w[0] and n[1] == w[1]:
        return True, "equal bits"
    if n[1] != w[1]:
        return False, f"count {n[1]} != {w[1]}"
    sn, an, lon, hin = (f64(v) for v in n[2:6])
    sw, aw, low, hiw = (f64(v) for v in w[2:6])
    scale = max(an, aw)
    ext = max(abs(lon), abs(hin), abs(low), abs(hiw))
    worst = 0.0
    for a, b, sc in ((sn, sw, scale), (an, aw, scale), (lon, low, ext), (hin, hiw, ext)):
        if not _close(a, b, sc, rel, abs_):
            return False, f"stat {a!r} != {b!r} beyond rel {rel:g} * {sc:g} + {abs_:g}"
        if sc > 0:
            worst = max(worst, abs(a - b) / sc)
    return True, f"within tolerance (worst {worst:.3g} of scale)"


def compare(rows: list[tuple[str, str]], native: list[int], wasm: list[int], label: str = "parity",
            rel: float = REL, abs_: float = ABS) -> bool:
    """Print one line per row and a verdict; True when every row passes."""
    need = width(rows)
    if len(native) != need or len(wasm) != need:
        print(f"{label}: expected {need} values, native {len(native)}, wasm64 {len(wasm)}")
        print(f"{label}: FAIL")
        return False
    ok, i = True, 0
    pad = max(len(name) for name, _ in rows)
    for name, kind in rows:
        if kind == "stream":
            n, w = native[i:i + STREAM], wasm[i:i + STREAM]
            good, note = stream_verdict(n, w, rel, abs_)
            print(f"{name:<{pad}} native {n[0]}  wasm64 {w[0]}  count {n[1]}  {note}")
            i += STREAM
        else:
            n, w = native[i], wasm[i]
            good = n == w
            print(f"{name:<{pad}} native {n}  wasm64 {w}  {'equal' if good else 'DIFFERENT'}")
            i += 1
        ok = ok and good
    print(f"{label}: {'PASS' if ok else 'FAIL'}")
    return ok


def selftest() -> int:
    t = 0

    def check(cond: bool, what: str) -> None:
        nonlocal t
        t += 1
        if not cond:
            sys.exit(f"parity_tol selftest FAIL: {what}")

    def s(h: int, c: int, su: float, sa: float, lo: float, hi: float) -> list[int]:
        return [h, c, bits(su), bits(sa), bits(lo), bits(hi)]

    a = s(1, 100, 10.0, 50.0, -1.0, 1.0)
    check(stream_verdict(a, list(a))[0], "same bits pass")
    check(stream_verdict(a, s(2, 100, 10.0001, 50.0002, -1.000001, 1.0))[0], "drift within 1e-5 of scale passes")
    check(not stream_verdict(a, s(2, 100, 10.01, 50.0, -1.0, 1.0))[0], "sum off by 2e-4 of scale fails")
    check(not stream_verdict(a, s(1, 101, 10.0, 50.0, -1.0, 1.0))[0], "a count change fails even with the same hash")
    check(not stream_verdict(a, s(2, 100, 10.0, 50.0, -1.0, 1.5))[0], "a max off by 0.5 fails")
    nan = s(1, 1, math.nan, math.nan, math.nan, math.nan)
    check(stream_verdict(nan, s(2, 1, math.nan, math.nan, math.nan, math.nan))[0], "NaN against NaN passes")
    check(not stream_verdict(nan, s(2, 1, 0.0, 0.0, 0.0, 0.0))[0], "NaN against a number fails")
    rows = [("x", "exact"), ("y", "stream")]
    check(width(rows) == 7, "width")
    check(compare(rows, [5, *a], [5, *a], "t"), "compare passes")
    check(not compare(rows, [5, *a], [6, *a], "t"), "an exact row differs")
    check(not compare(rows, [5, *a], [5], "t"), "a short list fails")
    print(f"parity_tol selftest: {t} / {t} checks")
    return 0


if __name__ == "__main__":
    if "--selftest" in sys.argv[1:]:
        sys.exit(selftest())
    sys.exit(__doc__)
