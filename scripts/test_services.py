#!/usr/bin/env python3
"""GameMode's store, subscription, ad, Play Games and review requests (game/services.mojo) through the host path of
AppOf (app/game_services.mojo): build app/services_probe.mojo to wasm64 and play it from node against the web page's
fake services and against a page with none (tests/test_services.mjs).

    pixi run -e wasm test-services"""
import subprocess
import sys
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent


def build() -> Path:
    out = ROOT / "build/services_probe.wasm"
    out.parent.mkdir(exist_ok=True)
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", ".", "-I", "build/deps/ludens-core", "-I", "app", "-I", ".",
           "app/services_probe.mojo", "--target", "wasm64", "-o", str(out), "--export", "p_*"]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)
    return out


def main() -> int:
    wasm = build()
    print(f"{wasm.relative_to(ROOT)}: {wasm.stat().st_size:,} bytes")
    return subprocess.run(["node", str(ROOT / "tests/test_services.mjs"), str(wasm), str(ludens_wasm_rt.HOST_MJS)], check=False).returncode


if __name__ == "__main__":
    sys.exit(main())
