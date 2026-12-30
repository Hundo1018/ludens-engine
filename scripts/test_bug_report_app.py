#!/usr/bin/env python3
"""Bug reports through the wasm app under node (ludens-engine #156): scripts/bug_report_node.mjs on build/app.wasm.

    pixi run -e wasm test-bug-report-app          # builds build/app.wasm first"""
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
DEPS = ROOT / "build/deps"

if __name__ == "__main__":
    sys.exit(subprocess.run(
        ["node", "--experimental-strip-types", "--no-warnings", str(ROOT / "scripts/bug_report_node.mjs"), str(ROOT / "build/app.wasm"),
         str(ludens_wasm_rt.HOST_MJS), str(DEPS / "wgpu-mojo"), str(DEPS / "miniaudio-mojo"), *sys.argv[1:]], check=False).returncode)
