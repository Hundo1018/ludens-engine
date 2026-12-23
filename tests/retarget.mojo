# tier: integration
"""game/retarget.mojo (issue #151) on the starter pack's humanoid (A, assets/starter/humanoid.lcharacter) and a rig B
built here with Mixamo names, other proportions (legs 1.35 and 1.15 times, spine 1.2, arms 0.9) and other local
axes on every bone (each joint's rest rotation differs; the rest posture is the same).

- canonical names across Mixamo, Unreal, Blender / Rigify and the starter pack
- auto map A -> B: all 14 joints, B's extra hand unmapped; the map as text and back
- A -> B -> A on idle, walk, run and jump: every joint's world position against the original
- A -> B keeps each mapped bone's world direction (thigh, shin, upper arm) on every frame
- foot contacts on the walk: drift on B before and after two-bone IK"""
from geometry.quat import Quat
from geometry.vec import Real, Vec3, length, dot
from app.assets import parse_character, joint_names
from game.retarget import (
    Rig, BoneMap, canonical_bone, auto_map, apply_map_text, map_text, retarget, root_scale, leg_chain, ankle_track,
    contacts, contact_path, contact_drift, plant_feet, world_pose, rest_world,
)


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


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _f(x: Real) -> Float32:
    return Float32(Float64(x))


def rig_b(a: Rig) -> Rig:
    """B: A's joints in A's order plus a left hand, Mixamo names, offsets scaled per segment, a different rest rotation
    on every joint with the child offsets expressed in it, so B's rest posture equals A's (scaled)."""
    var names: List[String] = [
        "mixamorig:Hips", "mixamorig:Spine", "mixamorig:Spine1", "mixamorig:Head", "mixamorig:LeftArm",
        "mixamorig:LeftForeArm", "mixamorig:RightArm", "mixamorig:RightForeArm", "mixamorig:LeftUpLeg",
        "mixamorig:LeftLeg", "mixamorig:RightUpLeg", "mixamorig:RightLeg", "mixamorig:LeftFoot", "mixamorig:RightFoot",
        "mixamorig:LeftHand",
    ]
    var scale: List[Float32] = [1.25, 1.2, 1.2, 1.0, 0.9, 0.9, 0.9, 0.9, 1.0, 1.35, 1.0, 1.35, 1.15, 1.15, 0.9]
    var parents = a.parents.copy()
    parents.append(5)
    var aw = rest_world(a)
    var world_q = List[Quat]()
    var rest = List[Float32]()
    for j in range(len(names)):
        var r = Quat.from_axis_angle(Vec3(1, Real(0.3) * Real(j), 0.5, 0), Real(0.4) * Real(j + 1))
        world_q.append(r)
        var p = parents[j]
        var off: Vec3
        if j < a.joints():
            off = (aw.p(j) - aw.p(p)) if p >= 0 else aw.p(j)
        else:
            off = Vec3(0, -0.26, 0, 0)  # the hand, under the left forearm
        off = off * Real(Float64(scale[j]))
        var lq = (world_q[p].conjugate() * r).normalized() if p >= 0 else r
        var lt = world_q[p].conjugate().rotate(off) if p >= 0 else off
        rest += [_f(lt[0]), _f(lt[1]), _f(lt[2]), _f(lq.x), _f(lq.y), _f(lq.z), _f(lq.w), 1.0, 1.0, 1.0]
    return Rig(names^, parents^, rest^)


def main() raises:
    var c = Check()
    var names: List[String] = [
        "mixamorig:LeftUpLeg", "thigh_r", "calf_l", "spine_01", "spine_02", "Spine1", "upper_arm.L", "DEF-forearm.R",
        "lowerarm_l", "pelvis", "Bip01 L Thigh", "foot_l", "ball_r", "upper_leg_l", "weapon_socket", "hand",
    ]
    var want: List[String] = [
        "upper_leg.l", "upper_leg.r", "lower_leg.l", "spine", "chest", "chest", "upper_arm.l", "lower_arm.r",
        "lower_arm.l", "hips", "upper_leg.l", "foot.l", "toe.r", "upper_leg.l", "", "",
    ]
    for i in range(len(names)):
        c.ok(canonical_bone(names[i]) == want[i], names[i] + " -> `" + want[i] + "`, got `" + canonical_bone(names[i]) + "`")

    var bytes = _read("assets/starter/humanoid.lcharacter")
    var h = parse_character(bytes, 100)
    var a = Rig(joint_names(bytes), h.parents.copy(), h.rest.copy())
    c.ok(a.joints() == 14 and a.names[8] == "upper_leg_l", "A: 14 joints from the header, joint 8 upper_leg_l")
    var b = rig_b(a)
    var m = auto_map(a, b)
    c.ok(m.mapped() == 14 and m.src_of[14] == -1, "auto map: 14 of A's joints, B's hand unmapped; got " + String(m.mapped()))
    var all_same = True
    for j in range(14):
        all_same = all_same and m.dst_of[j] == j
    c.ok(all_same, "auto map pairs joint j with joint j")
    var text = map_text(m, a, b)
    var m2 = BoneMap(List[Int](length=14, fill=-1), List[Int](length=15, fill=-1))
    apply_map_text(m2, a, b, text)
    var same = True
    for j in range(14):
        same = same and m2.dst_of[j] == m.dst_of[j]
    c.ok(same, "map_text -> apply_map_text gives the same map")
    var m3 = m.copy()
    apply_map_text(m3, a, b, "# comment\nhead = -\nupper_arm_l = mixamorig:LeftHand\n")
    c.ok(m3.dst_of[3] == -1 and m3.dst_of[4] == 14 and m3.src_of[4] == -1, "hand edits: unmap the head, move an arm")
    var bad = False
    try:
        apply_map_text(m3, a, b, "nose = mixamorig:Head\n")
    except:
        bad = True
    c.ok(bad, "an unknown joint name in a hand edit raises")
    var ring = Rig([String("a"), String("b")], [1, 0], List[Float32](length=20, fill=0))
    var refused = String()
    try:
        _ = retarget(ring, b, m, List[Float32](length=20, fill=0))
    except e:
        refused = String(e)
    c.ok(ring.root() is None and leg_chain(ring, "l") is None and "source rig has no root" in refused, "a rig where every joint has a parent is refused: " + refused)

    var k = root_scale(a, b)
    c.ok(abs(k - 1.25) < 1e-5, "root scale: leg length ratio 1.25, got " + String(k))
    var back_map = auto_map(b, a)
    var clip_names: List[String] = ["idle", "walk", "run", "jump"]
    var worst_all = Real(0)
    for ci in range(4):
        var clip = h.motion[ci].copy()
        var on_b = retarget(a, b, m, clip)
        var back = retarget(b, a, back_map, on_b)
        var frames = len(clip) // 140
        var worst = Real(0)
        var dir_err = Real(0)
        for f in range(frames):
            var wa = world_pose(a, clip, f)
            var wr = world_pose(a, back, f)
            var wb = world_pose(b, on_b, f)
            for j in range(14):
                worst = max(worst, length(wa.p(j) - wr.p(j)))
            # bone directions: thigh (8 -> 9), shin (9 -> 12), upper arm (4 -> 5)
            for pair in [(8, 9), (9, 12), (4, 5), (10, 11)]:
                var da = wa.p(pair[1]) - wa.p(pair[0])
                var db = wb.p(pair[1]) - wb.p(pair[0])
                var cosang = dot(da, db) / (length(da) * length(db))
                dir_err = max(dir_err, Real(1) - cosang)
        worst_all = max(worst_all, worst)
        print("  ", clip_names[ci], ": A -> B -> A max joint error", worst, "m; A -> B bone direction 1 - cos max", dir_err)
        c.ok(worst < 1e-4, clip_names[ci] + ": A -> B -> A within 0.1 mm, got " + String(worst))
        c.ok(dir_err < 1e-5, clip_names[ci] + ": B's bones point where A's do, 1 - cos " + String(dir_err))

    # walk on B: left ankle ahead at frame 0 (B's rest has the same posture)
    var walk_b = retarget(a, b, m, h.motion[1].copy())
    var w0 = world_pose(b, walk_b, 0)
    c.ok(w0.p(12)[2] > 0.2 and w0.p(13)[2] < -0.2, "walk on B frame 0: left ankle ahead, right behind")

    # foot contacts: B's thigh grew 1.35 times and its shin 1.15 times, so the ankle path is not A's times 1.25
    var on = contacts(ankle_track(a, h.motion[1], 12), 0.02)
    var planted = 0
    for x in on:
        if x:
            planted += 1
    c.ok(planted >= 6 and planted <= 20, "walk: the left foot is planted (ankle within 2 cm of its lowest) on 6 to 20 of 31 frames, got " + String(planted))
    var src_track = ankle_track(a, h.motion[1], 12)
    var path = contact_path(src_track, ankle_track(b, walk_b, 12), on, k)
    var before = contact_drift(ankle_track(b, walk_b, 12), path, on)
    var leg = leg_chain(b, "l").value().copy()
    c.ok(leg[0] == 8 and leg[1] == 9 and leg[2] == 12, "B's left leg chain by canonical names")
    var changed = plant_feet(b, walk_b, leg, on, path)
    var after = contact_drift(ankle_track(b, walk_b, 12), path, on)
    print("   walk on B: left foot planted on", planted, "frames; drift before IK", before, "m, after", after, "m;", changed, "frames changed")
    c.ok(before > 0.002, "without IK B's planted foot drifts over 2 mm, got " + String(before))
    c.ok(after < 1e-4, "with IK the drift is under 0.1 mm, got " + String(after))
    # IK changed only the hip, knee and foot of that leg
    var untouched = True
    var plain = retarget(a, b, m, h.motion[1].copy())
    for i in range(len(plain)):
        var j = (i // 10) % 15
        if j != 8 and j != 9 and j != 12 and plain[i] != walk_b[i]:
            untouched = False
    c.ok(untouched, "plant_feet writes only the leg's three joints")
    print("retarget:", c.passed, "/", c.total, "checks")
    if c.passed != c.total:
        raise Error("retarget failed")
