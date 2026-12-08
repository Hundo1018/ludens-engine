#!/usr/bin/env python3
"""Write a test terrain mesh as glTF 2.0 (.glb, or .gltf with an embedded base64 buffer) for the importer tests and the
import timing table (ludens-engine #12).

    python3 scripts/assets/gen_mesh.py --tris 1000 out.glb
    python3 scripts/assets/gen_mesh.py --tris 1000 --normals out.gltf

The mesh is a grid of quads over a gentle height field, two triangles per quad, and every quad has its own four
vertices (as an exporter splits vertices at UV seams), so the collision bake has seams to weld: n quads give 4n
vertices that weld to (w+1)(h+1). `--tris` is rounded up to an even number. Deterministic: the same arguments give the
same bytes. Stdlib only."""
import argparse
import base64
import json
import math
import struct
import sys
from pathlib import Path


def grid(tris: int) -> tuple[list[float], list[float], list[int]]:
    quads = (tris + 1) // 2
    w = max(1, int(math.isqrt(quads)))
    while quads % w:
        w -= 1
    h = quads // w
    pos, nrm, idx = [], [], []

    def y(i, j):
        return 0.25 * math.sin(i * 0.37) * math.cos(j * 0.21)

    for j in range(h):
        for i in range(w):
            base = len(pos) // 3
            for di, dj in ((0, 0), (1, 0), (1, 1), (0, 1)):
                pos += [float(i + di), y(i + di, j + dj), float(j + dj)]
                nrm += [0.0, 1.0, 0.0]
            idx += [base, base + 2, base + 1, base, base + 3, base + 2]
    return pos, nrm, idx


def gltf_doc(pos, nrm, idx, normals: bool, uri: str | None) -> tuple[dict, bytes]:
    nv = len(pos) // 3
    bpos = struct.pack(f"<{len(pos)}f", *pos)
    bnrm = struct.pack(f"<{len(nrm)}f", *nrm) if normals else b""
    bidx = struct.pack(f"<{len(idx)}I", *idx)
    blob = bpos + bnrm + bidx
    lo = [min(pos[k::3]) for k in range(3)]
    hi = [max(pos[k::3]) for k in range(3)]
    views = [{"buffer": 0, "byteOffset": 0, "byteLength": len(bpos)}]
    accs = [{"bufferView": 0, "componentType": 5126, "count": nv, "type": "VEC3", "min": lo, "max": hi}]
    attrs = {"POSITION": 0}
    if normals:
        views.append({"buffer": 0, "byteOffset": len(bpos), "byteLength": len(bnrm)})
        accs.append({"bufferView": 1, "componentType": 5126, "count": nv, "type": "VEC3"})
        attrs["NORMAL"] = 1
    views.append({"buffer": 0, "byteOffset": len(bpos) + len(bnrm), "byteLength": len(bidx)})
    accs.append({"bufferView": len(views) - 1, "componentType": 5125, "count": len(idx), "type": "SCALAR"})
    buf = {"byteLength": len(blob)}
    if uri is not None:
        buf["uri"] = uri + base64.b64encode(blob).decode("ascii")
    doc = {
        "asset": {"version": "2.0", "generator": "ludens gen_mesh.py"},
        "buffers": [buf],
        "bufferViews": views,
        "accessors": accs,
        "meshes": [{"primitives": [{"attributes": attrs, "indices": len(accs) - 1}]}],
    }
    return doc, blob


def write(path: Path, tris: int, normals: bool) -> None:
    pos, nrm, idx = grid(tris)
    if path.suffix == ".gltf":
        doc, _ = gltf_doc(pos, nrm, idx, normals, "data:application/octet-stream;base64,")
        path.write_text(json.dumps(doc, separators=(",", ":")), encoding="utf-8")
        return
    doc, blob = gltf_doc(pos, nrm, idx, normals, None)
    js = json.dumps(doc, separators=(",", ":")).encode("utf-8")
    js += b" " * (-len(js) % 4)
    blob += b"\0" * (-len(blob) % 4)
    total = 12 + 8 + len(js) + 8 + len(blob)
    path.write_bytes(struct.pack("<III", 0x46546C67, 2, total) + struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(blob), 0x004E4942) + blob)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tris", type=int, default=1000)
    ap.add_argument("--normals", action="store_true")
    ap.add_argument("out")
    a = ap.parse_args(argv)
    write(Path(a.out), a.tris, a.normals)
    return 0


if __name__ == "__main__":
    sys.exit(main())
