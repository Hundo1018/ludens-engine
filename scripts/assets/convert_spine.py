#!/usr/bin/env python3
"""Convert a Spine JSON skeleton (3.8 or 4.x export) to .lskel v1, read by game/skeleton2d.mojo (#218).

Usage:
  python3 scripts/assets/convert_spine.py hero.json out.lskel [--name hero] [--ppu 100] [--once die,attack]
  python3 scripts/assets/convert_spine.py --selftest

This is an independent reader of the JSON export; no Spine runtime code is used (the project decided on 2026-12-08 to
read Spine data this way). The .lskel layout is in scripts/assets/lskel.py.

What is read: bones (x, y, rotation, scaleX, scaleY), slots (bone, attachment, color "RRGGBBAA", blend "additive"),
the default skin's region attachments (x, y, rotation, scaleX, scaleY; the atlas frame is `path` or the attachment
name), and animations: bone rotate (`value`, or `angle` in 3.x), translate, scale; slot attachment, rgba (`color` in
3.x). Curves: none = linear, "stepped", and Bezier (4.x: absolute [cx1, cy1, cx2, cy2] per channel, turned into the
normalised form; 3.x: `curve` c1 with c2, c3, c4, already normalised). A key with two channels (translate, scale) keeps
one curve: the first channel whose value changes; if the other channel's normalised curve differs by more than 1e-3, a
warning names it.

Refused with a message, because the runtime would draw them wrongly: shear, a bone `transform` other than "normal", a
two-colour tint (`dark`), mesh / linkedmesh / clipping attachments, IK / transform / path constraints, split timelines
(translatex, scaley, ...), shear / deform / drawOrder timelines. Point, path and bounding-box attachments and events
are skipped with a note.

Spine has y up and counter-clockwise degrees like .lskel; positions are divided by ppu. Times are seconds, written as
round(time * 1000) ms. An animation lasts until its last key and loops unless named in --once. Rotation keys are
unwrapped so that each step is the short way round. Colour keys are stored as multipliers of the slot's setup colour.
The same input gives the same bytes; the selftest converts a Spine version of convert_dragonbones.py's sample and
checks that both give the same .lskel bytes."""
import argparse
import hashlib
import json
import math
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import lskel  # noqa: E402
from lskel import ATTACHMENT, BEZIER, COLOR, LINEAR, ROTATE, SCALE, STEP, TRANSLATE  # noqa: E402

DEFAULT_C = (0.0, 0.0, 1.0, 1.0)


def fail(msg: str) -> None:
    raise SystemExit(f"convert_spine: {msg}")


def note(msg: str) -> None:
    print(f"convert_spine: {msg}", file=sys.stderr)


def _rgba(hexs: str | None) -> tuple[float, float, float, float]:
    if not hexs:
        return (1.0, 1.0, 1.0, 1.0)
    if len(hexs) not in (6, 8):
        fail(f"colour {hexs!r} is not RRGGBB or RRGGBBAA")
    v = [int(hexs[i:i + 2], 16) / 255.0 for i in range(0, len(hexs), 2)]
    return tuple(v + [1.0] * (4 - len(v)))


def _curve(keys: list[dict], i: int, channels: list[str], defaults: list[float], v4: bool, what: str):
    """(curve kind, normalised (x1, y1, x2, y2)) from key i to key i + 1."""
    k = keys[i]
    c = k.get("curve")
    if c is None:
        return LINEAR, DEFAULT_C
    if c == "stepped":
        return STEP, DEFAULT_C
    if not v4:  # 3.x: c1 in `curve` (or a list of four), c2..c4 beside it, already normalised
        if isinstance(c, list):
            if len(c) != 4:
                fail(f"{what}: a 3.x curve of {len(c)} numbers")
            return BEZIER, tuple(float(x) for x in c)
        return BEZIER, (float(c), float(k.get("c2", 0.0)), float(k.get("c3", 1.0)), float(k.get("c4", 1.0)))
    if not isinstance(c, list) or len(c) != 4 * len(channels):
        fail(f"{what}: a 4.x curve needs {4 * len(channels)} numbers")
    if i + 1 >= len(keys):
        return LINEAR, DEFAULT_C
    t0 = float(k.get("time", 0.0))
    t1 = float(keys[i + 1].get("time", 0.0))
    dt = t1 - t0
    if dt <= 0.0:
        return LINEAR, DEFAULT_C
    norms = []
    for ch, (name, dflt) in enumerate(zip(channels, defaults, strict=True)):
        v0 = float(k.get(name, dflt))
        v1 = float(keys[i + 1].get(name, dflt))
        cx1, cy1, cx2, cy2 = (float(x) for x in c[4 * ch:4 * ch + 4])
        if v1 == v0:
            continue
        norms.append((name, ((cx1 - t0) / dt, (cy1 - v0) / (v1 - v0), (cx2 - t0) / dt, (cy2 - v0) / (v1 - v0))))
    if not norms:
        return LINEAR, DEFAULT_C
    for name, n in norms[1:]:
        if max(abs(a - b) for a, b in zip(n, norms[0][1], strict=True)) > 1e-3:
            note(f"{what}: channel {name!r} has its own curve; channel {norms[0][0]!r}'s is used for both")
    return BEZIER, norms[0][1]


def _ms(k: dict) -> int:
    return round(float(k.get("time", 0.0)) * 1000.0)


def convert(doc: dict, skel_name: str, ppu: float, once: set[str]) -> bytes:
    version = str(doc.get("skeleton", {}).get("spine", "4.1"))
    v4 = not version.startswith(("2.", "3."))
    for key in ("ik", "transform", "path"):
        if doc.get(key):
            fail(f"{key} constraints are not supported")
    src = doc.get("bones") or fail("no bones")
    bone_ix: dict[str, int] = {}
    bones = []
    for b in src:  # Spine lists parents first
        n = b["name"]
        p = b.get("parent")
        if p is not None and p not in bone_ix:
            fail(f"bone {n!r} comes before its parent {p!r}")
        if float(b.get("shearX", 0.0)) or float(b.get("shearY", 0.0)):
            fail(f"bone {n!r}: shear is not supported")
        if b.get("transform", "normal") != "normal":
            fail(f"bone {n!r}: transform {b['transform']!r} is not supported (normal only)")
        bone_ix[n] = len(bones)
        bones.append((n, bone_ix[p] if p is not None else -1, (
            float(b.get("x", 0.0)) / ppu, float(b.get("y", 0.0)) / ppu, math.radians(float(b.get("rotation", 0.0))),
            float(b.get("scaleX", 1.0)), float(b.get("scaleY", 1.0)))))
    slots = doc.get("slots", [])
    slot_ix = {s["name"]: i for i, s in enumerate(slots)}
    skins = doc.get("skins", {})
    if isinstance(skins, list):
        skin = next((s.get("attachments", {}) for s in skins if s.get("name") == "default"), {})
    else:
        skin = skins.get("default", {})
    atts = []
    att_of: dict[tuple[int, str], int] = {}
    for si, s in enumerate(slots):
        for an, a in skin.get(s["name"], {}).items():
            kind = a.get("type", "region")
            if kind in ("point", "path", "boundingbox"):
                note(f"slot {s['name']!r} attachment {an!r}: {kind} skipped")
                continue
            if kind != "region":
                fail(f"slot {s['name']!r} attachment {an!r}: type {kind!r} is not supported (region only)")
            att_of[(si, an)] = len(atts)
            atts.append((a.get("path", an), si, (
                float(a.get("x", 0.0)) / ppu, float(a.get("y", 0.0)) / ppu, math.radians(float(a.get("rotation", 0.0))),
                float(a.get("scaleX", 1.0)), float(a.get("scaleY", 1.0)))))
    out_slots = []
    setup_color = []
    for si, s in enumerate(slots):
        if s.get("bone") not in bone_ix:
            fail(f"slot {s['name']!r} names a missing bone {s.get('bone')!r}")
        if s.get("dark"):
            fail(f"slot {s['name']!r}: two-colour tint is not supported")
        col = _rgba(s.get("color"))
        setup_color.append(col)
        att = s.get("attachment")
        out_slots.append((s["name"], bone_ix[s["bone"]], att_of.get((si, att), -1) if att else -1, col,
                          1 if s.get("blend") == "additive" else 0))
    out_anims = []
    for aname, an in doc.get("animations", {}).items():
        for key in ("ik", "transform", "path", "deform", "drawOrder", "draworder"):
            if an.get(key):
                fail(f"animation {aname!r}: {key} timelines are not supported")
        if an.get("events"):
            note(f"animation {aname!r}: events skipped")
        tls = []
        end = 0
        for bname, bt in an.get("bones", {}).items():
            if bname not in bone_ix:
                fail(f"animation {aname!r} names a missing bone {bname!r}")
            bi = bone_ix[bname]
            what = f"animation {aname!r} bone {bname!r}"
            for tname in bt:
                if tname not in ("rotate", "translate", "scale"):
                    fail(f"{what}: {tname} timelines are not supported")
            for tname, kind, chans, dflt in (("translate", TRANSLATE, ["x", "y"], [0.0, 0.0]),
                                             ("rotate", ROTATE, ["value" if v4 else "angle"], [0.0]),
                                             ("scale", SCALE, ["x", "y"], [1.0, 1.0])):
                keys = bt.get(tname)
                if not keys:
                    continue
                out = []
                for i, k in enumerate(keys):
                    vals = [float(k.get(c, d)) for c, d in zip(chans, dflt, strict=True)]
                    if kind == TRANSLATE:
                        v = (vals[0] / ppu, vals[1] / ppu, 0.0, 0.0)
                    elif kind == ROTATE:
                        v = (math.radians(vals[0]), 0.0, 0.0, 0.0)
                    else:
                        v = (vals[0], vals[1], 0.0, 0.0)
                    cv, cc = _curve(keys, i, chans, dflt, v4, f"{what} {tname} key {i}")
                    out.append((_ms(k), cv, cc, v))
                    end = max(end, _ms(k))
                tls.append((kind, bi, lskel.unwrap(out) if kind == ROTATE else out))
        for sname, st in an.get("slots", {}).items():
            if sname not in slot_ix:
                fail(f"animation {aname!r} names a missing slot {sname!r}")
            si = slot_ix[sname]
            what = f"animation {aname!r} slot {sname!r}"
            for tname in st:
                if tname not in ("attachment", "rgba", "color"):
                    fail(f"{what}: {tname} timelines are not supported")
            if st.get("attachment"):
                out = []
                for k in st["attachment"]:
                    n = k.get("name")
                    out.append((_ms(k), STEP, DEFAULT_C, (float(att_of.get((si, n), -1) if n else -1), 0.0, 0.0, 0.0)))
                    end = max(end, _ms(k))
                tls.append((ATTACHMENT, si, out))
            ckeys = st.get("rgba") or st.get("color")
            if ckeys:
                base = setup_color[si]
                out = []
                for i, k in enumerate(ckeys):
                    c = _rgba(k.get("color"))
                    cv, cc = (STEP, DEFAULT_C) if k.get("curve") == "stepped" else (LINEAR, DEFAULT_C)
                    if k.get("curve") not in (None, "stepped"):
                        cv, cc = _curve(ckeys, i, [], [], False, f"{what} rgba key {i}") if not v4 else (LINEAR, DEFAULT_C)
                        if v4:
                            note(f"{what} rgba key {i}: Bezier colour curve read as linear")
                    out.append((_ms(k), cv, cc, tuple((v / b if b > 0 else 0.0) for v, b in zip(c, base, strict=True))))
                    end = max(end, _ms(k))
                tls.append((COLOR, si, out))
        out_anims.append((aname, end, 1 if aname in once else 0, tls))
    return lskel.write(skel_name, bones, out_slots, atts, out_anims)


def sample_doc() -> dict:
    """convert_dragonbones.py's sample character, written as a Spine 4.1 export (y up, counter-clockwise degrees)."""
    return {
        "skeleton": {"spine": "4.1.24"},
        "bones": [
            {"name": "root"},
            {"name": "body", "parent": "root", "y": 40},
            {"name": "arm", "parent": "body", "x": 10, "y": 20, "rotation": -30},
        ],
        "slots": [
            {"name": "body", "bone": "body", "attachment": "hero/body"},
            {"name": "arm", "bone": "arm", "color": "ffffffcc", "attachment": "hero/arm"},
        ],
        "skins": [{"name": "default", "attachments": {
            "body": {"hero/body": {"y": 10, "width": 16, "height": 32}},
            "arm": {"hero/arm": {"x": 8, "width": 8, "height": 8},
                    "hero/fist": {"x": 12, "rotation": -90, "width": 8, "height": 8}},
        }}],
        "animations": {
            "idle": {
                "bones": {"body": {
                    "translate": [{"curve": [0.25, 0, 0.25, 0, 0.25, 0, 0.25, 4]}, {"time": 0.5, "y": 4},
                                  {"time": 1, "curve": "stepped"}],
                    "scale": [{}, {"time": 0.5, "x": 1.05, "y": 0.95}, {"time": 1, "curve": "stepped"}],
                }},
                "slots": {"arm": {"rgba": [{"color": "ffffffcc"}, {"time": 0.5, "color": "ffffff66"},
                                           {"time": 1, "color": "ffffffff", "curve": "stepped"}]}},
            },
            "wave": {
                "bones": {"arm": {"rotate": [{"value": -170}, {"time": 10 / 24, "value": 170},
                                             {"time": 20 / 24, "curve": "stepped"}, {"time": 1.25, "curve": "stepped"}]}},
                "slots": {"arm": {"attachment": [{"name": "hero/arm"}, {"time": 0.625, "name": "hero/fist"}]}},
            },
        },
    }


def selftest() -> int:
    import convert_dragonbones
    doc = sample_doc()
    a = convert(doc, "hero", 16.0, {"wave"})
    b = convert(json.loads(json.dumps(doc)), "hero", 16.0, {"wave"})
    db = convert_dragonbones.convert(convert_dragonbones.sample_doc(), None, 16.0)
    ha, hb, hd = (hashlib.sha256(x).hexdigest()[:16] for x in (a, b, db))
    ok = ha == hb == hd
    for change, msg in [(lambda d: d["bones"][1].update(shearX=5), "shear"),
                        (lambda d: d["skins"][0]["attachments"]["arm"]["hero/arm"].update(type="mesh"), "mesh"),
                        (lambda d: d.update(ik=[{"name": "leg"}]), "ik")]:
        d = sample_doc()
        change(d)
        try:
            convert(d, "hero", 16.0, set())
            ok = False
        except SystemExit as e:
            ok &= msg in str(e)
    print(f"convert_spine selftest: {len(a)} bytes, sha256 {ha} twice; the DragonBones sample gives {hd}: "
          f"{'PASS (same bytes)' if ok else 'FAIL'}")
    return 0 if ok else 1


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("src", nargs="?")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--name", help="skeleton name (default: the file name without extension)")
    ap.add_argument("--ppu", type=float, default=100.0, help="pixels per world unit (default 100)")
    ap.add_argument("--once", default="", help="comma-separated animations that play once instead of looping")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    if not a.src or not a.out:
        ap.error("give the Spine JSON and the output .lskel")
    src = pathlib.Path(a.src)
    once = {s for s in a.once.split(",") if s}
    data = convert(json.loads(src.read_text()), a.name or src.stem, a.ppu, once)
    pathlib.Path(a.out).write_bytes(data)
    print(f"convert_spine: {a.out}: {len(data)} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
