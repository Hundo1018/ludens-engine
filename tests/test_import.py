#!/usr/bin/env python3
"""`ludens import` / `pack` / `check` on assets (ludens-engine #11, #12, #15), through the real command line.

    pixi run -e wasm test-import

new -> import (glTF binary, glTF with an embedded buffer, WAV) -> check -> pack -> run, in temporary projects:
the artifacts are deterministic, a second import redoes nothing, a changed source is the only one redone, the WAV
artifact's samples equal scripts/assets/convert_wav.py's, the mesh artifact holds the source triangles and a welded
collision mesh, bad and empty sources fail with their name while the good ones import, `pack` puts in exactly the
assets the scene names, the asset rows survive an editor command, and `check` names a missing or stale asset.
Then import settings and `ludens bake` (`<asset>.import`: a collision triangle budget simplifies only that mesh, only
it is imported again, a bad key or value fails naming its line) and the MP3 / FLAC importers on the streamed-audio
fixtures (kept byte for byte; truncated or foreign files fail)."""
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
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts/assets"))
import build_core  # noqa: E402
import gen_mesh  # noqa: E402

LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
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


def write_wav(path: Path, frames: int = 4410, rate: int = 44100, channels: int = 2) -> None:
    with wave.open(str(path), "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<hh", int(12000 * math.sin(i * 0.05)), int(-8000 * math.sin(i * 0.03))) for i in range(frames)))


def lmesh(data: bytes) -> dict:
    head = struct.unpack_from("<4s12I", data, 0)
    nv, nt, hn, cv, ct = head[2:7]
    o = 52
    pos = struct.unpack_from(f"<{3 * nv}f", data, o)
    o += 12 * nv * (1 + hn)
    idx = struct.unpack_from(f"<{3 * nt}I", data, o)
    return {"magic": head[0], "nv": nv, "nt": nt, "normals": hn, "cv": cv, "ct": ct, "report": head[7:13], "pos": pos, "idx": idx,
            "size_ok": len(data) == 52 + 4 * (3 * nv * (1 + hn) + 3 * nt + 3 * cv + 3 * ct) + ct}


def manifest(project: Path) -> dict:
    out = {}
    for line in (project / ".ludens/import/assets.manifest").read_text(encoding="utf-8").splitlines():
        p, k, h = line.split()
        out[p] = (k, h)
    return out


def artifact(project: Path, src: str) -> bytes:
    kind = "lmesh" if src.endswith((".glb", ".gltf")) else src.rsplit(".", 1)[1] if src.endswith((".mp3", ".flac")) else "lsound"
    return (project / ".ludens/import" / f"{manifest(project)[src][1]}.{kind}").read_bytes()


def add_rows(project: Path, rows: str) -> None:
    scene = project / "world.scene"
    scene.write_text(scene.read_text(encoding="utf-8") + rows, encoding="utf-8")


def main() -> int:
    os.environ["LUDENS_CORE"] = str(build_core.core())
    tmp = Path(tempfile.mkdtemp(prefix="ludens-import-"))
    try:
        src = tmp / "src"
        src.mkdir()
        gen_mesh.write(src / "rock.glb", 1000, False)
        gen_mesh.write(src / "hill.gltf", 200, True)
        write_wav(src / "beep.wav")
        files = [str(src / n) for n in ("rock.glb", "hill.gltf", "beep.wav")]

        p = tmp / "game"
        r = subprocess.run([*LUDENS, "new", str(p)], capture_output=True, text=True, check=False)
        check(r.returncode == 0, "ludens new")
        r = ludens(p, "import", *files)
        check(r.returncode == 0 and "3 imported, 0 unchanged, 0 failed" in r.stdout, "import: three assets imported" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        r = ludens(p, "import")
        check(r.returncode == 0 and "0 imported, 3 unchanged" in r.stdout, "a second import redoes nothing")

        q = tmp / "game2"
        subprocess.run([*LUDENS, "new", str(q)], capture_output=True, check=False)
        ludens(q, "import", *files)
        same = all(artifact(p, s) == artifact(q, s) for s in ("assets/rock.glb", "assets/hill.gltf", "assets/beep.wav"))
        check(same and manifest(p) == manifest(q), "two projects importing the same files get byte-identical artifacts and manifests")

        # the mesh: the source triangles as read, and a welded collision mesh
        m = lmesh(artifact(p, "assets/rock.glb"))
        pos, _, idx = gen_mesh.grid(1000)
        check(m["magic"] == b"LMSH" and m["size_ok"], ".lmesh header and size agree")
        check(m["nt"] == 1000 and list(m["idx"]) == idx, "draw mesh: 1000 triangles, indices as in the file")
        check(all(struct.pack("<f", a) == struct.pack("<f", b) for a, b in zip(m["pos"], pos, strict=True)), "draw mesh: positions bit-identical to the file's float32s")
        check(m["cv"] == 26 * 21 and m["report"][0] == 2000 - 546 and m["ct"] == 1000, f"collision mesh: 2000 split vertices welded to 26 x 21 = 546 ({m['cv']}), 1000 triangles kept")
        check(m["report"][4] == 2 * (25 + 20), f"collision mesh: the 90 boundary edges are open ({m['report'][4]})")
        g = lmesh(artifact(p, "assets/hill.gltf"))
        check(g["normals"] == 1 and g["nt"] == 200 and g["size_ok"], ".gltf with an embedded base64 buffer: 200 triangles, normals kept")

        # the sound: the same samples as scripts/assets/convert_wav.py
        ref = tmp / "beep_ref.lsound"
        subprocess.run([sys.executable, str(ROOT / "scripts/assets/convert_wav.py"), str(src / "beep.wav"), str(ref)], capture_output=True, check=True)
        a, b = ref.read_bytes(), artifact(p, "assets/beep.wav")
        ha, hb = struct.unpack_from("<I", a, 8)[0], struct.unpack_from("<I", b, 8)[0]
        ja, jb = json.loads(a[12:12 + ha]), json.loads(b[12:12 + hb])
        check(a[12 + ha:] == b[12 + hb:] and len(a) > 12 + ha, f"WAV: int16 samples identical to convert_wav.py ({(len(a) - 12 - ha) // 2} frames)")
        ja.pop("name")
        jb.pop("name")
        check(ja == jb, f"WAV: header fields equal apart from the name ({jb})")

        # a changed source is the only one imported again; its old artifact file is removed
        old = manifest(p)["assets/rock.glb"][1]
        gen_mesh.write(p / "assets/rock.glb", 1002, False)
        r = ludens(p, "import")
        check(r.returncode == 0 and "1 imported, 2 unchanged" in r.stdout and "assets/rock.glb" in r.stdout, "after changing rock.glb only it is imported again")
        check(not (p / f".ludens/import/{old}.lmesh").exists(), "the stale artifact of rock.glb is removed")

        # import settings: `<source>.import` beside the source; `ludens bake` imports again only what they change
        gen_mesh.write(p / "assets/rock.glb", 1000, False)  # back to the 25 x 20 grid: 546 vertices, 90 on the boundary
        r = ludens(p, "bake")
        before = lmesh(artifact(p, "assets/rock.glb"))
        check(r.returncode == 0 and "1 imported, 2 unchanged" in r.stdout and before["ct"] == 1000, "bake with no settings: rock.glb (changed) imported, 1000 collision triangles")
        (p / "assets/rock.glb.import").write_text("# collision budget for the rock\nsimplify_tris = 200\n", encoding="utf-8")
        t0 = time.perf_counter()
        r = ludens(p, "bake")
        bake_s = time.perf_counter() - t0
        after = lmesh(artifact(p, "assets/rock.glb"))
        check(r.returncode == 0 and "1 imported, 2 unchanged" in r.stdout, "bake after adding rock.glb.import: only rock.glb is imported again" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        # the boundary vertices are pinned (core 17.45), so this open grid stops above the budget of 200
        check(0 < after["ct"] < before["ct"] // 2 and after["nt"] == before["nt"] and after["idx"] == before["idx"],
              f"simplify_tris = 200: collision {before['ct']} -> {after['ct']} triangles, the draw mesh unchanged ({after['nt']}) [{bake_s:.2f} s]")
        line = next((ln for ln in r.stdout.splitlines() if ln.strip().startswith("assets/rock.glb:")), "")
        check(f"collision {after['ct']} tris" in line and "simplify_tris = 200" in line, f"bake prints the mesh's bake and its settings: {line.strip()}")
        r = ludens(p, "bake")
        check(r.returncode == 0 and "0 imported, 3 unchanged" in r.stdout, "a second bake imports nothing")
        (p / "assets/rock.glb.import").write_text("simplify_tris = 200\nsimplify_error = 0.01\n", encoding="utf-8")
        r = ludens(p, "bake")
        capped = lmesh(artifact(p, "assets/rock.glb"))
        check(r.returncode == 0 and "1 imported, 2 unchanged" in r.stdout and after["ct"] < capped["ct"] < before["ct"],
              f"adding simplify_error = 0.01 imports rock.glb again and stops the collapses earlier ({capped['ct']} triangles)")
        for text, why in (("simplify_tris = lots\n", "settings line 1: `simplify_tris` must be a number, got `lots`"),
                          ("simplify_tris = 10.5\n", "`simplify_tris` must be a whole number"),
                          ("# ok\nactive_angle_deg = 200\n", "settings line 2: `active_angle_deg` = 200 is outside"),
                          ("weld = 1\n", "unknown key `weld` (mesh settings: weld_tol, simplify_tris, simplify_error, active_angle_deg)"),
                          ("simplify_tris = 5\nsimplify_tris = 6\n", "settings line 2: `simplify_tris` again (first on line 1)"),
                          ("simplify_tris\n", "settings line 1: expected `key = value`")):
            (p / "assets/rock.glb.import").write_text(text, encoding="utf-8")
            r = ludens(p, "bake")
            check(r.returncode != 0 and "assets/rock.glb:" in r.stderr and why in r.stderr, f"bad settings fail naming the asset and line: {why}")
        (p / "assets/beep.wav.import").write_text("gain = 2\n", encoding="utf-8")
        r = ludens(p, "import")
        check(r.returncode != 0 and "assets/beep.wav:" in r.stderr and "WAV takes no import settings (got `gain`)" in r.stderr, "a WAV with settings fails: WAV takes none")
        (p / "assets/beep.wav.import").unlink()
        (p / "assets/rock.glb.import").write_text("simplify_tris = 200\n", encoding="utf-8")
        r = ludens(p, "bake")
        check(r.returncode == 0 and lmesh(artifact(p, "assets/rock.glb")) == after, "the same settings again give the same artifact as the first bake")

        # MP3 and FLAC: checked and kept compressed (the game streams them, docs/audio-streaming.md)
        stream = ROOT / "tests/data/stream"
        r = ludens(p, "import", str(stream / "calm.mp3"), str(stream / "calm.flac"))
        check(r.returncode == 0 and "2 imported" in r.stdout, "import calm.mp3 and calm.flac" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        check(artifact(p, "assets/calm.mp3") == (stream / "calm.mp3").read_bytes() and artifact(p, "assets/calm.flac") == (stream / "calm.flac").read_bytes(),
              f"the MP3 ({(stream / 'calm.mp3').stat().st_size} B) and FLAC ({(stream / 'calm.flac').stat().st_size} B) artifacts are the source bytes")
        mp3 = (stream / "calm.mp3").read_bytes()
        flac = (stream / "calm.flac").read_bytes()
        abad = tmp / "abad"
        subprocess.run([*LUDENS, "new", str(abad)], capture_output=True, check=False)
        (tmp / "cut.mp3").write_bytes(mp3[:len(mp3) - 100])
        (tmp / "text.mp3").write_bytes(b"ID3" + b"\0" * 7 + b"hello, not audio" * 8)
        (tmp / "wav.flac").write_bytes(b"RIFF" + flac[4:])
        (tmp / "short.flac").write_bytes(flac[:30])
        (tmp / "empty.mp3").write_bytes(b"")
        r = ludens(abad, "import", *[str(tmp / n) for n in ("cut.mp3", "text.mp3", "wav.flac", "short.flac", "empty.mp3")])
        check(r.returncode != 0 and "5 failed" in r.stdout, "five broken MP3 / FLAC files fail")
        for n, why in (("cut.mp3", "truncated"), ("text.mp3", "no MPEG layer III frame header"), ("wav.flac", "fLaC"),
                       ("short.flac", "too short for a STREAMINFO block"), ("empty.mp3", "source is empty")):
            check(f"assets/{n}:" in r.stderr and why in r.stderr, f"{n} fails naming the file: {why}")

        # bad sources fail with their name; the good ones still import
        bad = tmp / "bad"
        subprocess.run([*LUDENS, "new", str(bad)], capture_output=True, check=False)
        (tmp / "empty.glb").write_bytes(b"")
        (tmp / "junk.glb").write_bytes(b"not a glb at all")
        (tmp / "ext.gltf").write_text('{"asset":{"version":"2.0"},"buffers":[{"uri":"ext.bin","byteLength":4}],"meshes":[]}', encoding="utf-8")
        (tmp / "broken.gltf").write_text('{"asset": {', encoding="utf-8")
        (tmp / "noise.wav").write_bytes(b"RIFX0000WAVE")
        trunc = tmp / "trunc.glb"
        gen_mesh.write(trunc, 50, False)
        data = bytearray(trunc.read_bytes())
        js_len = struct.unpack_from("<I", data, 12)[0]
        js = json.loads(data[20:20 + js_len])
        js["accessors"][0]["count"] = 10_000
        new_js = json.dumps(js, separators=(",", ":")).encode()
        new_js += b" " * (-len(new_js) % 4)
        rest = data[20 + js_len:]
        trunc.write_bytes(struct.pack("<III", 0x46546C67, 2, 20 + len(new_js) + len(rest)) + struct.pack("<II", len(new_js), 0x4E4F534A) + new_js + rest)
        names = ["empty.glb", "junk.glb", "ext.gltf", "broken.gltf", "noise.wav", "trunc.glb"]
        r = ludens(bad, "import", str(src / "beep.wav"), *[str(tmp / n) for n in names])
        err = r.stderr
        check(r.returncode != 0 and "6 failed" in r.stdout and "1 imported" in r.stdout, "six bad sources fail, the good WAV still imports, exit code non-zero")
        for n, why in (("empty.glb", "source is empty"), ("junk.glb", "no `glTF` magic"), ("ext.gltf", "external file `ext.bin`"),
                       ("broken.gltf", "json:"), ("noise.wav", "not a RIFF WAVE"), ("trunc.glb", "runs past the end")):
            check(f"assets/{n}:" in err and why in err, f"{n} fails naming the file: {why}")
        r = ludens(bad, "import", str(ROOT / "README.md"))
        check(r.returncode != 0 and "no importer for README.md" in r.stderr, "a file no importer takes is refused before anything is copied")

        # pack: exactly the assets the scene names
        add_rows(p, "asset.rock = assets/rock.glb\nasset.beep = assets/beep.wav\n")
        r = ludens(p, "check")
        check(r.returncode == 0, "check passes with two imported assets named" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        r = ludens(p, "pack", "-o", str(tmp / "out"))
        packed = sorted(f.name for f in (tmp / "out/assets").iterdir())
        mm = manifest(p)
        want = sorted([f"{mm['assets/rock.glb'][1]}.lmesh", f"{mm['assets/beep.wav'][1]}.lsound", "index.txt"])
        check(r.returncode == 0 and packed == want, f"pack: the two named artifacts and index.txt, by hash ({len(packed)} files)")
        check(not any(mm["assets/hill.gltf"][1] in f for f in packed), "pack: hill.gltf, imported but not named by the scene, is not packed")
        index = (tmp / "out/assets/index.txt").read_text(encoding="utf-8").split("\n")
        check(index[0].startswith("rock " + mm["assets/rock.glb"][1]) and index[1].startswith("beep "), "index.txt lists the names in scene order")

        # the rows survive an editor command, and the asset rows do not change the simulation
        h = ludens(p, "list").stdout.split()
        r = ludens(p, "cmd", "move_body", h[1], "0", "3", "0")
        check(r.returncode == 0 and "asset.rock = assets/rock.glb" in (p / "world.scene").read_text(encoding="utf-8"), "asset rows are kept when `ludens cmd` saves the scene")
        r1 = ludens(p, "run", "120")
        subprocess.run([*LUDENS, "--project", str(q), "cmd", "move_body", h[1], "0", "3", "0"], capture_output=True, check=False)
        r2 = ludens(q, "run", "120")
        check(r1.returncode == 0 and r1.stdout.split()[:2] == r2.stdout.split()[:2], f"run 120: same world hash with and without asset rows ({r1.stdout.split()[1] if r1.stdout else '?'})")

        # check names what is wrong
        add_rows(p, "asset.gone = assets/gone.glb\n")
        r = ludens(p, "check")
        check(r.returncode != 0 and "asset.gone: no file assets/gone.glb" in r.stderr, "check: a named asset that does not exist")
        (p / "world.scene").write_text((p / "world.scene").read_text(encoding="utf-8").replace("asset.gone = assets/gone.glb\n", ""), encoding="utf-8")
        write_wav(p / "assets/beep.wav", frames=100)
        r = ludens(p, "check")
        check(r.returncode != 0 and "asset.beep: assets/beep.wav changed since it was imported" in r.stderr, "check: a source changed after the import")
        r = ludens(p, "pack", "-o", str(tmp / "out2"))
        check(r.returncode != 0 and not (tmp / "out2/assets").exists(), "pack refuses a stale asset and writes nothing")
        add_rows(p, "asset.bad/name = assets/beep.wav\n")
        r = ludens(p, "check")
        check(r.returncode != 0 and "asset.bad/name" in r.stderr, "check: a malformed asset row names its line")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"import: {passed} / {passed + failed} checks")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
