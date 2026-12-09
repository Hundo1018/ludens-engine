"""The .lskel v1 writer shared by the skeleton converters (convert_dragonbones.py, convert_spine.py; #218).

Layout (little endian; a name is u32 length + ASCII bytes), read by game/skeleton2d.mojo `parse_lskel`:
  "LSKL", u32 version=1, name
  u32 bones;       per bone: name, i32 parent (-1 root, always an earlier bone), f64 x, y, rot, sx, sy
  u32 slots;       per slot: name, u32 bone, i32 setup attachment (-1 none), f32 r, g, b, a, u32 blend (0 alpha, 1 add)
  u32 attachments; per attachment: name (atlas frame), u32 slot, f64 x, y, rot, sx, sy
  u32 anims;       per anim: name, u32 duration_ms, u32 plays (0 loop), u32 timelines;
                   per timeline: u8 kind (0 translate, 1 rotate, 2 scale, 3 attachment, 4 colour), u32 target, u32 keys;
                   per key: u32 time_ms, u8 curve (0 linear, 1 step, 2 Bezier), f32 x1, y1, x2, y2, f64 v0, v1, v2, v3
Units: world units with y up, radians counter-clockwise; translate keys are added to the setup, rotate keys added,
scale keys multiplied, colour keys multiply the setup colour, attachment keys are attachment indices (-1 none). A
Bezier is normalised: (0, 0) to (1, 1) in (time fraction, value fraction)."""
import math
import struct

MAGIC = b"LSKL"
VERSION = 1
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


def write(skel: str, bones: list, slots: list, atts: list, anims: list) -> bytes:
    """bones: (name, parent, (x, y, rot, sx, sy)); slots: (name, bone, attachment, (r, g, b, a), blend);
    atts: (frame name, slot, (x, y, rot, sx, sy)); anims: (name, duration_ms, plays, [(kind, target, keys)]) with keys
    (time_ms, curve, (x1, y1, x2, y2), (v0, v1, v2, v3))."""
    out = bytearray(MAGIC + struct.pack("<I", VERSION) + name(skel))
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
    return bytes(out)
