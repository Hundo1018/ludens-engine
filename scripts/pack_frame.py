#!/usr/bin/env python3
"""A drawn frame of the packed game, with and without its pack (ludens-engine #12): pack -> build -> load -> frame.

    pixi run -e wasm pack-frame                                   # a temporary project packed (target_parity.py's: a
                                                                  # 1000-triangle glTF mesh and a FLAC), then native
    pixi run -e wasm pack-frame -- build/native/assets            # native, drawn on wgpu-native (lavapipe without a GPU)
    pixi run -e wasm pack-frame -- build/web/assets --chrome URL  # also headless Chrome on the served web build
    pixi run -e wasm pack-frame -- --web                          # the temporary project's pack in headless Chrome on
                                                                  # build/web (built first), no native run: the nightly's check

Native: build/app.wasm through wasm2c with the wgpu-native imports (scripts/w2c_host.py `--gpu`, built once into
build/w2c/gpu/), run three times with no input (LUDENS_NO_INPUT: the camera stays where the game starts, so the arena is
in view) and the capture of shell/native/w2c_host.c's draw mode: with
the pack (LUDENS_ASSETS), again with it, and without it. Each frame is the PPM w2c_host.c writes; its RGB is hashed. The
two runs with the pack must give the same frame, and the run without it a different one: the packed mesh is on screen.
Prints the hashes, the world and mesh scene hashes, the pixels that differ and their bounding box, and writes the frames
as build/pack_frame/{pack,nopack}.ppm. `--chrome URL` runs scripts/pack_frame_check.mjs (the same three runs in a browser;
`?nopack` leaves the pack out) and applies the same checks. Exit 1 when a check fails."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build/pack_frame"
LAVAPIPE = Path("/usr/share/vulkan/icd.d/lvp_icd.json")


def read_ppm(path: Path) -> tuple[int, int, bytes]:
    data = path.read_bytes()
    parts = data.split(b"\n", 3)  # P6, "w h", 255, pixels
    w, h = (int(v) for v in parts[1].split())
    return w, h, parts[3]


def diff(a: tuple[int, int, bytes], b: tuple[int, int, bytes]) -> dict:
    w, h, pa = a
    _, _, pb = b
    n, box = 0, [w, h, -1, -1]
    for i in range(0, len(pa), 3):
        if pa[i:i + 3] != pb[i:i + 3]:
            n += 1
            x, y = (i // 3) % w, (i // 3) // w
            box = [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
    return {"pixels": n, "of": w * h, "box": box if n else None}


def native(assets: Path, frames: int, reuse: bool) -> dict:
    sys.path.insert(0, str(ROOT / "scripts"))
    import w2c_host
    exe = ROOT / "build/w2c/gpu/app_native"
    if not (reuse and exe.is_file()):
        w2c_host.build(ROOT / "build/app.wasm", False, out=ROOT / "build/w2c/gpu", gpu=True)
    env = {**os.environ}
    if "VK_ICD_FILENAMES" not in env and LAVAPIPE.is_file():
        env["VK_ICD_FILENAMES"] = str(LAVAPIPE)
    OUT.mkdir(parents=True, exist_ok=True)
    runs = {}
    for name, pack in (("pack", assets), ("again", assets), ("nopack", OUT / "no-pack")):
        ppm = OUT / f"{name}.ppm"
        ppm.unlink(missing_ok=True)
        p = subprocess.run([str(exe), str(frames), str(ppm), str(ROOT / "assets/fonts/NotoSansTC-Regular-24.lfont")],
                           capture_output=True, text=True, check=False, env={**env, "LUDENS_ASSETS": str(pack), "LUDENS_NO_INPUT": "1"})
        if p.returncode or not ppm.is_file():
            runs[name] = {"error": (p.stdout + p.stderr)[-1500:]}
            continue
        r = json.loads(p.stdout.strip().splitlines()[-1])
        img = read_ppm(ppm)
        runs[name] = {"packed": r.get("packed"), "meshSceneHash": r.get("meshSceneHash"), "hash": r.get("hashAfterStats"),
                      "sha256": hashlib.sha256(img[2]).hexdigest(), "colours15": r.get("captureColours15"),
                      "size": [img[0], img[1]], "_img": img,
                      "adapter": next((ln.split("adapter ", 1)[1] for ln in p.stderr.splitlines() if "w2c wgpu: adapter" in ln), "")}
    if all("_img" in runs.get(k, {}) for k in ("pack", "nopack")):
        runs["differing"] = diff(runs["pack"]["_img"], runs["nopack"]["_img"])
    for r in runs.values():
        r.pop("_img", None)
    return runs


def chrome(url: str, frames: int) -> dict:
    OUT.mkdir(parents=True, exist_ok=True)  # the native run makes it; `--web` skips that run, and node does not create it
    p = subprocess.run(["node", str(ROOT / "scripts/pack_frame_check.mjs"), os.environ.get("CHROME") or shutil.which("google-chrome") or "chromium",
                        url, str(frames), str(OUT / "chrome")], capture_output=True, text=True, check=False, cwd=ROOT)
    try:
        return json.loads(p.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return {"error": (p.stdout + p.stderr)[-1500:]}


def verdict(name: str, r: dict) -> list[str]:
    bad = []
    for k in ("pack", "again", "nopack"):
        if "error" in r.get(k, {"error": "missing"}):
            bad.append(f"{name} {k}: {r.get(k, {}).get('error', 'missing')[:300]}")
    if bad:
        return bad
    if (r["pack"].get("packed") or {}).get("meshes") != 1:
        bad.append(f"{name}: the pack run loaded {r['pack'].get('packed')}, not one mesh")
    if r["nopack"].get("packed") not in (None, {"meshes": 0, "sounds": 0, "assets": 0, "skipped": 0, "failed": 0}):
        bad.append(f"{name}: the run without the pack loaded {r['nopack'].get('packed')}")
    if r["pack"]["sha256"] != r["again"]["sha256"]:
        bad.append(f"{name}: two runs with the pack drew different frames")
    if r.get("differing", {}).get("pixels", 0) == 0:
        bad.append(f"{name}: the frame with the pack is the frame without it")
    return bad


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("assets", type=Path, nargs="?", help="a packed assets/ directory (index.txt and the artifacts); default: "
                    "pack target_parity.py's temporary project")
    ap.add_argument("--frames", type=int, default=60, help="frames before the capture (default 60)")
    ap.add_argument("--chrome", metavar="URL", help="also the served web build of the same pack in headless Chrome")
    ap.add_argument("--no-native", action="store_true", help="skip the native run")
    ap.add_argument("--web", action="store_true", help="pack the temporary project into build/web/assets, serve build/web and "
                    "check it in headless Chrome (implies --no-native; needs build/web, as `web-check` builds it)")
    ap.add_argument("--reuse", action="store_true", help="keep build/w2c/gpu/app_native if it exists")
    a = ap.parse_args()
    tmp = None
    if a.assets is None:
        import tempfile
        sys.path.insert(0, str(ROOT / "scripts"))
        sys.path.insert(0, str(ROOT / "scripts/assets"))
        import build_core
        import target_parity
        os.environ["LUDENS_CORE"] = str(build_core.core())
        tmp = Path(tempfile.mkdtemp(prefix="ludens-pack-frame-"))
        project = target_parity.make_project(tmp)
        r = subprocess.run([sys.executable, str(ROOT / "scripts/ludens.py"), "--project", str(project), "pack", "-o", str(tmp / "out")],
                           capture_output=True, text=True, check=False)
        if r.returncode:
            sys.exit(f"pack_frame: ludens pack failed: {r.stderr[-800:]}")
        a.assets = tmp / "out/assets"
        if not (ROOT / "build/app.wasm").is_file():
            subprocess.run(["bash", str(ROOT / "scripts/build_wasm.sh")], cwd=ROOT, check=True)
    if not (a.assets / "index.txt").is_file():
        sys.exit(f"pack_frame: {a.assets}/index.txt not found")
    server = None
    if a.web:
        web = ROOT / "build/web"
        if not (web / "index.html").is_file():
            sys.exit("pack_frame: build/web/index.html not found; build the web target first")
        shutil.rmtree(web / "assets", ignore_errors=True)
        shutil.copytree(a.assets, web / "assets")
        a.no_native = True
        port = "8161"
        server = subprocess.Popen([sys.executable, "shell/web/serve.py", port, "build/web"], cwd=ROOT,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        a.chrome = f"http://127.0.0.1:{port}/index.html?manual&offscreen"
        time.sleep(2)
    rep, bad = {}, []
    if not a.no_native:
        rep["native"] = native(a.assets.resolve(), a.frames, a.reuse)
        bad += verdict("native", rep["native"])
    try:
        if a.chrome:
            rep["chrome"] = chrome(a.chrome, a.frames)
            bad += verdict("chrome", rep["chrome"])
    finally:
        if server is not None:
            server.terminate()
    print(json.dumps(rep, indent=1))
    for k, r in rep.items():
        d = r.get("differing") or {}
        print(f"{k}: pack frame {r.get('pack', {}).get('sha256', '-')[:16]}, again {r.get('again', {}).get('sha256', '-')[:16]}, "
              f"no pack {r.get('nopack', {}).get('sha256', '-')[:16]}; {d.get('pixels')} of {d.get('of')} pixels differ, box {d.get('box')}")
    for b in bad:
        print("FAIL:", b)
    if tmp is not None:
        shutil.rmtree(tmp, ignore_errors=True)
    print("pack frame:", "PASS" if not bad else "FAIL")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
