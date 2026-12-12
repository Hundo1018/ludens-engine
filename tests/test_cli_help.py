#!/usr/bin/env python3
"""Every `ludens` subcommand answers `--help` and `-h` (ludens-engine #11: "all subcommands have --help").

    pixi run -e wasm test-cli-help

The subcommands are read from `ludens --help` itself, so a new one is checked without editing this file. Each must exit 0
within 10 s, print a usage line naming it, and build or run nothing (no core binary is needed: `LUDENS_CORE` points at a
file that does not exist). The edges: no subcommand, an unknown one, `--help` after other arguments, and a project
directory that does not exist all behave (0 for help, non-zero with a usage line otherwise, never a Python traceback)."""
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
passed = failed = 0


def check(cond: bool, label: str) -> None:
    global passed, failed
    passed += cond
    failed += not cond
    print(f"  [{'PASS' if cond else 'FAIL'}] {label}")


def run(*args: str, env: dict | None = None) -> tuple[subprocess.CompletedProcess, float]:
    t0 = time.perf_counter()
    r = subprocess.run([*LUDENS, *args], capture_output=True, text=True, check=False, timeout=60, env=env)
    return r, (time.perf_counter() - t0) * 1000


def main() -> int:
    with tempfile.TemporaryDirectory() as t:
        env = {**os.environ, "LUDENS_CORE": str(Path(t) / "no-such-core")}
        top, _ = run("--help", env=env)
        m = re.search(r"\{([a-z0-9_,-]+)\}", top.stdout)
        check(top.returncode == 0 and m is not None, "ludens --help lists the subcommands")
        subs = m.group(1).split(",") if m else []
        check(len(subs) >= 20, f"{len(subs)} subcommands found")
        times = []
        bad = []
        for s in subs:
            for flag in ("--help", "-h"):
                r, ms = run(s, flag, env=env)
                times.append((ms, s))
                ok = (r.returncode == 0 and "usage:" in r.stdout.lower() and s in r.stdout and ms < 10_000
                      and "Traceback" not in r.stderr and not (Path(t) / "no-such-core").exists())
                if not ok:
                    bad.append(f"{s} {flag}: exit {r.returncode}, {ms:.0f} ms, {(r.stdout + r.stderr).strip()[:160]!r}")
        check(not bad, f"every subcommand answers --help and -h: {2 * len(subs)} calls, exit 0, a usage line naming it" + ("; " + "; ".join(bad) if bad else ""))
        worst = max(times) if times else (0, "")
        check(worst[0] < 10_000, f"the slowest help takes {worst[0]:.0f} ms ({worst[1]})")
        # help with other arguments around it, and a project that does not exist: still help
        r, _ = run("--project", str(Path(t) / "missing"), "run", "120", "--help", env=env)
        check(r.returncode == 0 and "usage:" in r.stdout and "Traceback" not in r.stderr, "run 120 --help in a project that does not exist: help, exit 0")
        r, _ = run(env=env)
        check(r.returncode != 0 and "usage:" in r.stderr and "Traceback" not in r.stderr, f"no subcommand: exit {r.returncode}, a usage line")
        r, _ = run("no-such-command", "--help", env=env)
        check(r.returncode != 0 and "invalid choice" in r.stderr and "Traceback" not in r.stderr, f"an unknown subcommand: exit {r.returncode}, names the choices")
        r, _ = run("run", "120", "--no-such-flag", env=env)
        check(r.returncode != 0 and "unrecognized arguments" in r.stderr + r.stdout and "Traceback" not in r.stderr,
              f"an unknown flag: exit {r.returncode}, says so")
    print(f"cli-help: {passed} / {passed + failed} checks")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
