#!/usr/bin/env python3
"""The game loop (#126) native against wasm64: the hash of every frame's tick count, alpha and interpolated x over 5000
uneven frames with a pause, a single step, slow motion and a max_steps clamp, from app/game_loop_parity.mojo; plus the
tick count, the debt count and the final accumulator. Equality, not tolerance.

    pixi run -e wasm loop-same"""
import re
import subprocess
import sys
from pathlib import Path

from ludens_wasm_rt import parity

ROOT = Path(__file__).resolve().parent.parent


def build(*args: str) -> None:
    core = str(ROOT / "build/deps/ludens-core")
    proc = subprocess.run([sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", core, "--lib", ".", "-I", core, "-I", ".", *args],
                          cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    sys.path.insert(0, str(ROOT / "scripts"))
    import native_libs
    native_libs.build_all()
    build("app/game_loop_parity.mojo", "--target", "native", "-o", "build/game_loop_parity")
    build("app/game_loop_parity.mojo", "--target", "wasm64", "-o", "build/game_loop_parity.wasm", "--export", "game_loop_parity_*")
    out = subprocess.run([str(ROOT / "build/game_loop_parity")], capture_output=True, text=True, check=True).stdout
    print(out.strip())
    nat = re.search(r"loop frames (\d+) ticks (\d+) debt (\d+) acc (\d+)", out)
    wasm = parity.wasm_u64s(ROOT / "build/game_loop_parity.wasm", "game_loop_parity_run", 4)
    ok = parity.compare(["frame hash", "ticks", "debt", "acc"], [int(v) for v in nat.groups()], wasm, "game loop parity")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
