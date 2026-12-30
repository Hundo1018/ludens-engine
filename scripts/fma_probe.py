#!/usr/bin/env python3
"""How far native and wasm64 drift apart when the native build contracts a*b+c into FMA (ludens-core 17.105).

Runs this repo's native / wasm64 parity checks with the native side built for a CPU with FMA (default `haswell`)
instead of `x86-64` (what `ludens_wasm_rt.build_wasm` passes), and summarises what each check printed: the exact rows
that are no longer bit-equal and, for presentation streams (scripts/parity_tol.py), the worst distance as a fraction of
the stream's scale. This is where the tolerance `parity_tol.REL` comes from: the worst stream drift measured here, with
a margin. It patches the installed ludens_wasm_rt/build_wasm.py of this repo's wasm environment (the native build
only) and restores it afterwards, also on Ctrl-C.

    pixi run -e wasm fma-probe                            # every check below, haswell
    pixi run -e wasm fma-probe -- --cpu skylake --tasks ui-same audio-same --extra

Output: each check's verdict lines, then one summary row per check and a JSON line (`fma_probe: {...}`) with the worst
stream drift and the check it came from. Exit 0 whatever the checks say (it measures; it does not gate)."""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TASKS = ["particles-same", "tier2-same", "sprites-same", "ui-same", "font-same", "audio-same", "audio-stream-same",
         "loop-same", "sheet-same", "staging-same", "game-same", "xfer-same"]
EXTRA = ["python3 scripts/parity_hashes.py"]  # the world hash and the PCM
MARK = "  # fma_probe"
WORST = re.compile(r"within tolerance \(worst ([0-9.eE+-]+) of scale\)")
NOISE = ("Pixi task", " WARN", "\t-", "To enable", "\tpixi config", "More info", "\thttps")


def driver(env: Path) -> Path:
    found = sorted(env.glob("lib/python3*/site-packages/ludens_wasm_rt/build_wasm.py"))
    if not found:
        sys.exit(f"fma_probe: no ludens_wasm_rt/build_wasm.py under {env}; run `pixi install -e wasm` first")
    return found[0]


def patch(src: str, cpu: str) -> str:
    """build_native with `--target-cpu <cpu>` in place of x86-64; refuses a driver whose line moved."""
    old = "    cmd = mojo_cmd(entry, includes, libs, defines)\n"
    if src.count(old) != 1:
        sys.exit("fma_probe: build_native's `cmd = mojo_cmd(...)` line not found; ludens_wasm_rt changed, update patch()")
    return src.replace(old, old + f"    cmd[cmd.index('x86-64')] = {cpu!r}{MARK}\n")


def summarise(out: str) -> dict:
    """Counts from one check's output: rows bit-equal, exact rows different, streams within tolerance and the worst."""
    worst = [float(m) for m in WORST.findall(out)]
    return {
        "equal": len(re.findall(r"\bequal( bits)?\b", out)),
        "different": out.count("DIFFERENT"),
        "streams_drifted": len(worst),
        "worst": max(worst) if worst else 0.0,
        "pass": bool(re.search(r": PASS\b", out)) and "FAIL" not in out,
    }


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--cpu", default="haswell")
    ap.add_argument("--tasks", nargs="*", default=TASKS, help="pixi tasks of this repo to run (default: %(default)s)")
    ap.add_argument("--extra", nargs="*", default=EXTRA, help="other commands run with `pixi run -e wasm`")
    ap.add_argument("--env", type=Path, default=ROOT / ".pixi/envs/wasm")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    bw = driver(a.env)
    src = bw.read_text()
    if MARK in src:
        sys.exit(f"fma_probe: {bw} is still patched from an interrupted run; restore it (`pixi install -e wasm --force-reinstall`)")
    rows = {}
    try:
        bw.write_text(patch(src, a.cpu))
        for t in a.tasks + a.extra:
            print(f"\n===== {t} (native --target-cpu {a.cpu})", flush=True)
            r = subprocess.run(["pixi", "run", "-e", "wasm", *t.split()], cwd=ROOT, capture_output=True, text=True, check=False)
            text = "\n".join(ln for ln in (r.stdout + r.stderr).splitlines() if not ln.startswith(NOISE))
            print("\n".join(text.splitlines()[-40:]))
            rows[t] = summarise(text) | {"exit": r.returncode}
    finally:
        bw.write_text(src)
    print(f"\n{'check':<36} {'exit':>4} {'equal':>6} {'diff':>5} {'drift':>6}  worst of scale")
    for t, s in rows.items():
        print(f"{t:<36} {s['exit']:>4} {s['equal']:>6} {s['different']:>5} {s['streams_drifted']:>6}  {s['worst']:.3g}")
    worst_t = max(rows, key=lambda t: rows[t]["worst"]) if rows else ""
    print("fma_probe: " + json.dumps({"cpu": a.cpu, "worst": rows[worst_t]["worst"] if rows else 0.0, "worst_check": worst_t, "checks": rows}))
    return 0


def selftest() -> int:
    src = "def build_native(...):\n    cmd = mojo_cmd(entry, includes, libs, defines)\n    run(cmd)\n"
    p = patch(src, "haswell")
    assert "cmd[cmd.index('x86-64')] = 'haswell'" in p and MARK in p, p
    out = ("a native 1  wasm64 1  equal\nb native 2  wasm64 3  count 9  within tolerance (worst 6.1e-08 of scale)\n"
           "c native 4  wasm64 5  count 9  within tolerance (worst 2e-09 of scale)\nd native 7  wasm64 8  DIFFERENT\nx: FAIL\n")
    s = summarise(out)
    assert s == {"equal": 1, "different": 1, "streams_drifted": 2, "worst": 6.1e-08, "pass": False}, s
    ok = summarise("a native 1  wasm64 1  equal\nb native 1  wasm64 1  count 3  equal bits\nx: PASS\n")
    assert ok["equal"] == 2 and ok["pass"] and ok["worst"] == 0.0, ok
    print("fma_probe selftest: 3 / 3 checks")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
