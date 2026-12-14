#!/usr/bin/env python3
"""ludens-core's parallel solver on ludens-wasm-rt's worker pool against native threads (app/bench_pool.mojo).

    pixi run -e wasm bench-pool [-- --workers 0,1,2,3 --reps 3]

Builds app/bench_pool.mojo three times: native with parallel dispatch (`Dispatch.parallel()`, 1 / 2 / 4 threads),
wasm64 `--threads` with `-D LUDENS_WASM_POOL=True` (`Dispatch.from_host` over `rt_parallel_for`) and the same without
`--threads` (rt_parallel_for is a loop). Runs the wasm builds under node with host.mjs starting 0..N Workers, prints the
median physics ms per frame per thread count, and fails when any run's pose hash differs from the serial one."""
import argparse
import json
import re
import statistics
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import native_libs  # noqa: E402
from bench import build, parallel_engine  # noqa: E402

SIZES = [(1000, 30), (10000, 10)]


def pool_lib() -> Path:
    d = ROOT / "build/config-wasm-pool"
    d.mkdir(parents=True, exist_ok=True)
    (d / "wasm.toml").write_text('[lib]\nname = "ludens-wasm-pool"\nmojo_defines = ["LUDENS_WASM_POOL=True"]\n')
    return d


def run_wasm(wasm: Path, serial: Path, workers: list[int]) -> list[dict]:
    js = f"""const host = await import({json.dumps(Path(ludens_wasm_rt.HOST_MJS).as_uri())});
const {{ readFileSync }} = await import('node:fs');
const rows = [];
const one = async (bytes, w, build) => {{
  const rt = await host.instantiate(bytes, {{ threads: w }});
  const p = rt.alloc(16);
  for (const [n, frames] of {json.dumps(SIZES)}) for (const mode of [0, 1]) {{
    if (rt.call('bench_pool_run', n, frames, mode, p) !== 0) throw new Error('bench_pool_run failed');
    const v = new BigUint64Array(rt.memory.buffer, Number(p), 2);
    rows.push({{ build, workers: rt.threads, n, mode, ms: Number(v[0]) / 1e6, hash: v[1].toString() }});
  }}
  await rt.stopWorkers();
}};
for (const w of {json.dumps(workers)}) await one(readFileSync({json.dumps(str(wasm))}), w, 'threads');
await one(readFileSync({json.dumps(str(serial))}), 0, 'default');
console.log(JSON.stringify(rows));"""
    runner = ROOT / "build/bench_pool_run.mjs"
    runner.write_text(js)
    r = subprocess.run(["node", str(runner)], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(r.stdout + r.stderr[-2000:])
    return json.loads(r.stdout.strip().splitlines()[-1])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--workers", default="0,1,2,3", help="Worker counts for the wasm pool (threads = Workers + 1)")
    ap.add_argument("--reps", type=int, default=3)
    args = ap.parse_args()
    workers = [int(w) for w in args.workers.split(",")]
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True)
    lib = pool_lib()
    native_libs.build_all()  # libwasmrt_math.a etc., which wasm.toml's [native] section names
    build("--target", "native", "-o", "build/bench_pool", engine=parallel_engine(), entry="app/bench_pool.mojo")
    build("--lib", str(lib), "--threads", "-o", "build/bench_pool_threads.wasm", "--export", "bench_*",
          entry="app/bench_pool.mojo")
    build("--lib", str(lib), "-o", "build/bench_pool.wasm", "--export", "bench_*", entry="app/bench_pool.mojo")

    times: dict[tuple, list[float]] = {}
    hashes: dict[int, set] = {}
    for _ in range(args.reps):
        out = subprocess.run([str(ROOT / "build/bench_pool")], capture_output=True, text=True, check=True).stdout
        for m in re.finditer(r"n (\d+) mode (\w+) workers (\d+) physics_ns (\d+) hash (\d+)", out):
            n, mode, w, ns, h = int(m[1]), m[2], int(m[3]), int(m[4]), m[5]
            threads = 1 if mode == "serial" else w
            if mode == "serial" or w > 1:
                times.setdefault(("native", n, threads), []).append(ns / 1e6)
            hashes.setdefault(n, set()).add(h)
        for r in run_wasm(ROOT / "build/bench_pool_threads.wasm", ROOT / "build/bench_pool.wasm", workers):
            if r["build"] == "default" and r["mode"] == 1:
                key = ("wasm-default", r["n"], 1)
            elif r["mode"] == 0:
                key = ("wasm", r["n"], 1) if r["workers"] == 0 else None
            else:
                key = ("wasm", r["n"], r["workers"] + 1) if r["workers"] > 0 else None
            if key:
                times.setdefault(key, []).append(r["ms"])
            hashes.setdefault(r["n"], set()).add(r["hash"])
    thread_counts = sorted({k[2] for k in times})
    print(f"median physics ms per frame, {args.reps} runs; threads 1 = serial dispatcher")
    print("| threads | " + " | ".join(f"wasm64 {n:g} | native {n:g}" for n, _ in SIZES) + " |")
    print("|---:|" + "---:|---:|" * len(SIZES))
    for t in thread_counts:
        cells = []
        for n, _ in SIZES:
            for kind in ("wasm", "native"):
                v = times.get((kind, n, t))
                cells.append(f"{statistics.median(v):.1f}" if v else "")
        print(f"| {t} | " + " | ".join(cells) + " |")
    for n, _ in SIZES:
        d = times.get(("wasm-default", n, 1))
        if d:
            print(f"default build (no shared memory), {n} boxes: {statistics.median(d):.1f} ms")
    ok = all(len(h) == 1 for h in hashes.values())
    for n, h in hashes.items():
        print(f"pose hash, {n} boxes: {'one value ' + next(iter(h)) if len(h) == 1 else 'DIFFERS: ' + ', '.join(sorted(h))}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
