#!/usr/bin/env python3
"""Convert a Tiled map (.tmj, JSON) into the engine's tilemap (.ltilemap v1, read by game/tilemap.mojo; #191), and pack
its tileset images into an atlas (.latlas, scripts/assets/pack_atlas.py) whose frame names the map refers to.

Usage:
  python3 scripts/assets/convert_tilemap.py level.tmj level.ltilemap --atlas tiles.latlas
  python3 scripts/assets/convert_tilemap.py --selftest [--keep DIR]   # converts a generated map twice, checks it

What is read from the map (finite maps, orthogonal, tile layers only; other layer types are skipped):
- each tile layer's `data`, `name`, `offsetx` / `offsety`, and two custom properties: `sort_layer` (string, the
  `DrawLayers` name, default "world") and `order` (int, default the layer's position in the file)
- tilesets, embedded or external (`source`, a .tsj next to the map): the image is cut into a grid of tilewidth x
  tileheight cells, frame `<image stem>/<id>` (the names pack_atlas.py gives a sheet)
- per tile: collision rectangles from its `objectgroup` (rectangle objects, tile pixels), and the custom properties
  `terrain` (int), `rule` ("4" or "blob") and `mask` (int) for autotiling (game/tilemap.mojo `autotile`)

Flip bits: horizontal and vertical are kept; Tiled's diagonal flip (rotation) is refused. The output depends only on
the inputs: the selftest converts twice and compares sha256 of both files."""
import argparse
import hashlib
import json
import pathlib
import struct
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import pack_atlas  # noqa: E402

MAGIC = b"LTMP"
VERSION = 1
H_FLIP, V_FLIP, D_FLIP = 0x80000000, 0x40000000, 0x20000000
RULES = {"": 0, "4": 1, "blob": 2}


def props(obj: dict) -> dict:
    return {p["name"]: p["value"] for p in obj.get("properties", [])}


def name_bytes(s: str) -> bytes:
    if not s.isascii():
        raise SystemExit(f"convert_tilemap: name {s!r} must be ASCII")
    b = s.encode()
    return struct.pack("<I", len(b)) + b


def load_tilesets(m: dict, base: pathlib.Path) -> list[dict]:
    out = []
    for ts in m["tilesets"]:
        first = ts["firstgid"]
        tsdir = base
        if "source" in ts:
            path = base / ts["source"]
            ts = json.loads(path.read_text())
            tsdir = path.parent
        if "image" not in ts:
            raise SystemExit(f"convert_tilemap: tileset {ts.get('name')} has no single image (image collections are not supported)")
        ts = dict(ts, firstgid=first, dir=tsdir)
        out.append(ts)
    return out


def convert(tmj: pathlib.Path) -> tuple[bytes, list[dict], pathlib.Path]:
    """(.ltilemap bytes, pack_atlas image specs, base dir)."""
    m = json.loads(tmj.read_text())
    if m.get("infinite"):
        raise SystemExit("convert_tilemap: infinite maps (chunks) are not supported; save the map as finite")
    if m.get("orientation", "orthogonal") != "orthogonal":
        raise SystemExit("convert_tilemap: only orthogonal maps")
    tw, th = m["tilewidth"], m["tileheight"]
    tilesets = load_tilesets(m, tmj.parent)
    tiles, images, offsets = [], [], []
    for ts in tilesets:
        if ts["tilewidth"] != tw or ts["tileheight"] != th:
            raise SystemExit(f"convert_tilemap: tileset {ts['name']} has {ts['tilewidth']} x {ts['tileheight']} tiles, the map {tw} x {th}")
        stem = pathlib.Path(ts["image"]).stem
        cols = ts["columns"]
        count = ts["tilecount"]
        rows = (count + cols - 1) // cols
        images.append({"file": str((ts["dir"] / ts["image"]).resolve()), "grid": [cols, rows], "name": stem, "duration_ms": 100})
        offsets.append(len(tiles))
        extra = {t["id"]: t for t in ts.get("tiles", [])}
        for i in range(count):
            t = extra.get(i, {})
            p = props(t)
            rects = []
            for o in t.get("objectgroup", {}).get("objects", []):
                if o.get("ellipse") or o.get("polygon") or o.get("polyline") or o.get("point"):
                    raise SystemExit(f"convert_tilemap: tile {stem}/{i}: only rectangle collision objects")
                rects.append((round(o["x"]), round(o["y"]), round(o["width"]), round(o["height"])))
            tiles.append({"name": f"{stem}/{i}", "terrain": int(p.get("terrain", 0)), "rule": RULES[str(p.get("rule", ""))],
                          "mask": int(p.get("mask", 0)), "rects": rects})
    layers = [layer for layer in m["layers"] if layer["type"] == "tilelayer"]
    out = bytearray(MAGIC + struct.pack("<5I", VERSION, len(tiles), len(layers), tw, th))
    for t in tiles:
        out += name_bytes(t["name"]) + struct.pack("<4I", t["terrain"], t["rule"], t["mask"], len(t["rects"]))
        for r in t["rects"]:
            out += struct.pack("<4i", *r)
    for pos, layer in enumerate(layers):
        p = props(layer)
        cols, rows = layer["width"], layer["height"]
        data = layer["data"]
        if len(data) != cols * rows:
            raise SystemExit(f"convert_tilemap: layer {layer['name']} has {len(data)} cells for {cols} x {rows}")
        out += name_bytes(layer["name"]) + name_bytes(str(p.get("sort_layer", "world")))
        out += struct.pack("<3i2I", int(p.get("order", pos)), round(layer.get("offsetx", 0)), -round(layer.get("offsety", 0)), cols, rows)
        for gid in data:
            if gid == 0:
                out += struct.pack("<I", 0)
                continue
            if gid & D_FLIP:
                raise SystemExit(f"convert_tilemap: layer {layer['name']}: a rotated (diagonally flipped) tile is not supported")
            g = gid & ~(H_FLIP | V_FLIP | D_FLIP)
            k = max(i for i, ts in enumerate(tilesets) if ts["firstgid"] <= g)
            idx = offsets[k] + g - tilesets[k]["firstgid"]
            out += struct.pack("<I", (idx + 1) | (gid & (H_FLIP | V_FLIP)))
    return bytes(out), images, tmj.parent


def write(tmj: pathlib.Path, out: pathlib.Path, atlas: pathlib.Path | None) -> tuple[str, str]:
    data, images, base = convert(tmj)
    out.write_bytes(data)
    ah = ""
    if atlas:
        adata, _, _ = pack_atlas.build(images, [], base, 4096)
        atlas.write_bytes(adata)
        ah = hashlib.sha256(adata).hexdigest()
    return hashlib.sha256(data).hexdigest(), ah


def selftest(keep: str | None) -> int:
    from PIL import Image
    with tempfile.TemporaryDirectory() as td:
        d = pathlib.Path(keep) if keep else pathlib.Path(td)
        d.mkdir(parents=True, exist_ok=True)
        # a 4 x 2 tileset of 8 x 8 tiles: tile i is a solid colour (i * 30, 255 - i * 30, 64)
        img = Image.new("RGBA", (32, 16))
        img.putdata([(((y // 8) * 4 + x // 8) * 30, 255 - ((y // 8) * 4 + x // 8) * 30, 64, 255) for y in range(16) for x in range(32)])
        img.save(d / "ground.png")
        tsj = {"name": "ground", "tilewidth": 8, "tileheight": 8, "columns": 4, "tilecount": 8, "image": "ground.png",
               "tiles": [{"id": 1, "objectgroup": {"objects": [{"x": 0, "y": 0, "width": 8, "height": 8}]}},
                         {"id": 2, "objectgroup": {"objects": [{"x": 0, "y": 4, "width": 8, "height": 4}]},
                          "properties": [{"name": "terrain", "type": "int", "value": 1}, {"name": "rule", "type": "string", "value": "4"},
                                         {"name": "mask", "type": "int", "value": 5}]}]}
        (d / "ground.tsj").write_text(json.dumps(tsj))
        floor = [0] * 30 + [2] * 10  # 10 x 4: bottom row solid
        floor[25] = 3 | H_FLIP  # one half tile, flipped
        sky = [5] * 40
        tmj = {"width": 10, "height": 4, "tilewidth": 8, "tileheight": 8, "orientation": "orthogonal", "infinite": False,
               "tilesets": [{"firstgid": 1, "source": "ground.tsj"}],
               "layers": [{"type": "tilelayer", "name": "sky", "width": 10, "height": 4, "data": sky,
                           "properties": [{"name": "sort_layer", "type": "string", "value": "background"}]},
                          {"type": "objectgroup", "name": "spawns", "objects": []},
                          {"type": "tilelayer", "name": "floor", "width": 10, "height": 4, "data": floor, "offsety": 8}]}
        (d / "level.tmj").write_text(json.dumps(tmj))
        a = write(d / "level.tmj", d / "level.ltilemap", d / "tiles.latlas")
        b = write(d / "level.tmj", d / "level2.ltilemap", d / "tiles2.latlas")
        ok = a == b
        print(f"  [{'PASS' if ok else 'FAIL'}] converted twice: ltilemap sha256 {a[0][:16]} {b[0][:16]}, atlas {a[1][:16]} {b[1][:16]}")
        data = (d / "level.ltilemap").read_bytes()
        n_tiles, n_layers = struct.unpack_from("<2I", data, 8)
        shape = n_tiles == 8 and n_layers == 2
        print(f"  [{'PASS' if shape else 'FAIL'}] 8 tiles, 2 tile layers (the object layer skipped), {len(data)} bytes")
        refused = False
        bad = dict(tmj, layers=[dict(tmj["layers"][2], data=[1 | D_FLIP] * 40)])
        (d / "bad.tmj").write_text(json.dumps(bad))
        try:
            convert(d / "bad.tmj")
        except SystemExit:
            refused = True
        print(f"  [{'PASS' if refused else 'FAIL'}] a rotated tile is refused")
        return 0 if ok and shape and refused else 1


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("tmj", nargs="?")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--atlas")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--keep", help="with --selftest: write the generated files into this directory")
    args = ap.parse_args(argv)
    if args.selftest:
        return selftest(args.keep)
    if not args.tmj or not args.out:
        ap.error("a .tmj and an output .ltilemap are required")
    h, ah = write(pathlib.Path(args.tmj), pathlib.Path(args.out), pathlib.Path(args.atlas) if args.atlas else None)
    print(f"convert_tilemap: {args.out} sha256 {h[:16]}" + (f", {args.atlas} sha256 {ah[:16]}" if ah else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
