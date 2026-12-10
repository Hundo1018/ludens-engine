#!/usr/bin/env python3
"""The page going to the background and the system preferences end to end (ludens-engine #199): build/app.wasm under
node with `window.game`; app_suspend writes an autosave through os_file_write, a second module instance on the same
storage loads it and reaches the same state hash; app_system_prefs seeds reduced motion, text scale and high contrast
only while the profile holds no setting (tests/test_suspend.mjs).

    pixi run -e wasm test-suspend        # builds build/app.wasm first
    pixi run -e wasm test-display        # the same harness for tests/test_display.mjs (#215)
    pixi run -e wasm test-rhythm         # and for tests/test_rhythm.mjs (#217)
    pixi run -e wasm test-memory         # and for tests/test_memory.mjs (#219)"""
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import node_run  # noqa: E402
DEPS = ROOT / "build/deps"


def main() -> int:
    name = sys.argv[1] if len(sys.argv) > 1 else "suspend"
    if name not in ("suspend", "display", "rhythm", "memory"):
        sys.exit(f"test_suspend: unknown test `{name}` (suspend, display, rhythm, memory)")
    wasm = ROOT / "build/app.wasm"
    if not wasm.exists():
        sys.exit(f"test_suspend: {wasm} is missing; run `pixi run -e wasm build-wasm`")
    cmd = ["node", "--experimental-strip-types", "--no-warnings", str(ROOT / f"tests/test_{name}.mjs"), str(wasm),
           str(ludens_wasm_rt.HOST_MJS), str(DEPS / "wgpu-mojo"), str(DEPS / "miniaudio-mojo")]
    return node_run.run(cmd)


if __name__ == "__main__":
    sys.exit(main())
