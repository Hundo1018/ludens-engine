#!/usr/bin/env python3
"""Mods through the wasm app under node (ludens-engine #148): scripts/mods_node.mjs on build/app.wasm, and on the release
module build/app_release.wasm when it is there (test-console-web builds it).

    pixi run -e wasm test-mods-app          # builds build/app.wasm first"""
import subprocess
import sys
from pathlib import Path

import build_mod
import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
DEPS = ROOT / "build/deps"
MODS = ROOT / "build/mods_app"


def main() -> int:
    for name in ("director", "counter", "loop"):
        build_mod.build(ROOT / f"tests/data/mods/{name}.c", name, "1.0.0", MODS / name, [])
    release = ROOT / "build/app_release.wasm"
    runs = [(ROOT / "build/app.wasm", "debug")] + ([(release, "release")] if release.exists() else [])
    bad = 0
    for module, config in runs:
        bad += subprocess.run(
            ["node", "--experimental-strip-types", "--no-warnings", str(ROOT / "scripts/mods_node.mjs"), str(module), str(ludens_wasm_rt.HOST_MJS),
             str(DEPS / "wgpu-mojo"), str(DEPS / "miniaudio-mojo"), str(MODS), config], check=False).returncode != 0
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
