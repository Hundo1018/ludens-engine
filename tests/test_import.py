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
fixtures (kept byte for byte; truncated or foreign files fail). Then 30 meshes past every limit (NaN and infinite
positions, counts and offsets up to 2^63, negative and fractional counts, 4 GB headers, JSON nested 200000 deep, an
8 MB string, coordinates of 3e38 and 1e-45, every vertex at one point): each ends in an error naming the file or in an
artifact, never a crash. A physics capture (`ludens capture`) imports as a simulation cache, byte for byte; 13 chosen
and 187 random damaged copies of it each end in an error or an artifact, never a crash. Blender's Alembic and OpenVDB's
files (tests/data/simcache) import, a VDB grid is picked by `.import` settings, and `ludens preview` lists and draws them
(the readers themselves: tests/sim_cache_import.mojo)."""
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
    kind = "lmesh" if src.endswith((".glb", ".gltf")) else src.rsplit(".", 1)[1] if src.endswith((".mp3", ".flac", ".cap", ".ldpc", ".vdb", ".abc", ".ltexture", ".ktx2", ".latlas", ".ltilemap", ".lcharacter", ".bin")) else "lenv" if src.endswith(".hdr") else "lsound"
    return (project / ".ludens/import" / f"{manifest(project)[src][1]}.{kind}").read_bytes()


def add_rows(project: Path, rows: str) -> None:
    scene = project / "world.scene"
    scene.write_text(scene.read_text(encoding="utf-8") + rows, encoding="utf-8")


def glb(doc: dict, blob: bytes, length: int | None = None, json_len: int | None = None) -> bytes:
    js = json.dumps(doc, separators=(",", ":")).encode("utf-8")
    js += b" " * (-len(js) % 4)
    blob += b"\0" * (-len(blob) % 4)
    total = 12 + 8 + len(js) + 8 + len(blob)
    return (struct.pack("<III", 0x46546C67, 2, total if length is None else length) + struct.pack("<II", len(js) if json_len is None else json_len, 0x4E4F534A)
            + js + struct.pack("<II", len(blob), 0x004E4942) + blob)


def extreme_meshes() -> list[tuple[str, bytes, str | None]]:
    """Meshes past every limit (#12: \"bad file, empty file, oversized mesh: an error, not a crash\"): (file name, bytes,
    the error it must name, or None when importing it may also succeed). Counts and offsets run up to 2^63, beyond what
    the buffer holds, so a size computed from them overflows if it is not checked first."""
    pos, nrm, idx = gen_mesh.grid(50)

    def doc(mut=None, positions=None, indices=None):
        d, blob = gen_mesh.gltf_doc(positions if positions is not None else pos, nrm, indices if indices is not None else idx, False, None)
        if positions is not None:  # min / max would carry NaN or Infinity into the JSON, which is then not JSON
            d["accessors"][0].pop("min")
            d["accessors"][0].pop("max")
        if mut:
            mut(d)
        return d, blob

    out: list[tuple[str, bytes, str | None]] = []
    nan = list(pos)
    nan[4] = float("nan")
    out.append(("nan.glb", glb(*doc(positions=nan)), "is not a finite position"))
    inf = list(pos)
    inf[0] = float("inf")
    out.append(("inf.glb", glb(*doc(positions=inf)), "is not a finite position"))
    out.append(("ninf.glb", glb(*doc(positions=[-math.inf if i == 7 else v for i, v in enumerate(pos)])), "is not a finite position"))

    def acc(i, **kw):
        def f(d):
            d["accessors"][i].update(kw)
        return f

    def view(i, **kw):
        def f(d):
            d["bufferViews"][i].update(kw)
        return f
    out.append(("no_tris.glb", glb(*doc(acc(1, count=0))), None))
    out.append(("pos_2e53.glb", glb(*doc(acc(0, count=2**53))), "runs past the end"))  # the largest count a JSON number holds exactly
    out.append(("pos_2e61.glb", glb(*doc(acc(0, count=2**61))), "whole number 0 .. 2^53"))  # 2^61 * 12 would wrap past 2^63
    out.append(("pos_wrap.glb", glb(*doc(acc(0, count=(2**64 + 2 * 12) // 12))), None))  # (count - 1) * 12 wraps to just past 0
    out.append(("pos_2e63.glb", glb(*doc(acc(0, count=2**63 - 1))), None))
    out.append(("idx_2e62.glb", glb(*doc(acc(1, count=3 * 2**61))), None))
    out.append(("neg_count.glb", glb(*doc(acc(0, count=-1))), None))
    out.append(("off_2e63.glb", glb(*doc(acc(0, byteOffset=2**63 - 16))), None))
    out.append(("neg_off.glb", glb(*doc(acc(0, byteOffset=-12))), None))
    out.append(("view_2e64.glb", glb(*doc(view(0, byteLength=2**64))), None))
    out.append(("view_neg.glb", glb(*doc(view(1, byteOffset=-4, byteLength=8))), None))
    out.append(("stride_huge.glb", glb(*doc(view(0, byteStride=2**62))), "byteStride"))
    out.append(("stride_small.glb", glb(*doc(view(0, byteStride=4))), "byteStride"))
    out.append(("bad_view_index.glb", glb(*doc(acc(0, bufferView=2**40))), None))
    out.append(("bad_buffer_index.glb", glb(*doc(view(0, buffer=-1))), None))
    out.append(("float_count.glb", glb(*doc(acc(0, count=1.5))), None))
    out.append(("string_count.glb", glb(*doc(acc(0, count="1000"))), None))
    out.append(("idx_eq_nverts.glb", glb(*doc(indices=[*idx[:-1], len(pos) // 3])), "vertex count"))
    out.append(("len_4g.glb", glb(*doc(), length=0xFFFFFFFF), "header length"))
    out.append(("json_4g.glb", glb(*doc(), json_len=0xFFFFFFF0), None))
    out.append(("deep.gltf", (b"[" * 200_000), None))
    out.append(("deep_obj.gltf", b'{"a":' * 100_000, None))
    out.append(("long_string.gltf", b'{"asset":{"version":"2.0","generator":"' + b"x" * 8_000_000 + b'"}}', None))
    # finite but extreme coordinates, and every triangle collapsed to one point: import may succeed, it must not crash
    out.append(("huge_coords.glb", glb(*doc(positions=[3.0e38 if i % 3 == 0 else -3.0e38 for i in range(len(pos))])), "within 1e30"))
    out.append(("edge_coords.glb", glb(*doc(positions=[1e30 * (1 - 2 * (i % 2)) * 0.999 for i in range(len(pos))])), None))
    out.append(("tiny_coords.glb", glb(*doc(positions=[1e-45 * (i % 5) for i in range(len(pos))])), None))
    out.append(("one_point.glb", glb(*doc(positions=[1.0] * len(pos))), None))
    return out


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
                          ("weld = 1\n", "unknown key `weld` (mesh settings: weld_tol, simplify_tris, simplify_error, active_angle_deg, nodes)"),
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

        # bad sources fail with their name; the good ones still import (each extreme mesh below runs in this project too)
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
        # past every limit: each extreme mesh is imported alone, so a crash shows up as that file's exit code
        crashed, outcomes = [], {}
        for n, data, why in extreme_meshes():
            (tmp / n).write_bytes(data)
            shutil.rmtree(bad / "assets", ignore_errors=True)  # `import` takes every file in assets/: keep each case alone
            (bad / "assets").mkdir()
            t0 = time.perf_counter()
            r = ludens(bad, "import", str(tmp / n))
            ms = (time.perf_counter() - t0) * 1000
            ok = 0 <= r.returncode < 128 and "Segmentation" not in r.stderr and "Traceback" not in r.stderr
            if not ok:
                crashed.append(f"{n} (exit {r.returncode}: {r.stderr.strip()[-200:]})")
            outcomes[n] = ("imported" if r.returncode == 0 else "error", ms)
            if why is not None:
                check(r.returncode != 0 and f"assets/{n}:" in r.stderr and why in r.stderr, f"{n} fails naming the file: {why}")
            elif r.returncode != 0:
                said = next((ln for ln in r.stderr.splitlines() if f"assets/{n}:" in ln), "")
                check(bool(said), f"{n} fails naming the file ({said.split(': ', 1)[-1][:110] if said else 'no message: ' + r.stderr[-200:]})")
        check(not crashed, f"{len(outcomes)} extreme meshes: no crash, every one ends with an error or an artifact" + (": " + "; ".join(crashed) if crashed else ""))
        slow = max(outcomes.items(), key=lambda kv: kv[1][1])
        check(slow[1][1] < 30_000, f"the slowest extreme mesh takes {slow[1][1]:.0f} ms ({slow[0]})")
        print("  extreme meshes:", ", ".join(f"{n} {o} {ms:.0f} ms" for n, (o, ms) in outcomes.items()))
        # simulation caches: a physics capture (`ludens capture`) imports as itself; 300 damaged copies never crash
        cap = tmp / "fall.cap"
        r = ludens(p, "capture", "120", "-o", str(cap))
        check(r.returncode == 0 and cap.is_file(), "ludens capture 120 frames" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        cap_bytes = cap.read_bytes() if cap.is_file() else b""
        shutil.rmtree(bad / "assets", ignore_errors=True)
        (bad / "assets").mkdir()
        r = ludens(bad, "import", str(cap))
        check(r.returncode == 0 and artifact(bad, "assets/fall.cap") == cap_bytes, f"a capture imports byte for byte ({len(cap_bytes)} bytes)" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        crashed, kinds, rng = [], {"imported": 0, "error": 0}, __import__("random").Random(12)
        n_frames = struct.unpack_from("<q", cap_bytes, 24)[0] if len(cap_bytes) >= 32 else 0
        damaged: list[tuple[str, bytes]] = [
            ("empty", b""), ("header only", cap_bytes[:32]), ("one byte short", cap_bytes[:-1]), ("one byte more", cap_bytes + b"\0"),
            ("frames 0", cap_bytes[:24] + struct.pack("<q", 0) + cap_bytes[32:]),
            ("frames -1", cap_bytes[:24] + struct.pack("<q", -1) + cap_bytes[32:]),
            ("frames 2^62", cap_bytes[:24] + struct.pack("<q", 2**62) + cap_bytes[32:]),
            ("frames 2^63-1", cap_bytes[:24] + struct.pack("<q", 2**63 - 1) + cap_bytes[32:]),
            ("frames + 1", cap_bytes[:24] + struct.pack("<q", n_frames + 1) + cap_bytes[32:]),
            ("first frame 2^62 bytes", cap_bytes[:32] + struct.pack("<q", 2**62) + cap_bytes[40:]),
            ("first frame -8 bytes", cap_bytes[:32] + struct.pack("<q", -8) + cap_bytes[40:]),
            ("version 99", cap_bytes[:8] + struct.pack("<q", 99) + cap_bytes[16:]),
            ("bad magic", b"\xff" * 8 + cap_bytes[8:]),
        ]
        for i in range(187):
            b = bytearray(cap_bytes)
            if i % 3 == 0:  # cut at a random byte
                b = b[:rng.randrange(len(b))]
            else:  # 1 to 8 random bytes changed
                for _ in range(rng.randint(1, 8)):
                    b[rng.randrange(len(b))] = rng.randrange(256)
            damaged.append((f"fuzz {i}", bytes(b)))
        t0 = time.perf_counter()
        for label, data in damaged:
            shutil.rmtree(bad / "assets", ignore_errors=True)
            (bad / "assets").mkdir()
            f = tmp / "dmg.cap"
            f.write_bytes(data)
            r = ludens(bad, "import", str(f))
            if not (0 <= r.returncode < 128) or "Traceback" in r.stderr or (r.returncode and "assets/dmg.cap:" not in r.stderr):
                crashed.append(f"{label} (exit {r.returncode}: {r.stderr.strip()[-160:]!r})")
            kinds["imported" if r.returncode == 0 else "error"] += 1
        took = time.perf_counter() - t0
        named = [d for d in damaged[:13] if d[0] != "one byte more"]
        check(not crashed, f"{len(damaged)} damaged captures (13 chosen, 187 random): no crash, each an error naming the file or an artifact"
              f" ({kinds['error']} errors, {kinds['imported']} imported, {took:.1f} s)" + (": " + "; ".join(crashed[:5]) if crashed else ""))
        check(len(named) == 12, "the 12 chosen damaged headers and lengths are among them")
        shutil.rmtree(bad / "assets", ignore_errors=True)
        (bad / "assets").mkdir()
        for label, data in damaged[:13]:
            f = tmp / "dmg.cap"
            f.write_bytes(data)
            r = ludens(bad, "import", str(f))
            shutil.rmtree(bad / "assets", ignore_errors=True)
            (bad / "assets").mkdir()
            check(r.returncode != 0, f"damaged capture `{label}` is refused: {next((ln.split(': ', 1)[-1] for ln in r.stderr.splitlines() if 'assets/dmg.cap:' in ln), r.stderr[-120:])[:120]}")
        # simulation caches from other tools (tests/data/simcache, made by OpenVDB and Blender): import and preview
        sim = ROOT / "tests/data/simcache"
        shutil.rmtree(bad / "assets", ignore_errors=True)
        (bad / "assets").mkdir()
        r = ludens(bad, "import", str(sim / "scene.abc"), str(sim / "smoke.vdb"), str(sim / "sphere.vdb"))
        check(r.returncode == 0 and artifact(bad, "assets/sphere.vdb") == (sim / "sphere.vdb").read_bytes()
              and len(artifact(bad, "assets/smoke.vdb")) < (sim / "smoke.vdb").stat().st_size and artifact(bad, "assets/scene.abc")[:5] == b"Ogawa",
              "ludens import: Blender's Alembic (baked), a 3-grid smoke VDB (density kept, smaller) and a level set (byte for byte)"
              + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        (bad / "assets/smoke.vdb.import").write_text("grid = velocity\n", encoding="utf-8")
        r = ludens(bad, "bake")
        check(r.returncode != 0 and "Tree_vec3s_5_4_3" in r.stderr and "assets/smoke.vdb" in r.stderr, "bake: grid = velocity fails naming the file and the grid type")
        (bad / "assets/smoke.vdb.import").write_text("grid = temperature\n", encoding="utf-8")
        r = ludens(bad, "bake")
        check(r.returncode == 0, "bake: grid = temperature imports again" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        png = tmp / "scene.png"
        r = ludens(bad, "preview", str(sim / "scene.abc"), "-o", str(png), "--frame", "6")
        check(r.returncode == 0 and "Ball: mesh, 12 frames, 12 .. 12 vertices, 20 faces" in r.stdout and png.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n",
              "ludens preview scene.abc --frame 6: the objects listed, a PNG written" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        r = ludens(bad, "preview", str(bad / "assets/smoke.vdb"))
        check(r.returncode == 0 and "kept temperature" in r.stdout and "grid velocity: Tree_vec3s_5_4_3" in r.stdout,
              "ludens preview reads the asset's .import settings (kept temperature)" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        r = ludens(bad, "preview", str(ROOT / "README.md"))
        check(r.returncode != 0 and "no preview" in r.stderr, "ludens preview of a file that is not a cache is refused")
        r = ludens(bad, "import", str(ROOT / "README.md"))
        check(r.returncode != 0 and "no importer for README.md" in r.stderr, "a file no importer takes is refused before anything is copied")

        # what a game reads itself (#321): kept byte for byte, damaged ones refused by name
        shutil.rmtree(bad / "assets", ignore_errors=True)
        (bad / "assets").mkdir()
        grid = (ROOT / "assets/starter/grid_dark.ltexture").read_bytes()
        (tmp / "room.bin").write_bytes(b"\0\1\2")
        r = ludens(bad, "import", str(ROOT / "assets/starter/grid_dark.ltexture"), str(tmp / "room.bin"))
        check(r.returncode == 0 and artifact(bad, "assets/grid_dark.ltexture") == grid and artifact(bad, "assets/room.bin") == b"\0\1\2",
              "a texture and a game's own file are kept byte for byte" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        add_rows(bad, "asset.wall = assets/grid_dark.ltexture\nasset.room = assets/room.bin\n")
        r = ludens(bad, "pack", "-o", str(tmp / "own"))
        own = {ln.split()[0]: ln.split()[1] for ln in (tmp / "own/assets/index.txt").read_text(encoding="utf-8").splitlines()} if r.returncode == 0 else {}
        check(own.get("wall", "").endswith(".ltexture") and own.get("room", "").endswith(".bin") and (tmp / "own/assets" / own["wall"]).read_bytes() == grid,
              f"and packed under their names: {own}" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        for file, data, label in [
            ("bad.ltexture", grid[:-1], "one byte short"), ("bad.ltexture", b"LTEX", "four bytes"), ("bad.ltexture", b"", "empty"),
            ("bad.ltexture", grid[:8] + b"\xff" * 8 + grid[16:], "2^32 - 1 a side"), ("bad.ltexture", grid[:16] + b"\xff" * 4 + grid[20:], "2^32 - 1 levels"),
            ("bad.latlas", grid, "a texture named .latlas"), ("bad.bin", b"", "an empty data file"),
        ]:
            (tmp / file).write_bytes(data)
            r = ludens(bad, "import", str(tmp / file))
            check(r.returncode == 1 and f"assets/{file}" in r.stderr, f"{label} is refused: {r.stderr.strip().splitlines()[-1][:110] if r.stderr.strip() else r.returncode}")
            (bad / "assets" / file).unlink(missing_ok=True)

        # a compressed texture (#312): kept as it is too, its blocks read once
        zipped, flat = ((ROOT / f"tests/data/ktx2/{n}.ktx2").read_bytes() for n in ("paint_u", "line_n"))
        r = ludens(bad, "import", str(ROOT / "tests/data/ktx2/paint_u.ktx2"), str(ROOT / "tests/data/ktx2/paint_e.ktx2"))
        check(r.returncode == 0 and artifact(bad, "assets/paint_u.ktx2") == zipped and artifact(bad, "assets/paint_e.ktx2") == (ROOT / "tests/data/ktx2/paint_e.ktx2").read_bytes(),
              "two .ktx2 textures, UASTC and ETC1S, are kept byte for byte" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        for data, label in [(zipped[:-9], "nine bytes short"), (zipped[:40], "only a header"), (grid, "a .ltexture named .ktx2"), (flat[:-16] + b"\x45" + bytes(15), "a block of no UASTC mode")]:
            (tmp / "bad.ktx2").write_bytes(data)
            r = ludens(bad, "import", str(tmp / "bad.ktx2"))
            check(r.returncode == 1 and "assets/bad.ktx2" in r.stderr, f"{label} is refused: {r.stderr.strip().splitlines()[-1][:110] if r.stderr.strip() else r.returncode}")
            (bad / "assets/bad.ktx2").unlink(missing_ok=True)

        # the whole starter pack (#155) through import and pack: a game gets every file as it is in assets/starter/
        sp = tmp / "starter"
        ludens(tmp, "new", str(sp))
        pack_files = sorted(p for p in (ROOT / "assets/starter").iterdir() if p.suffix.startswith(".l"))
        r = ludens(sp, "import", *map(str, pack_files))
        kept = [p.name for p in pack_files if r.returncode == 0 and artifact(sp, f"assets/{p.name}") == p.read_bytes()]
        check(len(pack_files) == 20 and len(kept) == 20, f"the starter pack's {len(pack_files)} files import, {len(kept)} byte for byte" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        add_rows(sp, "".join(f"asset.{p.stem} = assets/{p.name}\n" for p in pack_files))
        r = ludens(sp, "pack", "-o", str(tmp / "starter_out"))
        idx = {ln.split()[0]: ln.split()[1] for ln in (tmp / "starter_out/assets/index.txt").read_text(encoding="utf-8").splitlines()} if r.returncode == 0 else {}
        same = [p.name for p in pack_files if idx.get(p.stem, "").endswith(p.suffix) and (tmp / "starter_out/assets" / idx[p.stem]).read_bytes() == p.read_bytes()]
        check(len(same) == 20, f"and pack under their names: {len(same)} of {len(pack_files)}" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        meshes = sorted((ROOT / "assets/starter/src").glob("*.glb"))
        r = ludens(sp, "import", *map(str, meshes))
        check(r.returncode == 0 and all(artifact(sp, f"assets/{p.name}")[:4] == b"LMSH" for p in meshes), f"its {len(meshes)} .glb sources import as meshes")

        # a photo of the surroundings (#313): one cube of the picture and its blurred levels, by its settings
        sky = (ROOT / "tests/data/look_sky.hdr").read_bytes()
        side = bad / "assets/sky.hdr.import"
        (tmp / "sky.hdr").write_bytes(sky)
        r = ludens(bad, "import", str(tmp / "sky.hdr"))
        a = artifact(bad, "assets/sky.hdr") if r.returncode == 0 else b""
        check(a[:4] == b"LENV" and struct.unpack_from("<3I", a, 4) == (1, 64, 3) and len(a) == 160 + 24 * (4096 + 1024 + 256),
              "a 128 x 64 panorama: faces of 64 texels, three levels" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        check(a == (ROOT / "tests/data/look_sky.lenv").read_bytes(), "tests/data/look_sky.lenv is what the importer makes of look_sky.hdr")
        side.write_text("size = 128\nturn = 90\nlimit = 2\n", encoding="utf-8")
        r = ludens(bad, "import")
        b = artifact(bad, "assets/sky.hdr")
        check(r.returncode == 0 and struct.unpack_from("<I", b, 8)[0] == 128 and b != a, "its settings: size, turn, limit")
        for text, why in (("size = 65", "power of two"), ("size = 32", "outside"), ("size = 2048", "outside"), ("limit = 0", "outside"), ("turn = x", "a number"), ("blur = 1", "unknown key")):
            side.write_text(text + "\n", encoding="utf-8")
            r = ludens(bad, "import")
            check(r.returncode == 1 and why in r.stderr, f"`{text}` is refused: {r.stderr.strip().splitlines()[-1][:110] if r.stderr.strip() else r.returncode}")
        side.unlink()
        check(ludens(bad, "import").returncode == 0, "without settings again")
        add_rows(bad, "asset.sky = assets/sky.hdr\n")
        r = ludens(bad, "pack", "-o", str(tmp / "own2"))
        check(r.returncode == 0 and any(ln.startswith("sky ") and ".lenv " in ln for ln in (tmp / "own2/assets/index.txt").read_text(encoding="utf-8").splitlines()),
              "packed as sky.lenv" + ("" if r.returncode == 0 else ": " + r.stderr[-300:]))
        size = sky.index(b"-Y")
        for data, label in [
            (b"", "an empty photo"), (sky[:-1], "one byte short"), (sky[:size], "a header alone"), (sky[:size] + b"-Y 128 +X 64\n" + sky[size + 13:], "higher than wide"),
            (sky[:size] + b"-Y 16384 +X 16384\n" + sky[size + 13:], "a size of 3 GB"), (b"\x89PNG" + sky[4:], "a PNG named .hdr"),
        ]:
            (tmp / "bad.hdr").write_bytes(data)
            r = ludens(bad, "import", str(tmp / "bad.hdr"))
            check(r.returncode == 1 and "assets/bad.hdr" in r.stderr, f"{label} is refused: {r.stderr.strip().splitlines()[-1][:110] if r.stderr.strip() else r.returncode}")
            (bad / "assets/bad.hdr").unlink(missing_ok=True)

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
