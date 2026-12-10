#!/usr/bin/env python3
"""Aseprite sprites to the atlas packer's input (ludens-engine #219): one sheet PNG and a manifest that
`scripts/assets/pack_atlas.py --manifest` (#191) packs into a `.latlas`.

    python3 scripts/assets/convert_aseprite.py hero.json OUT_DIR          # Aseprite's JSON export (array or hash) + its PNG
    python3 scripts/assets/convert_aseprite.py hero.aseprite OUT_DIR      # runs the Aseprite command line to export first
    python3 scripts/assets/convert_aseprite.py --selftest                 # a generated export with 3 tags, no Aseprite

Export by hand: `aseprite -b hero.aseprite --sheet hero.png --data hero.json --format json-array --list-tags --list-slices`.

Writes OUT_DIR/<name>.png (every frame at its full size, untrimmed, in one row, so frame i is column i) and
OUT_DIR/<name>.toml:

    [[image]]
    file = "hero.png"
    name = "hero"                 # frames hero/0 .. hero/N-1
    grid = [N, 1]
    pivot = [8, 15]               # a slice named "pivot" with a pivot point, else --pivot, else the centre
    duration_ms = [100, 100, ...] # Aseprite's frame durations

    [[anim]]                      # one per tag
    name = "walk"
    frames = ["hero/0", "hero/1", "hero/2"]
    mode = "loop"                 # forward: loop; reverse: the frames reversed; pingpong: ping_pong; repeat = 1: once

<name> is the PNG's stem unless `--name` is given. A frame trimmed by the export ("trimmed": true) is put back at its
`spriteSourceSize` offset inside `sourceSize`; a rotated frame is refused (export without --sheet-type packed rotation).
Every frame must have the same `sourceSize`. The output bytes depend only on the input: PNGs are written with Pillow
(pinned in pixi.toml) at compress level 9 and no metadata, the manifest in a fixed order."""
import argparse
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

DIRECTIONS = ("forward", "reverse", "pingpong", "pingpong_reverse")


def fail(msg: str) -> None:
    raise SystemExit(f"convert_aseprite: {msg}")


def frames_of(data: dict) -> list[dict]:
    frames = data.get("frames")
    if isinstance(frames, dict):  # --format json-hash: insertion order is frame order
        return list(frames.values())
    if isinstance(frames, list):
        return frames
    fail("no `frames` in the JSON (export with --data)")
    return []


def pivot_of(data: dict, w: int, h: int, given: list[int] | None) -> list[int]:
    for s in data.get("meta", {}).get("slices", []):
        if s.get("name") == "pivot":
            for key in s.get("keys", []):
                if "pivot" in key:
                    b = key.get("bounds", {"x": 0, "y": 0})
                    return [int(b["x"]) + int(key["pivot"]["x"]), int(b["y"]) + int(key["pivot"]["y"])]
    if given:
        return list(given)
    return [w // 2, h // 2]


def anims_of(data: dict, name: str, n: int) -> list[dict]:
    out = []
    seen = set()
    for tag in data.get("meta", {}).get("frameTags", []):
        tname, a, b = tag["name"], int(tag["from"]), int(tag["to"])
        direction = tag.get("direction", "forward")
        if direction not in DIRECTIONS:
            fail(f"tag {tname!r}: unknown direction {direction!r}")
        if not (0 <= a <= b < n):
            fail(f"tag {tname!r}: frames {a}..{b} outside 0..{n - 1}")
        if tname in seen:
            fail(f"two tags are named {tname!r}")
        if not tname.isascii() or not tname or '"' in tname:
            fail(f"tag {tname!r}: animation names are ASCII without quotes")
        seen.add(tname)
        idx = list(range(a, b + 1))
        if direction in ("reverse", "pingpong_reverse"):
            idx.reverse()
        mode = "ping_pong" if direction.startswith("pingpong") else "loop"
        if str(tag.get("repeat", "")) == "1":
            mode = "once"
        out.append({"name": tname, "frames": [f"{name}/{i}" for i in idx], "mode": mode})
    return out


def convert(json_path: pathlib.Path, out_dir: pathlib.Path, name: str | None = None,
            pivot: list[int] | None = None) -> tuple[pathlib.Path, pathlib.Path]:
    data = json.loads(json_path.read_text(encoding="utf-8"))
    frames = frames_of(data)
    if not frames:
        fail(f"{json_path}: no frames")
    image = data.get("meta", {}).get("image")
    if not image:
        fail(f"{json_path}: no meta.image (the sheet PNG)")
    sheet = Image.open(json_path.parent / image).convert("RGBA")
    sizes = {(int(f["sourceSize"]["w"]), int(f["sourceSize"]["h"])) for f in frames}
    if len(sizes) != 1:
        fail(f"frames have different sizes {sorted(sizes)}")
    w, h = sizes.pop()
    name = name or pathlib.Path(image).stem
    if not name.isascii() or not name or "/" in name or '"' in name:
        fail(f"name {name!r} must be ASCII without / or quotes")
    strip = Image.new("RGBA", (w * len(frames), h), (0, 0, 0, 0))
    durations = []
    for i, f in enumerate(frames):
        if f.get("rotated"):
            fail(f"frame {i} is rotated in the sheet; export without rotation")
        r = f["frame"]
        cell = sheet.crop((int(r["x"]), int(r["y"]), int(r["x"]) + int(r["w"]), int(r["y"]) + int(r["h"])))
        off = f.get("spriteSourceSize", {"x": 0, "y": 0})
        strip.paste(cell, (i * w + int(off["x"]), int(off["y"])))
        durations.append(int(f.get("duration", 100)))
    out_dir.mkdir(parents=True, exist_ok=True)
    png = out_dir / f"{name}.png"
    strip.save(png, format="PNG", compress_level=9, optimize=False)
    lines = [
        "# written by scripts/assets/convert_aseprite.py from " + json_path.name + "; pack with scripts/assets/pack_atlas.py",
        "[[image]]",
        f'file = "{png.name}"',
        f'name = "{name}"',
        f"grid = [{len(frames)}, 1]",
        "pivot = [{}, {}]".format(*pivot_of(data, w, h, pivot)),
        "duration_ms = [" + ", ".join(str(d) for d in durations) + "]",
    ]
    for a in anims_of(data, name, len(frames)):
        lines += ["", "[[anim]]", f'name = "{a["name"]}"',
                  "frames = [" + ", ".join(f'"{x}"' for x in a["frames"]) + "]", f'mode = "{a["mode"]}"']
    toml = out_dir / f"{name}.toml"
    toml.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return png, toml


def export_aseprite(src: pathlib.Path, tmp: pathlib.Path) -> pathlib.Path:
    exe = shutil.which("aseprite")
    if not exe:
        fail(f"{src}: the Aseprite command line is not on PATH; export by hand with\n"
             f"  aseprite -b {src} --sheet {src.stem}.png --data {src.stem}.json --format json-array --list-tags --list-slices")
    data = tmp / f"{src.stem}.json"
    subprocess.run([exe, "-b", str(src), "--sheet", str(tmp / f"{src.stem}.png"), "--data", str(data),
                    "--format", "json-array", "--list-tags", "--list-slices"], check=True)
    return data


def _selftest_export(tmp: pathlib.Path, as_hash: bool) -> pathlib.Path:
    """Six 8x8 frames packed in a 3x2 sheet; frames 1 and 4 trimmed to 6x5 at (1, 2); 3 tags; a pivot slice."""
    sheet = Image.new("RGBA", (24, 16), (0, 0, 0, 0))
    frames = []
    for i in range(6):
        x, y = (i % 3) * 8, (i // 3) * 8
        trimmed = i in (1, 4)
        fw, fh = (6, 5) if trimmed else (8, 8)
        for py in range(fh):
            for px in range(fw):
                sheet.putpixel((x + px, y + py), (40 * i, 255 - 30 * px, 20 * py, 255))
        frames.append({
            "filename": f"hero {i}.aseprite", "frame": {"x": x, "y": y, "w": fw, "h": fh}, "rotated": False,
            "trimmed": trimmed, "spriteSourceSize": {"x": 1 if trimmed else 0, "y": 2 if trimmed else 0, "w": fw, "h": fh},
            "sourceSize": {"w": 8, "h": 8}, "duration": 80 + 20 * i,
        })
    sheet.save(tmp / "hero.png")
    meta = {"app": "https://www.aseprite.org/", "image": "hero.png", "size": {"w": 24, "h": 16},
            "frameTags": [
                {"name": "walk", "from": 0, "to": 2, "direction": "forward"},
                {"name": "idle", "from": 3, "to": 4, "direction": "pingpong"},
                {"name": "die", "from": 3, "to": 5, "direction": "reverse", "repeat": "1"},
            ],
            "slices": [{"name": "pivot", "keys": [{"frame": 0, "bounds": {"x": 2, "y": 1, "w": 4, "h": 7}, "pivot": {"x": 2, "y": 6}}]}]}
    body = {"frames": {f["filename"]: f for f in frames} if as_hash else frames, "meta": meta}
    p = tmp / ("hero_hash.json" if as_hash else "hero.json")
    p.write_text(json.dumps(body), encoding="utf-8")
    return p


EXPECTED_TOML = """\
[[image]]
file = "hero.png"
name = "hero"
grid = [6, 1]
pivot = [4, 7]
duration_ms = [80, 100, 120, 140, 160, 180]

[[anim]]
name = "walk"
frames = ["hero/0", "hero/1", "hero/2"]
mode = "loop"

[[anim]]
name = "idle"
frames = ["hero/3", "hero/4"]
mode = "ping_pong"

[[anim]]
name = "die"
frames = ["hero/5", "hero/4", "hero/3"]
mode = "once"
"""


def selftest() -> int:
    problems = []
    with tempfile.TemporaryDirectory() as d:
        tmp = pathlib.Path(d)
        outs = []
        for as_hash in (False, True):
            src = _selftest_export(tmp, as_hash)
            png, toml = convert(src, tmp / ("out_hash" if as_hash else "out"))
            text = toml.read_text(encoding="utf-8")
            body = text.split("\n", 1)[1]
            if body != EXPECTED_TOML:
                problems.append(f"manifest ({'hash' if as_hash else 'array'} export) differs:\n{body}")
            outs.append(hashlib.sha256(png.read_bytes()).hexdigest())
        if outs[0] != outs[1]:
            problems.append("the array and the hash export give different PNGs")
        strip = Image.open(tmp / "out/hero.png").convert("RGBA")
        if strip.size != (48, 8):
            problems.append(f"strip is {strip.size}, not (48, 8)")
        # frame 1 was trimmed to 6x5 at (1, 2): its top-left texel of the export lands at (8 + 1, 2); (8, 0) is empty
        if strip.getpixel((9, 2)) != (40, 255, 0, 255) or strip.getpixel((8, 0))[3] != 0:
            problems.append(f"trimmed frame 1 not put back at (1, 2): {strip.getpixel((9, 2))}, {strip.getpixel((8, 0))}")
        again, _ = convert(tmp / "hero.json", tmp / "again")
        if hashlib.sha256(again.read_bytes()).hexdigest() != outs[0]:
            problems.append("a second run gave other PNG bytes")
        bad = json.loads((tmp / "hero.json").read_text())
        bad["meta"]["frameTags"].append({"name": "walk", "from": 0, "to": 1, "direction": "forward"})
        (tmp / "bad.json").write_text(json.dumps(bad))
        try:
            convert(tmp / "bad.json", tmp / "bad")
            problems.append("two tags with the same name were accepted")
        except SystemExit as e:
            if "two tags" not in str(e):
                problems.append(f"wrong error for a repeated tag: {e}")
        print(f"convert_aseprite selftest: 6 frames, 3 tags, strip sha256 {outs[0][:16]}...")
    for p in problems:
        print("  " + p)
    print("convert_aseprite selftest:", "FAIL" if problems else "ok")
    return 1 if problems else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("src", nargs="?", help="Aseprite JSON export, or a .aseprite / .ase file")
    ap.add_argument("out", nargs="?", help="output directory")
    ap.add_argument("--name", help="frame and file name (default: the sheet PNG's stem)")
    ap.add_argument("--pivot", type=int, nargs=2, metavar=("X", "Y"), help="pivot when the sprite has no pivot slice")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if not a.src or not a.out:
        ap.error("src and out are required")
    src = pathlib.Path(a.src)
    with tempfile.TemporaryDirectory() as d:
        if src.suffix in (".aseprite", ".ase"):
            src = export_aseprite(src, pathlib.Path(d))
        png, toml = convert(src, pathlib.Path(a.out), a.name, a.pivot)
    print(f"convert_aseprite: {png} ({png.stat().st_size} bytes), {toml}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
