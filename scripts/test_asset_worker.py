#!/usr/bin/env python3
"""shell/native/asset_worker.h on its own (ludens-engine #154): built plain with AddressSanitizer, and with ThreadSanitizer, and run.

    pixi run -e wasm test-asset-worker"""
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    cc = shutil.which("gcc", path="/usr/bin:/usr/local/bin") or shutil.which("clang")  # gcc ships the sanitizer runtimes
    if not cc:
        sys.exit("test_asset_worker: no C compiler")
    (ROOT / "build").mkdir(exist_ok=True)
    bad = 0
    for san in ("address,undefined", "thread"):
        exe = ROOT / f"build/asset_worker_{san.split(',')[0]}"
        subprocess.run([cc, "-O1", "-g", "-Wall", "-Wextra", "-Werror", f"-fsanitize={san}", "shell/native/asset_worker_test.c", "-lpthread", "-o", str(exe)],
                       cwd=ROOT, check=True)
        # -R: no address randomization, which older ThreadSanitizer runtimes need on newer kernels
        run = [str(exe)]
        r = subprocess.run(run, capture_output=True, text=True, check=False)
        if "unexpected memory mapping" in r.stderr and shutil.which("setarch"):
            r = subprocess.run(["setarch", "-R", *run], capture_output=True, text=True, check=False)
        print(f"{san}: {r.stdout}{r.stderr[:4000]}", end="")
        bad += r.returncode != 0
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
