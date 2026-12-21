#!/usr/bin/env python3
"""How often the console's `crash` on the native shell gives a report without the wasm address (#444).

Runs the LUDENS_TEL_PHASE=crash launch of a w2c-host telemetry executable (scripts/w2c_host.py --telemetry builds
build/w2c/telemetry/app_native) N times, each over fresh files and collector directories, with address space
randomization on and, with --no-aslr, under `setarch <machine> -R`. Each report's reason is read with
scripts/telemetry_read.py and counted: with the wasm address, "at (nil)" (a general protection fault on a non-canonical
address), or none written. Prints one JSON line per mode.

  python3 scripts/crash_address_probe.py build/w2c/telemetry/app_native --runs 400 --no-aslr 20
"""
from __future__ import annotations

import argparse
import collections
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import telemetry_read  # noqa: E402
import w2c_host  # noqa: E402


def one(exe: Path, prefix: list[str]) -> str:
    """The report's reason after one crash launch, or "no report" / "exit N"."""
    with tempfile.TemporaryDirectory() as d:
        files, coll = Path(d) / "files", Path(d) / "collector"
        files.mkdir()
        coll.mkdir()
        env = {**os.environ, "LUDENS_FILES_ROOT": str(files), "LUDENS_COLLECTOR_DIR": str(coll), "LUDENS_TEL_PHASE": "crash"}
        p = subprocess.run([*prefix, str(exe)], env=env, capture_output=True, check=False)
        slot = files / "saves/crash/pending"
        if p.returncode != 70:
            return f"exit {p.returncode}"
        if not slot.is_file() or slot.stat().st_size == 0:
            return "no report"
        return telemetry_read.decode(slot.read_bytes())["reason"]


def kind(reason: str) -> str:
    if "(wasm address " in reason:
        return "wasm address"
    if " at (nil)" in reason:
        return "at (nil)"
    return reason


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("exe", type=Path)
    ap.add_argument("--runs", type=int, default=200, help="launches with randomization on")
    ap.add_argument("--no-aslr", type=int, default=0, help="launches under setarch -R")
    ap.add_argument("--want", default=w2c_host.CRASH_WASM, help="text every reason must hold (exit 1 otherwise)")
    a = ap.parse_args()
    if not shutil.which("setarch") and a.no_aslr:
        sys.exit("setarch is missing")
    bad = 0
    for mode, n, prefix in (("aslr", a.runs, []), ("no_aslr", a.no_aslr, w2c_host.no_aslr())):
        if not n:
            continue
        counts: collections.Counter[str] = collections.Counter()
        sample: dict[str, str] = {}
        for _ in range(n):
            r = one(a.exe, prefix)
            k = kind(r)
            counts[k] += 1
            sample.setdefault(k, r)
            bad += a.want not in r
        print(json.dumps({"mode": mode, "runs": n, "counts": dict(counts), "sample": sample}))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
