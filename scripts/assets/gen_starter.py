#!/usr/bin/env python3
"""Build the starter asset pack in assets/starter/ (ludens-engine #155): prototype meshes, a rigged humanoid with idle,
walk, run and jump clips, grid and checker textures, a 2D tileset with a room (starter_tiles.py), and a few sound effects
(docs/starter-pack.md).

    pixi run -e wasm python3 scripts/assets/gen_starter.py            # write assets/starter/
    pixi run -e wasm python3 scripts/assets/gen_starter.py --check    # compare the committed files with a fresh build

Everything is computed here: boxes, wedges and steps from their corner numbers, the clips from sines of the frame
number (gen_audio.py's Taylor-series sine, so no libm is involved), the textures from integer pixel rules and the
sounds from sines and a linear congruential noise. No third-party file goes in. Each mesh is written twice: as a glTF
binary under `src/` (the source a person opens in Blender) and as the engine's file, made by the same converters a
game's own assets go through (convert_glb.py, convert_texture.py, convert_tilemap.py, gen_audio.lsound), so the pack loads like any other
content and app/assets.mojo reads it.

Every mesh is skinned, because convert_glb.py reads skinned glTF only: a prop has one joint `root` (and the door a
second, `hinge`, for its slab). app/assets.mojo `parse_static_mesh` takes the triangles of a one-joint file for
`MeshRegistry.add_static`. Units are metres, +y up, the humanoid faces +z, uv are metres on each face so the grid
texture shows a 1 m grid on every prop."""
import argparse
import hashlib
import io
import json
import struct
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import convert_glb  # noqa: E402
import convert_texture  # noqa: E402
import convert_tilemap  # noqa: E402
import starter_tiles  # noqa: E402
from gen_audio import RATE, TAU, lsound, sin  # noqa: E402

OUT = ROOT / "assets/starter"
FPS = 30
# Files in assets/starter/ that this script does not make (a CC0 download, a hand-made file): each needs a row with its
# source and licence in assets/starter/README.md. Empty: the whole pack is computed here.
EXTERNAL: set[str] = set()
PI = TAU / 2


def cos(x: float) -> float:
    return sin(x + PI / 2)


def qx(a: float) -> list[float]:
    """Quaternion x y z w for a turn of a radians about +x."""
    return [sin(a / 2), 0.0, 0.0, cos(a / 2)]


def qy(a: float) -> list[float]:
    return [0.0, sin(a / 2), 0.0, cos(a / 2)]


def qmul(a: list[float], b: list[float]) -> list[float]:
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return [aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz]


# ---- geometry: lists of (position, normal, uv) triangles, one joint per part --------------------------------------


class Builder:
    def __init__(self):
        self.pos, self.nrm, self.uv, self.jnt, self.idx = [], [], [], [], []

    def quad(self, a, b, c, d, n, joint):
        """Four corners counter-clockwise seen from the side n points to; uv in metres along the edges a->b and a->d."""
        base = len(self.pos) // 3
        eu = [b[i] - a[i] for i in range(3)]
        ev = [d[i] - a[i] for i in range(3)]
        lu = sum(x * x for x in eu) ** 0.5
        lv = sum(x * x for x in ev) ** 0.5
        for p, uv in ((a, (0.0, 0.0)), (b, (lu, 0.0)), (c, (lu, lv)), (d, (0.0, lv))):
            self.pos += list(p)
            self.nrm += list(n)
            self.uv += list(uv)
            self.jnt.append(joint)
        self.idx += [base, base + 1, base + 2, base, base + 2, base + 3]

    def tri(self, a, b, c, n, joint):
        base = len(self.pos) // 3
        eu = [b[i] - a[i] for i in range(3)]
        lu = sum(x * x for x in eu) ** 0.5
        for p, uv in ((a, (0.0, 0.0)), (b, (lu, 0.0)), (c, (0.0, lu))):
            self.pos += list(p)
            self.nrm += list(n)
            self.uv += list(uv)
            self.jnt.append(joint)
        self.idx += [base, base + 1, base + 2]

    def box(self, lo, hi, joint):
        x0, y0, z0 = lo
        x1, y1, z1 = hi
        self.quad((x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1), (0, 0, 1), joint)  # +z
        self.quad((x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0), (0, 0, -1), joint)  # -z
        self.quad((x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1), (1, 0, 0), joint)  # +x
        self.quad((x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0), (-1, 0, 0), joint)  # -x
        self.quad((x0, y1, z1), (x1, y1, z1), (x1, y1, z0), (x0, y1, z0), (0, 1, 0), joint)  # +y
        self.quad((x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1), (0, -1, 0), joint)  # -y


def block(sx, sy, sz) -> Builder:
    """A box standing on y = 0, centred on x and z."""
    b = Builder()
    b.box((-sx / 2, 0.0, -sz / 2), (sx / 2, sy, sz / 2), 0)
    return b


def ramp(width, height, length) -> Builder:
    """A wedge on y = 0 rising from z = -length/2 (height 0) to z = +length/2 (height `height`)."""
    b = Builder()
    w, h, z0, z1 = width / 2, height, -length / 2, length / 2
    s = (height * height + length * length) ** 0.5
    n = (0.0, length / s, -height / s)
    b.quad((-w, 0.0, z0), (w, 0.0, z0), (w, h, z1), (-w, h, z1), n, 0)  # slope
    b.quad((w, 0.0, z1), (-w, 0.0, z1), (-w, h, z1), (w, h, z1), (0, 0, 1), 0)  # back wall
    b.quad((-w, 0.0, z0), (-w, 0.0, z1), (w, 0.0, z1), (w, 0.0, z0), (0, -1, 0), 0)  # bottom
    b.tri((w, 0.0, z0), (w, 0.0, z1), (w, h, z1), (1, 0, 0), 0)
    b.tri((-w, 0.0, z1), (-w, 0.0, z0), (-w, h, z1), (-1, 0, 0), 0)
    return b


def stairs(width, steps, rise, run) -> Builder:
    """`steps` solid steps going up toward +z, each `rise` high and `run` deep, the first starting at z = 0."""
    b = Builder()
    for k in range(steps):
        b.box((-width / 2, 0.0, k * run), (width / 2, (k + 1) * rise, (k + 1) * run), 0)
    return b


DOOR_W, DOOR_H, FRAME, DEPTH, SLAB = 1.0, 2.1, 0.1, 0.2, 0.05


def door() -> Builder:
    """A frame (joint 0) and a slab (joint 1, `hinge`, at the frame's left inner edge) that the `open` clip turns."""
    b = Builder()
    w = DOOR_W / 2
    b.box((-w - FRAME, 0.0, -DEPTH / 2), (-w, DOOR_H + FRAME, DEPTH / 2), 0)
    b.box((w, 0.0, -DEPTH / 2), (w + FRAME, DOOR_H + FRAME, DEPTH / 2), 0)
    b.box((-w, DOOR_H, -DEPTH / 2), (w, DOOR_H + FRAME, DEPTH / 2), 0)
    b.box((-w, 0.0, -SLAB / 2), (w, DOOR_H, SLAB / 2), 1)
    return b


# ---- the humanoid ----------------------------------------------------------------------------------------------

# name, parent, offset from the parent joint in the bind pose (metres); the hips sit 0.95 m above the feet
JOINTS = [
    ("hips", -1, (0.0, 0.95, 0.0)),
    ("spine", 0, (0.0, 0.15, 0.0)),
    ("chest", 1, (0.0, 0.20, 0.0)),
    ("head", 2, (0.0, 0.30, 0.0)),
    ("upper_arm_l", 2, (0.22, 0.22, 0.0)),
    ("lower_arm_l", 4, (0.0, -0.28, 0.0)),
    ("upper_arm_r", 2, (-0.22, 0.22, 0.0)),
    ("lower_arm_r", 6, (0.0, -0.28, 0.0)),
    ("upper_leg_l", 0, (0.10, -0.05, 0.0)),
    ("lower_leg_l", 8, (0.0, -0.42, 0.0)),
    ("upper_leg_r", 0, (-0.10, -0.05, 0.0)),
    ("lower_leg_r", 10, (0.0, -0.42, 0.0)),
    ("foot_l", 9, (0.0, -0.42, 0.0)),  # the ankle, 0.06 m above the ground
    ("foot_r", 11, (0.0, -0.42, 0.0)),
]


def joint_globals() -> list[tuple[float, float, float]]:
    out = []
    for _n, p, off in JOINTS:
        base = out[p] if p >= 0 else (0.0, 0.0, 0.0)
        out.append(tuple(base[i] + off[i] for i in range(3)))
    return out


def humanoid() -> Builder:
    g = joint_globals()
    b = Builder()

    def part(j, cx, cy, cz, hx, hy, hz):
        b.box((cx - hx, cy - hy, cz - hz), (cx + hx, cy + hy, cz + hz), j)

    part(0, 0.0, g[0][1] + 0.02, 0.0, 0.15, 0.09, 0.10)  # pelvis
    part(1, 0.0, g[1][1] + 0.10, 0.0, 0.14, 0.10, 0.09)  # belly
    part(2, 0.0, g[2][1] + 0.13, 0.0, 0.19, 0.15, 0.11)  # chest
    part(3, 0.0, g[3][1] + 0.12, 0.0, 0.10, 0.12, 0.10)  # head
    part(3, 0.0, g[3][1] + 0.12, 0.10, 0.03, 0.02, 0.02)  # nose: shows which way it faces
    for up, lo, side in ((4, 5, 1.0), (6, 7, -1.0)):
        part(up, side * 0.22, g[up][1] - 0.14, 0.0, 0.05, 0.14, 0.05)
        part(lo, side * 0.22, g[lo][1] - 0.13, 0.0, 0.045, 0.13, 0.045)
    for up, lo, foot, side in ((8, 9, 12, 1.0), (10, 11, 13, -1.0)):
        part(up, side * 0.10, g[up][1] - 0.21, 0.0, 0.07, 0.21, 0.07)
        part(lo, side * 0.10, g[lo][1] - 0.18, 0.0, 0.06, 0.18, 0.06)
        part(foot, side * 0.10, 0.03, 0.05, 0.06, 0.03, 0.11)  # pointing +z
    return b


def clip_pose(name: str, f: int, frames: int) -> tuple[dict[int, list[float]], float]:
    """(rotation per joint, hips height offset) at frame f of a clip that is `frames` long."""
    t = f / (frames - 1)  # 0 .. 1 over the clip
    rot = {}
    dy = 0.0
    if name == "idle":  # 2 s loop: breathing in the chest, a slight sway of the arms
        ph = TAU * t
        rot[2] = qx(0.03 * sin(ph))
        rot[4] = qmul(qy(0.0), [0.0, 0.0, sin(0.10), cos(0.10)])
        rot[6] = [0.0, 0.0, sin(-0.10), cos(-0.10)]
        rot[5] = qx(-0.10 - 0.03 * sin(ph))
        rot[7] = qx(-0.10 - 0.03 * sin(ph))
    elif name in ("walk", "run"):  # one cycle: left foot forward at t = 0, right at t = 0.5
        run = name == "run"
        ph = TAU * t
        leg, knee, arm, elbow, lean, bob = (0.80, 1.20, 0.70, 1.0, 0.18, 0.05) if run else (0.45, 0.60, 0.35, 0.25, 0.03, 0.03)
        s = cos(ph)
        rot[8] = qx(-leg * s)  # negative turns the foot toward +z (forward)
        rot[10] = qx(leg * s)
        rot[9] = qx(knee * max(0.0, -sin(ph)))  # the knee bends while that leg swings from the back to the front
        rot[11] = qx(knee * max(0.0, sin(ph)))
        rot[12] = qx(leg * s - knee * max(0.0, -sin(ph)))  # the ankles keep the feet level with the ground
        rot[13] = qx(-leg * s - knee * max(0.0, sin(ph)))
        rot[4] = qx(arm * s)  # arms opposite to the legs
        rot[6] = qx(-arm * s)
        rot[5] = qx(-elbow)
        rot[7] = qx(-elbow)
        rot[1] = qx(lean)
        dy = -bob * (1 + cos(2 * ph)) / 2
    elif name == "jump":  # 1 s, not a loop: crouch, take off, tuck, land, stand
        if t < 0.2:  # crouch: 0 -> 1
            crouch, lift = sin(t / 0.2 * PI / 2), 0.0
        elif t < 0.8:  # in the air: legs straighten over the first 0.1 s, then a small tuck; hips on a parabola
            a = (t - 0.2) / 0.6
            crouch, lift = max(0.0, 1.0 - a * 6.0) + 0.4 * sin(a * PI), 0.55 * 4 * a * (1 - a)
        else:  # landing: absorb (0 -> 0.8 -> 0)
            crouch, lift = 0.8 * sin((t - 0.8) / 0.2 * PI), 0.0
        rot[8] = qx(-0.9 * crouch)
        rot[10] = qx(-0.9 * crouch)
        rot[9] = qx(1.6 * crouch)
        rot[11] = qx(1.6 * crouch)
        rot[12] = qx(-0.7 * crouch)  # the ankles keep the feet flat
        rot[13] = qx(-0.7 * crouch)
        rot[1] = qx(0.25 * crouch)
        rot[4] = qx(-1.2 * (lift / 0.55))
        rot[6] = qx(-1.2 * (lift / 0.55))
        # the hips drop by exactly what the bent legs lose in height, so the feet stay on the ground while crouched
        dy = lift - 0.42 * ((1 - cos(0.9 * crouch)) + (1 - cos(0.7 * crouch)))
    elif name == "open":
        a = t * PI / 2
        rot[1] = qy(-a)
    return rot, dy


CLIPS = {"idle": 61, "walk": 31, "run": 16, "jump": 31}  # frames at 30 fps: 2 s, 1 s, 0.5 s, 1 s


# ---- glTF binary writer -------------------------------------------------------------------------------------------


class Glb:
    def __init__(self):
        self.gltf = {"asset": {"version": "2.0", "generator": "ludens-engine scripts/assets/gen_starter.py"},
                     "accessors": [], "bufferViews": [], "buffers": [{"byteLength": 0}]}
        self.bin = b""

    def acc(self, fmt: str, values: list, ctype: int, kind: str, n: int, minmax: bool = False) -> int:
        data = struct.pack(f"<{len(values)}{fmt}", *values)
        self.bin += b"\0" * (-len(self.bin) % 4)
        self.gltf["bufferViews"].append({"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data)})
        self.bin += data
        a = {"bufferView": len(self.gltf["bufferViews"]) - 1, "componentType": ctype, "count": len(values) // n, "type": kind}
        if minmax:
            a["min"] = [min(values[i::n]) for i in range(n)]
            a["max"] = [max(values[i::n]) for i in range(n)]
        self.gltf["accessors"].append(a)
        return len(self.gltf["accessors"]) - 1

    def bytes(self) -> bytes:
        self.bin += b"\0" * (-len(self.bin) % 4)
        self.gltf["buffers"][0]["byteLength"] = len(self.bin)
        js = json.dumps(self.gltf, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4)
        body = struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(self.bin), 0x004E4942) + self.bin
        return struct.pack("<III", 0x46546C67, 2, 12 + len(body)) + body


def skinned_glb(name: str, b: Builder, joints: list, clips: dict) -> bytes:
    """joints: (name, parent, local offset); clips: name -> list of frames, each (rotations by joint, root dy)."""
    g = Glb()
    nv = len(b.pos) // 3
    attrs = {
        "POSITION": g.acc("f", b.pos, 5126, "VEC3", 3, minmax=True),
        "NORMAL": g.acc("f", [float(x) for x in b.nrm], 5126, "VEC3", 3),
        "TEXCOORD_0": g.acc("f", b.uv, 5126, "VEC2", 2),
        "JOINTS_0": g.acc("H", [v for j in b.jnt for v in (j, 0, 0, 0)], 5123, "VEC4", 4),
        "WEIGHTS_0": g.acc("f", [1.0, 0.0, 0.0, 0.0] * nv, 5126, "VEC4", 4),
    }
    ind = g.acc("I", b.idx, 5125, "SCALAR", 1)
    glob = []
    for _n, p, off in joints:
        base = glob[p] if p >= 0 else (0.0, 0.0, 0.0)
        glob.append(tuple(base[i] + off[i] for i in range(3)))
    ibm = []
    for p in glob:  # bind pose has no rotation: the inverse bind matrix is a translation by -p (column-major)
        ibm += [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -p[0], -p[1], -p[2], 1.0]
    nodes = [{"name": n, "translation": list(off)} for n, _p, off in joints]
    for i, (_n, p, _o) in enumerate(joints):
        if p >= 0:
            nodes[p].setdefault("children", []).append(i)
    nodes.append({"name": name, "mesh": 0, "skin": 0})
    g.gltf["nodes"] = nodes
    g.gltf["meshes"] = [{"name": name, "primitives": [{"attributes": attrs, "indices": ind, "material": 0}]}]
    g.gltf["materials"] = [{"name": "starter", "pbrMetallicRoughness": {"baseColorFactor": [0.8, 0.8, 0.8, 1.0]}}]
    g.gltf["skins"] = [{"name": f"{name}_skin", "joints": list(range(len(joints))), "inverseBindMatrices": g.acc("f", ibm, 5126, "MAT4", 16)}]
    g.gltf["scenes"] = [{"nodes": [0, len(joints)]}]
    g.gltf["scene"] = 0
    anims = []
    for cname, frames in clips.items():
        times = g.acc("f", [k / FPS for k in range(len(frames))], 5126, "SCALAR", 1, minmax=True)
        samplers, channels = [], []
        for j in range(len(joints)):
            q = [v for rot, _dy in frames for v in rot.get(j, [0.0, 0.0, 0.0, 1.0])]
            samplers.append({"input": times, "output": g.acc("f", q, 5126, "VEC4", 4), "interpolation": "LINEAR"})
            channels.append({"sampler": len(samplers) - 1, "target": {"node": j, "path": "rotation"}})
        root = joints[0][2]
        t = [v for _rot, dy in frames for v in (root[0], root[1] + dy, root[2])]
        samplers.append({"input": times, "output": g.acc("f", t, 5126, "VEC3", 3), "interpolation": "LINEAR"})
        channels.append({"sampler": len(samplers) - 1, "target": {"node": 0, "path": "translation"}})
        anims.append({"name": cname, "samplers": samplers, "channels": channels})
    if anims:
        g.gltf["animations"] = anims
    return g.bytes()


def lcharacter(glb: bytes) -> bytes:
    with tempfile.TemporaryDirectory() as d:
        src, out = Path(d) / "in.glb", Path(d) / "out.lcharacter"
        src.write_bytes(glb)
        convert_glb.write(out, convert_glb.convert(src, FPS))
        return out.read_bytes()


# ---- textures and sounds ------------------------------------------------------------------------------------------


def grid_png(size: int, cells: int, bg: tuple, line: tuple, major: tuple) -> bytes:
    """A size x size image: one line every size/cells pixels, the border lines (the 1 m edge) in `major`."""
    from PIL import Image
    img = Image.new("RGBA", (size, size), bg)
    px = img.load()
    step = size // cells
    for y in range(size):
        for x in range(size):
            if x in (0, size - 1) or y in (0, size - 1):
                px[x, y] = major
            elif x % step == 0 or y % step == 0:
                px[x, y] = line
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def checker_png(size: int, cells: int, a: tuple, b: tuple) -> bytes:
    from PIL import Image
    img = Image.new("RGBA", (size, size), a)
    px = img.load()
    step = size // cells
    for y in range(size):
        for x in range(size):
            if (x // step + y // step) % 2:
                px[x, y] = b
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def ltexture(png: bytes, size: int) -> bytes:
    with tempfile.TemporaryDirectory() as d:
        src, out = Path(d) / "in.png", Path(d) / "out.ltexture"
        src.write_bytes(png)
        convert_texture.write(out, convert_texture.build_levels(src, size))
        return out.read_bytes()


class Noise:
    """Linear congruential noise in [-1, 1) (the constants of gen_audio.py's percussion)."""

    def __init__(self, seed: int):
        self.s = seed

    def __call__(self) -> float:
        self.s = (self.s * 1103515245 + 12345) & 0x7FFFFFFF
        return self.s / 0x40000000 - 1.0


def env(i: int, n: int, attack: int) -> float:
    """Linear attack over `attack` samples, then a quadratic fall to 0 at n."""
    if i < attack:
        return i / attack
    r = 1.0 - (i - attack) / (n - attack)
    return r * r


def sweep(f0: float, f1: float, secs: float, amp: float) -> list[float]:
    n = int(RATE * secs)
    out, ph = [], 0.0
    for i in range(n):
        f = f0 + (f1 - f0) * i / n
        ph += TAU * f / RATE
        if ph > TAU:
            ph -= TAU
        out.append(amp * env(i, n, 96) * sin(ph))
    return out


def sounds() -> dict[str, list[float]]:
    out = {}
    out["jump"] = sweep(220.0, 660.0, 0.18, 0.6)
    n = int(RATE * 0.25)
    nz = Noise(7)
    out["land"] = [0.7 * env(i, n, 48) * (0.7 * sin(TAU * 70.0 * i / RATE) + 0.3 * nz()) for i in range(n)]
    n = int(RATE * 0.08)
    nz = Noise(11)
    lp, step = 0.0, []
    for i in range(n):  # one-pole low-pass on the noise: a dull scuff
        lp += 0.25 * (nz() - lp)
        step.append(0.8 * env(i, n, 24) * lp)
    out["footstep"] = step
    out["pickup"] = sweep(880.0, 880.0, 0.07, 0.4) + sweep(1320.0, 1320.0, 0.12, 0.4)
    n = int(RATE * 0.15)
    nz = Noise(23)
    out["hit"] = [0.7 * env(i, n, 24) * (0.5 * nz() + 0.5 * sin(TAU * 140.0 * i / RATE)) for i in range(n)]
    out["click"] = sweep(2000.0, 2000.0, 0.025, 0.35)
    return out


# ---- the pack ----------------------------------------------------------------------------------------------------

PROPS = {
    "block_1m": lambda: block(1.0, 1.0, 1.0),
    "block_2x1": lambda: block(2.0, 1.0, 1.0),
    "wall_4x3": lambda: block(4.0, 3.0, 0.2),
    "floor_10x10": lambda: block(10.0, 0.1, 10.0),
    "ramp_1x2": lambda: ramp(1.0, 1.0, 2.0),
    "stairs_4": lambda: stairs(1.0, 4, 0.25, 0.3),
}


def files() -> dict[str, bytes]:
    out = {}
    root = [("root", -1, (0.0, 0.0, 0.0))]
    for name, make in PROPS.items():
        glb = skinned_glb(name, make(), root, {})
        out[f"src/{name}.glb"] = glb
        out[f"{name}.lcharacter"] = lcharacter(glb)
    door_joints = root + [("hinge", 0, (-DOOR_W / 2, 0.0, 0.0))]
    # the slab is built at its closed place; its vertices are relative to the hinge joint through the inverse bind
    glb = skinned_glb("door", door(), door_joints, {"open": [clip_pose("open", f, 31) for f in range(31)]})
    out["src/door.glb"] = glb
    out["door.lcharacter"] = lcharacter(glb)
    clips = {c: [clip_pose(c, f, n) for f in range(n)] for c, n in CLIPS.items()}
    clips = {"rest": [({}, 0.0)], **clips}  # kind 100 = rest, then idle 101, walk 102, run 103, jump 104
    glb = skinned_glb("humanoid", humanoid(), JOINTS, clips)
    out["src/humanoid.glb"] = glb
    out["humanoid.lcharacter"] = lcharacter(glb)
    pngs = {
        "grid_light": grid_png(128, 4, (205, 205, 205, 255), (150, 150, 150, 255), (90, 90, 90, 255)),
        "grid_dark": grid_png(128, 4, (60, 62, 66, 255), (95, 98, 104, 255), (140, 144, 150, 255)),
        "grid_orange": grid_png(128, 4, (230, 140, 50, 255), (190, 105, 30, 255), (140, 70, 20, 255)),
        "checker": checker_png(128, 8, (220, 220, 220, 255), (40, 40, 40, 255)),
    }
    for name, png in pngs.items():
        out[f"src/{name}.png"] = png
        out[f"{name}.ltexture"] = ltexture(png, 128)
    for name, s in sounds().items():
        out[f"{name}.lsound"] = lsound(s, name)
    tiles = starter_tiles.files()
    for name, data in tiles.items():
        out[f"src/{name}"] = data
    with tempfile.TemporaryDirectory() as d:
        for name, data in tiles.items():
            (Path(d) / name).write_bytes(data)
        convert_tilemap.write(Path(d) / "room.tmj", Path(d) / "room.ltilemap", Path(d) / "tiles.latlas")
        for name in ("room.ltilemap", "tiles.latlas"):
            out[name] = (Path(d) / name).read_bytes()
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="fail if a committed file differs from a fresh build")
    args = ap.parse_args()
    fresh = files()
    if args.check:
        bad = [n for n, b in fresh.items() if not (OUT / n).is_file() or (OUT / n).read_bytes() != b]
        known = set(fresh) | {"README.md", "LICENSE.txt"} | EXTERNAL
        extra = [str(p.relative_to(OUT)) for p in OUT.rglob("*") if p.is_file() and str(p.relative_to(OUT)) not in known]
        for n in bad:
            print(f"gen_starter: {n} differs from a fresh build")
        for n in extra:
            print(f"gen_starter: {n} is in assets/starter/ but not made by this script and not in EXTERNAL")
        total = sum(len(b) for b in fresh.values())
        print("gen_starter --check:", "FAIL" if bad or extra else f"{len(fresh)} files identical, {total} bytes")
        return 1 if bad or extra else 0
    (OUT / "src").mkdir(parents=True, exist_ok=True)
    for n, b in fresh.items():
        (OUT / n).write_bytes(b)
        print(f"{n}: {len(b)} bytes, sha256 {hashlib.sha256(b).hexdigest()[:16]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
