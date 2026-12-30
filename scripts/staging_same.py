#!/usr/bin/env python3
"""A staged scene in a physics world (#165), native against wasm64: the world hash at the scene's end and 60 ticks later,
played through and skipped at tick 20, the stage hash and the tick count, from app/staging_parity.mojo. All equal, and
the skipped hashes equal the played ones on both.

    pixi run -e wasm staging-same"""
import subprocess
import sys
from pathlib import Path

from ludens_wasm_rt import parity

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
from bench import serial_engine  # noqa: E402

NAMES = ["world, played", "world, skipped", "+60, played", "+60, skipped", "stage", "ticks"]


def build(eng: Path, *extra: str) -> None:
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", str(eng), "--lib", ".", "-I", str(eng), "-I", ".",
           "app/staging_parity.mojo", *extra]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    import native_libs
    native_libs.build_all()
    build(serial_engine(), "--target", "native", "-o", "build/staging_parity")
    build(ROOT / "build/deps/ludens-core", "--target", "wasm64", "-o", "build/staging_parity.wasm", "--export", "staging_parity_*")
    out = subprocess.run([str(ROOT / "build/staging_parity")], capture_output=True, text=True, check=True).stdout
    nat = [int(v) for v in out.split()[1:]]
    wasm = parity.wasm_u64s(ROOT / "build/staging_parity.wasm", "staging_parity_run", len(NAMES))
    ok = parity.compare(NAMES, nat, wasm, "staging parity")
    if wasm[0] != wasm[1] or wasm[2] != wasm[3]:
        print("staging parity: the skipped scene's world differs from the played one")
        ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
