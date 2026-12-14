#!/usr/bin/env python3
"""Tier 3 frames (#141, app/tier3_frame.mojo): native against a browser, as pictures and as a table.

    pixi run -e wasm python3 scripts/tier3_web.py [browser ...] [--docs]

Reads build/tier3_native/tier3_<scene>.rgba (scripts/parity_pixels_native.py) and build/tier3_<scene>_<browser>.rgba
(uploaded by ?selftest=parity in that browser, scripts/test_web.sh); browser defaults to every one found. Writes
build/shots/tier3_web/<scene>_{native,<browser>,diff_<browser>}.png and one sheet per browser, and prints per scene the
pixels whose largest channel difference is over 8 and over 32, split as app.ts splits them: an edge pixel has a luma step
of more than 8 in the 3 x 3 around it in the native frame. --docs copies the native and browser pictures and the sheet to
docs/images/tier3/web/.

    pixi run -e wasm python3 scripts/tier3_web.py --native-bench [W H FRAMES]

runs build/tier3_pixels --bench (built by scripts/parity_pixels_native.py; default 1920 1080 5): ms per frame per scene,
natively. The same in a browser: index.html?selftest=tier3-bench&size=WxH&frames=N (app.ts)."""
import os
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
W, H = 320, 180
SCENES = ["lod_full", "lod_picked", "vol_off", "vol_shafts", "vol_lights", "gi_env", "gi_probes", "gi_bake", "gi_dynamic", "sky", "clouds"]


def load(path: Path) -> np.ndarray:
    data = np.fromfile(path, np.uint8)
    if data.size != W * H * 4:
        sys.exit(f"tier3_web: {path} is {data.size} bytes, not {W} x {H} RGBA")
    return data.reshape(H, W, 4)


def edges(native: np.ndarray) -> np.ndarray:
    luma = native[:, :, :3].astype(int).sum(2) / 3
    p = np.pad(luma, 1, mode="edge")
    near = np.stack([p[1 + j:1 + j + H, 1 + i:1 + i + W] for j in (-1, 0, 1) for i in (-1, 0, 1)])
    return (near.max(0) - near.min(0)) > 8


def compare(native: np.ndarray, web: np.ndarray) -> dict:
    d = np.abs(native.astype(int) - web.astype(int)).max(2)
    e = edges(native)
    return {"max": int(d.max()), "over8": int((d > 8).sum()), "over32": int((d > 32).sum()),
            "edge": int(e.sum()), "edge_over8": int((d[e] > 8).sum()), "edge_over32": int((d[e] > 32).sum()),
            "edge_max": int(d[e].max()) if e.any() else 0,
            "flat_over8": int((d[~e] > 8).sum()), "flat_max": int(d[~e].max()), "diff": d}


def native_bench(args: list[str]) -> int:
    w, h, frames = (args + ["1920", "1080", "5"][len(args):])[:3]
    exe = ROOT / "build/tier3_pixels"
    if not exe.exists():
        print("tier3_web: build/tier3_pixels is missing; run scripts/parity_pixels_native.py first", file=sys.stderr)
        return 1
    env = dict(os.environ, CONDA_PREFIX=str(ROOT / ".pixi/envs/wasm"))
    return subprocess.run([str(exe), "--bench", w, h, frames], env=env, check=False).returncode


def main(argv: list[str]) -> int:
    if "--native-bench" in argv:
        return native_bench([a for a in argv if a != "--native-bench"])
    out = ROOT / "build/shots/tier3_web"
    out.mkdir(parents=True, exist_ok=True)
    browsers = [a for a in argv if not a.startswith("--")] or sorted(
        {p.stem.rsplit("_", 1)[1] for p in (ROOT / "build").glob("tier3_*_*.rgba")} - {"native"})
    if not browsers:
        print("tier3_web: no build/tier3_<scene>_<browser>.rgba; run ?selftest=parity in a browser first", file=sys.stderr)
        return 1
    written = []
    for s in SCENES:
        native = load(ROOT / f"build/tier3_native/tier3_{s}.rgba")
        png = out / f"{s}_native.png"
        Image.fromarray(native[:, :, :3]).save(png, optimize=True)
        written.append(png)
    for b in browsers:
        print(f"{b}: scene, max, over 8, over 32 | edge pixels, over 8, over 32, max | flat over 8, flat max")
        sheet = Image.new("RGB", (W * 3, H * len(SCENES)))
        for i, s in enumerate(SCENES):
            native = load(ROOT / f"build/tier3_native/tier3_{s}.rgba")
            web = load(ROOT / f"build/tier3_{s}_{b}.rgba")
            c = compare(native, web)
            print(f"  {s:11s} {c['max']:3d} {c['over8']:4d} {c['over32']:4d} | {c['edge']:5d} {c['edge_over8']:4d} "
                  f"{c['edge_over32']:4d} {c['edge_max']:3d} | {c['flat_over8']:3d} {c['flat_max']:3d}")
            mask = np.zeros((H, W, 3), np.uint8)
            mask[c["diff"] > 8] = (255, 200, 0)
            mask[c["diff"] > 32] = (255, 40, 40)
            for name, img in ((f"{s}_{b}.png", web[:, :, :3]), (f"{s}_diff_{b}.png", mask)):
                Image.fromarray(img).save(out / name, optimize=True)
                written.append(out / name)
            for col, img in enumerate((native[:, :, :3], web[:, :, :3], mask)):
                sheet.paste(Image.fromarray(img), (col * W, i * H))
        sheet_png = out / f"sheet_{b}.png"
        sheet.save(sheet_png, optimize=True)
        written.append(sheet_png)
        print(f"  sheet: {sheet_png.relative_to(ROOT)} (columns: native, {b}, pixels over 8 yellow / over 32 red)")
    if "--docs" in argv:
        dst = ROOT / "docs/images/tier3/web"
        dst.mkdir(parents=True, exist_ok=True)
        for p in written:
            if "_diff_" not in p.name:
                shutil.copy(p, dst / p.name)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
