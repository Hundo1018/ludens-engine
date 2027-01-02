#!/usr/bin/env python3
"""Compare what two model files look like: placed triangles, uv, materials and posed characters.

    python3 scripts/assets/mesh_compare.py <a.glb|a.fbx> <b.glb|b.fbx> [--whole]

Used by tests/test_fbx.py (#153) to hold an .fbx against the .glb of the same scene, and by the Blender exporter's test.
Nothing about how the files are laid out counts: not the order of nodes, vertices or triangles, nor how transforms are
split between parent and child. Every corner of every triangle becomes (position, normal, uv) in the scene, and each
triangle of one file must have a partner in the other within TOLERANCE. `--whole` is for files that cut their polygons
differently: then the corners must match as a set and the area of every material as a sum.

Clips are compared by the skinned vertices: every clip sampled at 30 Hz, each vertex's place at each frame."""
import argparse
import json
import math
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "scripts/assets")]
import convert_glb as cg  # noqa: E402

TOLERANCE = {"position": 2e-5, "normal": 2e-4, "uv": 1e-5, "pose": 1e-4, "area": 1e-5}  # metres, unit vector, uv, metres, share


def worlds(g: dict) -> list:
    nodes = g["nodes"]
    parent = {c: i for i, n in enumerate(nodes) for c in n.get("children", [])}
    done: dict = {}

    def of(i: int):
        if i not in done:
            m = cg._local_matrix(nodes[i])
            done[i] = cg._mat_mul(of(parent[i]), m) if i in parent else m
        return done[i]

    return [of(i) for i in range(len(nodes))]


def _unit(v):
    n = math.sqrt(sum(x * x for x in v)) or 1.0
    return [x / n for x in v]


def _normal(m, n):
    """n under the inverse transpose of m, unit length; turned over by a mirror, as the surface is."""
    c = [[m[4 * ((a + 1) % 3) + (b + 1) % 3] * m[4 * ((a + 2) % 3) + (b + 2) % 3] - m[4 * ((a + 1) % 3) + (b + 2) % 3] * m[4 * ((a + 2) % 3) + (b + 1) % 3]
          for b in range(3)] for a in range(3)]
    side = -1.0 if sum(m[k] * c[0][k] for k in range(3)) < 0 else 1.0
    return _unit([side * sum(c[a][b] * n[a] for a in range(3)) for b in range(3)])


def _det(m):
    return (m[0] * (m[5] * m[10] - m[6] * m[9]) - m[4] * (m[1] * m[10] - m[2] * m[9]) + m[8] * (m[1] * m[6] - m[2] * m[5]))


def triangles(g: dict, b: bytes) -> dict:
    """material name -> the scene's triangles, each three corners (x, y, z, nx, ny, nz, u, v); meshes without a skin."""
    out: dict = {}
    for node, world in zip(g["nodes"], worlds(g), strict=True):
        if "mesh" not in node or "skin" in node:
            continue
        for p in g["meshes"][node["mesh"]]["primitives"]:
            a = p["attributes"]
            pos, nrm = (cg.accessor_values(g, b, a[k])[0] for k in ("POSITION", "NORMAL"))
            uv = cg.accessor_values(g, b, a["TEXCOORD_0"])[0] if "TEXCOORD_0" in a else [0.0] * (len(pos) // 3 * 2)
            corner = [(*cg._mat_vec(world, [*pos[3 * i:3 * i + 3], 1.0])[:3], *_normal(world, nrm[3 * i:3 * i + 3]), *uv[2 * i:2 * i + 2])
                      for i in range(len(pos) // 3)]
            idx = [int(i) for i in cg.accessor_values(g, b, p["indices"])[0]]
            name = g["materials"][p["material"]]["name"] if "material" in p else ""
            flip = _det(world) < 0
            for t in range(0, len(idx), 3):
                i, j, k = idx[t:t + 3]
                out.setdefault(name, []).append((corner[i], corner[k], corner[j]) if flip else (corner[i], corner[j], corner[k]))
    return out


def _turns(t):
    return (t, (t[1], t[2], t[0]), (t[2], t[0], t[1]))


def _far(c, d) -> dict:
    return {"position": max(abs(x - y) for x, y in zip(c[:3], d[:3], strict=True)), "normal": max(abs(x - y) for x, y in zip(c[3:6], d[3:6], strict=True)),
            "uv": max(abs(x - y) for x, y in zip(c[6:], d[6:], strict=True))}


def _cell(c):
    return tuple(round(x * 100) for x in c[:3])


def _pair(a: list, b: list, turns, worst: dict) -> int:
    """Give every item of `a` its own partner in `b` within TOLERANCE; returns how many have none."""
    grid: dict = {}
    for k, t in enumerate(b):
        for r in turns(t):
            grid.setdefault(_cell(r[0]), []).append((k, r))
    used: set = set()
    missing = 0
    for t in a:
        x, y, z = _cell(t[0])
        best = None
        for cell in ((x + i, y + j, z + k) for i in (-1, 0, 1) for j in (-1, 0, 1) for k in (-1, 0, 1)):
            for k, r in grid.get(cell, ()):
                if k in used:
                    continue
                far = [_far(c, d) for c, d in zip(t, r, strict=True)]
                top = {q: max(f[q] for f in far) for q in far[0]}
                score = max(top[q] / TOLERANCE[q] for q in top)
                if best is None or score < best[0]:
                    best = (score, k, top)
        if best is None or best[0] > 1:
            missing += 1
            continue
        used.add(best[1])
        for q, v in best[2].items():
            worst[q] = max(worst.get(q, 0.0), v)
    return missing


def _area(t) -> float:
    u = [t[1][k] - t[0][k] for k in range(3)]
    v = [t[2][k] - t[0][k] for k in range(3)]
    return 0.5 * math.sqrt(sum((u[(k + 1) % 3] * v[(k + 2) % 3] - u[(k + 2) % 3] * v[(k + 1) % 3]) ** 2 for k in range(3)))


def compare_scene(a, b, whole: bool = False) -> tuple[list[str], dict]:
    """(what differs, the largest distances seen). a and b: (document, binary chunk)."""
    ta, tb = triangles(*a), triangles(*b)
    out: list[str] = []
    worst: dict = {}
    if sorted(ta) != sorted(tb):
        out.append(f"materials: {sorted(ta)} against {sorted(tb)}")
    for m in sorted(set(ta) & set(tb)):
        x, y = ta[m], tb[m]
        if whole:
            area = sum(map(_area, x)), sum(map(_area, y))
            share = abs(area[0] - area[1]) / max(area[0], 1e-30)
            worst["area"] = max(worst.get("area", 0.0), share)
            if share > TOLERANCE["area"]:
                out.append(f"material `{m}`: area {area[0]:.6f} against {area[1]:.6f}")

            def corners(ts):
                return [(c,) for c in {tuple(round(v, 4) + 0.0 for v in c): c for t in ts for c in t}.values()]

            x, y = corners(x), corners(y)
        if len(x) != len(y):
            out.append(f"material `{m}`: {len(x)} {'corners' if whole else 'triangles'} against {len(y)}")
        missing = _pair(x, y, (lambda t: (t,)) if whole else _turns, worst)
        if missing:
            out.append(f"material `{m}`: {missing} of {len(x)} {'corners' if whole else 'triangles'} have no partner within {TOLERANCE}")
    return out, worst


# ------------------------------------------------------------------ characters


def _posed(d: dict, clip: dict, frame: int) -> list:
    """Where the character's vertices stand, as app/assets.mojo and the skinning shader place them."""
    n = d["joints"]
    at = frame * n * 10
    glob: list = [None] * n
    todo = list(range(n))
    while todo:
        j = todo.pop(0)
        p = d["joint_parents"][j]
        if p >= 0 and glob[p] is None:
            todo.append(j)
            continue
        v = clip["values"][at + 10 * j: at + 10 * j + 10]
        glob[j] = cg._mat_mul(glob[p] if p >= 0 else d["root_transform"], cg._mat_from_trs(v[:3], v[3:7], v[7:10]))
    pal = [cg._mat_mul(glob[j], d["ibm"][16 * j:16 * j + 16]) for j in range(n)]
    r = d["rows"]
    return [cg._skin_point(r["positions"][3 * i:3 * i + 3], r["joints"][4 * i:4 * i + 4], r["weights"][4 * i:4 * i + 4], pal) for i in range(d["vertices"])]


def compare_character(a: dict, b: dict, every: int = 1) -> tuple[list[str], dict]:
    """a and b: what convert_glb.convert returns. Bones by name, and each clip's vertices at every `every`-th frame."""
    out: list[str] = []
    worst = {"pose": 0.0, "moved": 0.0}

    def bones(d):
        names = d["joint_names"]
        return {n: names[p] if p >= 0 else "" for n, p in zip(names, d["joint_parents"], strict=True)}

    if bones(a) != bones(b):
        out.append(f"bones: {bones(a)} against {bones(b)}")
    ca, cb = ({c["name"]: c for c in d["clips"]} for d in (a, b))
    if sorted(ca) != sorted(cb):
        out.append(f"clips: {sorted(ca)} against {sorted(cb)}")
        return out, worst

    def by_uv(d, verts):
        """A vertex of one file is found in the other by what does not move: its uv, normal and weights at rest."""
        r = d["rows"]
        keys = {}
        for i, v in enumerate(verts):
            keys.setdefault(tuple(round(x, 3) + 0.0 for x in (*r["uv"][2 * i:2 * i + 2],)), []).append(v)
        return keys

    for name in sorted(ca):
        if ca[name]["frames"] != cb[name]["frames"]:
            out.append(f"clip `{name}`: {ca[name]['frames']} frames against {cb[name]['frames']}")
            continue
        first = None
        for f in range(0, ca[name]["frames"], every):
            pa, pb = by_uv(a, _posed(a, ca[name], f)), by_uv(b, _posed(b, cb[name], f))
            if pa.keys() != pb.keys():
                out.append(f"clip `{name}`: the files have different uv corners")
                break
            first = first or pa
            far = max(min(math.dist(v, w) for w in pb[k]) for k in pa for v in pa[k])
            worst["pose"] = max(worst["pose"], far)
            worst["moved"] = max(worst["moved"], max(math.dist(v, w) for k in pa for v, w in zip(pa[k], first[k], strict=True)))
            if far > TOLERANCE["pose"]:
                out.append(f"clip `{name}` frame {f}: a vertex is {far:.6f} m away")
                break
    return out, worst


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("a", type=Path)
    ap.add_argument("b", type=Path)
    ap.add_argument("--whole", action="store_true", help="the files cut polygons differently: compare corners and areas")
    args = ap.parse_args()
    a, b = cg.read_glb(args.a), cg.read_glb(args.b)
    out, worst = compare_scene(a, b, args.whole)
    if "skins" in a[0] and "skins" in b[0]:
        more, far = compare_character(cg.convert_doc(*a, 30), cg.convert_doc(*b, 30))
        out += more
        worst |= far
    elif ("skins" in a[0]) != ("skins" in b[0]):
        out.append("one file has a skin, the other none")
    print(json.dumps({k: float(f"{v:.3g}") for k, v in worst.items()}))
    for line in out:
        print("DIFFERENT", line)
    return 1 if out else 0


if __name__ == "__main__":
    sys.exit(main())
