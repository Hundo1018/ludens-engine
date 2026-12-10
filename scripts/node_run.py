"""Run a node test harness with a time limit (shared by test_suspend.py, test_access.py, test_input.py, test_device.py,
test_crash.py). Node 24.22 can deadlock in `process.exit` (its platform shutdown joins a background compile thread that
waits for a garbage collection the exiting main thread never runs), so the harnesses end by setting `process.exitCode`;
the limit makes any other hang fail the step in minutes instead of holding a CI runner until the job times out."""
import subprocess
import sys

LIMIT_S = 300  # the slowest harness (test_device) takes about 60 s on a CI runner


def run(cmd: list[str], limit: float = LIMIT_S, **kw) -> int:
    """The exit code of `cmd`, or 124 (as `timeout(1)`) with a message naming it when it runs past `limit` seconds."""
    try:
        return subprocess.run(cmd, check=False, timeout=limit, **kw).returncode
    except subprocess.TimeoutExpired:
        print(f"node_run: {' '.join(str(c) for c in cmd[:4])} ... did not end within {limit:g} s; killed", file=sys.stderr)
        return 124
