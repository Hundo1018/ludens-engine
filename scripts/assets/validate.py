#!/usr/bin/env python3
"""Asset import rules and per-platform variants (docs/asset-rules.md, ludens-engine #153).

    python3 scripts/assets/validate.py check FILE... [--rules asset_rules.toml]      one line per broken rule; exit 1 if any
    python3 scripts/assets/validate.py variants SRC_DIR OUT_DIR --target mobile [--rules ...]
    python3 scripts/assets/validate.py --selftest

Rules are data (`asset_rules.toml` in the project, the defaults below otherwise), so CI runs the same check an import
runs. A broken rule names the file, the rule and the value:

    props/crate.glb: mesh `Crate` has 70412 triangles, rule mesh.max_triangles = 50000

| rule | applies to | checks |
|---|---|---|
| `mesh.max_triangles` | each glTF mesh (all its primitives) | triangles (index count / 3, or vertex count / 3) |
| `mesh.max_bones` | each glTF skin | joints |
| `mesh.max_materials` | each glTF mesh | distinct material indices over its primitives |
| `texture.max_size` | each image (embedded in a .glb, or a .png / .jpg file) | the larger side, pixels |
| `texture.power_of_two` | each image | both sides powers of two |
| `name.pattern` | the file name and each mesh, node and material name | a regular expression that must match whole |

`[variant.<target>]` tables say how a target's copy differs: `texture_scale` (0.5 halves each side, never below
`texture_min`), `max_lods` (LOD levels kept, a `_lodN` suffix in the file name; higher ones are left out). `variants`
writes the copies for one target and a `variants.json` listing, per source, the file each target uses; packing for a
target (#15) reads it. Needs Pillow for images (pinned in pixi.toml)."""
import argparse
import json
import re
import shutil
import struct
import sys
import tempfile
import tomllib
from io import BytesIO
from pathlib import Path

DEFAULTS = {
    "mesh": {"max_triangles": 100000, "max_bones": 128, "max_materials": 8},
    "texture": {"max_size": 4096, "power_of_two": True},
    "name": {"pattern": r"[A-Za-z0-9_.\-]+"},
    "variant": {"mobile": {"texture_scale": 0.5, "texture_min": 64, "max_lods": 2}},
}
GLTF_MAGIC, CHUNK_JSON, CHUNK_BIN = 0x46546C67, 0x4E4F534A, 0x004E4942


def load_rules(path: Path | None) -> dict:
    rules = json.loads(json.dumps(DEFAULTS))
    if path and path.exists():
        for k, v in tomllib.loads(path.read_text()).items():
            rules.setdefault(k, {}).update(v)
    return rules


def read_glb(data: bytes) -> tuple[dict, bytes]:
    magic, version, length = struct.unpack_from("<III", data, 0)
    if magic != GLTF_MAGIC or version != 2 or length != len(data):
        raise ValueError("not a glTF 2.0 binary of the length its header says")
    off, gltf, binchunk = 12, None, b""
    while off < length:
        clen, ctype = struct.unpack_from("<II", data, off)
        body = data[off + 8: off + 8 + clen]
        if ctype == CHUNK_JSON:
            gltf = json.loads(body)
        elif ctype == CHUNK_BIN:
            binchunk = body
        off += 8 + clen
    if gltf is None:
        raise ValueError("no JSON chunk")
    return gltf, binchunk


def _image_size(data: bytes) -> tuple[int, int]:
    from PIL import Image
    with Image.open(BytesIO(data)) as im:
        return im.size


def _pow2(n: int) -> bool:
    return n > 0 and n & (n - 1) == 0


def check_image(label: str, w: int, h: int, rules: dict) -> list[str]:
    out = []
    t = rules["texture"]
    if max(w, h) > t["max_size"]:
        out.append(f"{label} is {w} x {h}, rule texture.max_size = {t['max_size']}")
    if t.get("power_of_two") and not (_pow2(w) and _pow2(h)):
        out.append(f"{label} is {w} x {h}, rule texture.power_of_two = true")
    return out


def check_name(label: str, name: str, rules: dict) -> list[str]:
    pat = rules["name"]["pattern"]
    return [] if re.fullmatch(pat, name) else [f"{label} `{name}` breaks rule name.pattern = '{pat}'"]


def check_glb(path: Path, rules: dict) -> list[str]:
    gltf, binchunk = read_glb(path.read_bytes())
    out = []
    m = rules["mesh"]
    for i, mesh in enumerate(gltf.get("meshes", [])):
        name = mesh.get("name", f"#{i}")
        out += check_name(f"{path.name}: mesh", name, rules)
        tris = 0
        for prim in mesh["primitives"]:
            if prim.get("mode", 4) != 4:
                continue
            idx = prim.get("indices")
            count = gltf["accessors"][idx]["count"] if idx is not None else gltf["accessors"][prim["attributes"]["POSITION"]]["count"]
            tris += count // 3
        if tris > m["max_triangles"]:
            out.append(f"{path.name}: mesh `{name}` has {tris} triangles, rule mesh.max_triangles = {m['max_triangles']}")
        mats = len({prim.get("material", -1) for prim in mesh["primitives"]})
        if mats > m["max_materials"]:
            out.append(f"{path.name}: mesh `{name}` has {mats} materials, rule mesh.max_materials = {m['max_materials']}")
    for i, skin in enumerate(gltf.get("skins", [])):
        if len(skin["joints"]) > m["max_bones"]:
            out.append(f"{path.name}: skin `{skin.get('name', i)}` has {len(skin['joints'])} bones, rule mesh.max_bones = {m['max_bones']}")
    for kind in ("nodes", "materials"):
        for item in gltf.get(kind, []):
            if "name" in item:
                out += check_name(f"{path.name}: {kind[:-1]}", item["name"], rules)
    for i, img in enumerate(gltf.get("images", [])):
        if "bufferView" in img:
            v = gltf["bufferViews"][img["bufferView"]]
            data = binchunk[v.get("byteOffset", 0): v.get("byteOffset", 0) + v["byteLength"]]
            w, h = _image_size(data)
            out += check_image(f"{path.name}: image `{img.get('name', i)}`", w, h, rules)
    return out


def check_file(path: Path, rules: dict) -> list[str]:
    out = check_name(f"{path.name}: file", path.stem, rules)
    suffix = path.suffix.lower()
    if suffix == ".glb":
        out += check_glb(path, rules)
    elif suffix in (".png", ".jpg", ".jpeg"):
        w, h = _image_size(path.read_bytes())
        out += check_image(path.name, w, h, rules)
    return out


LOD = re.compile(r"_lod(\d+)$")


def make_variants(src: Path, out: Path, target: str, rules: dict) -> dict:
    """Copies for `target` under out/<target>/, and the listing (also written to out/variants.json, merged)."""
    from PIL import Image
    v = rules["variant"].get(target)
    if v is None:
        raise SystemExit(f"validate: no [variant.{target}] in the rules")
    listing_path = out / "variants.json"
    listing = json.loads(listing_path.read_text()) if listing_path.exists() else {}
    dest = out / target
    dest.mkdir(parents=True, exist_ok=True)
    for f in sorted(p for p in src.rglob("*") if p.is_file()):
        rel = f.relative_to(src).as_posix()
        m = LOD.search(f.stem)
        if m and int(m.group(1)) >= v.get("max_lods", 99):
            listing.setdefault(rel, {})[target] = None  # left out of this target
            continue
        o = dest / rel
        o.parent.mkdir(parents=True, exist_ok=True)
        if f.suffix.lower() in (".png", ".jpg", ".jpeg") and v.get("texture_scale", 1) != 1:
            with Image.open(f) as im:
                lo = v.get("texture_min", 1)
                w = max(lo, int(im.width * v["texture_scale"]))
                h = max(lo, int(im.height * v["texture_scale"]))
                im.resize((w, h), Image.Resampling.LANCZOS).save(o)
        else:
            shutil.copyfile(f, o)
        listing.setdefault(rel, {})[target] = f"{target}/{rel}"
    listing_path.write_text(json.dumps(listing, indent=1, sort_keys=True) + "\n")
    return listing


def _glb(meshes: list, skins: list, images: list[bytes]) -> bytes:
    """A small glTF binary for the self-test: meshes as (name, triangle count, primitives)."""
    gltf = {"asset": {"version": "2.0"}, "meshes": [], "accessors": [], "bufferViews": [], "buffers": [{"byteLength": 0}]}
    bin_ = b""
    for name, tris, prims in meshes:
        mesh = {"name": name, "primitives": []}
        for k in range(prims):
            share = tris // prims + (tris % prims if k == 0 else 0)
            gltf["accessors"].append({"componentType": 5125, "type": "SCALAR", "count": share * 3})
            mesh["primitives"].append({"attributes": {"POSITION": 0}, "indices": len(gltf["accessors"]) - 1, "material": k})
        gltf["meshes"].append(mesh)
    gltf["skins"] = [{"name": n, "joints": list(range(j))} for n, j in skins]
    gltf["images"] = []
    for i, data in enumerate(images):
        gltf["bufferViews"].append({"buffer": 0, "byteOffset": len(bin_), "byteLength": len(data)})
        gltf["images"].append({"name": f"img{i}", "bufferView": len(gltf["bufferViews"]) - 1, "mimeType": "image/png"})
        bin_ += data + b"\0" * (-len(data) % 4)
    gltf["buffers"][0]["byteLength"] = len(bin_)
    js = json.dumps(gltf).encode()
    js += b" " * (-len(js) % 4)
    body = struct.pack("<II", len(js), CHUNK_JSON) + js + struct.pack("<II", len(bin_), CHUNK_BIN) + bin_
    return struct.pack("<III", GLTF_MAGIC, 2, 12 + len(body)) + body


def _png(w: int, h: int) -> bytes:
    from PIL import Image
    b = BytesIO()
    Image.new("RGBA", (w, h), (200, 100, 50, 255)).save(b, "PNG")
    return b.getvalue()


def selftest() -> int:
    fails = []
    rules = load_rules(None)
    rules["mesh"]["max_triangles"] = 1000
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        good = r / "crate.glb"
        good.write_bytes(_glb([("Crate", 12, 1)], [("rig", 20)], [_png(256, 256)]))
        bad = r / "big rock.glb"
        bad.write_bytes(_glb([("Rock", 1500, 9)], [("rig", 200)], [_png(300, 200)]))
        if check_file(good, rules):
            fails.append(f"a good file passes: {check_file(good, rules)}")
        errs = check_file(bad, rules)
        want = ["breaks rule name.pattern", "1500 triangles, rule mesh.max_triangles = 1000", "9 materials", "200 bones",
                "300 x 200, rule texture.power_of_two"]
        for w in want:
            if not any(w in e for e in errs):
                fails.append(f"a broken file names `{w}`: {errs}")
        src = r / "src"
        (src / "tex").mkdir(parents=True)
        (src / "tex/wall.png").write_bytes(_png(512, 256))
        (src / "tex/tiny.png").write_bytes(_png(64, 64))
        for k in range(4):
            (src / f"rock_lod{k}.glb").write_bytes(good.read_bytes())
        out = r / "out"
        listing = make_variants(src, out, "mobile", rules)
        from PIL import Image
        with Image.open(out / "mobile/tex/wall.png") as im:
            if im.size != (256, 128):
                fails.append(f"mobile wall.png halves to 256 x 128, got {im.size}")
        with Image.open(out / "mobile/tex/tiny.png") as im:
            if im.size != (64, 64):
                fails.append(f"tiny.png stays at texture_min 64, got {im.size}")
        if listing["rock_lod1.glb"]["mobile"] != "mobile/rock_lod1.glb" or listing["rock_lod2.glb"]["mobile"] is not None:
            fails.append(f"two LODs kept on mobile: {listing}")
    for f in fails:
        print("validate selftest FAIL:", f)
    print(f"validate selftest: {'ok' if not fails else str(len(fails)) + ' failed'}")
    return 1 if fails else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--rules", type=Path, default=Path("asset_rules.toml"))
    sp = ap.add_subparsers(dest="cmd", required=True)
    c = sp.add_parser("check")
    c.add_argument("files", nargs="+", type=Path)
    v = sp.add_parser("variants")
    v.add_argument("src", type=Path)
    v.add_argument("out", type=Path)
    v.add_argument("--target", required=True)
    a = ap.parse_args(argv)
    rules = load_rules(a.rules)
    if a.cmd == "variants":
        listing = make_variants(a.src, a.out, a.target, rules)
        kept = sum(1 for x in listing.values() if x.get(a.target))
        print(f"validate: {kept} files for {a.target} in {a.out / a.target}, listing {a.out / 'variants.json'}")
        return 0
    bad = 0
    for f in a.files:
        for e in check_file(f, rules):
            print(e)
            bad += 1
    print(f"validate: {len(a.files)} files, {bad} broken rules")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
