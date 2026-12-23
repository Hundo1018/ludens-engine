#!/usr/bin/env python3
"""ludens build --target web (ludens-engine #15): reproducible output and the failure paths.

    pixi run -e wasm test-build

Builds the web target twice from a clean build/web and compares the two MANIFEST.sha256 files byte for byte, then checks
the files a browser needs are there, that the manifest matches the files on disk, and that a refused option (--target android --offline)
exits non-zero without touching build/web. Then new -> import -> build -> run in a temporary project (#11, #15): a debug
build inside the project packs exactly the assets its scene names, by hash, the manifest lists them, and the scene
runs to a fixed hash; last, a table of the output sizes, release against debug. Builds the wasm64 module three times,
so it takes a few minutes."""
import hashlib
import math
import shutil
import struct
import tempfile
import wave
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
WEB = ROOT / "build/web"
passed = failed = 0


def check(cond: bool, label: str) -> None:
    global passed, failed
    if cond:
        passed += 1
        print("  [PASS]", label)
    else:
        failed += 1
        print("  [FAIL]", label)


def build() -> subprocess.CompletedProcess:
    return subprocess.run([*LUDENS, "build", "--target", "web"], cwd=ROOT, capture_output=True, text=True, check=False)


RUN_HASH = "6c0aff03e68c4b2f"  # `ludens new` then `ludens run 300`: the demo scene (editor/demo_scene.mojo demo()), ludens-core built for x86-64 (no FMA, scripts/build_core.py REFERENCE_CPU)


def manifest_sizes(text: str) -> dict:
    """Bytes per file group: the module, the shell's JS, packed assets, everything else."""
    out: dict = {}
    for line in text.splitlines():
        _, size, name = line.split("  ")
        group = "app.wasm" if name == "app.wasm" else "assets/ (packed)" if name.startswith("assets/") else "*.js, *.mjs" if name.endswith((".js", ".mjs")) else "other"
        out[group] = out.get(group, 0) + int(size)
    return out


def project_flow() -> None:
    """new -> import -> build --config debug -> run, in a temporary project."""
    sys.path.insert(0, str(ROOT / "scripts/assets"))
    import gen_mesh
    tmp = Path(tempfile.mkdtemp(prefix="ludens-build-"))
    try:
        p = tmp / "game"
        r = subprocess.run([*LUDENS, "new", str(p)], capture_output=True, text=True, check=False)
        gen_mesh.write(tmp / "rock.glb", 1000, False)
        gen_mesh.write(tmp / "unused.glb", 10, False)
        with wave.open(str(tmp / "hit.wav"), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(48000)
            w.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(i * 0.1))) for i in range(4800)))
        r2 = subprocess.run([*LUDENS, "--project", str(p), "import", str(tmp / "rock.glb"), str(tmp / "unused.glb"), str(tmp / "hit.wav")], capture_output=True, text=True, check=False)
        check(r.returncode == 0 and r2.returncode == 0 and "3 imported" in r2.stdout, "project: new, then import of two meshes and a sound")
        scene = p / "world.scene"
        scene.write_text(scene.read_text(encoding="utf-8") + "asset.rock = assets/rock.glb\nasset.hit = assets/hit.wav\n", encoding="utf-8")
        man = {line.split()[0]: line.split()[2] for line in (p / ".ludens/import/assets.manifest").read_text(encoding="utf-8").splitlines()}
        shutil.rmtree(WEB, ignore_errors=True)
        r = subprocess.run([*LUDENS, "--project", str(p), "build", "--target", "web", "--config", "debug"], cwd=ROOT, capture_output=True, text=True, check=False)
        check(r.returncode == 0 and "packed 2 asset(s)" in r.stdout, "project build (debug) packs the scene's two assets" + ("" if r.returncode == 0 else ": " + (r.stdout + r.stderr)[-400:]))
        listed = {line.split("  ")[2] for line in (WEB / "MANIFEST.sha256").read_text(encoding="utf-8").splitlines()} if (WEB / "MANIFEST.sha256").exists() else set()
        want = {f"assets/{man['assets/rock.glb']}.lmesh", f"assets/{man['assets/hit.wav']}.lsound", "assets/index.txt"}
        check(want <= listed, "MANIFEST.sha256 lists the packed artifacts by hash and assets/index.txt")
        check(not any(man["assets/unused.glb"] in n for n in listed), "an imported asset the scene does not name is not in the build")
        r = subprocess.run([*LUDENS, "--project", str(p), "run", "300"], capture_output=True, text=True, check=False)
        check(r.returncode == 0 and r.stdout.split()[1:2] == [RUN_HASH], f"project: run 300 gives the fixed hash {RUN_HASH} ({r.stdout.strip()})")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    shutil.rmtree(WEB, ignore_errors=True)
    r1 = build()
    check(r1.returncode == 0, "first build exits 0" + ("" if r1.returncode == 0 else f": {(r1.stdout + r1.stderr)[-400:]}"))
    m1 = (WEB / "MANIFEST.sha256").read_text(encoding="utf-8") if (WEB / "MANIFEST.sha256").exists() else ""
    names = {line.split("  ")[2] for line in m1.splitlines()}
    need = {"app.wasm", "index.html", "app.js", "host.mjs", "worklet.js", "pixel_tolerance.json"}
    check(need <= names, f"the files a browser needs are listed ({sorted(need - names) or 'all present'})")
    ok = True
    for line in m1.splitlines():
        digest, size, name = line.split("  ")
        data = (WEB / name).read_bytes()
        ok &= hashlib.sha256(data).hexdigest() == digest and len(data) == int(size)
    check(ok and len(m1) > 0, "every manifest line matches its file (sha256 and size)")
    check(m1.splitlines() == sorted(m1.splitlines(), key=lambda l: l.split("  ")[2]), "the manifest is sorted by path")

    shutil.rmtree(WEB, ignore_errors=True)
    (ROOT / "build/app.wasm").unlink(missing_ok=True)
    r2 = build()
    m2 = (WEB / "MANIFEST.sha256").read_text(encoding="utf-8") if (WEB / "MANIFEST.sha256").exists() else ""
    check(r2.returncode == 0 and m1 == m2 and m1 != "", "a second build from scratch gives a byte-identical manifest (wasm module included)")

    before = (WEB / "MANIFEST.sha256").read_bytes()
    # native: tests/test_build_native.py; android: scripts/target_parity.py --android (CI android workflow)
    r = subprocess.run([*LUDENS, "build", "--target", "android", "--offline"], cwd=ROOT, capture_output=True, text=True, check=False)
    check(r.returncode != 0 and "--offline is for --target web" in r.stderr, "--target android --offline exits non-zero (a service worker is web only)")
    check((WEB / "MANIFEST.sha256").read_bytes() == before, "...and leaves build/web as it was")

    release = manifest_sizes(m1)
    project_flow()
    debug = manifest_sizes((WEB / "MANIFEST.sha256").read_text(encoding="utf-8") if (WEB / "MANIFEST.sha256").exists() else "")
    print("\n| file | release bytes | debug bytes |\n|---|---:|---:|")
    for name in sorted(set(release) | set(debug)):
        print(f"| {name} | {release.get(name, 0):,} | {debug.get(name, 0):,} |")
    print(f"| total | {sum(release.values()):,} | {sum(debug.values()):,} |\n")
    print(f"build: {passed} / {passed + failed} checks")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
