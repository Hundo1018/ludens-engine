#!/usr/bin/env python3
"""Particle simulation native against wasm64 (#121): every particle's state and the records the particle pass uploads
(sorted and packed), as streams compared bit for bit or within scripts/parity_tol.py's tolerance (presentation output),
plus the live count and the drop count, equal, from app/particles_parity.mojo.

    pixi run -e wasm particles-same"""
import re
import subprocess
import sys
from pathlib import Path

from ludens_wasm_rt import parity

import parity_tol

ROOT = Path(__file__).resolve().parent.parent
# particle state and the uploaded records are presentation output (tolerance); the counts decide what is drawn (exact)
ROWS = [("state", "stream"), ("records", "stream"), ("live", "exact"), ("drops", "exact")]


def build(*args: str) -> None:
    proc = subprocess.run([sys.executable, "-m", "ludens_wasm_rt.build_wasm", "-I", "build/deps/ludens-core", "-I", ".", *args],
                          cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    sys.path.insert(0, str(ROOT / "scripts"))
    import native_libs
    native_libs.build_all()  # libwasmrt_math.a etc., which wasm.toml's [native] section names
    build("app/particles_parity.mojo", "--target", "native", "-o", "build/particles_parity")
    build("app/particles_parity.mojo", "--target", "wasm64", "-o", "build/particles_parity.wasm", "--export", "particles_parity_*")
    out = subprocess.run([str(ROOT / "build/particles_parity")], capture_output=True, text=True, check=True).stdout
    nat = [int(v) for v in re.search(r"^particles ([\d ]+)$", out, re.M).group(1).split()]
    wasm = parity.wasm_u64s(ROOT / "build/particles_parity.wasm", "particles_parity_run", parity_tol.width(ROWS))
    ok = parity_tol.compare(ROWS, nat, wasm, "particles parity")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
