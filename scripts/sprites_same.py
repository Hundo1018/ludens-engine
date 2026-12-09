#!/usr/bin/env python3
"""2D sprites native against wasm64 (#191): the hash of the draw order's entity ids, the hash of the records the sprite
pass would upload over 120 ticks, the draw count and the sprite count, from app/sprites_parity.mojo. Equality, not
tolerance. Also 2D skeletons (#218): 1000 ten-bone skeletons over 120 ticks, the hash of every tick's sprites, from
app/skeleton2d_parity.mojo; and the 2D camera's (#211) per-tick view bits over 600 ticks, from app/camera2d_parity.mojo.

    pixi run -e wasm sprites-same"""
import re
import subprocess
import sys
from pathlib import Path

from ludens_wasm_rt import parity

ROOT = Path(__file__).resolve().parent.parent


def build(*args: str) -> None:
    proc = subprocess.run([sys.executable, "-m", "ludens_wasm_rt.build_wasm", "-I", ".", *args],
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
    print(out.strip())
    nat = re.search(r"order (\d+) records (\d+) draws (\d+) sprites (\d+)", out)
    wasm = parity.wasm_u64s(ROOT / "build/sprites_parity.wasm", "sprites_parity_run", 4)
    ok = parity.compare(["order hash", "record hash", "draws", "sprites"], [int(v) for v in nat.groups()], wasm, "sprites parity")
    build("app/camera2d_parity.mojo", "--target", "native", "-o", "build/camera2d_parity")
    build("app/camera2d_parity.mojo", "--target", "wasm64", "-o", "build/camera2d_parity.wasm", "--export", "camera2d_parity_*")
    out = subprocess.run([str(ROOT / "build/camera2d_parity")], capture_output=True, text=True, check=True).stdout
    print(out.strip())
    nat = re.search(r"camera view (\d+) x (\d+) y (\d+) ticks (\d+)", out)
    wasm = parity.wasm_u64s(ROOT / "build/camera2d_parity.wasm", "camera2d_parity_run", 4)
    ok = parity.compare(["view hash", "x bits", "y bits", "ticks"], [int(v) for v in nat.groups()], wasm, "camera2d parity") and ok
    ok = same_skeletons() and ok
    return 0 if ok else 1


def same_skeletons() -> bool:
    core = str(ROOT / "build/deps/ludens-core")
    for target, out in (("native", "build/skeleton2d_parity"), ("wasm64", "build/skeleton2d_parity.wasm")):
        extra = ["--export", "skeleton2d_*"] if target == "wasm64" else []
        build("--lib", core, "--lib", ".", "-I", core, "app/skeleton2d_parity.mojo", "--target", target, "-o", out, *extra)
    out = subprocess.run([str(ROOT / "build/skeleton2d_parity")], capture_output=True, text=True, check=True).stdout
    print(out.strip())
    nat = re.search(r"skeleton sprites (\d+) count (\d+) ticks (\d+) bones (\d+)", out)
    wasm = parity.wasm_u64s(ROOT / "build/skeleton2d_parity.wasm", "skeleton2d_parity_run", 4)
    ok = parity.compare(["sprite hash", "sprites", "ticks", "bones"], [int(v) for v in nat.groups()], wasm, "skeleton2d parity")
    cost = parity.wasm_u64s(ROOT / "build/skeleton2d_parity.wasm", "skeleton2d_cost_run", 4)
    print(f"skeleton cost per tick, 10 000 bones: wasm64 {cost[0] / 1e6:.2f} ms (node)")
    natm = re.search(r"skeleton meshes (\d+) count (\d+) ticks (\d+) vertices (\d+)", out)
    wm = parity.wasm_u64s(ROOT / "build/skeleton2d_parity.wasm", "skeleton2d_mesh_run", 5)
    ok = parity.compare(["sprite and mesh hash", "sprites", "ticks", "mesh vertices"], [int(v) for v in natm.groups()], wm[:4],
                        "skeleton2d mesh parity") and ok
    print(f"skinned mesh cost per tick, 10 000 meshes: wasm64 {wm[4] / 1e6:.2f} ms (node)")
    return ok


if __name__ == "__main__":
    sys.exit(main())
