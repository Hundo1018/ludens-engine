#!/usr/bin/env python3
"""One game, every target, the same numbers (ludens-engine #15): the packed game built for web, native and Android runs
the same 300 scripted ticks and gives the same world hash, and every target ships the same asset bytes.

    pixi run -e wasm target-parity                      # web (headless Chrome and Firefox) + native + node
    pixi run -e wasm target-parity -- --require-firefox # fail instead of skipping when Firefox / geckodriver is missing
    pixi run -e wasm target-parity -- --targets web,android   # web and the Android bundle (SDK fetched; no device), as
                                                        # the CI android workflow runs it before its emulator
    pixi run -e wasm target-parity -- node --out F      # only node's run, as JSON: the reference an Android device
                                                        # compares with (android_apk.py --run --expect-300 F); add
                                                        # --assets DIR for the pack the device loads

The script is the one of scripts/game_node.mjs: D held from the start, Space down for frame 10, 240 frames, then 60
more with D still held, at a fixed 1/60 s step. The hash after 240 frames (`hash`) and after 300 (`hashAfterStats`) are
compared, on:
  - node: game_node.mjs on build/app.wasm (the reference);
  - native: build/native/app_native, from `ludens build --target native` (wasm2c + clang);
  - Chrome and Firefox: build/web from `ludens build --target web`, served by shell/web/serve.py and opened with
    `?manual&offscreen`; the frames come only from `window.game.step` (scripts/hook_web.mjs, scripts/hook_firefox.mjs);
  - Android (CI, an emulator): the APK runs the same 300 frames when launched with ludens_script, before its assets
    load, and logs `hash300` (shell/native/w2c_android.c); then it loads assets/pack/ and logs the packed counts and
    `app_mesh_scene_hash`. android_apk.py compares the first with node's run without the pack and the second with
    node's run with it.

The builds run in a temporary project with a glTF mesh, a WAV and a FLAC imported and two of them named by its scene,
so each target also packs assets and loads them at start (#12: the mesh is drawn and collided with, so the world hash
depends on it; every target must report the packed counts of PACKED and node's meshSceneHash): their content hashes (assets/index.txt and the files) must be equal across web,
native and the Android bundle's base/assets/pack/. Writes build/target_parity.json, and to
build/node300.json (what android_apk.py --expect-300 reads) node's hashAfterStats without the pack and its packed
counts and meshSceneHash with it. Firefox: geckodriver and firefox on PATH, or GECKODRIVER
and FIREFOX. LUDENS_ANDROID_ARGS passes more options to android_apk.py (`ludens build --target android`). The default
targets build the wasm64 module twice and compile its C once: a few minutes."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts/assets"))
LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
STATS_FRAMES = 60  # after the 240 scripted frames: 300 in all
FIELDS = ("hash", "hashAfterStats", "meshSceneHash")
PACKED = {"meshes": 1, "sounds": 1, "assets": 0, "skipped": 0, "failed": 0}  # what every target loads from the pack (#12)

# window.game replays game_node.mjs's script: D down before frame 0, Space down before frame 10 and up after it. The steps
# do not draw (app_step): a headless browser may have no WebGPU adapter (Firefox here), and drawing does not change the
# simulation (scripts/hook_web_check.py checks that).
EXPR = """(async () => {
  const g = window.game;
  const t0 = performance.now();
  g.hold("KeyD");
  g.step(10, false);
  g.hold("Space");
  g.step(1, false);
  g.release("Space");
  g.step(229, false);
  const hash = g.hash();
  g.step(60, false);
  const s = window.shell;
  return { hash, hashAfterStats: g.hash(), meshSceneHash: s.meshSceneHash(), packed: s.packed, tick: g.state().tick,
           ms: performance.now() - t0, ua: navigator.userAgent };
})()"""


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def write_wav(path: Path, frames: int = 4410) -> None:
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(44100)
        w.writeframes(b"".join(struct.pack("<h", int(12000 * math.sin(i * 0.05))) for i in range(frames)))


def last_json(text: str) -> dict:
    return json.loads(text.strip().splitlines()[-1])


def run_node(assets: Path | None) -> dict:
    """game_node.mjs, handed the packed assets as the other targets load theirs (LUDENS_ASSETS, #12)."""
    import ludens_wasm_rt
    t0 = time.perf_counter()
    env = {k: v for k, v in os.environ.items() if k != "LUDENS_ASSETS"}
    if assets is not None:
        env["LUDENS_ASSETS"] = str(assets)
    r = subprocess.run(["node", str(ROOT / "scripts/game_node.mjs"), str(ROOT / "build/app.wasm"), str(ludens_wasm_rt.HOST_MJS),
                        str(ROOT / "build/deps/wgpu-mojo"), str(ROOT / "build/deps/miniaudio-mojo"), str(STATS_FRAMES)],
                       capture_output=True, text=True, check=True, cwd=ROOT, env=env)
    out = last_json(r.stdout)
    return {"meshHash": out["meshHash"], "hash": out["hash"], "hashAfterStats": out["hashAfterStats"],
            "meshSceneHash": out.get("meshSceneHash"), "packed": out.get("packed"), "seconds": time.perf_counter() - t0}


def make_project(tmp: Path) -> Path:
    import gen_mesh
    gen_mesh.write(tmp / "rock.glb", 1000, False)
    write_wav(tmp / "beep.wav")
    p = tmp / "game"
    subprocess.run([*LUDENS, "new", str(p)], capture_output=True, check=True)
    r = subprocess.run([*LUDENS, "--project", str(p), "import", str(tmp / "rock.glb"), str(tmp / "beep.wav"),
                        str(ROOT / "tests/data/stream/calm.flac")], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(f"target_parity: import failed: {r.stderr[-800:]}")
    scene = p / "world.scene"
    scene.write_text(scene.read_text(encoding="utf-8") + "asset.rock = assets/rock.glb\nasset.music = assets/calm.flac\n", encoding="utf-8")
    # the licenses of the shipped assets: a store build (--target android) refuses an asset without one
    (p / "LICENSE.txt").write_text("MIT License\n\nCopyright (c) 2026 Hundo1018\n", encoding="utf-8")
    (p / "assets/shipped.toml").write_text("".join(
        f'[[asset]]\nbuilt = "{built}"\nwhat = "{what}"\nsource = "ludens-engine {src}"\nlicense = "MIT"\n'
        f'copyright = "Copyright (c) 2026 Hundo1018"\nlicense_file = "LICENSE.txt"\n\n'
        for built, what, src in (("assets/*.glb", "a generated test mesh", "scripts/assets/gen_mesh.py"),
                                 ("assets/calm.flac", "a generated test tone", "tests/data/stream/calm.flac"))), encoding="utf-8")
    return p


def build(project: Path, target: str) -> float:
    t0 = time.perf_counter()
    r = subprocess.run([*LUDENS, "--project", str(project), "build", "--target", target], capture_output=True, text=True, check=False)
    if r.returncode:
        sys.exit(f"target_parity: ludens build --target {target} failed:\n{(r.stdout + r.stderr)[-3000:]}")
    return time.perf_counter() - t0


def pack_hashes(assets: Path) -> dict[str, str]:
    """file name -> sha256 of a packed assets/ directory (the artifacts and index.txt)."""
    return {f.name: hashlib.sha256(f.read_bytes()).hexdigest() for f in sorted(assets.iterdir()) if f.is_file()}


def run_native() -> dict:
    exe = ROOT / "build/native/app_native"
    t0 = time.perf_counter()
    r = subprocess.run([str(exe), str(STATS_FRAMES)], capture_output=True, text=True, check=False, cwd=exe.parent)
    if r.returncode:
        return {"error": r.stderr[-800:]}
    out = last_json(r.stdout)
    return {"meshHash": out["meshHash"], "hash": out["hash"], "hashAfterStats": out["hashAfterStats"],
            "meshSceneHash": out.get("meshSceneHash"), "packed": out.get("packed"), "seconds": time.perf_counter() - t0}


def run_browser(runner: list[str], url: str, env: dict | None = None) -> dict:
    with tempfile.TemporaryDirectory() as t:
        expr = Path(t) / "expr.js"
        expr.write_text(EXPR)
        t0 = time.perf_counter()
        r = subprocess.run([*runner, url, str(expr), "180"], cwd=ROOT, capture_output=True, text=True, check=False, env=env)
    if r.returncode:
        return {"error": (r.stdout + r.stderr)[-1500:]}
    out = last_json(r.stdout)
    out["seconds"] = time.perf_counter() - t0
    return out


def firefox() -> tuple[str | None, dict]:
    gecko = os.environ.get("GECKODRIVER") or shutil.which("geckodriver")
    ff = os.environ.get("FIREFOX") or shutil.which("firefox")
    return (gecko if gecko and ff else None), {**os.environ, **({"FIREFOX": ff} if ff else {})}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("what", nargs="?", choices=["all", "node"], default="all")
    ap.add_argument("--out", type=Path, help="node: where to write its JSON (default: print it)")
    ap.add_argument("--assets", type=Path, help="node: the packed assets to hand over (an assets/ directory with index.txt)")
    ap.add_argument("--targets", default="native,web", help="comma-separated: native, web (Chrome and Firefox; always built: its pack and module are the reference), android (built; a device runs it in CI)")
    ap.add_argument("--require-firefox", action="store_true", help="fail when Firefox or geckodriver is missing")
    a = ap.parse_args()
    targets = set(a.targets.split(","))
    if not targets <= {"native", "web", "android"}:
        sys.exit(f"target_parity: unknown target in {a.targets}")
    import build_core
    if a.what == "node":
        if not (ROOT / "build/app.wasm").is_file():
            subprocess.run(["bash", str(ROOT / "scripts/build_wasm.sh")], cwd=ROOT, check=True)
        r = run_node(a.assets)
        text = json.dumps(r)
        if a.out:
            a.out.write_text(text + "\n")
        print(text)
        return 0

    os.environ["LUDENS_CORE"] = str(build_core.core())
    tmp = Path(tempfile.mkdtemp(prefix="ludens-targets-"))
    rep: dict = {"targets": {}, "build_s": {}, "packs": {}}
    try:
        project = make_project(tmp)
        if "native" in targets:
            rep["build_s"]["native"] = build(project, "native")
            rep["packs"]["native"] = pack_hashes(ROOT / "build/native/assets")
            rep["targets"]["native"] = run_native()
        if "android" in targets:
            rep["build_s"]["android"] = build(project, "android")
            import zipfile
            game = ROOT / "build/android/game"
            app = next(game.glob("*.aab"), None) or next(game.glob("*.apk"))
            prefix = "base/assets/pack/" if app.suffix == ".aab" else "assets/pack/"
            with zipfile.ZipFile(app) as z:
                rep["packs"]["android"] = {n[len(prefix):]: hashlib.sha256(z.read(n)).hexdigest()
                                           for n in sorted(z.namelist()) if n.startswith(prefix) and not n.endswith("/")}
            rep["android_app"] = {"file": app.name, "bytes": app.stat().st_size}
        # web last: build/app.wasm is the web build's from here on (the same bytes: a build is reproducible)
        rep["build_s"]["web"] = build(project, "web")
        rep["packs"]["web"] = pack_hashes(ROOT / "build/web/assets")
        rep["targets"]["node"] = run_node(ROOT / "build/web/assets")
        # Android's scripted 300 frames run before its assets load (w2c_android.c), so its hash300 is node's without the
        # pack; the pack it loads afterwards is checked by its counts and meshSceneHash (android_apk.py check_pack).
        bare = run_node(None)
        (ROOT / "build/node300.json").write_text(json.dumps({
            "hashAfterStats": bare["hashAfterStats"], "packed": rep["targets"]["node"].get("packed"),
            "meshSceneHash": rep["targets"]["node"].get("meshSceneHash")}) + "\n")
        port = free_port()
        server = subprocess.Popen([sys.executable, "shell/web/serve.py", str(port), "build/web"], cwd=ROOT,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            time.sleep(2)
            url = f"http://127.0.0.1:{port}/index.html?manual&offscreen"
            chrome = os.environ.get("CHROME") or shutil.which("google-chrome") or shutil.which("chromium")
            rep["targets"]["chrome"] = run_browser(["node", "scripts/hook_web.mjs", chrome], url) if chrome else {"skipped": "no Chrome"}
            gecko, env = firefox()
            rep["targets"]["firefox"] = (run_browser(["node", "scripts/hook_firefox.mjs", gecko], url, env) if gecko
                                         else {"skipped": "no Firefox or geckodriver"})
        finally:
            server.kill()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    ok = True
    ref = rep["targets"]["node"]
    print("| target | hash (240) | hashAfterStats (300) | meshSceneHash | packed | equal to node | seconds |")
    print("|---|---:|---:|---:|---|:---:|---:|")
    for name, r in rep["targets"].items():
        if "skipped" in r or "error" in r:
            bad = "error" in r or (name == "firefox" and a.require_firefox) or name == "chrome"
            ok &= not bad
            print(f"| {name} | {r.get('skipped') or 'ERROR'} | | | | {'NO' if bad else 'skipped'} | |")
            if "error" in r:
                print(r["error"], file=sys.stderr)
            continue
        same = all(str(r.get(k)) == str(ref.get(k)) for k in FIELDS) and r.get("packed") == PACKED
        ok &= same
        p = r.get("packed") or {}
        print(f"| {name} | {r['hash']} | {r['hashAfterStats']} | {r.get('meshSceneHash')} | {p.get('meshes')} mesh, {p.get('sounds')} sound | {'yes' if same else 'NO'} | {r['seconds']:.1f} |")
    print("| android | in CI: android_apk.py --run --expect-300 (an emulator) | | | |")
    packs = rep["packs"]
    same_pack = all(p == packs["web"] for p in packs.values()) and len(packs["web"]) == 3
    ok &= same_pack
    print(f"packed assets: {', '.join(f'{k} {len(v)} files' for k, v in packs.items())}; "
          f"{'the same bytes in every target' if same_pack else 'DIFFERENT between targets: ' + json.dumps(packs)}")
    for name, digest in packs["web"].items():
        print(f"  {digest[:16]}  {name}")
    print("build seconds:", ", ".join(f"{k} {v:.0f}" for k, v in rep["build_s"].items()))
    if "android_app" in rep:
        print(f"android: {rep['android_app']['file']} {rep['android_app']['bytes']:,} bytes")
    rep["ok"] = ok
    (ROOT / "build/target_parity.json").write_text(json.dumps(rep, indent=1))
    print("target parity:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
