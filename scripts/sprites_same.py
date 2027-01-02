#!/usr/bin/env python3
"""2D sprites native against wasm64 (#191): the hash of the draw order's entity ids, the hash of the records the sprite
pass would upload over 120 ticks, the draw count and the sprite count, from app/sprites_parity.mojo. Draw order and counts equal; the float parts
are presentation output, bit for bit or within scripts/parity_tol.py's tolerance. Also 2D skeletons (#218): 1000 ten-bone skeletons over 120 ticks, the hash of every tick's sprites, from
app/skeleton2d_parity.mojo; and the 2D camera's (#211) per-tick view bits over 600 ticks, from app/camera2d_parity.mojo.

    pixi run -e wasm sprites-same"""
import re
import subprocess
import sys
from pathlib import Path

from ludens_wasm_rt import parity

import parity_tol

ROOT = Path(__file__).resolve().parent.parent
# the draw order and the counts decide what is drawn (exact); positions, records and views are presentation (tolerance)
SPRITES = [("order hash", "exact"), ("records", "stream"), ("draws", "exact"), ("sprites", "exact")]
CAMERA = [("view", "stream"), ("ticks", "exact")]
SKELETON = [("frames hash", "exact"), ("sprite floats", "stream"), ("sprites", "exact"), ("ticks", "exact"),
            ("mesh vertices", "exact")]


def values(out: str, label: str) -> list[int]:
    m = re.search(rf"^{label} ([\d ]+)$", out, re.M)
    if not m:
        sys.exit(f"no '{label}' line in:\n{out}")
    return [int(v) for v in m.group(1).split()]


def build(*args: str) -> None:
    proc = subprocess.run([sys.executable, "-m", "ludens_wasm_rt.build_wasm", "-I", "build/deps/ludens-core", "-I", ".", *args],
                          cwd=ROOT, capture_output=True, text=True, check=False)
    if proc.returncode:
        sys.exit(proc.stdout + proc.stderr)


def main() -> int:
    sys.path.insert(0, str(ROOT / "scripts"))
    import native_libs
    native_libs.build_all()  # libwasmrt_math.a etc., which wasm.toml's [native] section names
    build("app/sprites_parity.mojo", "--target", "native", "-o", "build/sprites_parity")
    build("app/sprites_parity.mojo", "--target", "wasm64", "-o", "build/sprites_parity.wasm", "--export", "sprites_parity_*")
    out = subprocess.run([str(ROOT / "build/sprites_parity")], capture_output=True, text=True, check=True).stdout
    print("\n".join(ln for ln in out.splitlines() if not ln.startswith("sprites ")))
    wasm = parity.wasm_u64s(ROOT / "build/sprites_parity.wasm", "sprites_parity_run", parity_tol.width(SPRITES))
    ok = parity_tol.compare(SPRITES, values(out, "sprites"), wasm, "sprites parity")
    build("app/camera2d_parity.mojo", "--target", "native", "-o", "build/camera2d_parity")
    build("app/camera2d_parity.mojo", "--target", "wasm64", "-o", "build/camera2d_parity.wasm", "--export", "camera2d_parity_*")
    out = subprocess.run([str(ROOT / "build/camera2d_parity")], capture_output=True, text=True, check=True).stdout
    wasm = parity.wasm_u64s(ROOT / "build/camera2d_parity.wasm", "camera2d_parity_run", parity_tol.width(CAMERA))
    ok = parity_tol.compare(CAMERA, values(out, "camera2d"), wasm, "camera2d parity") and ok
    ok = same_skeletons() and ok
    return 0 if ok else 1


def same_skeletons() -> bool:
    core = str(ROOT / "build/deps/ludens-core")
    for target, out in (("native", "build/skeleton2d_parity"), ("wasm64", "build/skeleton2d_parity.wasm")):
        extra = ["--export", "skeleton2d_*"] if target == "wasm64" else []
        build("--lib", core, "--lib", ".", "-I", core, "app/skeleton2d_parity.mojo", "--target", target, "-o", out, *extra)
    out = subprocess.run([str(ROOT / "build/skeleton2d_parity")], capture_output=True, text=True, check=True).stdout
    print("\n".join(ln for ln in out.splitlines() if not ln.startswith("skeleton sprites ") and not ln.startswith("skeleton meshes ")))
    n = parity_tol.width(SKELETON)
    wasm = parity.wasm_u64s(ROOT / "build/skeleton2d_parity.wasm", "skeleton2d_parity_run", n)
    ok = parity_tol.compare(SKELETON, values(out, "skeleton sprites"), wasm, "skeleton2d parity")
    cost = parity.wasm_u64s(ROOT / "build/skeleton2d_parity.wasm", "skeleton2d_cost_run", 4)
    print(f"skeleton cost per tick, 10 000 bones: wasm64 {cost[0] / 1e6:.2f} ms (node)")
    wm = parity.wasm_u64s(ROOT / "build/skeleton2d_parity.wasm", "skeleton2d_mesh_run", n + 1)
    ok = parity_tol.compare(SKELETON, values(out, "skeleton meshes"), wm[:n], "skeleton2d mesh parity") and ok
    print(f"skinned mesh cost per tick, 10 000 meshes: wasm64 {wm[n] / 1e6:.2f} ms (node)")
    return ok


if __name__ == "__main__":
    sys.exit(main())
