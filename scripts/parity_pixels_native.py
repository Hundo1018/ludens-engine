#!/usr/bin/env python3
"""B4 pixels, native side: build app/pixels.mojo and render the reference frame with wgpu-native, headless.
Writes build/pixels_native.rgba (960x540 RGBA8, tightly packed)."""
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import native_libs  # noqa: E402
from parity_hashes import D, entry_build  # noqa: E402
from bench import serial_engine  # noqa: E402

FRAMES = 240


def main() -> int:
    subprocess.run(["bash", "scripts/deps.sh"], cwd=ROOT, check=True)
    native_libs.build_all()
    if not native_libs.wgpu_native_present():
        sys.exit("libwgpu_native.so / libwgpu_mojo_cb.so are missing from .pixi/envs/wasm/lib "
                 "(run build/deps/wgpu-mojo/scripts/setup-native.sh with CONDA_PREFIX pointing at that env)")
    ma, wg, eng = D / "miniaudio-mojo", D / "wgpu-mojo", serial_engine()
    entry_build("app/pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app"],
                "--target", "native", "-o", "build/pixels")
    env = dict(os.environ, CONDA_PREFIX=str(ROOT / ".pixi/envs/wasm"))
    r = subprocess.run([str(ROOT / "build/pixels"), str(ROOT / "build/pixels_native.rgba"), str(FRAMES)],
                       capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-600:])
    if r.returncode:
        return r.returncode
    # #121: the particle frame (app/particle_frame.mojo), 480 x 270, same device and driver
    entry_build("app/particle_pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/particle_pixels")
    r = subprocess.run([str(ROOT / "build/particle_pixels"), str(ROOT / "build/particles_native.rgba")],
                       capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-600:])
    if r.returncode:
        return r.returncode
    # #139: the picture-effects frames (app/post_fx_frame.mojo), 480 x 270 each, same device and driver
    entry_build("app/post_fx_pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/post_fx_pixels")
    r = subprocess.run([str(ROOT / "build/post_fx_pixels"), str(ROOT / "build/post_fx_native.rgba"),
                        str(ROOT / "build/post_fx_msaa_native.rgba")], capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-600:])
    if r.returncode:
        return r.returncode
    # #140: terrain, decals and trails (app/tier2_frame.mojo), 480 x 270, same device and driver
    entry_build("app/tier2_pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/tier2_pixels")
    r = subprocess.run([str(ROOT / "build/tier2_pixels"), str(ROOT / "build/tier2_native.rgba")],
                       capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-600:])
    if r.returncode:
        return r.returncode
    # #191, #218: the 2D frame (app/sprite_frame.mojo), 480 x 270, same device and driver
    entry_build("app/sprite_pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/sprite_pixels")
    r = subprocess.run([str(ROOT / "build/sprite_pixels"), str(ROOT / "build/sprites_native.rgba")],
                       capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-600:])
    if r.returncode:
        return r.returncode
    # #210: the HUD frame (app/hud_frame.mojo: images, nine-slice panels, progress bars), 480 x 270
    entry_build("app/hud_pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/hud_pixels")
    r = subprocess.run([str(ROOT / "build/hud_pixels"), str(ROOT / "build/hud_native.rgba")],
                       capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-600:])
    if r.returncode:
        return r.returncode
    # #141: the tier 3 scenes (app/tier3_frame.mojo: mesh LOD, volumetric fog, probes), 320 x 180 each, into build/tier3_native/
    entry_build("app/tier3_pixels.mojo", [eng, wg, ma, Path(".")], [eng, wg, ma, ma / "examples/web", ROOT / "app", ROOT],
                "--target", "native", "-o", "build/tier3_pixels")
    (ROOT / "build/tier3_native").mkdir(parents=True, exist_ok=True)
    r = subprocess.run([str(ROOT / "build/tier3_pixels"), str(ROOT / "build/tier3_native")],
                       capture_output=True, text=True, env=env, check=False)
    print((r.stdout + r.stderr).strip()[-900:])
    return r.returncode


if __name__ == "__main__":
    sys.exit(main())
