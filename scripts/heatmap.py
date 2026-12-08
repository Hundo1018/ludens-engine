#!/usr/bin/env python3
"""Playtest heatmaps from telemetry batches (docs/playtest.md, ludens-engine #156).

    python3 scripts/heatmap.py BATCH... --level N [--cell 1000] [--out map.png] [--scale 4] [--expect totals.json]
    python3 scripts/heatmap.py --selftest

Reads batch files with scripts/telemetry_read.py's decoder, keeps the events of one level and bins them on the x / z
plane in squares of `cell` of the game's fixed-point units: `EV_POSITION` samples (time spent: one sample per interval),
`EV_DEATH` (where players died). Prints one JSON object: the grid bounds, the totals, the ten busiest cells of each
layer, and the feedback answers per prompt (`EV_FEEDBACK`). `--out` writes a PNG, `scale` pixels per cell: time spent in
the green channel, deaths in red, both scaled to their maximum, so a death spot shows red over the paths in green.
Standard library only."""
import argparse
import json
import struct
import sys
import tempfile
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from telemetry_read import decode, fnv1a64  # noqa: E402

EV_DEATH, EV_POSITION, EV_FEEDBACK = 3, 6, 7


def bin_events(batches: list[dict], level: int, cell: int) -> dict:
    time, death, feedback = {}, {}, {}
    sessions = set()
    for b in batches:
        sessions.add(b["session_id"])
        for ev in b["events"]:
            k, v = ev["kind"], ev["values"]
            if k == EV_FEEDBACK:
                feedback.setdefault(ev["key"], {}).setdefault(v[0], 0)
                feedback[ev["key"]][v[0]] += 1
                continue
            if ev["key"] != level:
                continue
            if k == EV_POSITION and len(v) >= 3:
                c = (v[0] // cell, v[2] // cell)
                time[c] = time.get(c, 0) + 1
            elif k == EV_DEATH and len(v) >= 4:
                c = (v[1] // cell, v[3] // cell)
                death[c] = death.get(c, 0) + 1
    return {"time": time, "death": death, "feedback": feedback, "sessions": len(sessions)}


def bounds(grids: list[dict]) -> tuple[int, int, int, int]:
    cells = [c for g in grids for c in g]
    if not cells:
        return (0, 0, 0, 0)
    return (min(c[0] for c in cells), min(c[1] for c in cells), max(c[0] for c in cells), max(c[1] for c in cells))


def png(width: int, height: int, rgb: bytes) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    rows = b"".join(b"\x00" + rgb[y * width * 3:(y + 1) * width * 3] for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def render(res: dict, scale: int) -> tuple[int, int, bytes]:
    x0, z0, x1, z1 = bounds([res["time"], res["death"]])
    w, h = (x1 - x0 + 1) * scale, (z1 - z0 + 1) * scale
    tmax = max(res["time"].values(), default=1)
    dmax = max(res["death"].values(), default=1)
    px = bytearray(w * h * 3)
    for gx in range(x0, x1 + 1):
        for gz in range(z0, z1 + 1):
            r = 255 * res["death"].get((gx, gz), 0) // dmax
            g = 255 * res["time"].get((gx, gz), 0) // tmax
            for dy in range(scale):
                for dx in range(scale):
                    i = (((gz - z0) * scale + dy) * w + (gx - x0) * scale + dx) * 3
                    px[i], px[i + 1], px[i + 2] = r, g, 24 if (r or g) else 0
    return w, h, bytes(px)


def summary(res: dict, level: int, cell: int) -> dict:
    def top(g: dict) -> list:
        return [{"cell": list(c), "count": n} for c, n in sorted(g.items(), key=lambda kv: (-kv[1], kv[0]))[:10]]
    return {"level": level, "cell": cell, "sessions": res["sessions"], "bounds": list(bounds([res["time"], res["death"]])),
            "position_samples": sum(res["time"].values()), "deaths": sum(res["death"].values()),
            "top_time": top(res["time"]), "top_deaths": top(res["death"]),
            "feedback": {str(k): {str(a): n for a, n in sorted(v.items())} for k, v in sorted(res["feedback"].items())}}


def _batch(session: int, events: list[tuple]) -> bytes:
    """A batch in the format of docs/telemetry.md, for the self-test."""
    out = b"LTEL" + struct.pack("<HH", 1, 0) + bytes(range(1, 17)) + struct.pack("<QII", session, 0, 0)
    out += bytes([4]) + b"test" + bytes([0]) + struct.pack("<I", len(events))
    for kind, tick, key, values in events:
        out += struct.pack("<HBBqIq", kind, len(values), 0, tick, tick * 16, key) + b"".join(struct.pack("<q", v) for v in values)
    return out + struct.pack("<Q", fnv1a64(out))


def selftest() -> int:
    evs = [(EV_POSITION, t, 1, [t * 100, 0, 500]) for t in range(20)]  # a walk along x at z = 500
    evs += [(EV_DEATH, 30, 1, [2, 1550, 0, 520]), (EV_DEATH, 31, 1, [2, 1990, 0, 999]), (EV_DEATH, 32, 2, [2, 0, 0, 0])]
    evs += [(EV_FEEDBACK, 40, 0, [4]), (EV_FEEDBACK, 41, 0, [-1])]
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "s.ltel"
        p.write_bytes(_batch(9, evs))
        res = bin_events([decode(p.read_bytes())], 1, 1000)
    s = summary(res, 1, 1000)
    w, h, px = render(res, 2)
    checks = [
        (s["position_samples"] == 20, "20 samples"),
        (res["time"] == {(0, 0): 10, (1, 0): 10}, f"time cells {res['time']}"),
        (res["death"] == {(1, 0): 2}, f"death cells {res['death']} (level 2 left out)"),
        (s["feedback"] == {"0": {"-1": 1, "4": 1}}, f"feedback {s['feedback']}"),
        ((w, h) == (4, 2) and px[3 * 2] == 255, "image 4 x 2, red where the deaths are"),
        (png(w, h, px)[:8] == b"\x89PNG\r\n\x1a\n", "png signature"),
    ]
    bad = [m for ok, m in checks if not ok]
    for m in bad:
        print("heatmap selftest FAIL:", m)
    print(f"heatmap selftest: {len(checks) - len(bad)}/{len(checks)}")
    return 1 if bad else 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("files", nargs="*")
    ap.add_argument("--level", type=int, default=0)
    ap.add_argument("--cell", type=int, default=1000)
    ap.add_argument("--scale", type=int, default=4)
    ap.add_argument("--out")
    ap.add_argument("--expect", help="a JSON file of totals the summary must match (exit 1 otherwise)")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    if not a.files:
        ap.error("no batch files")
    batches = [decode(Path(f).read_bytes()) for f in a.files]
    batches = [b for b in batches if b["type"] == "batch"]
    res = bin_events(batches, a.level, a.cell)
    if a.out:
        w, h, px = render(res, a.scale)
        Path(a.out).write_bytes(png(w, h, px))
    s = summary(res, a.level, a.cell)
    print(json.dumps(s))
    if a.expect:
        want = json.loads(Path(a.expect).read_text())
        bad = {k: (s.get(k), v) for k, v in want.items() if s.get(k) != v}
        if bad:
            print("heatmap: differs from " + a.expect + ": " + json.dumps(bad), file=sys.stderr)
            return 1
        print("heatmap: matches " + a.expect)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
