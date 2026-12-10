"""The .lskel writer shared by the skeleton converters (convert_dragonbones.py, convert_spine.py; #218).

Layout (little endian; a name is u32 length + ASCII bytes), read by game/skeleton2d.mojo `parse_lskel`:
  "LSKL", u32 version (1 without meshes, 2 with, 3 with meshes and deform timelines), name
  u32 bones;       per bone: name, i32 parent (-1 root, always an earlier bone), f64 x, y, rot, sx, sy
  u32 slots;       per slot: name, u32 bone, i32 setup attachment (-1 none), f32 r, g, b, a, u32 blend (0 alpha, 1 add)
  u32 attachments; per attachment: name (atlas frame), u32 slot, f64 x, y, rot, sx, sy
  u32 anims;       per anim: name, u32 duration_ms, u32 plays (0 loop), u32 timelines;
                   per timeline: u8 kind (0 translate, 1 rotate, 2 scale, 3 attachment, 4 colour, 5 deform), u32 target
                   (a bone, a slot, or for deform a mesh attachment), u32 keys;
                   per key: u32 time_ms, u8 curve (0 linear, 1 step, 2 Bezier), f32 x1, y1, x2, y2, f64 v0, v1, v2, v3;
                   a deform key (version 3) then has u32 n and n f64: x, y offsets for every influence of the mesh, in
                   the influence's bone space, added to its x, y (n = 2 x the mesh's influences)
  versions 2 and 3:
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
VERSION_DEFORM = 3
TRANSLATE, ROTATE, SCALE, ATTACHMENT, COLOR, DEFORM = range(6)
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
    (time_ms, curve, (x1, y1, x2, y2), (v0, v1, v2, v3)), a deform key with a fifth item: the offsets, 2 per influence;
    meshes: (attachment, [([(bone, x, y, w)], u, v)], indices).
    Without meshes the file is version 1, and without deform timelines version 2, byte for byte what they were before
    deform existed."""
    meshes = meshes or []
    infl_of = {att: sum(len(infl) for infl, _, _ in verts) for att, verts, _ in meshes}
    has_deform = False
    for n, _, _, tls in anims:
        for kind, target, keys in tls:
            if kind != DEFORM:
                continue
            has_deform = True
            if target not in infl_of:
                raise LskelError(f"lskel: animation {n!r}: deform of attachment {target}, which is not a mesh")
            for k in keys:
                if len(k) != 5 or len(k[4]) != 2 * infl_of[target]:
                    raise LskelError(f"lskel: animation {n!r}: a deform key of {atts[target][0]!r} needs "
                                     f"{2 * infl_of[target]} offsets")
    for att, verts, tris in meshes:
        if not 0 <= att < len(atts):
            raise LskelError(f"lskel: mesh names attachment {att} of {len(atts)}")
        if len(tris) % 3 or any(not 0 <= i < len(verts) for i in tris):
            raise LskelError(f"lskel: mesh of {atts[att][0]!r}: indices must be whole triangles of its {len(verts)} vertices")
        for infl, _, _ in verts:
            if not infl or any(not 0 <= b < len(bones) for b, _, _, _ in infl):
                raise LskelError(f"lskel: mesh of {atts[att][0]!r}: a vertex needs influences on existing bones")
    ver = VERSION_DEFORM if has_deform else VERSION_MESH if meshes else VERSION
    out = bytearray(MAGIC + struct.pack("<I", ver) + name(skel))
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
            for k in keys:
                t, curve, c, v = k[:4]
                out += struct.pack("<IB4f4d", t, curve, *c, *z(v))
                if kind == DEFORM:
                    out += struct.pack("<I", len(k[4])) + struct.pack(f"<{len(k[4])}d", *z(k[4]))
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


def read(b: bytes) -> tuple:
    """The inverse of `write`: (name, bones, slots, atts, anims, meshes) in write's shapes (colours and curves as f32
    values widened to float). Raises LskelError on a bad magic, version or length."""
    if b[:4] != MAGIC:
        raise LskelError("lskel: bad magic")
    pos = 4

    def take(fmt: str):
        nonlocal pos
        v = struct.unpack_from("<" + fmt, b, pos)
        pos += struct.calcsize("<" + fmt)
        return v

    def nm() -> str:
        nonlocal pos
        (n,) = take("I")
        s = b[pos:pos + n].decode()
        pos += n
        return s

    (ver,) = take("I")
    if ver not in (VERSION, VERSION_MESH, VERSION_DEFORM):
        raise LskelError(f"lskel: version {ver}")
    skel = nm()
    bones = [(nm(), take("i")[0], take("5d")) for _ in range(take("I")[0])]
    slots = []
    for _ in range(take("I")[0]):
        n = nm()
        bone, att = take("Ii")
        *col, blend = take("4fI")
        slots.append((n, bone, att, tuple(col), blend))
    atts = [(nm(), take("I")[0], take("5d")) for _ in range(take("I")[0])]
    anims = []
    for _ in range(take("I")[0]):
        n = nm()
        dur, plays, ntl = take("III")
        tls = []
        for _ in range(ntl):
            kind, target, nk = take("BII")
            keys = []
            for _ in range(nk):
                t, curve, *rest = take("IB4f4d")
                k = (t, curve, tuple(rest[:4]), tuple(rest[4:]))
                if kind == DEFORM:
                    (nd,) = take("I")
                    k = (*k, list(take(f"{nd}d")))
                keys.append(k)
            tls.append((kind, target, keys))
        anims.append((n, dur, plays, tls))
    meshes = []
    if ver >= VERSION_MESH:
        for _ in range(take("I")[0]):
            att, nv = take("II")
            verts = []
            for _ in range(nv):
                infl = [(take("I")[0], *take("3d")) for _ in range(take("I")[0])]
                u, v = take("2f")
                verts.append((infl, u, v))
            (ni,) = take("I")
            meshes.append((att, verts, list(take(f"{ni}I"))))
    if pos != len(b):
        raise LskelError(f"lskel: {len(b) - pos} bytes after the end")
    return skel, bones, slots, atts, anims, meshes


def close(a, b, tol: float = 1e-9) -> bool:
    """Two `read` results (or parts of them) equal, floats within tol."""
    if isinstance(a, float) or isinstance(b, float):
        return isinstance(a, (int, float)) and isinstance(b, (int, float)) and abs(a - b) <= tol
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(close(x, y, tol) for x, y in zip(a, b, strict=True))
    return a == b
