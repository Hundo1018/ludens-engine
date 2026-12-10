#!/usr/bin/env python3
"""Convert a DragonBones JSON skeleton (format 5.x) to .lskel (v1, v2 with meshes, v3 with deform), read by
game/skeleton2d.mojo (#218).

Usage:
  python3 scripts/assets/convert_dragonbones.py hero_ske.json out.lskel [--armature hero] [--ppu 100]
  python3 scripts/assets/convert_dragonbones.py --selftest [--keep build/skel_selftest]

DragonBones' runtimes are MIT licensed, so reading its export is not tied to an editor licence. Spine JSON has its own converter,
scripts/assets/convert_spine.py.

What is read: bones (x, y, skX = skY rotation, scX, scY), slots (parent bone, displayIndex, color, blendMode "add"),
the first skin's image displays (name and transform) and mesh displays, and animations (duration, playTimes; bone
translateFrame, rotateFrame, scaleFrame; slot displayFrame, colorFrame; mesh `ffd` frames; tweenEasing 0 = linear,
absent = stepped, curve [x1, y1, x2, y2] = cubic Bezier). What is refused with a message: skew (skX != skY),
bounding-box / armature displays, and curves with more than four numbers.

Meshes: `vertices` (x, y pairs), `uvs` (0..1 across the frame `path` or `name`), `triangles`. Without `weights` the
vertices are in the slot's display space: the display transform carries them into the bone, like an image. With
`weights` (per vertex: bone count, then bone index and weight per bone; indices into the file's `bone` list) the
vertices are placed by `slotPose` (a, b, c, d, tx, ty: x' = a x + c y + tx, y' = b x + d y + ty) and carried into each
bone by the inverse of its `bonePose` (bone index, then a, b, c, d, tx, ty). `ffd` frames (`offset` and `vertices`,
missing numbers 0) move the vertices in the same space: an unweighted mesh's offsets go through the display
transform, a weighted mesh's through slotPose and each bone's inverse bind pose (no translation), one offset per
influence as .lskel keeps them. DragonBones has y down and clockwise degrees; .lskel has y up, counter-clockwise
radians, and positions in world units (pixels / ppu). Rotation keys are unwrapped so that each step to the next key is
the short way round. Colour keys are stored as multipliers of the slot's setup colour.

The .lskel layout is in scripts/assets/lskel.py (the writer both skeleton converters share).
Key times are round(frame * 1000 / frameRate) from the animation start, so they do not drift over long animations.
The same input gives the same bytes (the selftest converts twice and compares sha256)."""
import argparse
import hashlib
import json
import math
import pathlib
import struct
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import lskel  # noqa: E402
from lskel import ATTACHMENT, BEZIER, COLOR, DEFORM, LINEAR, ROTATE, SCALE, STEP, TRANSLATE  # noqa: E402



def fail(msg: str) -> None:
    raise SystemExit(f"convert_dragonbones: {msg}")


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


def _apply(tr: tuple, x: float, y: float, translate: bool = True) -> tuple[float, float]:
    """A .lskel transform (x, y, rot, sx, sy) applied to a point (or, without translate, a vector)."""
    tx, ty, rot, sx, sy = tr
    c, s = math.cos(rot), math.sin(rot)
    px, py = x * sx, y * sy
    ox, oy = (tx, ty) if translate else (0.0, 0.0)
    return ox + c * px - s * py, oy + s * px + c * py


def _mat(m: list, what: str) -> tuple[float, ...]:
    if len(m) != 6:
        fail(f"{what}: a matrix of {len(m)} numbers (want a, b, c, d, tx, ty)")
    return tuple(float(v) for v in m)


def _inv(m: tuple) -> tuple[float, ...]:
    a, b, c, d, tx, ty = m
    det = a * d - b * c
    if abs(det) < 1e-12:
        fail("a bone pose that cannot be inverted")
    ia, ib, ic, id_ = d / det, -b / det, -c / det, a / det
    return ia, ib, ic, id_, -(ia * tx + ic * ty), -(ib * tx + id_ * ty)


def _mul(m: tuple, x: float, y: float, translate: bool = True) -> tuple[float, float]:
    a, b, c, d, tx, ty = m
    return a * x + c * y + (tx if translate else 0.0), b * x + d * y + (ty if translate else 0.0)


class _Mesh:
    """A DragonBones mesh display turned into .lskel influences, with what its ffd offsets need."""

    def __init__(self, d: dict, what: str, slot_bone: int, display_tr: tuple, file_bone: list[int], ppu: float):
        vs = [float(v) for v in d.get("vertices") or []]
        uvs = [float(v) for v in d.get("uvs") or []]
        if not vs or len(vs) % 2 or len(uvs) != len(vs):
            fail(f"{what}: mesh vertices and uvs must be x, y pairs of the same count")
        n = len(vs) // 2
        self.tris = [int(i) for i in d.get("triangles") or []]
        if not self.tris or len(self.tris) % 3 or any(not 0 <= i < n for i in self.tris):
            fail(f"{what}: mesh triangles must be whole triangles of its {n} vertices")
        self.ppu = ppu
        self.display_tr = display_tr
        self.verts = []
        self.vertex_bones: list[list[tuple]] = []  # per vertex: (inverse bind pose) per influence; [] when unweighted
        ws = d.get("weights")
        if not ws:
            for k in range(n):
                x, y = _apply(display_tr, vs[2 * k] / ppu, -vs[2 * k + 1] / ppu)
                self.verts.append(([(slot_bone, x, y, 1.0)], uvs[2 * k], uvs[2 * k + 1]))
            return
        self.slot_pose = _mat(d.get("slotPose") or [1, 0, 0, 1, 0, 0], f"{what} slotPose")
        bp = [float(v) for v in d.get("bonePose") or []]
        if len(bp) % 7:
            fail(f"{what}: bonePose must be groups of 7 numbers")
        inv = {int(bp[i]): _inv(tuple(bp[i + 1:i + 7])) for i in range(0, len(bp), 7)}
        i = 0
        for k in range(n):
            if i >= len(ws):
                fail(f"{what}: weights end early")
            c = int(ws[i])
            i += 1
            if c < 1 or i + 2 * c > len(ws):
                fail(f"{what}: vertex {k} weights end early")
            wx, wy = _mul(self.slot_pose, vs[2 * k], vs[2 * k + 1])
            infl, binds = [], []
            for _ in range(c):
                fb, w = int(ws[i]), float(ws[i + 1])
                i += 2
                if not 0 <= fb < len(file_bone):
                    fail(f"{what}: vertex {k} names bone {fb}")
                if fb not in inv:
                    fail(f"{what}: vertex {k} names bone {fb}, which has no bonePose")
                lx, ly = _mul(inv[fb], wx, wy)
                infl.append((file_bone[fb], lx / ppu, -ly / ppu, w))
                binds.append(inv[fb])
            self.verts.append((infl, uvs[2 * k], uvs[2 * k + 1]))
            self.vertex_bones.append(binds)
        if i != len(ws):
            fail(f"{what}: {len(ws) - i} numbers left after the weights")

    def offsets(self, fr: dict, what: str) -> list[float]:
        """A ffd frame's offsets per influence, in the influences' bone spaces, y up, world units."""
        n = 2 * len(self.verts)
        vs = [float(v) for v in fr.get("vertices") or []]
        off = int(fr.get("offset", 0))
        if off < 0 or off + len(vs) > n:
            fail(f"{what}: offset {off} + {len(vs)} numbers, the mesh has {n}")
        full = [0.0] * off + vs + [0.0] * (n - off - len(vs))
        out = []
        for k in range(len(self.verts)):
            dx, dy = full[2 * k], full[2 * k + 1]
            if not self.vertex_bones:
                x, y = _apply(self.display_tr, dx / self.ppu, -dy / self.ppu, translate=False)
                out += [x, y]
                continue
            wx, wy = _mul(self.slot_pose, dx, dy, translate=False)
            for ib in self.vertex_bones[k]:
                lx, ly = _mul(ib, wx, wy, translate=False)
                out += [lx / self.ppu, -ly / self.ppu]
        return out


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
    bones = []
    for n in order:
        b = by_name[n]
        p = bone_ix[b["parent"]] if b.get("parent") is not None else -1
        bones.append((n, p, _transform(b.get("transform"), ppu, f"bone {n!r}")))
    # slots and the first skin's displays
    slots = arm.get("slot", [])
    slot_ix = {s["name"]: i for i, s in enumerate(slots)}
    skin = (arm.get("skin") or [{}])[0]
    displays: dict[str, list] = {s["name"]: s.get("display", []) for s in skin.get("slot", [])}
    atts: list[tuple[str, int, tuple]] = []
    att_of: dict[tuple[int, int], int] = {}  # (slot, display index) -> attachment
    mesh_of: dict[tuple[int, str], tuple[int, _Mesh]] = {}  # (slot, display name) -> (attachment, mesh)
    file_bone = [bone_ix[b["name"]] for b in src]
    for si, s in enumerate(slots):
        for di, d in enumerate(displays.get(s["name"], [])):
            kind = d.get("type", "image")
            what = f"slot {s['name']!r} display {d.get('name')!r}"
            if kind not in ("image", "mesh"):
                fail(f"{what}: type {kind!r} is not supported (image and mesh only)")
            att_of[(si, di)] = len(atts)
            tr = _transform(d.get("transform"), ppu, f"display {d['name']!r}")
            if kind == "mesh":
                if s.get("parent") not in bone_ix:
                    fail(f"slot {s['name']!r} names a missing bone {s.get('parent')!r}")
                mesh_of[(si, d["name"])] = (len(atts), _Mesh(d, what, bone_ix[s["parent"]], tr, file_bone, ppu))
                atts.append((d.get("path", d["name"]), si, (0.0, 0.0, 0.0, 1.0, 1.0)))
                continue
            atts.append((d["name"], si, tr))
    setup_color: list[tuple] = []
    out_slots = []
    for si, s in enumerate(slots):
        if s.get("parent") not in bone_ix:
            fail(f"slot {s['name']!r} names a missing bone {s.get('parent')!r}")
        di = int(s.get("displayIndex", 0))
        col = _color(s.get("color"))
        setup_color.append(col)
        out_slots.append((s["name"], bone_ix[s["parent"]], att_of.get((si, di), -1), col, 1 if s.get("blendMode") == "add" else 0))
    # animations
    out_anims = []
    for an in arm.get("animation", []):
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
                tls.append((ROTATE, bi, lskel.unwrap(_keys(bt["rotateFrame"], rate, lambda f: (
                    -math.radians(float(f.get("rotate", 0.0))), 0.0, 0.0, 0.0), what + " rotate"))))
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
        for ft in an.get("ffd", []):
            what = f"animation {an['name']!r} ffd {ft.get('slot')!r}/{ft.get('name')!r}"
            if ft.get("skin", "") not in ("", (arm.get("skin") or [{}])[0].get("name", "")):
                fail(f"{what}: skin {ft['skin']!r} (only the first skin is read)")
            found = mesh_of.get((slot_ix.get(ft.get("slot"), -1), ft.get("name")))
            if found is None:
                fail(f"{what}: not a mesh display of the first skin")
            ai, mesh = found
            frames = ft.get("frame", [])
            ks = _keys(frames, rate, lambda f: (0.0, 0.0, 0.0, 0.0), what)
            tls.append((DEFORM, ai, [(t, cv, c, v, mesh.offsets(fr, f"{what} key {i}"))
                                     for i, ((t, cv, c, v), fr) in enumerate(zip(ks, frames, strict=True))]))
        out_anims.append((an["name"], round(int(an.get("duration", 1)) * 1000.0 / rate), int(an.get("playTimes", 1)), tls))
    meshes = [(ai, m.verts, m.tris) for ai, m in sorted(mesh_of.values(), key=lambda am: am[0])]
    return lskel.write(arm.get("name", "skeleton"), bones, out_slots, atts, out_anims, meshes)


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


def mesh_doc() -> dict:
    """convert_spine.py's mesh sample in DragonBones form: the arm image is a weighted 4-vertex mesh (bind poses of
    body and arm, vertices placed by slotPose), "hero/plain" an unweighted one, and animation "bend" moves both with ffd
    frames. Converted, it gives the Spine sample's .lskel (floats within 1e-9; vertex 3's two influences come out at other
bone-space positions that put it at the same place, since DragonBones keeps one position per vertex)."""
    d = sample_doc()
    arm = d["armature"][0]
    c, s = math.cos(math.radians(30)), math.sin(math.radians(30))
    m_arm = (c, s, -s, c, 10.0, -60.0)  # the arm's world matrix at bind time (DragonBones y down), file bone 0
    m_body = (1.0, 0.0, 0.0, 1.0, 0.0, -40.0)  # file bone 2

    def world(m, x, y):
        return [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]

    def vec(m, x, y):
        return [m[0] * x + m[2] * y, m[1] * x + m[3] * y]

    # vertex 3 is half arm (4, 4 down), half body (14, -16): its slot-space position is where both put it at bind time
    v3 = [(a + b) * 0.5 for a, b in zip(world(m_arm, 4, 4), world(m_body, 14, -16), strict=True)]
    verts = world(m_arm, 4, -4) + world(m_arm, 12, -4) + world(m_arm, 12, 4) + v3
    arm_slot = arm["skin"][0]["slot"][1]
    arm_slot["display"][0] = {"type": "mesh", "name": "hero/arm", "width": 8, "height": 8,
                              "vertices": verts, "uvs": [0, 0, 1, 0, 1, 1, 0, 1], "triangles": [0, 1, 2, 2, 3, 0],
                              "weights": [1, 0, 1, 1, 0, 1, 1, 0, 1, 2, 0, 0.5, 2, 0.5],
                              "slotPose": [1, 0, 0, 1, 0, 0], "bonePose": [0, *m_arm, 2, *m_body]}
    arm_slot["display"].append({"type": "mesh", "name": "hero/plain", "width": 8, "height": 8,
                                "vertices": [4, -4, 12, -4, 12, 4, 4, 4], "uvs": [0, 0, 1, 0, 1, 1, 0, 1],
                                "triangles": [0, 1, 2, 2, 3, 0]})
    up = vec(m_arm, 0, -4)  # 4 px up in the arm bone, in slot space
    arm["animation"].append({"name": "bend", "duration": 24, "playTimes": 0, "ffd": [
        {"name": "hero/plain", "slot": "arm", "frame": [{"duration": 24, "tweenEasing": 0, "offset": 6, "vertices": [8, 0]},
                                                        {"duration": 0}]},
        {"name": "hero/arm", "slot": "arm", "frame": [{"duration": 12, "tweenEasing": 0},
                                                      {"duration": 12, "offset": 2, "vertices": up + up, "curve": [0.2, 0.25, 0.8, 1]},
                                                      {"duration": 0}]}]})
    return d


def _setup_world(bones: list, bone: int, x: float, y: float) -> tuple[float, float]:
    """A point in a bone's space carried through the setup pose to the root (the .lskel transforms)."""
    while bone >= 0:
        _, parent, tr = bones[bone]
        x, y = _apply(tr, x, y)
        bone = parent
    return x, y


def _same_meshes(a: tuple, b: tuple) -> bool:
    """Two .lskel `read` results equal within 1e-9, except that a vertex's influences may differ when they put it at
    the same setup-pose place (Spine keeps one position per influence, DragonBones one per vertex)."""
    if not lskel.close(a[:5], b[:5]) or len(a[5]) != len(b[5]):
        return False
    for (aa, av, at), (ba, bv, bt) in zip(a[5], b[5], strict=True):
        if aa != ba or at != bt or len(av) != len(bv):
            return False
        for (ai, au, avv), (bi, bu, bvv) in zip(av, bv, strict=True):
            if not lskel.close((au, avv), (bu, bvv)) or [i[0] for i in ai] != [i[0] for i in bi]:
                return False
            pa = [sum(w * _setup_world(a[1], bn, x, y)[k] for bn, x, y, w in ai) for k in (0, 1)]
            pb = [sum(w * _setup_world(b[1], bn, x, y)[k] for bn, x, y, w in bi) for k in (0, 1)]
            if not lskel.close(pa, pb):
                return False
    return True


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
    import convert_spine
    m = convert(mesh_doc(), None, 16.0)
    want = convert_spine.convert(convert_spine.mesh_doc(), "hero", 16.0, {"wave"})
    same = _same_meshes(lskel.read(m), lskel.read(want))
    ok &= same and m[4:8] == bytes([3, 0, 0, 0])
    for change, msg in [(lambda d: d["armature"][0]["skin"][0]["slot"][1]["display"][0].update(weights=[1, 0, 1]), "weights"),
                        (lambda d: d["armature"][0]["skin"][0]["slot"][1]["display"][0].update(bonePose=[0, 1, 0, 0, 1, 0, 0]),
                         "no bonePose"),
                        (lambda d: d["armature"][0]["animation"][2]["ffd"][0]["frame"][0].update(offset=7), "offset")]:
        d = mesh_doc()
        change(d)
        try:
            convert(d, None, 16.0)
            ok = False
        except SystemExit as e:
            ok &= msg in str(e)
    print(f"convert_dragonbones selftest: {len(a)} bytes, sha256 {ha[:16]} twice, bones {names}; meshes and ffd (v3) "
          f"{len(m)} bytes, {'the same' if same else 'NOT the same'} as convert_spine's mesh sample: {'PASS' if ok else 'FAIL'}")
    if keep:
        p = pathlib.Path(keep)
        p.mkdir(parents=True, exist_ok=True)
        (p / "hero_ske.json").write_text(json.dumps(doc, indent=1))
        (p / "hero.lskel").write_bytes(a)
        (p / "hero_mesh_ske.json").write_text(json.dumps(mesh_doc(), indent=1))
        (p / "hero_mesh_db.lskel").write_bytes(m)
    return 0 if ok else 1


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("src", nargs="?")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--armature")
    ap.add_argument("--ppu", type=float, default=100.0, help="pixels per world unit (default 100)")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--keep", help="with --selftest: write the sample JSONs and .lskel files into this directory")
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
