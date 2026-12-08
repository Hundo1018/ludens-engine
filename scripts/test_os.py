#!/usr/bin/env python3
"""os_* imports (ludens-engine #8): build app/os_probe.mojo and app/os_input_probe.mojo to wasm64 and drive them from node
(tests/test_os.mjs: clipboard, files, services; tests/test_os_input.mjs: directory list, dialogs, text input and IME).

    pixi run -e wasm test-os"""
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent


def build(entry: str = "app/os_probe.mojo", out: str = "build/os_probe.wasm") -> None:
    """build/os_probe.wasm (also linked into the native shells by scripts/w2c_host.py and scripts/android_apk.py), or another
    probe; build/os_input_probe.wasm is web only."""
    (ROOT / "build").mkdir(exist_ok=True)
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", ".", "-I", "app", "-I", ".", entry,
           "--target", "wasm64", "-o", out, "--export", "p_*"]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    build()
    build("app/os_input_probe.mojo", "build/os_input_probe.wasm")
    rc = subprocess.run(["node", str(ROOT / "tests/test_os.mjs"), str(ROOT / "build/os_probe.wasm"), str(ludens_wasm_rt.HOST_MJS)], check=False).returncode
    rc |= subprocess.run(["node", str(ROOT / "tests/test_os_input.mjs"), str(ROOT / "build/os_input_probe.wasm"), str(ludens_wasm_rt.HOST_MJS)], check=False).returncode
    return 1 if rc else 0


if __name__ == "__main__":
    sys.exit(main())
