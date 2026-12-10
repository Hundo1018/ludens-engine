#!/usr/bin/env python3
"""Run one command many times with a time limit and count how often it fails or hangs (for a CI step that sometimes
never ends). Standard library only.

    python3 scripts/repeat_run.py 30 60 -- python3 scripts/test_suspend.py memory

prints one line per run (exit code, or `timeout`, and seconds) and a summary: runs, passed, failed, hung."""
import subprocess
import sys
import time


def main(argv: list[str]) -> int:
    if len(argv) < 4 or argv[2] != "--":
        sys.exit(__doc__)
    runs, limit, cmd = int(argv[0]), float(argv[1]), argv[3:]
    passed = failed = hung = 0
    for i in range(runs):
        t = time.monotonic()
        try:
            rc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=limit, check=False).returncode
            state = str(rc)
            passed += rc == 0
            failed += rc != 0
        except subprocess.TimeoutExpired:
            state = "timeout"
            hung += 1
        print(f"run {i + 1}: {state} {time.monotonic() - t:.1f} s", flush=True)
    print(f"repeat_run: {runs} runs, {passed} passed, {failed} failed, {hung} hung (limit {limit:g} s)")
    return 0 if passed == runs else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
