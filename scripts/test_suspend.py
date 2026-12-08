#!/usr/bin/env python3
"""The page going to the background and the system preferences end to end (ludens-engine #199): build/app.wasm under
node with `window.game`; app_suspend writes an autosave through os_file_write, a second module instance on the same
storage loads it and reaches the same state hash; app_system_prefs seeds reduced motion, text scale and high contrast
only while the profile holds no setting (tests/test_suspend.mjs).

    pixi run -e wasm test-suspend        # builds build/app.wasm first"""
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
DEPS = ROOT / "build/deps"


def main() -> int:
    wasm = ROOT / "build/app.wasm"
    if not wasm.exists():
        sys.exit(f"test_suspend: {wasm} is missing; run `pixi run -e wasm build-wasm`")
    cmd = ["node", "--experimental-strip-types", "--no-warnings", str(ROOT / "tests/test_suspend.mjs"), str(wasm),
           str(ludens_wasm_rt.HOST_MJS), str(DEPS / "wgpu-mojo"), str(DEPS / "miniaudio-mojo")]
    return subprocess.run(cmd, check=False).returncode


if __name__ == "__main__":
    sys.exit(main())
