#!/usr/bin/env python3
"""Import time and artifact size of a glTF mesh by triangle count (ludens-engine #12), through the editor core.

    pixi run -e wasm import-bench                      # 1e3, 1e5, 1e6 triangles
    pixi run -e wasm import-bench -- --tris 1000 20000 --runs 5

Each mesh is scripts/assets/gen_mesh.py's split-vertex grid written as .glb, imported alone into an empty directory by
`ludens-core import` (glTF read, collision bake: weld, repair, active edges; .lmesh written). The time is the whole
process, best of --runs (default 3; 1 above 1e5 triangles), so it includes about 10 ms of process start. Prints a
markdown table."""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts/assets"))


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tris", type=int, nargs="+", default=[1_000, 100_000, 1_000_000])
    ap.add_argument("--runs", type=int, default=3)
    a = ap.parse_args(argv)
    import build_core
    import gen_mesh
    core = Path(os.environ["LUDENS_CORE"]) if "LUDENS_CORE" in os.environ else build_core.core()
    tmp = Path(tempfile.mkdtemp(prefix="ludens-import-bench-"))
    rows = []
    try:
        for n in a.tris:
            src = tmp / "src"
            shutil.rmtree(src, ignore_errors=True)
            src.mkdir()
            gen_mesh.write(src / "mesh.glb", n, False)
            best = None
            out_bytes = 0
            for _ in range(a.runs if n <= 100_000 else 1):
                out = tmp / "out"
                shutil.rmtree(out, ignore_errors=True)
                out.mkdir()
                t = time.perf_counter()
                r = subprocess.run([str(core), "import", str(out), str(src), "mesh.glb"], capture_output=True, text=True, check=False)
                dt = time.perf_counter() - t
                if r.returncode:
                    print(r.stdout + r.stderr, file=sys.stderr)
                    return 1
                best = dt if best is None else min(best, dt)
                out_bytes = sum(f.stat().st_size for f in out.glob("*.lmesh"))
            src_bytes = (src / "mesh.glb").stat().st_size
            rows.append((n, src_bytes, out_bytes, best))
            print(f"  {n} triangles: {best * 1000:.0f} ms", file=sys.stderr)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("| triangles | .glb bytes | .lmesh bytes | import ms |")
    print("|---:|---:|---:|---:|")
    for n, s, o, t in rows:
        print(f"| {n:,} | {s:,} | {o:,} | {t * 1000:,.0f} |")
    return 0


if __name__ == "__main__":
    sys.exit(main())
