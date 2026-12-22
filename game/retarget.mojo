"""Animation retargeting between skeletons (issue #151): a bone map made from common naming schemes and editable as
text, clip retargeting through the rest poses with root motion scaled by leg length, and foot contacts kept with
ludens-core's two-bone IK (`procedural/ik_pose.two_bone_pose`). docs/retargeting.md.

A skeleton is a `Rig`: joint names, parents (parents first) and the rest pose, 10 numbers per joint (translation,
quaternion x y z w, scale), which is what `.lcharacter` files carry (`app/assets.mojo` `parse_character` for parents
and rest, `joint_names` for the names). A clip is 10 numbers per joint per frame in the same layout.

    var map = auto_map(src, dst)                     # canonical names: Mixamo, Unreal, Blender, the starter pack
    apply_map_text(map, src, dst, "LeftHand = -\\n")  # hand edits: `src = dst` or `src = -`; map_text(...) writes them
    var out = retarget(src, dst, map, clip)          # world rotation deltas from rest, root scaled by leg length
    var left = leg_chain(dst, "l").value()           # (upper leg, lower leg, foot) by canonical name
    var src_track = ankle_track(src, clip, leg_chain(src, "l").value()[2])
    var on = contacts(src_track, 0.01)              # planted where the source ankle is within 1 cm of its lowest
    var path = contact_path(src_track, ankle_track(dst, out, left[2]), on, root_scale(src, dst))
    _ = plant_feet(dst, out, left, on, path)        # IK puts the ankle on the path on the planted frames

Rotations go through the rest pose: a mapped target joint gets world rotation `R_src(t) * R_src_rest^-1 * R_dst_rest`.
The two rigs' bones may therefore use different local axes, but the rest postures should match (both T-pose or both
A-pose); any posture difference is carried into every frame. Unmapped target joints keep their rest rotation relative
to their parent. Translations of non-root joints are the target's rest translations (proportions are the target's),
and the root's offset from rest is multiplied by the ratio of the target's leg length to the source's."""
from geometry.quat import Quat
from geometry.vec import Real, Vec3, length
from procedural.anim_graph import Pose, to_world
from procedural.ik_pose import two_bone_pose, to_local


@fieldwise_init
struct Rig(Copyable, Movable):
    """A skeleton: names, parents (each parent before its children) and the rest pose, 10 per joint."""

    var names: List[String]
    var parents: List[Int]
    var rest: List[Float32]

    def joints(self) -> Int:
        return len(self.parents)

    def root(self) -> Optional[Int]:
        for j in range(len(self.parents)):
            if self.parents[j] < 0:
                return j
        return None

    def find(self, canonical: String) -> Optional[Int]:
        """The first joint whose canonical name (`canonical_bone`) is this, or None."""
        for j in range(len(self.names)):
            if canonical_bone(self.names[j]) == canonical:
                return j
        return None


@fieldwise_init
struct BoneMap(Copyable, Movable):
    """dst_of[source joint] = target joint or -1; src_of is the same map the other way."""

    var dst_of: List[Int]
    var src_of: List[Int]

    def set(mut self, src: Int, dst: Int):
        """Map source joint `src` to target joint `dst` (dst -1 unmaps), dropping whatever either was mapped to."""
        var old = self.dst_of[src]
        if old >= 0:
            self.src_of[old] = -1
        if dst >= 0:
            var prev = self.src_of[dst]
            if prev >= 0:
                self.dst_of[prev] = -1
            self.src_of[dst] = src
        self.dst_of[src] = dst

    def mapped(self) -> Int:
        var n = 0
        for d in self.dst_of:
            if d >= 0:
                n += 1
        return n


# ---- names -------------------------------------------------------------------------------------------------------


def _tokens(name: String) -> List[String]:
    """Lower-case runs of letters and digits; anything else separates. `mixamorig:LeftUpLeg` -> mixamorig, leftupleg."""
    var out = List[String]()
    var cur = String()
    for b in name.lower().as_bytes():
        var c = Int(b)
        if (c >= 97 and c <= 122) or (c >= 48 and c <= 57):
            cur += chr(c)
        elif cur.byte_length() > 0:
            out.append(cur)
            cur = String()
    if cur.byte_length() > 0:
        out.append(cur)
    return out^


def _drop_prefix(s: String, p: String) -> String:
    var sb = s.as_bytes()
    var out = String()
    for i in range(p.byte_length(), len(sb)):
        out += chr(Int(sb[i]))
    return out^


def _noise_words() -> List[String]:
    return ["mixamorig", "bip01", "bip001", "def", "org", "mch", "armature", "bone", "jnt", "b", "j", "bn"]


def _key_of(word: String) -> String:
    """Bone word -> canonical part, or "" if unknown. Spine numbering: Unreal counts from spine_01, Mixamo from Spine."""
    if word in ["hips", "pelvis", "hip"]:
        return "hips"
    if word in ["spine", "spine01", "spine0", "abdomen", "belly"]:
        return "spine"
    if word in ["chest", "spine1", "spine02"]:
        return "chest"
    if word in ["upperchest", "spine2", "spine03"]:
        return "upper_chest"
    if word in ["neck", "neck01", "neck1"]:
        return "neck"
    if word == "head":
        return "head"
    if word in ["shoulder", "clavicle", "collar"]:
        return "shoulder"
    if word in ["upperarm", "arm", "uparm"]:
        return "upper_arm"
    if word in ["forearm", "lowerarm", "elbow"]:
        return "lower_arm"
    if word in ["hand", "wrist"]:
        return "hand"
    if word in ["upleg", "thigh", "upperleg"]:
        return "upper_leg"
    if word in ["leg", "calf", "shin", "lowerleg", "knee"]:
        return "lower_leg"
    if word in ["foot", "ankle"]:
        return "foot"
    if word in ["toe", "toes", "toebase", "ball"]:
        return "toe"
    return ""


def canonical_bone(name: String) -> String:
    """A naming-scheme-free name: `hips`, `spine`, `chest`, `upper_chest`, `neck`, `head`, and with a side
    (`.l` / `.r`) `shoulder`, `upper_arm`, `lower_arm`, `hand`, `upper_leg`, `lower_leg`, `foot`, `toe`; "" for a bone
    it does not know. Reads Mixamo (`mixamorig:LeftUpLeg`), Unreal (thigh_l, spine_01), Blender / Rigify
    (`upper_arm.L`, `DEF-thigh.R`) and the starter pack (`upper_leg_l`)."""
    var side = String()
    var word = String()
    var noise = _noise_words()
    for t in _tokens(name):
        if t in noise:
            continue
        if t == "l" or t == "left":
            side = ".l"
            continue
        if t == "r" or t == "right":
            side = ".r"
            continue
        var w = t
        if t.startswith("left"):
            side = ".l"
            w = _drop_prefix(t, "left")
        elif t.startswith("right"):
            side = ".r"
            w = _drop_prefix(t, "right")
        word += w
    var key = _key_of(word)
    if key.byte_length() == 0:
        return ""
    if key in ["hips", "spine", "chest", "upper_chest", "neck", "head"]:
        return key
    if side.byte_length() == 0:
        return ""
    return key + side


def auto_map(src: Rig, dst: Rig) -> BoneMap:
    """Map each source joint to the first target joint with the same non-empty canonical name."""
    var m = BoneMap(List[Int](length=src.joints(), fill=-1), List[Int](length=dst.joints(), fill=-1))
    var dcanon = List[String]()
    for n in dst.names:
        dcanon.append(canonical_bone(n))
    for s in range(src.joints()):
        var c = canonical_bone(src.names[s])
        if c.byte_length() == 0:
            continue
        for d in range(dst.joints()):
            if dcanon[d] == c and m.src_of[d] < 0:
                m.set(s, d)
                break
    return m^


def _index(names: List[String], name: String) -> Optional[Int]:
    for i in range(len(names)):
        if names[i] == name:
            return i
    return None


def apply_map_text(mut m: BoneMap, src: Rig, dst: Rig, text: String) raises:
    """Hand edits, one per line: `source name = target name`, or `source name = -` to unmap; `#` starts a comment."""
    var ln = 0
    for raw in text.split("\n"):
        ln += 1
        var whole = String(raw)
        var hash = whole.find("#").or_else(-1)
        var cut = String(whole[byte=0:hash]) if hash >= 0 else whole
        var line = String(cut.strip())
        if line.byte_length() == 0:
            continue
        var eq = line.find("=").or_else(-1)
        if eq < 0:
            raise Error("bone map line " + String(ln) + ": want `source = target`, got `" + line + "`")
        var a = String(line[byte=0:eq].strip())
        var b = String(line[byte = eq + 1 :].strip())
        guard case .some(s) = _index(src.names, a) else:
            raise Error("bone map line " + String(ln) + ": no source joint `" + a + "`")
        if b == "-":
            m.set(s, -1)
            continue
        guard case .some(d) = _index(dst.names, b) else:
            raise Error("bone map line " + String(ln) + ": no target joint `" + b + "`")
        m.set(s, d)


def map_text(m: BoneMap, src: Rig, dst: Rig) -> String:
    """The map as `apply_map_text` reads it: every source joint, mapped or `-`."""
    var out = String()
    for s in range(src.joints()):
        out += src.names[s] + " = " + (dst.names[m.dst_of[s]] if m.dst_of[s] >= 0 else String("-")) + "\n"
    return out^


# ---- poses -------------------------------------------------------------------------------------------------------


def _r(x: Float32) -> Real:
    return Real(Float64(x))


def local_pose(v: List[Float32], frame: Int, joints: Int) -> Pose:
    """Frame `frame` of a 10-per-joint list as a local Pose (scale is dropped)."""
    var p = Pose(joints)
    for j in range(joints):
        var o = (frame * joints + j) * 10
        p.set(j, Vec3(_r(v[o]), _r(v[o + 1]), _r(v[o + 2]), 0), Quat(_r(v[o + 3]), _r(v[o + 4]), _r(v[o + 5]), _r(v[o + 6])))
    return p^


def world_pose(rig: Rig, clip: List[Float32], frame: Int) -> Pose:
    return to_world(local_pose(clip, frame, rig.joints()), rig.parents)


def rest_world(rig: Rig) -> Pose:
    return world_pose(rig, rig.rest, 0)


def leg_chain(rig: Rig, side: String) -> Optional[List[Int]]:
    """(upper leg, lower leg, foot) of one side (`l` or `r`) by canonical name; None when one of them is missing."""
    var out = List[Int]()
    for bone in ["upper_leg.", "lower_leg.", "foot."]:
        guard case .some(j) = rig.find(bone + side) else:
            return None
        out.append(j)
    return out^


def leg_length(rig: Rig) -> Real:
    """Hip to knee plus knee to ankle on the left leg at rest, else the right; 0 when neither chain is complete."""
    var w = rest_world(rig)
    for side in ["l", "r"]:
        if case .some(c) = leg_chain(rig, side):
            return length(w.p(c[1]) - w.p(c[0])) + length(w.p(c[2]) - w.p(c[1]))
    return 0


def root_scale(src: Rig, dst: Rig) -> Real:
    """Leg length ratio target / source; the root's rest-height ratio when a rig has no complete leg; else 1."""
    var a = leg_length(src)
    var b = leg_length(dst)
    if a > 1e-9 and b > 1e-9:
        return b / a
    guard case .some(sr) = src.root() else:
        return 1
    guard case .some(dr) = dst.root() else:
        return 1
    var ha = rest_world(src).p(sr)[1]
    var hb = rest_world(dst).p(dr)[1]
    if ha > 1e-9 and hb > 1e-9:
        return hb / ha
    return 1


def retarget(src: Rig, dst: Rig, m: BoneMap, clip: List[Float32]) raises -> List[Float32]:
    """The clip on the target rig, 10 numbers per target joint per frame (see the module docstring)."""
    var sj = src.joints()
    var dj = dst.joints()
    if len(clip) % (10 * sj) != 0:
        raise Error("retarget: clip length " + String(len(clip)) + " is not a whole number of frames of " + String(sj) + " joints")
    guard case .some(sr) = src.root() else:
        raise Error("retarget: the source rig has no root (every joint has a parent)")
    guard case .some(dr) = dst.root() else:
        raise Error("retarget: the target rig has no root (every joint has a parent)")
    if m.dst_of[sr] != dr:
        raise Error("retarget: the source root `" + src.names[sr] + "` must map to the target root `" + dst.names[dr] + "`")
    var frames = len(clip) // (10 * sj)
    var srest = rest_world(src)
    var drest = rest_world(dst)
    var k = root_scale(src, dst)
    var out = List[Float32](capacity=frames * dj * 10)
    for f in range(frames):
        var sw = world_pose(src, clip, f)
        var dq = List[Quat]()
        for j in range(dj):
            var p = dst.parents[j]
            var restl = Quat(_r(dst.rest[10 * j + 3]), _r(dst.rest[10 * j + 4]), _r(dst.rest[10 * j + 5]), _r(dst.rest[10 * j + 6]))
            var a = m.src_of[j]
            var q: Quat
            if a >= 0:
                q = (sw.q(a) * srest.q(a).conjugate() * drest.q(j)).normalized()
            elif p >= 0:
                q = (dq[p] * restl).normalized()
            else:
                q = restl
            dq.append(q)
            var lq = (dq[p].conjugate() * q).normalized() if p >= 0 else q
            var o = 10 * j
            if j == dr:
                var so = (f * sj + sr) * 10
                for c in range(3):
                    out.append(dst.rest[o + c] + Float32(Float64(k)) * (clip[so + c] - src.rest[10 * sr + c]))
            else:
                for c in range(3):
                    out.append(dst.rest[o + c])
            out.append(Float32(Float64(lq.x)))
            out.append(Float32(Float64(lq.y)))
            out.append(Float32(Float64(lq.z)))
            out.append(Float32(Float64(lq.w)))
            for c in range(7, 10):
                out.append(dst.rest[o + c])
    return out^


# ---- foot contacts -----------------------------------------------------------------------------------------------


def ankle_track(rig: Rig, clip: List[Float32], ankle: Int) -> List[Vec3]:
    """The ankle joint's world position at every frame."""
    var n = len(clip) // (10 * rig.joints())
    var out = List[Vec3]()
    for f in range(n):
        out.append(world_pose(rig, clip, f).p(ankle))
    return out^


def contacts(track: List[Vec3], tol: Real) -> List[Bool]:
    """Frames where the ankle is within `tol` of its lowest height over the clip: the planted frames."""
    var lo = Real(1e30)
    for p in track:
        lo = min(lo, p[1])
    var out = List[Bool]()
    for p in track:
        out.append(p[1] <= lo + tol)
    return out^


def contact_path(src_track: List[Vec3], dst_track: List[Vec3], on: List[Bool], k: Real) -> List[Vec3]:
    """Where the target's ankle should be on each frame: on a planted run starting at frame s, the target's own ankle at
    s plus `k` times the source ankle's movement since s (k = `root_scale`); off a run, the target's ankle as it is.
    For a clip with root motion the source's planted ankle hardly moves, so the target's stays put; for an in-place
    clip it slides back at the walking speed, and the target's slides at that speed times k, matching its root."""
    var out = List[Vec3]()
    var start = -1
    for f in range(len(dst_track)):
        if not on[f]:
            start = -1
            out.append(dst_track[f])
            continue
        if start < 0:
            start = f
        out.append(dst_track[start] + (src_track[f] - src_track[start]) * k)
    return out^


def contact_drift(track: List[Vec3], path: List[Vec3], on: List[Bool]) -> Real:
    """The largest distance between the ankle and its `contact_path` over the planted frames: how far the foot slides."""
    var worst = Real(0)
    for f in range(len(track)):
        if on[f]:
            worst = max(worst, length(track[f] - path[f]))
    return worst


def plant_feet(rig: Rig, mut clip: List[Float32], leg: List[Int], on: List[Bool], path: List[Vec3]) raises -> Int:
    """Move the ankle of `leg` (upper leg, lower leg, foot) onto `path` (`contact_path`) on its planted frames, with
    two-bone IK on the hip and knee; the foot keeps its world rotation. Returns the frames changed."""
    var j = rig.joints()
    if len(leg) != 3 or leg[0] < 0 or leg[1] < 0 or leg[2] < 0:
        raise Error("plant_feet: the leg chain needs three joints")
    var changed = 0
    for f in range(len(on)):
        if not on[f]:
            continue
        var target = path[f]
        var w = world_pose(rig, clip, f)
        var foot_q = w.q(leg[2])
        var hip = w.p(leg[0])
        var knee = w.p(leg[1])
        var ankle = w.p(leg[2])
        var pole = knee + (knee - (hip + ankle) * Real(0.5))
        _ = two_bone_pose(w, rig.parents, leg[0], leg[1], leg[2], target, pole)
        var l = to_local(w, rig.parents)
        for b in range(2):
            var q = l.q(leg[b])
            var o = (f * j + leg[b]) * 10
            clip[o + 3] = Float32(Float64(q.x))
            clip[o + 4] = Float32(Float64(q.y))
            clip[o + 5] = Float32(Float64(q.z))
            clip[o + 6] = Float32(Float64(q.w))
        var fq = (w.q(leg[1]).conjugate() * foot_q).normalized()
        var o = (f * j + leg[2]) * 10
        clip[o + 3] = Float32(Float64(fq.x))
        clip[o + 4] = Float32(Float64(fq.y))
        clip[o + 5] = Float32(Float64(fq.z))
        clip[o + 6] = Float32(Float64(fq.w))
        changed += 1
    return changed
