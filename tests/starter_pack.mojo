# tier: integration
"""The starter asset pack (assets/starter/, scripts/assets/gen_starter.py, docs/starter-pack.md; issue #155) read
through app/assets.mojo the way a game reads its own converted assets.

Props become static meshes in a MeshRegistry; the humanoid's clips move the joints the way their names say (walk:
left foot ahead at frame 0; jump: hips up at the top; the door's slab turns 90 degrees); the textures have full mip
chains; the sounds have the lengths the script asks for."""
from app.assets import parse_character, parse_ltexture, parse_static_mesh, pose_palette_clip
from app.mesh_data import MeshRegistry


struct Check:
    var passed: Int
    var total: Int

    def __init__(out self):
        self.passed = 0
        self.total = 0

    def ok(mut self, cond: Bool, label: String):
        self.total += 1
        if cond:
            self.passed += 1
        else:
            print("  FAIL", label)


def _read(name: String) raises -> List[UInt8]:
    with open("assets/starter/" + name, "r") as f:
        return f.read_bytes()


def _apply(pal: List[Float32], joint: Int, x: Float32, y: Float32, z: Float32) -> List[Float32]:
    """The joint's palette matrix (16 floats, column-major) applied to (x, y, z, 1)."""
    var out = List[Float32]()
    var o = 16 * joint
    for r in range(3):
        out.append(pal[o + r] * x + pal[o + 4 + r] * y + pal[o + 8 + r] * z + pal[o + 12 + r])
    return out^


def _lsound_frames(b: List[UInt8]) -> Int:
    var hlen = Int(b[8]) | (Int(b[9]) << 8) | (Int(b[10]) << 16) | (Int(b[11]) << 24)
    return (len(b) - 12 - hlen) // 2


def _ymax(positions: List[Float32]) -> Float32:
    var m = Float32(-1e9)
    for i in range(1, len(positions), 3):
        m = max(m, positions[i])
    return m


def _ymin(positions: List[Float32]) -> Float32:
    var m = Float32(1e9)
    for i in range(1, len(positions), 3):
        m = min(m, positions[i])
    return m


def main() raises:
    var c = Check()
    var reg = MeshRegistry()
    var props = ["block_1m", "block_2x1", "wall_4x3", "floor_10x10", "ramp_1x2", "stairs_4", "door"]
    var tris = [12, 12, 12, 12, 8, 48, 48]
    var heights: List[Float32] = [1.0, 1.0, 3.0, 0.1, 1.0, 1.0, 2.2]
    for i in range(len(props)):
        var m = parse_static_mesh(_read(props[i] + ".lcharacter"))
        c.ok(len(m.indices) == 3 * tris[i], props[i] + ": " + String(tris[i]) + " triangles, got " + String(len(m.indices) // 3))
        c.ok(abs(_ymin(m.positions)) < 1e-6 and abs(_ymax(m.positions) - heights[i]) < 1e-5,
             props[i] + ": stands on y = 0, height " + String(heights[i]) + ", got " + String(_ymax(m.positions)))
        var id = reg.add_static(m.positions.copy(), m.normals.copy(), m.uv.copy(), m.indices.copy())
        c.ok(id == i, props[i] + ": registered as static mesh " + String(i))

    var h = parse_character(_read("humanoid.lcharacter"), 100)
    c.ok(h.joint_count == 14, "humanoid: 14 joints, got " + String(h.joint_count))
    c.ok(len(h.motion) == 4, "humanoid: idle, walk, run and jump after rest, got " + String(len(h.motion)))
    var frames = [61, 31, 16, 31]
    for k in range(min(4, len(h.motion))):
        c.ok(len(h.motion[k]) == frames[k] * 14 * 10, "clip " + String(101 + k) + ": " + String(frames[k]) + " frames")
    c.ok(abs(_ymax(h.positions) - 1.84) < 1e-4 and abs(_ymin(h.positions)) < 1e-6,
         "humanoid: 1.84 m tall, feet on y = 0, got " + String(_ymax(h.positions)))
    # walk frame 0: left foot (foot_l, joint 12) ahead (+z), right (foot_r, joint 13) behind; a point 0.05 m ahead of the ankle.
    var walk = pose_palette_clip(h, h.motion[1], 0)
    var fl = _apply(walk, 12, 0.10, 0.03, 0.05)
    var fr = _apply(walk, 13, -0.10, 0.03, 0.05)
    c.ok(fl[2] > 0.2 and fr[2] < -0.1, "walk frame 0: left foot ahead, right behind: z " + String(fl[2]) + ", " + String(fr[2]))
    # no clip pushes a foot into the ground: the lowest of the four sole corners over every frame of every clip
    var lowest = Float32(1e9)
    for k in range(len(h.motion)):
        var n = len(h.motion[k]) // (10 * h.joint_count)
        for f in range(n):
            var pal = pose_palette_clip(h, h.motion[k], f)
            for j in range(12, 14):
                var x = Float32(0.10) if j == 12 else Float32(-0.10)
                for zc in range(2):
                    var z = Float32(-0.06) if zc == 0 else Float32(0.16)
                    lowest = min(lowest, _apply(pal, j, x, 0.0, z)[1])
    c.ok(lowest > -0.003, "feet never more than 3 mm under y = 0 in any clip, lowest " + String(lowest))
    # jump: the hips (joint 0, bind y 0.95) are lower than rest at the crouch (frame 6) and 0.5 m up at the top (frame 15)
    var jump = h.motion[3].copy()
    var crouch = _apply(pose_palette_clip(h, jump, 6), 0, 0.0, 0.95, 0.0)
    var top = _apply(pose_palette_clip(h, jump, 15), 0, 0.0, 0.95, 0.0)
    c.ok(crouch[1] < 0.75, "jump frame 6: hips crouched below 0.75 m, got " + String(crouch[1]))
    c.ok(top[1] > 1.35, "jump frame 15: hips above 1.35 m, got " + String(top[1]))
    var last = _apply(pose_palette_clip(h, jump, 30), 0, 0.0, 0.95, 0.0)
    c.ok(abs(last[1] - 0.95) < 1e-4, "jump ends standing, hips at 0.95, got " + String(last[1]))

    var d = parse_character(_read("door.lcharacter"), 100)
    var shut = _apply(pose_palette_clip(d, d.clip, 0), 1, 0.5, 1.0, 0.0)
    var open_ = _apply(pose_palette_clip(d, d.clip, d.frames - 1), 1, 0.5, 1.0, 0.0)
    c.ok(abs(shut[0] - 0.5) < 1e-5 and abs(shut[2]) < 1e-5, "door: slab edge at x 0.5 when shut")
    c.ok(abs(open_[0] + 0.5) < 1e-4 and abs(open_[2] - 1.0) < 1e-4,
         "door open: slab edge swings to (-0.5, z 1.0), got " + String(open_[0]) + ", " + String(open_[2]))

    for t in ["grid_light", "grid_dark", "grid_orange", "checker"]:
        var lv = parse_ltexture(_read(t + ".ltexture"))
        c.ok(len(lv) == 8 and len(lv[0]) == 128 * 128 * 4 and len(lv[7]) == 4, t + ": 128 x 128 with 8 levels")
    var g = parse_ltexture(_read("grid_light.ltexture"))
    c.ok(g[0][0] == 90 and g[0][4 * 64] == 90 and g[0][4 * (128 * 5 + 5)] == 205, "grid_light: border line 90, cell 205")
    var ck = parse_ltexture(_read("checker.ltexture"))
    c.ok(ck[0][0] == 220 and ck[0][4 * 16] == 40, "checker: 16-pixel cells, 220 then 40")

    var snd = ["jump", "land", "footstep", "pickup", "hit", "click"]
    var lens = [8640, 12000, 3840, 9120, 7200, 1200]
    for i in range(len(snd)):
        var n = _lsound_frames(_read(snd[i] + ".lsound"))
        c.ok(n == lens[i], snd[i] + ".lsound: " + String(lens[i]) + " frames at 48 kHz, got " + String(n))
    print("starter_pack:", c.passed, "/", c.total, "checks")
    if c.passed != c.total:
        raise Error("starter_pack failed")
