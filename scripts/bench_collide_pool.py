#!/usr/bin/env python3
"""ludens-core's parallel narrowphase on ludens-wasm-rt's worker pool against native threads (app/bench_collide_pool.mojo,
ludens-wasm-rt #10).

    pixi run -e wasm bench-collide-pool [-- --threads 1,2,4,8 --reps 3 --json out.json]

Builds app/bench_collide_pool.mojo three times: native with parallel dispatch (`Dispatch.parallel()` capped at 1 / 2 / 4
/ 8 threads), wasm64 `--threads` with `-D LUDENS_WASM_POOL=True` (`Dispatch.from_host` over `rt_parallel_for`) and the
same without `--threads` (rt_parallel_for is a loop). Runs the wasm builds under node with host.mjs starting threads - 1
Workers. Prints the median microseconds per step for core's two bench_collide_par scenes (box piles, bodies on a
heightfield) at 1024 and 4096 bodies, the wasm / native ratio per thread count, and the machine's core count (a thread
count above it measures oversubscription, not the pool). All three are built with `-D LUDENS_TRACE`, so a second table
gives the stage the dispatcher fans out (the solver's `narrowphase` + `contact_prep` spans) on its own; the first table's
step also holds the serial broadphase and solver. Fails when any run's pose hash differs from the serial one."""
import argparse
import json
import os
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
from bench_pool import pool_lib  # noqa: E402

CASES = [(0, 1024), (0, 4096), (1, 1024), (1, 4096)]
STEPS = 30
SCENES = {0: "box piles", 1: "hulls / spheres / boxes on a heightfield"}


def run_wasm(wasm: Path, serial: Path, threads: list[int]) -> list[dict]:
    js = f"""const host = await import({json.dumps(Path(ludens_wasm_rt.HOST_MJS).as_uri())});
const {{ readFileSync }} = await import('node:fs');
const rows = [];
const one = async (bytes, w, build) => {{
  const rt = await host.instantiate(bytes, {{ threads: w }});
  const p = rt.alloc(32);
  for (const [scene, n] of {json.dumps(CASES)}) for (const mode of [0, 1]) {{
    if (mode === 0 && build === 'threads' && w > 0) continue;
    if (rt.call('bench_collide_run', scene, n, {STEPS}, mode, p) !== 0) throw new Error('bench_collide_run failed');
    const v = new BigUint64Array(rt.memory.buffer, Number(p), 4);
    rows.push({{ build, workers: rt.threads, scene, n, mode, us: Number(v[0]) / 1e3, hash: v[1].toString(), contacts: Number(v[2]),
                 stage: Number(v[3]) / 1e3 }});
  }}
  await rt.stopWorkers();
}};
for (const w of {json.dumps([t - 1 for t in threads])}) await one(readFileSync({json.dumps(str(wasm))}), w, 'threads');
await one(readFileSync({json.dumps(str(serial))}), 0, 'default');
console.log(JSON.stringify(rows));"""
    runner = ROOT / "build/bench_collide_pool_run.mjs"
    runner.write_text(js)
    r = subprocess.run(["node", str(runner)], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(r.stdout + r.stderr[-2000:])
    return json.loads(r.stdout.strip().splitlines()[-1])


def trace_lib() -> Path:
    """A config library that defines LUDENS_TRACE, so core's solver records its stage spans."""
    d = ROOT / "build/config-trace"
    d.mkdir(parents=True, exist_ok=True)
    (d / "wasm.toml").write_text('[lib]\nname = "ludens-trace"\nmojo_defines = ["LUDENS_TRACE=1"]\n\n'
                               '[native]\nmojo_defines = ["LUDENS_TRACE=1"]\n')
    return d


def table(med: dict, contacts: dict, threads: list[int], cores: int | None, title: str) -> None:
    print(title)
    print("| scene | N | contacts | threads | wasm64 us | native us | wasm / native |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for scene, n in CASES:
        for t in [0, *threads]:
            wv, nv = med.get(("wasm", scene, n, t)), med.get(("native", scene, n, t))
            over = " (more threads than cores)" if cores and t > cores else ""
            if wv and nv:
                print(f"| {SCENES[scene]} | {n} | {min(contacts[(scene, n)])} | {t}{over} | {wv:.0f} | {nv:.0f} | {wv / nv:.2f} |")
            else:
                print(f"| {SCENES[scene]} | {n} | | {t}{over} | {wv} | {nv} | |")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--threads", default="1,2,4,8", help="thread counts (wasm: the calling instance plus threads - 1 Workers)")
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--json", type=Path, help="also write every measurement here")
    ap.add_argument("--no-build", action="store_true")
    args = ap.parse_args()
    threads = [int(t) for t in args.threads.split(",")]
    if not args.no_build:
        subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        lib, tr = pool_lib(), trace_lib()
        native_libs.build_all()  # libwasmrt_math.a etc., which wasm.toml's [native] section names
        build("--lib", str(tr), "--target", "native", "-o", "build/bench_collide_pool", engine=parallel_engine(),
              entry="app/bench_collide_pool.mojo")
        build("--lib", str(lib), "--lib", str(tr), "--threads", "-o", "build/bench_collide_pool_threads.wasm", "--export",
              "bench_*", entry="app/bench_collide_pool.mojo")
        build("--lib", str(lib), "--lib", str(tr), "-o", "build/bench_collide_pool.wasm", "--export", "bench_*",
              entry="app/bench_collide_pool.mojo")

    times: dict[tuple, list[float]] = {}
    stages: dict[tuple, list[float]] = {}
    hashes: dict[tuple, set] = {}
    contacts: dict[tuple, set] = {}
    for _ in range(args.reps):
        out = subprocess.run([str(ROOT / "build/bench_collide_pool")], capture_output=True, text=True, check=True).stdout
        for m in re.finditer(r"scene (\d) n (\d+) workers (\d+) step_ns (\d+) hash (\d+) contacts (\d+) stage_ns (\d+)", out):
            scene, n, w, ns, h, c, st = int(m[1]), int(m[2]), int(m[3]), int(m[4]), m[5], int(m[6]), int(m[7])
            key = ("native", scene, n, w)  # w 0 = the serial dispatcher
            if w == 0 or w in threads:
                times.setdefault(key, []).append(ns / 1e3)
                stages.setdefault(key, []).append(st / 1e3)
            hashes.setdefault((scene, n), set()).add(h)
            contacts.setdefault((scene, n), set()).add(c)
        for r in run_wasm(ROOT / "build/bench_collide_pool_threads.wasm", ROOT / "build/bench_collide_pool.wasm", threads):
            if r["build"] == "default":
                key = ("wasm-serial" if r["mode"] == 0 else "wasm-loop", r["scene"], r["n"], 0)
            elif r["mode"] == 0:
                key = ("wasm", r["scene"], r["n"], 0)
            else:
                key = ("wasm", r["scene"], r["n"], r["workers"] + 1)
            times.setdefault(key, []).append(r["us"])
            stages.setdefault(key, []).append(r["stage"])
            hashes.setdefault((r["scene"], r["n"]), set()).add(r["hash"])
            contacts.setdefault((r["scene"], r["n"]), set()).add(r["contacts"])
    med = {k: statistics.median(v) for k, v in times.items()}
    smed = {k: statistics.median(v) for k, v in stages.items()}
    cores = os.cpu_count()
    print(f"{STEPS} timed steps after 30, median per step over the steps, then the median of {args.reps} runs; "
          f"{cores} logical cores here; threads 0 = the serial dispatcher\n")
    table(med, contacts, threads, cores, "whole step (us)")
    print()
    table(smed, contacts, threads, cores, "narrowphase + contact_prep, the stage the dispatcher fans out (us)")
    print()
    for scene, n in CASES:
        d = med.get(("wasm-loop", scene, n, 0))
        if d:
            print(f"default build (no shared memory, rt_parallel_for a loop), {SCENES[scene]} {n}: {d:.0f} us")
    ok = all(len(h) == 1 for h in hashes.values())
    for (scene, n), h in sorted(hashes.items()):
        print(f"pose hash, {SCENES[scene]} {n}: {'one value ' + next(iter(h)) if len(h) == 1 else 'DIFFERS: ' + ', '.join(sorted(h))}")
    if args.json:
        args.json.write_text(json.dumps({"cores": cores, "threads": threads, "reps": args.reps,
                                         "median_us": {"|".join(map(str, k)): v for k, v in med.items()},
                                         "stage_median_us": {"|".join(map(str, k)): v for k, v in smed.items()},
                                         "hashes": {f"{s}|{n}": sorted(h) for (s, n), h in hashes.items()}}, indent=1))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
