#!/usr/bin/env python3
"""Compressed glTF (#312): Draco, meshopt and KHR_mesh_quantization through `ludens-core gltf-expand`, `ludens import` and
scripts/assets/convert_glb.py.

    pixi run -e wasm test-gltf-codecs

The files of tests/data/gltf come from the official encoders and expected.json from the official decoders
(scripts/gltf_codec_check.mjs --keep; it also runs the 600 larger cases that are not kept here). Checked:
  - every accessor has the bytes the official decoder gives;
  - damaged files (cut short, bytes changed, counts that lie) end with an error or a file, never a crash, a hang or more
    than 1 GB of memory;
  - an extension the reader does not know is refused by name;
  - whole-number meshes land where the nodes put them: moved, turned, stretched, mirrored, shown twice, skinned;
  - the starter humanoid comes out of convert_glb.py with the same surface and the same animated joints, compressed or not."""
import hashlib
import json
import math
import os
import random
import resource
import struct
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "tests/data/gltf"
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts/assets"))
import build_core  # noqa: E402
import convert_glb  # noqa: E402

LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
results: list[bool] = []


def check(cond, label: str) -> None:
    results.append(bool(cond))
    if not cond:
        print("FAIL " + label)


def chunks(data: bytes) -> tuple[dict, bytes]:
    n = struct.unpack_from("<I", data, 12)[0]
    return json.loads(data[20:20 + n]), data[28 + n:]


def glb(doc: dict, blob: bytes) -> bytes:
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    blob += b"\0" * (-len(blob) % 4)
    return struct.pack("<5I", 0x46546C67, 2, 28 + len(js) + len(blob), len(js), 0x4E4F534A) + js + struct.pack("<2I", len(blob), 0x004E4942) + blob


def expand(data: bytes, where: Path, name: str) -> tuple[int, str, bytes]:
    """(exit code, error text, expanded file) under a limit of 1 GB and 20 s. A signal is a negative code; a hang is 999."""
    src, out = where / f"{name}.in.glb", where / f"{name}.out.glb"
    src.write_bytes(data)
    try:
        r = subprocess.run([str(build_core.core()), "gltf-expand", str(src), str(out)], capture_output=True, text=True, errors="replace", timeout=20, check=False,
                           preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_DATA, (1 << 30, 1 << 30)))
    except subprocess.TimeoutExpired:
        return 999, "no end after 20 s", b""
    got = out.read_bytes() if out.exists() else b""
    src.unlink()
    out.unlink(missing_ok=True)
    return r.returncode, (r.stderr or r.stdout).strip(), got


def element_bytes(doc: dict, blob: bytes, index: int) -> bytes:
    acc, view = doc["accessors"][index], doc["bufferViews"][doc["accessors"][index]["bufferView"]]
    size = convert_glb.COMPONENT[acc["componentType"]][1] * convert_glb.NCOMP[acc["type"]]
    start, stride = view.get("byteOffset", 0) + acc.get("byteOffset", 0), view.get("byteStride", size)
    return b"".join(blob[start + i * stride:start + i * stride + size] for i in range(acc["count"]))


def official(tmp: Path) -> None:
    for name, want in json.loads((DATA / "expected.json").read_text(encoding="utf-8")).items():
        code, err, out = expand((DATA / name).read_bytes(), tmp, name)
        check(code == 0, f"{name}: {err}")
        if code == 0:
            doc, blob = chunks(out)
            for acc, sha in want.items():
                check(hashlib.sha256(element_bytes(doc, blob, int(acc))).hexdigest() == sha, f"{name}: accessor {acc} is what the official decoder gives")


def damaged(tmp: Path) -> None:
    rng = random.Random(312)
    cases: list[tuple[str, bytes, str | None]] = []
    for path in sorted(DATA.glob("*.glb")):
        doc, blob = chunks(path.read_bytes())
        for k in range(12):  # the data cut short, the file itself whole
            cases.append((f"{path.stem}.cut{k}", glb(doc, blob[:len(blob) * k // 12]), "past the end"))
        for k in range(40):
            bad = bytearray(blob)
            for _ in range(1 if k % 2 else 8):
                # half of the changes near the start, where the headers and counts are
                bad[rng.randrange(min(64, len(bad)) if k % 4 < 2 else len(bad))] = rng.randrange(256)
            cases.append((f"{path.stem}.flip{k}", glb(doc, bytes(bad)), None))
        text = json.dumps(doc)
        for k, lie in enumerate((0, 1, 3, 2**24, 149_999_997, 2**31, 2**53)):
            d = json.loads(text)
            for v in d["bufferViews"]:
                for e in v.get("extensions", {}).values():
                    e["count"] = lie
                    v["byteLength"] = lie * e["byteStride"]
            for a in d["accessors"]:
                a["count"] = lie
            cases.append((f"{path.stem}.count{k}", glb(d, blob), None))
    with ThreadPoolExecutor(os.cpu_count()) as pool:
        for (name, _, want), (code, err, _) in zip(cases, pool.map(lambda c: expand(c[1], tmp, c[0]), cases), strict=True):
            check(code in (0, 1) and "ABORT" not in err and (code == 0 or err), f"{name}: exit {code}: {err[:200]}")
            check(want is None or (code == 1 and want in err), f"{name}: `{want}` in `{err[:200]}`")
    print(f"  {len(cases)} damaged files")


def quantized(nodes: list, *, skin: bool = False, required: str = "KHR_mesh_quantization") -> bytes:
    """A flat L of two triangles as normalized 16-bit positions and 8-bit normals, in units of 1/32767."""
    pos = [(0, 0, 0), (32767, 0, 0), (0, 32767, 0), (0, 0, 0), (0, 32767, 0), (-16384, 0, 0)]
    blob = b"".join(struct.pack("<4h", *p, 0) for p in pos) + b"".join(struct.pack("<4b", 0, 0, 127, 0) for _ in pos)
    views = [{"buffer": 0, "byteOffset": 0, "byteLength": 48, "byteStride": 8}, {"buffer": 0, "byteOffset": 48, "byteLength": 24, "byteStride": 4}]
    accs = [{"bufferView": 0, "componentType": 5122, "normalized": True, "count": 6, "type": "VEC3"}, {"bufferView": 1, "componentType": 5120, "normalized": True, "count": 6, "type": "VEC3"}]
    attrs = {"POSITION": 0, "NORMAL": 1}
    doc = {"asset": {"version": "2.0"}, "extensionsRequired": [required], "nodes": nodes, "scenes": [{"nodes": [0]}], "bufferViews": views, "accessors": accs}
    if skin:  # every vertex half on joint 1, half on joint 2; the matrices hold the scale, as gltfpack writes them
        views += [{"buffer": 0, "byteOffset": 72, "byteLength": 24}, {"buffer": 0, "byteOffset": 96, "byteLength": 24}, {"buffer": 0, "byteOffset": 120, "byteLength": 128}]
        blob += bytes([0, 1, 0, 0]) * 6 + bytes([128, 127, 0, 0]) * 6 + struct.pack("<16f", 2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 1) * 2
        accs += [{"bufferView": 2, "componentType": 5121, "count": 6, "type": "VEC4"}, {"bufferView": 3, "componentType": 5121, "normalized": True, "count": 6, "type": "VEC4"},
                 {"bufferView": 4, "componentType": 5126, "count": 2, "type": "MAT4"}]
        attrs.update(JOINTS_0=2, WEIGHTS_0=3)
        doc["skins"] = [{"joints": [1, 2], "inverseBindMatrices": 4}]
    doc["meshes"] = [{"primitives": [{"attributes": attrs}]}]
    doc["buffers"] = [{"byteLength": len(blob)}]
    return glb(doc, blob)


def lmesh(data: bytes) -> tuple[list, list, list]:
    """(positions, normals, triangles) of an .lmesh."""
    head = struct.unpack_from("<4s12I", data, 0)
    nv, nt, hn = head[2:5]
    f = struct.unpack_from(f"<{3 * nv * (1 + hn)}f", data, 52)
    idx = struct.unpack_from(f"<{3 * nt}I", data, 52 + 12 * nv * (1 + hn))
    rows = [f[i:i + 3] for i in range(0, len(f), 3)]
    return rows[:nv], rows[nv:], [idx[i:i + 3] for i in range(0, len(idx), 3)]


def near(a, b, tol=2e-4) -> bool:
    return len(a) == len(b) and all(abs(x - y) <= tol for p, q in zip(a, b, strict=True) for x, y in zip(p, q, strict=True))


def placed(project: Path) -> None:
    """What `ludens import` makes of whole-number meshes and of the compressed humanoid."""
    flat = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 0), (0, 1, 0), (-0.5, 0, 0)]
    half = math.sqrt(0.5)
    src = project.parent / "src"
    src.mkdir()
    cases = {
        # a parent that moves, a child that turns 90 degrees about z and stretches
        "moved": (quantized([{"children": [1], "translation": [5, 0, -1]}, {"mesh": 0, "rotation": [0, 0, half, half], "scale": [2, 3, 1]}]),
                  [(5 - 3 * y, 2 * x, -1) for x, y, _ in flat], (0, 0, 1), False),
        "mirrored": (quantized([{"mesh": 0, "scale": [-1, 1, 1]}]), [(-x, y, 0) for x, y, _ in flat], (0, 0, 1), True),
        "matrix": (quantized([{"mesh": 0, "matrix": [0, 0, 1, 0, 0, 4, 0, 0, 1, 0, 0, 0, 7, 8, 9, 1]}]), [(7, 4 * y + 8, x + 9) for x, y, _ in flat], (1, 0, 0), True),
        "twice": (quantized([{"children": [1, 2]}, {"mesh": 0}, {"mesh": 0, "translation": [0, 0, 3]}]), flat + [(x, y, 3) for x, y, _ in flat], (0, 0, 1), False),
        "unseen": (quantized([{}]), flat, (0, 0, 1), False),
        "skinned": (quantized([{"mesh": 0, "skin": 0, "translation": [99, 99, 99]}, {"translation": [0, 0, 4]}, {"translation": [0, 0, 4]}], skin=True),
                    [(2 * x, 2 * y, 4) for x, y, _ in flat], (0, 0, 1), False),
    }
    for name, (data, *_rest) in cases.items():
        (src / f"{name}.glb").write_bytes(data)
    humanoid = {"plain": ROOT / "assets/starter/src/humanoid.glb", "draco": DATA / "humanoid_draco.glb", "meshopt": DATA / "humanoid_meshopt.glb"}
    for name, path in humanoid.items():
        (src / f"humanoid_{name}.glb").write_bytes(path.read_bytes())
    bad = {
        "two_parents": (quantized([{"children": [2]}, {"children": [2]}, {"mesh": 0}]), "two parents"),
        "circle": (quantized([{"children": [0], "mesh": 0}]), None),
        "no_child": (quantized([{"children": [7], "mesh": 0}]), "does not exist"),
        "unknown": (quantized([{"mesh": 0}], required="ACME_folded_space"), "ACME_folded_space"),
        "gpu_instancing": (quantized([{"mesh": 0}], required="EXT_mesh_gpu_instancing"), "EXT_mesh_gpu_instancing"),
    }
    for name, (data, _) in bad.items():
        (src / f"{name}.glb").write_bytes(data)
    good = [f"{n}.glb" for n in cases] + [f"humanoid_{n}.glb" for n in humanoid]
    subprocess.run([*LUDENS, "new", str(project)], capture_output=True, check=True)
    r = subprocess.run([*LUDENS, "import", *[str(src / n) for n in good]], cwd=project, capture_output=True, text=True, check=False)
    check(r.returncode == 0, f"import: {(r.stderr + r.stdout)[-600:]}")
    if r.returncode:
        return
    listed = {row.split()[0]: row.split()[2] for row in (project / ".ludens/import/assets.manifest").read_text(encoding="utf-8").splitlines()}

    def mesh(name):
        return lmesh(next((project / ".ludens/import" / f"{h}.lmesh").read_bytes() for p, h in listed.items() if p.endswith(f"/{name}.glb") or p == f"{name}.glb"))
    for name, (_, want, normal, flip) in cases.items():
        pos, nrm, tris = mesh(name)
        check(near(pos, want), f"{name}: positions {pos}")
        check(near(nrm, [normal] * len(want), 1e-3), f"{name}: normals {nrm}")
        order = [(k, k + 2, k + 1) if flip else (k, k + 1, k + 2) for k in range(0, len(want), 3)]
        check(tris == order, f"{name}: triangles {tris}")
    base = surface(*mesh("humanoid_plain")[::2])
    for name in ("draco", "meshopt"):
        worst = furthest(surface(*mesh(f"humanoid_{name}")[::2]), base)
        check(worst < 5e-4, f"humanoid_{name}: a triangle is {worst:.2e} m away")
    for name, (_, want) in bad.items():
        r = subprocess.run([*LUDENS, "import", str(src / f"{name}.glb")], cwd=project, capture_output=True, text=True, timeout=30, check=False)
        check(r.returncode == 1 and (want or "") in r.stderr + r.stdout, f"{name} is refused: exit {r.returncode} {(r.stderr + r.stdout)[-300:]}")


def surface(points: list, tris: list) -> list[tuple]:
    """Each triangle as its corners, starting with the smallest, so the order of files does not matter."""
    out = []
    for t in tris:
        c = [tuple(points[i]) for i in t]
        k = min(range(3), key=lambda i: tuple(round(x, 2) for x in c[i]))
        out.append((*c[k], *c[(k + 1) % 3], *c[(k + 2) % 3]))
    return out


def furthest(a: list[tuple], b: list[tuple]) -> float:
    """The largest distance from a triangle of one surface to the nearest of the other, or infinity when the counts differ."""
    if len(a) != len(b):
        return math.inf
    turns = [(t[k:] + t[:k]) for t in b for k in (0, 3, 6)]
    return max(min(max(abs(x - y) for x, y in zip(t, u, strict=True)) for u in turns) for t in a)


def characters() -> None:
    """convert_glb.py: the skinned surface at rest, and the joints of every clip."""
    def posed(d):
        gltf_ibm, rest = d["ibm"], d["rest"]
        parents, glob = d["joint_parents"], [None] * d["joints"]
        while None in glob:
            for j, p in enumerate(parents):
                if glob[j] is None and (p < 0 or glob[p] is not None):
                    local = convert_glb._mat_from_trs(rest[10 * j:10 * j + 3], rest[10 * j + 3:10 * j + 7], rest[10 * j + 7:10 * j + 10])
                    glob[j] = convert_glb._mat_mul(d["root_transform"] if p < 0 else glob[p], local)
        pal = [convert_glb._mat_mul(g, gltf_ibm[16 * j:16 * j + 16]) for j, g in enumerate(glob)]
        r = d["rows"]
        pts = [convert_glb._skin_point(r["positions"][3 * v:3 * v + 3], r["joints"][4 * v:4 * v + 4], r["weights"][4 * v:4 * v + 4], pal) for v in range(d["vertices"])]
        return surface(pts, [r["indices"][i:i + 3] for i in range(0, d["indices"], 3)]), r["positions"]

    base = convert_glb.convert(ROOT / "assets/starter/src/humanoid.glb", 30)
    want, raw = posed(base)
    for name in ("humanoid_draco.glb", "humanoid_meshopt.glb"):
        d = convert_glb.convert(DATA / name, 30)
        got, pos = posed(d)
        check(furthest(got, want) < 5e-4, f"{name}: the skinned surface differs by {furthest(got, want):.2e} m")
        check(max(abs(max(pos) - max(raw)), abs(min(pos) - min(raw))) < 5e-4, f"{name}: positions are in metres, {min(pos):.3f} .. {max(pos):.3f}")
        ours = {n: j for j, n in enumerate(d["joint_names"])}
        check(set(ours) == set(base["joint_names"]), f"{name}: joint names {sorted(ours)}")
        clips = {c["name"]: c for c in d["clips"]}
        check(set(clips) == {c["name"] for c in base["clips"]}, f"{name}: clips {sorted(clips)}")
        if set(ours) != set(base["joint_names"]):
            continue
        for c in base["clips"]:
            o, worst = clips.get(c["name"]), 0.0
            check(o is not None and o["frames"] == c["frames"], f"{name}: clip {c['name']} has its frames")
            if o is None or o["frames"] != c["frames"]:
                continue
            for f in range(c["frames"]):
                for j, n in enumerate(base["joint_names"]):
                    a = c["values"][10 * (f * base["joints"] + j):][:10]
                    b = o["values"][10 * (f * d["joints"] + ours[n]):][:10]
                    side = -1.0 if sum(x * y for x, y in zip(a[3:7], b[3:7], strict=True)) < 0 else 1.0
                    worst = max(worst, *(abs(x - (side if 3 <= k < 7 else 1) * y) for k, (x, y) in enumerate(zip(a, b, strict=True))))
            check(worst < 1e-3, f"{name}: clip {c['name']} differs by {worst:.2e}")


def main() -> int:
    build_core.core()
    with tempfile.TemporaryDirectory(prefix="ludens-gltf-") as d:
        tmp = Path(d)
        official(tmp)
        damaged(tmp)
        placed(tmp / "game")
        characters()
    print(f"gltf codecs: {sum(results)} / {len(results)} checks")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
