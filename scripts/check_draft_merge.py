#!/usr/bin/env python3
"""Cross-check the editor's draft merge (`editor/draft.mojo`, `merge_scenes`) against `ludens merge` (`scene_merge.py`).

    pixi run -e wasm python scripts/check_draft_merge.py [--cases 300] [--seed 1]

Random scenes of `--bodies` bodies; each side edits some rows (a value changed, a row kept) of bodies chosen apart from the
other side (cases that must merge) or the same body (cases that may conflict). Both tools must agree on whether there is
a conflict, and on the merged rows when there is none. A difference is printed with its three inputs and the script exits 1.
Structure changes (a body added or deleted) are left out: the editor adds a conflict for them that `ludens merge` lacks."""
import argparse
import random
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import build_core  # noqa: E402
import scene_merge  # noqa: E402

FIELDS = ["pos.x", "pos.y", "pos.z", "vel.x", "mass", "friction"]


def scene(rng: random.Random, n: int) -> dict[str, str]:
    rows = {"version": "1", "gravity.x": "0", "gravity.y": "-9.8", "gravity.z": "0", "dt": "0.016667", "bodies.count": str(n)}
    for i in range(n):
        for f in FIELDS:
            rows[f"body.{i}.{f}"] = f"{rng.uniform(-9, 9):.3f}"
    return rows


def text(rows: dict[str, str]) -> str:
    return "".join(f"{k} = {v}\n" for k, v in rows.items())


def edit(rng: random.Random, rows: dict[str, str], bodies: list[int], k: int) -> dict[str, str]:
    out = dict(rows)
    for _ in range(k):
        b = rng.choice(bodies)
        out[f"body.{b}.{rng.choice(FIELDS)}"] = f"{rng.uniform(-9, 9):.3f}"
    if rng.random() < 0.3:
        out["gravity.y"] = f"{rng.uniform(-12, -1):.3f}"
    return out


def parse(t: str) -> dict[str, str]:
    return dict(line.split(" = ", 1) for line in t.splitlines() if " = " in line and not line.startswith("#"))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cases", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--bodies", type=int, default=40)
    a = ap.parse_args()
    exe = build_core.build_native("tests/draft_merge_cli.mojo", ROOT / "build/draft_merge_cli", asserts=True)
    rng = random.Random(a.seed)
    bad = clean = conflicted = 0
    with tempfile.TemporaryDirectory() as d:
        paths = [Path(d) / n for n in ("base", "ours", "theirs")]
        for case in range(a.cases):
            base = scene(rng, a.bodies)
            ids = list(range(a.bodies))
            apart = rng.random() < 0.6
            mine, other = (ids[: a.bodies // 2], ids[a.bodies // 2:]) if apart else (ids, ids)
            ours = edit(rng, base, mine, rng.randint(0, 20))
            theirs = edit(rng, base, other, rng.randint(0, 20))
            for p, r in zip(paths, (base, ours, theirs), strict=True):
                p.write_text(text(r))
            got = subprocess.run([str(exe), *map(str, paths)], capture_output=True, text=True, check=True, cwd=ROOT).stdout
            merged, conflicts = scene_merge.merge_text(*(p.read_text() for p in paths))
            mine_conflict = not got.startswith("conflicts 0")
            if mine_conflict != bool(conflicts):
                bad += 1
                print(f"case {case}: editor {'conflict' if mine_conflict else 'clean'}, ludens merge {len(conflicts)} conflicts")
                continue
            if mine_conflict:
                conflicted += 1
                continue
            clean += 1
            if parse(got.split("\n", 1)[1]) != parse(merged):
                bad += 1
                print(f"case {case}: merged rows differ")
    print(f"{a.cases} cases: {clean} clean, {conflicted} conflicted, {bad} differences")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
