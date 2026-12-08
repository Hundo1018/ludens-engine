#!/usr/bin/env python3
"""What the debug tools cost per tick (ludens-engine #13): the plain editor core against the trace build
(`-D LUDENS_TRACE=True`, `ludens trace`) and the overlay build (`-D LUDENS_DEBUG_DRAW=True`, `ludens overlay`), on a scene
of N boxes resting in a grid on a floor.

    pixi run -e wasm debug-cost                     # 1000 boxes, 300 ticks, best of 3
    python3 scripts/debug_cost.py --bodies 100 --ticks 120 --repeat 1

Each build runs the scene for 0 and for T ticks; (t_T - t_0) / T is the per-tick cost, so loading and writing the
output are not counted. The trace and overlay runs also write their file (the last frame's arrows, every span), which
is part of what the tool costs. The world hash of the three runs must agree (the tools do not change the simulation);
the script exits 1 if it does not."""
import argparse
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import build_core  # noqa: E402


def grid_scene(core: Path, n: int, out: Path) -> Path:
    """The demo scene's floor and first box, with the box repeated n times on a grid (1.1 m apart, one layer)."""
    demo = out.with_name("demo.scene")
    subprocess.run([str(core), "demo", str(demo)], check=True, capture_output=True)
    rows = demo.read_text(encoding="utf-8").splitlines()
    head = [r for r in rows if not r.startswith("body") and not r.startswith("bodies.count")]
    floor = [r for r in rows if r.startswith("body.0.")]
    floor = [re.sub(r"^body\.0\.size\.(x|z) = .*", lambda m: f"body.0.size.{m.group(1)} = 200.0", r) for r in floor]
    box = [r for r in rows if r.startswith("body.1.")]
    side = max(1, int(n ** 0.5 + 0.999))
    body_rows = list(floor)
    for i in range(n):
        x, z = (i % side - side / 2) * 1.1, (i // side - side / 2) * 1.1
        for r in box:
            r = r.replace("body.1.", f"body.{i + 1}.", 1)
            r = re.sub(r"^(body\.\d+\.pos\.x) = .*", rf"\1 = {x!r}", r)
            r = re.sub(r"^(body\.\d+\.pos\.y) = .*", r"\1 = 0.5", r)
            r = re.sub(r"^(body\.\d+\.pos\.z) = .*", rf"\1 = {z!r}", r)
            body_rows.append(r)
    out.write_text("\n".join(head + [f"bodies.count = {n + 1}"] + body_rows) + "\n", encoding="utf-8")
    return out


def timed(cmd: list[str], repeat: int) -> tuple[float, str]:
    best = float("inf")
    out = ""
    for _ in range(repeat):
        t = time.perf_counter()
        p = subprocess.run(cmd, capture_output=True, text=True, check=True)
        best = min(best, time.perf_counter() - t)
        out = p.stdout
    return best, out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bodies", type=int, default=1000)
    ap.add_argument("--ticks", type=int, default=300)
    ap.add_argument("--repeat", type=int, default=3)
    a = ap.parse_args()
    cores = {"plain": build_core.core(), "trace": build_core.core_trace(), "overlay": build_core.core_overlay()}
    with tempfile.TemporaryDirectory() as tmp:
        scene = grid_scene(cores["plain"], a.bodies, Path(tmp) / "grid.scene")
        out = str(Path(tmp) / "out.json")
        rows = {}
        hashes = {}
        for name, core in cores.items():
            sub = ["run", str(scene)] if name == "plain" else [name, str(scene)]
            tail = [] if name == "plain" else [out]
            t0, _ = timed([str(core), *sub, "0", *tail], a.repeat)
            t1, text = timed([str(core), *sub, str(a.ticks), *tail], a.repeat)
            m = re.search(r"hash ([0-9a-f]{16})", text)
            hashes[name] = m.group(1) if m else None
            rows[name] = (t1 - t0) / a.ticks * 1000
    base = rows["plain"]
    print(f"{a.bodies} boxes resting on a floor, {a.ticks} ticks, best of {a.repeat}, native editor core")
    print()
    print("| build | ms / tick | vs plain | world hash |")
    print("|---|---:|---:|---|")
    for name, ms in rows.items():
        print(f"| {name} | {ms:.3f} | {ms / base:.2f}x | {hashes[name]} |")
    same = len(set(hashes.values())) == 1 and None not in hashes.values()
    print()
    print("hashes agree" if same else "HASHES DIFFER")
    return 0 if same else 1


if __name__ == "__main__":
    sys.exit(main())
