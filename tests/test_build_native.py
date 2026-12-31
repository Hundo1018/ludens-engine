#!/usr/bin/env python3
"""ludens build --target native (ludens-engine #15): a packed Linux executable, and the same game numbers as node.

    pixi run -e wasm test-build-native

In a temporary project (new -> import a glTF mesh, a WAV and a FLAC -> two asset rows): `ludens build --target native`
writes build/native with app_native (build/app.wasm through wasm2c + clang, scripts/w2c_host.py), the two named
artifacts by hash with index.txt, and MANIFEST.sha256. Then app_native runs 300 frames (the scripted 240 of
scripts/game_node.mjs, then 60 more) and its meshHash, world hash and rmsAfterJump after 240 frames and its world
hash after 300 (`hashAfterStats`) must equal node's run of the same build/app.wasm. Since #12 the executable hands
its packed assets (assets/index.txt beside it) to the module and node gets the same through LUDENS_ASSETS: the game draws
the mesh and collides with its baked collision mesh, so the world hash differs from a run without the pack, and
`packed` and `meshSceneHash` (app_mesh_scene_hash) must agree too. Two more asset directories: the mesh with its positions
doubled (meshSceneHash changes) and seven broken files (cut short, a byte too many, a wrong size in the index, missing, a
NaN position, an index out of range, a 2^32 - 1 vertex header) that are refused and counted without a crash, leaving the
world as without a pack. Prints the sizes and times. Builds the wasm64 module once and compiles its C once: a few minutes."""
import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import wave
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts/assets"))
import build_core  # noqa: E402
import gen_mesh  # noqa: E402

LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
NATIVE = ROOT / "build/native"
STATS_FRAMES = 60  # after the 240 scripted frames: 300 in all
passed = failed = 0


def check(cond: bool, label: str) -> None:
    global passed, failed
    if cond:
        passed += 1
        print("  [PASS]", label)
    else:
        failed += 1
        print("  [FAIL]", label)


def ludens(project: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run([*LUDENS, "--project", str(project), *args], capture_output=True, text=True, check=False)


def write_wav(path: Path, frames: int = 4410) -> None:
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(44100)
        w.writeframes(b"".join(struct.pack("<h", int(12000 * math.sin(i * 0.05))) for i in range(frames)))


def last_json(text: str) -> dict:
    return json.loads(text.strip().splitlines()[-1])


def run_native(exe: Path, assets: Path | None) -> subprocess.CompletedProcess:
    env = {**os.environ}
    env.pop("LUDENS_ASSETS", None)
    if assets is not None:
        env["LUDENS_ASSETS"] = str(assets)
    return subprocess.run([str(exe), str(STATS_FRAMES)], capture_output=True, text=True, check=False, cwd=exe.parent, env=env)


def run_node(assets: Path | None) -> subprocess.CompletedProcess:
    import ludens_wasm_rt
    env = {**os.environ}
    env.pop("LUDENS_ASSETS", None)
    if assets is not None:
        env["LUDENS_ASSETS"] = str(assets)
    return subprocess.run(["node", str(ROOT / "scripts/game_node.mjs"), str(ROOT / "build/app.wasm"), str(ludens_wasm_rt.HOST_MJS),
                           str(ROOT / "build/deps/wgpu-mojo"), str(ROOT / "build/deps/miniaudio-mojo"), str(STATS_FRAMES)],
                          capture_output=True, text=True, check=False, cwd=ROOT, env=env)


def pack_variants(root: Path, lmesh: bytes) -> Path:
    """Two asset directories made from the packed .lmesh: `scaled` (positions doubled, so the content changes and the size
    does not) and `broken`, seven refused files and one skipped kind: cut short, a byte too many, the index naming the wrong
    size, a missing file, a NaN position, an index outside the vertex range, a header claiming 2^32 - 1 vertices, and a
    `.cap` (no run-time loader: skipped)."""
    nv, nt, hn = struct.unpack_from("<3I", lmesh, 8)
    scaled = bytearray(lmesh)
    for i in range(3 * nv):
        struct.pack_into("<f", scaled, 52 + 4 * i, 2.0 * struct.unpack_from("<f", lmesh, 52 + 4 * i)[0])
    nan = bytearray(lmesh)
    struct.pack_into("<f", nan, 52 + 4, float("nan"))
    bad_idx = bytearray(lmesh)
    struct.pack_into("<I", bad_idx, 52 + 12 * nv * (1 + hn), nv)
    huge = bytearray(lmesh)
    struct.pack_into("<I", huge, 8, 0xFFFFFFFF)
    files = {
        "scaled": [("rock", "s.lmesh", bytes(scaled)), ("cap", "c.cap", b"CAPT")],
        "broken": [("cut", "a.lmesh", lmesh[:-1]), ("long", "b.lmesh", lmesh + b"\0"), ("size", "c.lmesh", lmesh),
                   ("missing", "d.lmesh", None), ("nan", "e.lmesh", bytes(nan)), ("index", "f.lmesh", bytes(bad_idx)),
                   ("huge", "g.lmesh", bytes(huge)), ("cap", "h.cap", b"CAPT")],
    }
    for name, rows in files.items():
        d = root / name
        d.mkdir(parents=True, exist_ok=True)
        index = []
        for asset, fname, data in rows:
            if data is not None:
                (d / fname).write_bytes(data)
            size = len(data) if data is not None else 100
            index.append(f"{asset} {fname} {size + 1 if asset == 'size' else size}")
        (d / "index.txt").write_text("".join(x + "\n" for x in index), encoding="utf-8")
    return root


def main() -> int:
    os.environ["LUDENS_CORE"] = str(build_core.core())
    tmp = Path(tempfile.mkdtemp(prefix="ludens-native-"))
    try:
        gen_mesh.write(tmp / "rock.glb", 1000, False)
        write_wav(tmp / "beep.wav")
        p = tmp / "game"
        subprocess.run([*LUDENS, "new", str(p)], capture_output=True, check=True)
        r = ludens(p, "import", str(tmp / "rock.glb"), str(tmp / "beep.wav"), str(ROOT / "tests/data/stream/calm.flac"))
        check(r.returncode == 0 and "3 imported" in r.stdout, "import a glTF, a WAV and a FLAC" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        scene = p / "world.scene"
        scene.write_text(scene.read_text(encoding="utf-8") + "asset.rock = assets/rock.glb\nasset.music = assets/calm.flac\n", encoding="utf-8")

        r = ludens(p, "build", "--target", "native", "--offline")
        check(r.returncode != 0 and "--offline is for --target web" in r.stderr, "--offline is refused for the native target")

        t0 = time.perf_counter()
        r = ludens(p, "build", "--target", "native")
        build_s = time.perf_counter() - t0
        check(r.returncode == 0, f"ludens build --target native ({build_s:.0f} s)" + ("" if r.returncode == 0 else ": " + (r.stdout + r.stderr)[-1500:]))
        print("\n".join("    " + ln for ln in r.stdout.splitlines() if ln.startswith("build:")))
        exe = NATIVE / "app_native"
        check(exe.is_file() and os.access(exe, os.X_OK), "build/native/app_native is an executable")
        index = (NATIVE / "assets/index.txt").read_text(encoding="utf-8").splitlines() if (NATIVE / "assets/index.txt").exists() else []
        man = {ln.split()[0]: (ln.split()[1], ln.split()[2]) for ln in (p / ".ludens/import/assets.manifest").read_text(encoding="utf-8").splitlines()}
        want = [f"rock {man['assets/rock.glb'][1]}.lmesh", f"music {man['assets/calm.flac'][1]}.flac"]
        check([" ".join(ln.split()[:2]) for ln in index] == want, f"assets/index.txt: the two named assets by hash, in scene order ({len(index)})")
        packed = sorted(f.name for f in (NATIVE / "assets").iterdir()) if (NATIVE / "assets").is_dir() else []
        check(len(packed) == 3 and not any(man["assets/beep.wav"][1] in f for f in packed), "the WAV the scene does not name is not packed")
        flac = NATIVE / "assets" / f"{man['assets/calm.flac'][1]}.flac"
        check(flac.is_file() and flac.read_bytes() == (ROOT / "tests/data/stream/calm.flac").read_bytes(), "the FLAC is packed as its source bytes")
        lines = (NATIVE / "MANIFEST.sha256").read_text(encoding="utf-8").splitlines() if (NATIVE / "MANIFEST.sha256").exists() else []
        ok = len(lines) == 4
        for ln in lines:
            digest, size, name = ln.split("  ")
            data = (NATIVE / name).read_bytes()
            ok &= hashlib.sha256(data).hexdigest() == digest and len(data) == int(size)
        check(ok, f"MANIFEST.sha256: app_native, index.txt, the two artifacts and nothing else, each line matching its file ({len(lines)} lines)")
        check(not any(n.endswith((".wasm", ".js", ".html")) for n in (ln.split("  ")[2] for ln in lines)), "no web files in build/native")

        t0 = time.perf_counter()
        rn = run_native(exe, None)
        native_s = time.perf_counter() - t0
        t0 = time.perf_counter()
        rj = run_node(NATIVE / "assets")
        node_s = time.perf_counter() - t0
        check(rn.returncode == 0 and rj.returncode == 0, "app_native and node both run 300 frames" + ("" if rn.returncode == 0 else ": " + rn.stderr[-500:]) + ("" if rj.returncode == 0 else ": " + rj.stderr[-500:]))
        a = last_json(rn.stdout) if rn.returncode == 0 else {}
        b = last_json(rj.stdout) if rj.returncode == 0 else {}
        print("\n| field | node (build/app.wasm, LUDENS_ASSETS) | build/native/app_native | equal |\n|---|---:|---:|:---:|")
        for k in ("meshHash", "hash", "rmsAfterJump", "hashAfterStats", "packed", "meshSceneHash"):
            same = k in a and str(a.get(k)) == str(b.get(k))
            print(f"| {k} | {b.get(k)} | {a.get(k)} | {'yes' if same else 'NO'} |")
            check(same, f"{'300' if k == 'hashAfterStats' else '240'} frames: {k} equal, native and node ({a.get(k)})")
        # #12: the executable reads its packed assets (assets/index.txt beside it) and the game draws and collides with the mesh
        check(a.get("packed") == {"meshes": 1, "sounds": 1, "assets": 0, "skipped": 0, "failed": 0}, f"app_native loaded the packed mesh and the FLAC from assets/ ({a.get('packed')})")
        bare = last_json(run_native(exe, tmp / "no-pack").stdout)
        bare_node = last_json(run_node(None).stdout)
        check("packed" not in bare and bare.get("hash") == bare_node.get("hash"), f"no pack: no packed field, native = node ({bare.get('hash')})")
        check(a.get("hash") != bare.get("hash"), f"the packed mesh's collision body is in the world: hash {a.get('hash')} with it, {bare.get('hash')} without")
        rock = NATIVE / "assets" / f"{man['assets/rock.glb'][1]}.lmesh"
        variants = pack_variants(tmp / "variants", rock.read_bytes())
        for name, want_packed in [("scaled", {"meshes": 1, "sounds": 0, "assets": 0, "skipped": 1, "failed": 0}),
                                  ("broken", {"meshes": 0, "sounds": 0, "assets": 0, "skipped": 1, "failed": 7})]:
            vn = run_native(exe, variants / name)
            vj = run_node(variants / name)
            x = last_json(vn.stdout) if vn.returncode == 0 else {}
            y = last_json(vj.stdout) if vj.returncode == 0 else {}
            check(vn.returncode == 0 and x.get("packed") == want_packed and x.get("packed") == y.get("packed"),
                  f"pack '{name}': native and node count {x.get('packed')} (want {want_packed})" + ("" if vn.returncode == 0 else ": " + vn.stderr[-300:]))
            check(x.get("meshSceneHash") == y.get("meshSceneHash") and x.get("hash") == y.get("hash"), f"pack '{name}': meshSceneHash and world hash equal, native and node ({x.get('meshSceneHash')})")
            if name == "scaled":
                check(x.get("meshSceneHash") != a.get("meshSceneHash"), "a mesh with its positions doubled changes meshSceneHash")
            else:
                check(x.get("hash") == bare.get("hash"), "refused meshes leave nothing behind: the world hash is the no-pack run's")
        print(f"\n| run, 300 frames, whole process | seconds |\n|---|---:|\n| app_native | {native_s:.2f} |\n| node | {node_s:.2f} |")
        print(f"\n| file | bytes |\n|---|---:|\n| build/app.wasm | {(ROOT / 'build/app.wasm').stat().st_size:,} |\n| build/native/app_native | {exe.stat().st_size:,} |\n")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"build-native: {passed} / {passed + failed} checks")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
