#!/usr/bin/env python3
"""Convert a DragonBones JSON skeleton (format 5.x) to .lskel v1, read by game/skeleton2d.mojo (#218).

Usage:
  python3 scripts/assets/convert_dragonbones.py hero_ske.json out.lskel [--armature hero] [--ppu 100]
  python3 scripts/assets/convert_dragonbones.py --selftest [--keep build/skel_selftest]

DragonBones' runtimes are MIT licensed, so reading its export is not tied to an editor licence. Spine's JSON is not
read: the Spine Runtimes License allows its runtimes only with a Spine Editor licence, and whether an independent reader
of the export falls under it is undecided (docs/2d.md "Skeletons").

What is read: bones (x, y, skX = skY rotation, scX, scY), slots (parent bone, displayIndex, color, blendMode "add"),
the first skin's image displays (name and transform), and animations (duration, playTimes; bone translateFrame,
rotateFrame, scaleFrame; slot displayFrame, colorFrame; tweenEasing 0 = linear, absent = stepped, curve [x1, y1, x2,
y2] = cubic Bezier). What is refused with a message: skew (skX != skY), mesh / bounding-box / armature displays, and
curves with more than four numbers. DragonBones has y down and clockwise degrees; .lskel has y up, counter-clockwise
radians, and positions in world units (pixels / ppu). Rotation keys are unwrapped so that each step to the next key is
the short way round. Colour keys are stored as multipliers of the slot's setup colour.

.lskel v1, little endian; a name is u32 length + ASCII bytes:
  "LSKL", u32 version=1, name
  u32 bones;       per bone: name, i32 parent (-1 root, always an earlier bone), f64 x, y, rot, sx, sy
  u32 slots;       per slot: name, u32 bone, i32 setup attachment (-1 none), f32 r, g, b, a, u32 blend (0 alpha, 1 add)
  u32 attachments; per attachment: name (atlas frame), u32 slot, f64 x, y, rot, sx, sy
  u32 anims;       per anim: name, u32 duration_ms, u32 plays (0 loop), u32 timelines;
                   per timeline: u8 kind (0 translate, 1 rotate, 2 scale, 3 attachment, 4 colour), u32 target, u32 keys;
                   per key: u32 time_ms, u8 curve (0 linear, 1 step, 2 Bezier), f32 x1, y1, x2, y2, f64 v0, v1, v2, v3
Key times are round(frame * 1000 / frameRate) from the animation start, so they do not drift over long animations.
The same input gives the same bytes (the selftest converts twice and compares sha256)."""
import argparse
import hashlib
import json
import math
import pathlib
import struct
import sys

MAGIC = b"LSKL"
VERSION = 1
TRANSLATE, ROTATE, SCALE, ATTACHMENT, COLOR = range(5)
LINEAR, STEP, BEZIER = range(3)


def fail(msg: str) -> None:
    raise SystemExit(f"convert_dragonbones: {msg}")


def _name(s: str) -> bytes:
    if not s.isascii():
        fail(f"name {s!r} must be ASCII")
    b = s.encode()
    return struct.pack("<I", len(b)) + b


def _transform(t: dict | None, ppu: float, what: str) -> tuple[float, float, float, float, float]:
    t = t or {}
    skx, sky = float(t.get("skX", 0.0)), float(t.get("skY", 0.0))
    if abs(skx - sky) > 1e-6:
        fail(f"{what}: skew (skX {skx} != skY {sky}) is not supported")
    return _z((float(t.get("x", 0.0)) / ppu, -float(t.get("y", 0.0)) / ppu, -math.radians(sky),
               float(t.get("scX", 1.0)), float(t.get("scY", 1.0))))


def _z(v: tuple) -> tuple:
    """-0.0 written as 0.0, so a negated zero does not change the bytes."""
    return tuple(x + 0.0 for x in v)


def _color(c: dict | None) -> tuple[float, float, float, float]:
    c = c or {}
    return (c.get("rM", 100) / 100.0, c.get("gM", 100) / 100.0, c.get("bM", 100) / 100.0, c.get("aM", 100) / 100.0)


def _curve(fr: dict, what: str) -> tuple[int, tuple[float, float, float, float]]:
    if "curve" in fr:
        c = fr["curve"]
        if len(c) != 4:
            fail(f"{what}: a curve of {len(c)} numbers (only [x1, y1, x2, y2] is read)")
        return BEZIER, tuple(float(v) for v in c)
    if fr.get("tweenEasing") is not None:
        return LINEAR, (0.0, 0.0, 1.0, 1.0)
    return STEP, (0.0, 0.0, 1.0, 1.0)


def _keys(frames: list[dict], rate: float, value, what: str) -> list[tuple]:
    """(time_ms, curve, (x1, y1, x2, y2), (v0, v1, v2, v3)) per frame; `value(frame)` gives the four values."""
    out = []
    at = 0
    for i, fr in enumerate(frames):
        curve, c = _curve(fr, f"{what} key {i}")
        out.append((round(at * 1000.0 / rate), curve, c, _z(value(fr))))
        at += int(fr.get("duration", 1))
    return out


def convert(doc: dict, armature: str | None, ppu: float) -> bytes:
    arms = doc.get("armature") or fail("no armature in the file")
    arm = arms[0] if armature is None else next((a for a in arms if a.get("name") == armature), None)
    if arm is None:
        fail(f"no armature named {armature!r}")
    rate = float(arm.get("frameRate", doc.get("frameRate", 24)))
    # bones, parents first
    src = arm.get("bone", [])
    by_name = {b["name"]: b for b in src}
    order: list[str] = []
    seen: set[str] = set()

    def visit(n: str, depth: int = 0) -> None:
        if n in seen:
            return
        if depth > len(src):
            fail(f"bone parent cycle at {n!r}")
        p = by_name[n].get("parent")
        if p is not None:
            if p not in by_name:
                fail(f"bone {n!r} names a missing parent {p!r}")
            visit(p, depth + 1)
        seen.add(n)
        order.append(n)

    for b in src:
        visit(b["name"])
    bone_ix = {n: i for i, n in enumerate(order)}
    out = bytearray(MAGIC + struct.pack("<I", VERSION) + _name(arm.get("name", "skeleton")))
    out += struct.pack("<I", len(order))
    for n in order:
        b = by_name[n]
        p = bone_ix[b["parent"]] if b.get("parent") is not None else -1
        out += _name(n) + struct.pack("<i", p) + struct.pack("<5d", *_transform(b.get("transform"), ppu, f"bone {n!r}"))
    # slots and the first skin's displays
    slots = arm.get("slot", [])
    slot_ix = {s["name"]: i for i, s in enumerate(slots)}
    skin = (arm.get("skin") or [{}])[0]
    displays: dict[str, list] = {s["name"]: s.get("display", []) for s in skin.get("slot", [])}
    atts: list[tuple[str, int, tuple]] = []
    att_of: dict[tuple[int, int], int] = {}  # (slot, display index) -> attachment
    for si, s in enumerate(slots):
        for di, d in enumerate(displays.get(s["name"], [])):
            kind = d.get("type", "image")
            if kind != "image":
                fail(f"slot {s['name']!r} display {d.get('name')!r}: type {kind!r} is not supported (image only)")
            att_of[(si, di)] = len(atts)
            atts.append((d["name"], si, _transform(d.get("transform"), ppu, f"display {d['name']!r}")))
    setup_color: list[tuple] = []
    out += struct.pack("<I", len(slots))
    for si, s in enumerate(slots):
        if s.get("parent") not in bone_ix:
            fail(f"slot {s['name']!r} names a missing bone {s.get('parent')!r}")
        di = int(s.get("displayIndex", 0))
        col = _color(s.get("color"))
        setup_color.append(col)
        blend = 1 if s.get("blendMode") == "add" else 0
        out += _name(s["name"]) + struct.pack("<Ii", bone_ix[s["parent"]], att_of.get((si, di), -1))
        out += struct.pack("<4fI", *col, blend)
    out += struct.pack("<I", len(atts))
    for name, si, tr in atts:
        out += _name(name) + struct.pack("<I", si) + struct.pack("<5d", *tr)
    # animations
    anims = arm.get("animation", [])
    out += struct.pack("<I", len(anims))
    for an in anims:
        tls: list[tuple[int, int, list]] = []
        for bt in an.get("bone", []):
            if bt["name"] not in bone_ix:
                fail(f"animation {an['name']!r} names a missing bone {bt['name']!r}")
            bi = bone_ix[bt["name"]]
            what = f"animation {an['name']!r} bone {bt['name']!r}"
            if bt.get("translateFrame"):
                tls.append((TRANSLATE, bi, _keys(bt["translateFrame"], rate, lambda f: (
                    float(f.get("x", 0.0)) / ppu, -float(f.get("y", 0.0)) / ppu, 0.0, 0.0), what + " translate")))
            if bt.get("rotateFrame"):
                ks = _keys(bt["rotateFrame"], rate, lambda f: (-math.radians(float(f.get("rotate", 0.0))), 0.0, 0.0, 0.0),
                           what + " rotate")
                for i in range(1, len(ks)):  # unwrap: each step the short way round
                    prev, cur = ks[i - 1][3][0], ks[i][3][0]
                    cur = prev + (cur - prev + math.pi) % (2.0 * math.pi) - math.pi
                    ks[i] = (ks[i][0], ks[i][1], ks[i][2], (cur, 0.0, 0.0, 0.0))
                tls.append((ROTATE, bi, ks))
            if bt.get("scaleFrame"):
                tls.append((SCALE, bi, _keys(bt["scaleFrame"], rate, lambda f: (
                    float(f.get("x", 1.0)), float(f.get("y", 1.0)), 0.0, 0.0), what + " scale")))
        for st in an.get("slot", []):
            if st["name"] not in slot_ix:
                fail(f"animation {an['name']!r} names a missing slot {st['name']!r}")
            si = slot_ix[st["name"]]
            what = f"animation {an['name']!r} slot {st['name']!r}"
            if st.get("displayFrame"):
                ks = _keys(st["displayFrame"], rate, lambda f, si=si: (float(att_of.get((si, int(f.get("value", 0))), -1)), 0.0, 0.0, 0.0),
                           what + " display")
                tls.append((ATTACHMENT, si, [(t, STEP, c, v) for t, _, c, v in ks]))
            if st.get("colorFrame"):
                base = setup_color[si]
                tls.append((COLOR, si, _keys(st["colorFrame"], rate, lambda f, base=base: tuple(
                    (v / b if b > 0 else 0.0) for v, b in zip(_color(f.get("value")), base, strict=True)), what + " colour")))
        out += _name(an["name"]) + struct.pack("<III", round(int(an.get("duration", 1)) * 1000.0 / rate),
                                                int(an.get("playTimes", 1)), len(tls))
        for kind, target, keys in tls:
            out += struct.pack("<BII", kind, target, len(keys))
            for t, curve, c, v in keys:
                out += struct.pack("<IB4f4d", t, curve, *c, *v)
    return bytes(out)


def sample_doc() -> dict:
    """A three-bone character (root, body, arm), two slots, the arm with two images; animations: idle (loops, Bezier,
    colour) and wave (plays once, a stepped image swap and a rotation through 180 degrees)."""
    return {
        "frameRate": 24, "name": "sample", "version": "5.5",
        "armature": [{
            "type": "Armature", "frameRate": 24, "name": "hero",
            "bone": [
                {"name": "arm", "parent": "body", "transform": {"x": 10, "y": -20, "skX": 30, "skY": 30}},
                {"name": "root"},
                {"name": "body", "parent": "root", "transform": {"y": -40, "scX": 1, "scY": 1}},
            ],
            "slot": [
                {"name": "body", "parent": "body"},
                {"name": "arm", "parent": "arm", "color": {"aM": 80}},
            ],
            "skin": [{"slot": [
                {"name": "body", "display": [{"name": "hero/body", "transform": {"y": -10}}]},
                {"name": "arm", "display": [{"name": "hero/arm", "transform": {"x": 8}},
                                            {"name": "hero/fist", "transform": {"x": 12, "skX": 90, "skY": 90}}]},
            ]}],
            "animation": [
                {"name": "idle", "duration": 24, "playTimes": 0,
                 "bone": [{"name": "body",
                           "translateFrame": [{"duration": 12, "curve": [0.5, 0, 0.5, 1]}, {"duration": 12, "y": -4, "tweenEasing": 0},
                                              {"duration": 0}],
                           "scaleFrame": [{"duration": 12, "tweenEasing": 0}, {"duration": 12, "x": 1.05, "y": 0.95, "tweenEasing": 0},
                                          {"duration": 0}]}],
                 "slot": [{"name": "arm", "colorFrame": [{"duration": 12, "tweenEasing": 0, "value": {"aM": 80}},
                                                         {"duration": 12, "tweenEasing": 0, "value": {"aM": 40}}, {"duration": 0}]}]},
                {"name": "wave", "duration": 30, "playTimes": 1,
                 "bone": [{"name": "arm", "rotateFrame": [{"duration": 10, "tweenEasing": 0, "rotate": 170},
                                                          {"duration": 10, "tweenEasing": 0, "rotate": -170},
                                                          {"duration": 10, "rotate": 0}, {"duration": 0}]}],
                 "slot": [{"name": "arm", "displayFrame": [{"duration": 15}, {"duration": 15, "value": 1}]}]},
            ],
        }],
    }


def selftest(keep: str | None) -> int:
    doc = sample_doc()
    a = convert(doc, None, 16.0)
    b = convert(json.loads(json.dumps(doc)), "hero", 16.0)
    ha, hb = hashlib.sha256(a).hexdigest(), hashlib.sha256(b).hexdigest()
    ok = ha == hb
    # bones come out parent-first, the arm's rotation is -30 degrees in radians
    pos = 8 + 4 + 4  # magic, version, name "hero"
    nb = struct.unpack_from("<I", a, pos)[0]
    pos += 4
    names = []
    for _ in range(nb):
        n = struct.unpack_from("<I", a, pos)[0]
        names.append(a[pos + 4:pos + 4 + n].decode())
        pos += 4 + n
        parent = struct.unpack_from("<i", a, pos)[0]
        x, y, rot, sx, sy = struct.unpack_from("<5d", a, pos + 4)
        pos += 4 + 40
        if names[-1] == "arm":
            ok &= abs(rot + math.radians(30)) < 1e-12 and abs(x - 10 / 16) < 1e-12 and abs(y - 20 / 16) < 1e-12 and parent == 1
    ok &= names == ["root", "body", "arm"]
    for bad, msg in [({"skX": 10, "skY": 20}, "skew"), ]:
        d = sample_doc()
        d["armature"][0]["bone"][0]["transform"] = bad
        try:
            convert(d, None, 16.0)
            ok = False
        except SystemExit as e:
            ok &= msg in str(e)
    print(f"convert_dragonbones selftest: {len(a)} bytes, sha256 {ha[:16]} twice, bones {names}: {'PASS' if ok else 'FAIL'}")
    if keep:
        p = pathlib.Path(keep)
        p.mkdir(parents=True, exist_ok=True)
        (p / "hero_ske.json").write_text(json.dumps(doc, indent=1))
        (p / "hero.lskel").write_bytes(a)
    return 0 if ok else 1


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("src", nargs="?")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--armature")
    ap.add_argument("--ppu", type=float, default=100.0, help="pixels per world unit (default 100)")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--keep", help="with --selftest: write the sample JSON and .lskel into this directory")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest(a.keep)
    if not a.src or not a.out:
        ap.error("give the DragonBones JSON and the output .lskel")
    data = convert(json.loads(pathlib.Path(a.src).read_text()), a.armature, a.ppu)
    pathlib.Path(a.out).write_bytes(data)
    print(f"convert_dragonbones: {a.out}: {len(data)} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
