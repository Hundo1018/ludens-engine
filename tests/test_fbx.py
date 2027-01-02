#!/usr/bin/env python3
"""FBX import (#153) against the .glb of the same Blender scene, and on files no exporter should write.

    pixi run -e wasm test-fbx

tests/data/fbx is written by scripts/assets/gen_fbx_fixtures.py. Checked:
  - every .fbx places the same triangles, normals, uv, materials, bones and posed vertices as the .glb
    (scripts/assets/mesh_compare.py, tolerances fixed there), whichever way is up and whatever the unit;
  - pivots, pre-rotation, rotation order and geometric offsets of a hand-written file, against the SDK's formula worked out here;
  - the text form of a file imports to the same bytes as the binary one;
  - `ludens import`, the asset pack, the character converter and the import rules take .fbx; the picture inside a file survives;
  - cut, changed, empty and foreign files end in an error with the file's name, and the C reader passes the address and
    undefined-behaviour sanitizers on thousands of damaged copies."""
import hashlib
import json
import math
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "tests/data/fbx"
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "scripts/assets")]
import asset_pack  # noqa: E402
import build_core  # noqa: E402
import convert_glb  # noqa: E402
import mesh_compare  # noqa: E402
import validate  # noqa: E402

LUDENS = [sys.executable, str(ROOT / "scripts/ludens.py")]
results: list[bool] = []


def check(cond, label: str) -> None:
    results.append(bool(cond))
    if not cond:
        print("FAIL " + label)


# ------------------------------------------------------------------ the text form of a binary file


def _value(data: bytes, at: int) -> tuple[str, int]:
    kind = chr(data[at])
    at += 1
    if kind in "SR":
        n = struct.unpack_from("<I", data, at)[0]
        text = data[at + 4:at + 4 + n]
        if kind == "R":
            return '""', at + 4 + n  # raw bytes (ids, thumbnails)
        name, cls, tail = text.partition(b"\0\1")
        whole = (tail + b"::" + name if cls else text).decode("utf-8").replace("&", "&amp;").replace('"', "&quot;")
        return f'"{whole}"', at + 4 + n
    if kind in "fdlib":
        count, packed, size = struct.unpack_from("<3I", data, at)
        raw = data[at + 12:at + 12 + size]
        fmt = {"f": "f", "d": "d", "l": "q", "i": "i", "b": "b"}[kind]
        values = struct.unpack(f"<{count}{fmt}", zlib.decompress(raw) if packed else raw)
        return f"*{count} {{\na: {','.join(map(repr, values))}\n}}", at + 12 + size
    fmt = {"Y": "<h", "C": "<b", "I": "<i", "F": "<f", "D": "<d", "L": "<q"}[kind]
    value = struct.unpack_from(fmt, data, at)[0]
    return ("T" if value else "F") if kind == "C" else repr(value), at + struct.calcsize(fmt)


def as_text(data: bytes) -> bytes:
    """A binary FBX 7.4 file as the ASCII one with the same contents."""
    if data[:20] != b"Kaydara FBX Binary  " or struct.unpack_from("<I", data, 23)[0] != 7400:
        raise ValueError("not a binary FBX 7.4 file")
    out = ["; FBX 7.4.0 project file"]

    def nodes(at: int, end: int) -> int:
        while at < end:
            stop, count, _, n = struct.unpack_from("<3IB", data, at)
            if stop == 0:
                return at + 13
            name = data[at + 13:at + 13 + n].decode()
            at += 13 + n
            values = []
            for _ in range(count):
                text, at = _value(data, at)
                values.append(text)
            out.append(f"{name}: {', '.join(values)}" + (" {" if at < stop else ""))
            if at < stop:
                nodes(at, stop)
                out.append("}")
            at = stop
        return at

    nodes(27, len(data))
    return "\n".join(out).encode() + b"\n"


# ------------------------------------------------------------------ checks


def expand(data: bytes, where: Path, name: str) -> tuple[int, str, bytes]:
    src, out = where / f"{name}.fbx", where / f"{name}.glb"
    src.write_bytes(data)
    try:
        r = subprocess.run([str(build_core.core()), "gltf-expand", str(src), str(out)], capture_output=True, text=True, errors="replace", timeout=20, check=False)
    except subprocess.TimeoutExpired:
        return 999, "no end after 20 s", b""
    got = out.read_bytes() if out.exists() else b""
    src.unlink()
    out.unlink(missing_ok=True)
    return r.returncode, (r.stderr or r.stdout).strip(), got


def same_scene(_: Path) -> None:
    for name, other, whole in (("scene", "scene", True), ("scene_baked", "scene", True), ("tri", "tri", False), ("tri_zup", "tri", False),
                               ("tri_cm", "tri", False), ("tri_units", "tri", False)):
        a, b = convert_glb.read_glb(DATA / f"{other}.glb"), convert_glb.read_glb(DATA / f"{name}.fbx")
        out, worst = mesh_compare.compare_scene(a, b, whole)
        more, far = mesh_compare.compare_character(convert_glb.convert_doc(*a, 30), convert_glb.convert_doc(*b, 30), every=5)
        check(not out and not more, f"{name}.fbx against {other}.glb: {out + more}")
        check(far["moved"] > 1, f"{name}.fbx: the clips move the character ({far['moved']:.2f} m)")
        names = {n["name"] for n in b[0]["nodes"]}
        check({"Base", "Prism", "Mirror", "Twin", '石 "quoted"', "side"} <= names, f"{name}.fbx: node names {sorted(names)}")
        print(f"  {name}.fbx: " + ", ".join(f"{k} {v:.2g}" for k, v in (worst | far).items()))
    # the comparison itself: it must see a moved corner, a turned normal, a flipped triangle
    a = convert_glb.read_glb(DATA / "tri.glb")
    # (two axes of the normal: a change along the normal itself does not turn it)
    for what, attribute, at in (("position", "POSITION", (0,)), ("normal", "NORMAL", (0, 1)), ("uv", "TEXCOORD_0", (0,))):
        doc, blob = json.loads(json.dumps(a[0])), bytearray(a[1])
        acc = doc["accessors"][doc["meshes"][0]["primitives"][0]["attributes"][attribute]]
        where = doc["bufferViews"][acc["bufferView"]].get("byteOffset", 0) + acc.get("byteOffset", 0)
        for k in at:
            struct.pack_into("<f", blob, where + 4 * k, struct.unpack_from("<f", blob, where + 4 * k)[0] + 0.001)
        check(mesh_compare.compare_scene(a, (doc, bytes(blob)))[0], f"the comparison sees a {what} changed by 0.001")


HAND = """; FBX 7.4.0 project file
FBXHeaderExtension: {{
  FBXVersion: 7400
}}
GlobalSettings: {{
  Properties70: {{
    P: "UpAxis", "int", "Integer", "",1
    P: "UpAxisSign", "int", "Integer", "",1
    P: "FrontAxis", "int", "Integer", "",2
    P: "FrontAxisSign", "int", "Integer", "",1
    P: "CoordAxis", "int", "Integer", "",0
    P: "CoordAxisSign", "int", "Integer", "",1
    P: "UnitScaleFactor", "double", "Number", "",1
  }}
}}
Objects: {{
  Geometry: 10, "Geometry::Tri", "Mesh" {{
    Vertices: *9 {{
      a: 0,0,0,100,0,0,0,50,0
    }}
    PolygonVertexIndex: *3 {{
      a: 0,1,-3
    }}
    GeometryVersion: 124
  }}
  Model: 20, "Model::Tri", "Mesh" {{
    Version: 232
    Properties70: {{
      P: "RotationActive", "bool", "", "",1
      P: "RotationOrder", "enum", "", "",{order}
{rows}
    }}
  }}
}}
Connections: {{
  C: "OO",20,0
  C: "OO",10,20
}}
"""
ORDERS = ("XYZ", "XZY", "YZX", "YXZ", "ZXY", "ZYX")  # the first axis turns first


def _turn(axis: str, degrees: float) -> list:
    c, s = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
    i, j = {"X": (1, 2), "Y": (2, 0), "Z": (0, 1)}[axis]
    m = [[float(a == b) for b in range(3)] for a in range(3)]
    m[i][i] = m[j][j] = c
    m[i][j], m[j][i] = -s, s
    return m


def _mul(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def _rotation(angles, order: str) -> list:
    m = [[float(a == b) for b in range(3)] for a in range(3)]
    for axis in order:
        m = _mul(_turn(axis, angles["XYZ".index(axis)]), m)
    return m


def transforms(tmp: Path) -> None:
    """World = T Roff Rp Rpre R Rpost^-1 Rp^-1 Soff Sp S Sp^-1, then the mesh's own geometric T R S (FBX SDK, "Computing
    transformation matrices"); pre, post and geometric rotations always turn X, Y, Z."""
    rng = random.Random(153)
    worst = 0.0
    for case in range(24):
        def three(span):
            return [round(rng.uniform(-span, span), 3) for _ in range(3)]

        v = {"RotationOffset": three(40), "RotationPivot": three(40), "ScalingOffset": three(40), "ScalingPivot": three(40), "PreRotation": three(170), "PostRotation": three(170),
             "GeometricTranslation": three(60), "GeometricRotation": three(170), "GeometricScaling": [round(rng.uniform(0.3, 2), 3) for _ in range(3)],
             "Lcl Translation": three(300), "Lcl Rotation": three(350), "Lcl Scaling": [round(rng.uniform(0.3, 2) * rng.choice((1, 1, -1)), 3) for _ in range(3)]}
        rows = "\n".join(f'      P: "{k}", "{k if k.startswith("Lcl") else "Vector3D"}", "{"" if k.startswith("Lcl") else "Vector"}", "{"A" if k.startswith("Lcl") else ""}",{",".join(map(str, x))}'
                         for k, x in v.items())
        code, err, out = expand(HAND.format(order=case % 6, rows=rows).encode(), tmp, f"hand{case}")
        check(code == 0, f"hand-written file {case}: {err}")
        if code:
            continue
        post = _rotation(v["PostRotation"], "XYZ")
        turn = _mul(_mul(_rotation(v["PreRotation"], "XYZ"), _rotation(v["Lcl Rotation"], ORDERS[case % 6])), [list(r) for r in zip(*post, strict=True)])

        def apply(m, p):
            return [sum(m[i][k] * p[k] for k in range(3)) for i in range(3)]

        want = []
        for p in ((0, 0, 0), (100, 0, 0), (0, 50, 0)):
            p = apply(_rotation(v["GeometricRotation"], "XYZ"), [x * s for x, s in zip(p, v["GeometricScaling"], strict=True)])
            p = [x + t for x, t in zip(p, v["GeometricTranslation"], strict=True)]
            p = [(x - c) * s + c + o for x, c, s, o in zip(p, v["ScalingPivot"], v["Lcl Scaling"], v["ScalingOffset"], strict=True)]
            p = apply(turn, [x - c for x, c in zip(p, v["RotationPivot"], strict=True)])
            want.append([(x + c + o + t) / 100 for x, c, o, t in zip(p, v["RotationPivot"], v["RotationOffset"], v["Lcl Translation"], strict=True)])
        path = tmp / "placed.glb"
        path.write_bytes(out)
        tri = next(iter(mesh_compare.triangles(*convert_glb.read_glb(path)).values()))[0]
        mirrored = math.prod(v["Lcl Scaling"]) < 0
        want = [want[0], want[2], want[1]] if mirrored else want
        far = min(max(math.dist(c[:3], w) for c, w in zip(turned, want, strict=True)) for turned in mesh_compare._turns(tri))
        worst = max(worst, far)
        check(far < 2e-5, f"hand-written file {case}, rotation order {ORDERS[case % 6]}: a corner is {far:.6f} m from the SDK's formula")
    print(f"  24 hand-written transforms, 6 rotation orders: at most {worst:.2g} m from the formula")


def text_form(tmp: Path) -> None:
    for name in ("scene", "tri_cm"):
        data = (DATA / f"{name}.fbx").read_bytes()
        text = as_text(data)
        a, b = expand(data, tmp, "binary"), expand(text, tmp, "text")
        check(a[0] == b[0] == 0 and a[2] == b[2], f"{name}.fbx as text ({len(text)} bytes) imports to the same bytes: {a[1]} {b[1]}")


def damaged(tmp: Path) -> None:
    rng = random.Random(154)
    whole = (DATA / "tri_cm.fbx").read_bytes()
    text = as_text(whole)
    cases = [("empty", b""), ("png", (DATA / "embedded.png").read_bytes()), ("glb", (DATA / "tri.glb").read_bytes()), ("magic", whole[:27]), ("zeros", bytes(4096)),
             ("noise", rng.randbytes(65536)), ("nothing_in_it", b"; FBX 7.4.0 project file\n")]
    refused = {c[0] for c in cases}
    cases += [(f"text_cut{k}", text[:len(text) * k // 20]) for k in range(1, 20)]
    for k in range(60):
        source = text if k % 2 else whole
        bad = bytearray(source)
        for _ in range(1 + k % 5):
            bad[rng.randrange(len(bad))] = rng.randrange(256)
        cases.append((f"changed{k}", bytes(bad)))
    with ThreadPoolExecutor(4) as pool:
        got = list(pool.map(lambda c: expand(c[1], tmp, c[0]), cases))
    for (name, _), (code, err, _) in zip(cases, got, strict=True):
        check(code in (0, 1) and "ABORT" not in err and (code == 0 or err), f"{name}: exit {code}: {err[:200]}")
        check(name not in refused or code == 1, f"{name} is refused: exit {code}")
    print(f"  {len(cases)} damaged files through ludens-core, {sum(c[0] == 1 for c in got)} refused")


def sanitizers(tmp: Path) -> None:
    fbx = ROOT / "third_party/fbx"
    flags = ["-O1", "-g", "-ffp-contract=off", "-fsanitize=address,undefined", "-fno-sanitize-recover=all", '-DUFBX_CONFIG_HEADER="fbx_config.h"', f"-I{fbx}", f"-I{fbx / 'ufbx'}"]
    sources = [fbx / "ufbx/ufbx.c", fbx / "fbx_shim.c", fbx / "fbx_libc.c", ROOT / "tests/fbx_fuzz.c"]
    objs = [tmp / (p.stem + ".o") for p in sources]
    with ThreadPoolExecutor() as pool:
        list(pool.map(lambda j: subprocess.run(["cc", *flags, "-c", str(j[0]), "-o", str(j[1])], check=True), zip(sources, objs, strict=True)))
    subprocess.run(["cc", *flags, *map(str, objs), "-lm", "-o", str(tmp / "fuzz")], check=True)
    (tmp / "text.fbx").write_bytes(as_text((DATA / "tri_cm.fbx").read_bytes()))

    def run(path: Path, cut: int):
        return path.name, subprocess.run([str(tmp / "fuzz"), str(path), str(cut), "150"], capture_output=True, text=True, timeout=300, check=False)

    with ThreadPoolExecutor(4) as pool:
        for name, r in pool.map(lambda j: run(*j), [(DATA / "scene.fbx", 997), (DATA / "embedded.fbx", 997), (DATA / "tri_units.fbx", 997), (tmp / "text.fbx", 3989)]):
            check(r.returncode == 0, f"{name} under the sanitizers: {(r.stderr or r.stdout)[:1500]}")
            print(f"  sanitizers, {name} (read, refused): {' '.join(r.stdout.split())}")


def command_line(tmp: Path) -> None:
    def ludens(*args: str):
        return subprocess.run([*LUDENS, "--project", str(tmp / "game"), *args], capture_output=True, text=True, check=False)

    r = subprocess.run([*LUDENS, "new", str(tmp / "game")], capture_output=True, text=True, check=False)
    assets = tmp / "game/assets"
    assets.mkdir(parents=True, exist_ok=True)
    for name in ("tri.glb", "tri_cm.fbx"):
        shutil.copy(DATA / name, assets / name)
    (assets / "tri.glb.import").write_text("nodes = apply\n")
    r = ludens("import")
    check(r.returncode == 0 and "tri_cm.fbx" in r.stdout, f"ludens import takes an .fbx: {r.stdout}{r.stderr}")
    made = {hashlib.sha256(p.read_bytes()).hexdigest(): p for p in (tmp / "game").rglob("*.lmesh")}
    check(len(made) == 2, f"two .lmesh files: {sorted(map(str, made.values()))}")
    heads = {p.read_bytes()[:8] for p in made.values()}
    check(len(heads) == 1, f"both are the same kind of file: {heads}")
    (assets / "tri_cm.fbx.import").write_text("nodes = ignore\n")
    r = ludens("import")
    check(r.returncode != 0 and "tri_cm.fbx" in r.stdout + r.stderr and "nodes" in r.stdout + r.stderr, f"`nodes = ignore` is refused for an .fbx: {r.stdout}{r.stderr}")
    (assets / "tri_cm.fbx.import").unlink()
    (assets / "broken.fbx").write_bytes((DATA / "tri.fbx").read_bytes()[:5000])
    r = ludens("import")
    check(r.returncode != 0 and "broken.fbx" in r.stdout + r.stderr, f"a cut file fails by name: {r.stdout}{r.stderr}")
    check(asset_pack.kind_of("a/b.FBX") == asset_pack.kind_of("a/b.glb"), "the pack treats .fbx as a mesh")


def rules_and_pictures(_: Path) -> None:
    rules = validate.load_rules(None)
    rules["mesh"].update(max_triangles=90, max_bones=3, max_materials=1)
    rules["texture"]["multiple_of"] = 4
    got = "\n".join(validate.check_file(DATA / "embedded.fbx", rules))
    for want in ("mesh `Strip` has 96 triangles, rule mesh.max_triangles = 90", "bones, rule mesh.max_bones = 3", "mesh `Base` has 2 materials", "is 4 x 2, rule texture.multiple_of = 4",
                 "node `石 \"quoted\"` breaks rule name.pattern"):
        check(want in got, f"rules on an .fbx: `{want}` in\n{got}")
    doc, blob = convert_glb.read_glb(DATA / "embedded.fbx")
    views = [doc["bufferViews"][i["bufferView"]] for i in doc.get("images", [])]
    pictures = [blob[v.get("byteOffset", 0):v.get("byteOffset", 0) + v["byteLength"]] for v in views]
    check(pictures == [(DATA / "embedded.png").read_bytes()], f"the picture inside comes out byte for byte ({len(pictures)} found)")


def main() -> int:
    build_core.core()
    for step in (same_scene, transforms, text_form, rules_and_pictures, command_line, damaged, sanitizers):
        print(step.__name__)
        with tempfile.TemporaryDirectory() as d:
            step(Path(d))
    print(f"test_fbx: {sum(results)}/{len(results)} checks passed")
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
