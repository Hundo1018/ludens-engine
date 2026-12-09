"""The .lskel writer shared by the skeleton converters (convert_dragonbones.py, convert_spine.py; #218).

Layout (little endian; a name is u32 length + ASCII bytes), read by game/skeleton2d.mojo `parse_lskel`:
  "LSKL", u32 version (1 without meshes, 2 with), name
  u32 bones;       per bone: name, i32 parent (-1 root, always an earlier bone), f64 x, y, rot, sx, sy
  u32 slots;       per slot: name, u32 bone, i32 setup attachment (-1 none), f32 r, g, b, a, u32 blend (0 alpha, 1 add)
  u32 attachments; per attachment: name (atlas frame), u32 slot, f64 x, y, rot, sx, sy
  u32 anims;       per anim: name, u32 duration_ms, u32 plays (0 loop), u32 timelines;
                   per timeline: u8 kind (0 translate, 1 rotate, 2 scale, 3 attachment, 4 colour), u32 target, u32 keys;
                   per key: u32 time_ms, u8 curve (0 linear, 1 step, 2 Bezier), f32 x1, y1, x2, y2, f64 v0, v1, v2, v3
  version 2 only:
  u32 meshes;      per mesh: u32 attachment (that attachment draws as this mesh), u32 vertices;
                   per vertex: u32 influences, per influence u32 bone, f64 x, y (in that bone's space), f64 weight;
                   then f32 u, v (0..1 across the attachment's atlas frame, v down);
                   u32 indices (a multiple of 3), u32 each (vertex numbers, three per triangle)
Units: world units with y up, radians counter-clockwise; translate keys are added to the setup, rotate keys added,
scale keys multiplied, colour keys multiply the setup colour, attachment keys are attachment indices (-1 none). A
Bezier is normalised: (0, 0) to (1, 1) in (time fraction, value fraction)."""
import math
import struct

MAGIC = b"LSKL"
VERSION = 1
VERSION_MESH = 2
TRANSLATE, ROTATE, SCALE, ATTACHMENT, COLOR = range(5)
LINEAR, STEP, BEZIER = range(3)


class LskelError(SystemExit):
    pass


def name(s: str) -> bytes:
    if not s.isascii():
        raise LskelError(f"lskel: name {s!r} must be ASCII")
    b = s.encode()
    return struct.pack("<I", len(b)) + b


def z(v) -> tuple:
    """-0.0 written as 0.0, so a negated zero does not change the bytes."""
    return tuple(x + 0.0 for x in v)


def unwrap(keys: list[tuple]) -> list[tuple]:
    """Rotation keys (t, curve, c, (angle, ...)) with each step to the next key taken the short way round."""
    out = list(keys)
    for i in range(1, len(out)):
        prev, cur = out[i - 1][3][0], out[i][3][0]
        cur = prev + (cur - prev + math.pi) % (2.0 * math.pi) - math.pi
        out[i] = (out[i][0], out[i][1], out[i][2], (cur, 0.0, 0.0, 0.0))
    return out


def write(skel: str, bones: list, slots: list, atts: list, anims: list, meshes: list | None = None) -> bytes:
    """bones: (name, parent, (x, y, rot, sx, sy)); slots: (name, bone, attachment, (r, g, b, a), blend);
    atts: (frame name, slot, (x, y, rot, sx, sy)); anims: (name, duration_ms, plays, [(kind, target, keys)]) with keys
    (time_ms, curve, (x1, y1, x2, y2), (v0, v1, v2, v3)); meshes: (attachment, [([(bone, x, y, w)], u, v)], indices).
    Without meshes the file is version 1, byte for byte what it was before meshes existed."""
    meshes = meshes or []
    for att, verts, tris in meshes:
        if not 0 <= att < len(atts):
            raise LskelError(f"lskel: mesh names attachment {att} of {len(atts)}")
        if len(tris) % 3 or any(not 0 <= i < len(verts) for i in tris):
            raise LskelError(f"lskel: mesh of {atts[att][0]!r}: indices must be whole triangles of its {len(verts)} vertices")
        for infl, _, _ in verts:
            if not infl or any(not 0 <= b < len(bones) for b, _, _, _ in infl):
                raise LskelError(f"lskel: mesh of {atts[att][0]!r}: a vertex needs influences on existing bones")
    out = bytearray(MAGIC + struct.pack("<I", VERSION_MESH if meshes else VERSION) + name(skel))
    out += struct.pack("<I", len(bones))
    for n, parent, tr in bones:
        out += name(n) + struct.pack("<i", parent) + struct.pack("<5d", *z(tr))
    out += struct.pack("<I", len(slots))
    for n, bone, att, col, blend in slots:
        out += name(n) + struct.pack("<Ii", bone, att) + struct.pack("<4fI", *col, blend)
    out += struct.pack("<I", len(atts))
    for n, slot, tr in atts:
        out += name(n) + struct.pack("<I", slot) + struct.pack("<5d", *z(tr))
    out += struct.pack("<I", len(anims))
    for n, dur, plays, tls in anims:
        out += name(n) + struct.pack("<III", dur, plays, len(tls))
        for kind, target, keys in tls:
            out += struct.pack("<BII", kind, target, len(keys))
            for t, curve, c, v in keys:
                out += struct.pack("<IB4f4d", t, curve, *c, *z(v))
    if meshes:
        out += struct.pack("<I", len(meshes))
        for att, verts, tris in meshes:
            out += struct.pack("<II", att, len(verts))
            for infl, u, v in verts:
                out += struct.pack("<I", len(infl))
                for b, x, y, w in infl:
                    out += struct.pack("<I", b) + struct.pack("<3d", *z((x, y, w)))
                out += struct.pack("<2f", u, v)
            out += struct.pack("<I", len(tris)) + struct.pack(f"<{len(tris)}I", *tris)
    return bytes(out)
