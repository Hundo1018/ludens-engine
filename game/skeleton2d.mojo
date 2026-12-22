"""2D skeletal animation (#218): bones, slots with image or mesh attachments, keyed animations, crossfades, and the
sprites and skinned meshes a pose turns into. Read from `.lskel` (layout in scripts/assets/lskel.py), written by
`scripts/assets/convert_dragonbones.py` from DragonBones JSON and `scripts/assets/convert_spine.py` from Spine JSON.

Data (`SkeletonData`): bones in parent-first order, each with a setup transform relative to its parent (x, y in world
units with y up, rotation in radians counter-clockwise, scale x / y); slots (draw order back to front), each on a bone
with a setup attachment and colour; attachments (an atlas frame by name, placed relative to the slot's bone with the
image centre at x, y), or meshes (`Mesh2D`, from `.lskel` v2: vertices bound to one or more bones with weights, texture
coordinates across the attachment's frame, triangles); animations made of timelines. A timeline changes one bone's translation (added to the setup),
rotation (added) or scale (multiplied), one slot's attachment (stepped) or colour (multiplied), or (`.lskel` v3) one
mesh attachment's deform: an x, y offset per influence, in that influence's bone space, kept in `Timeline2D.deform` and
sampled into `Pose2D.deform` (mesh m's offsets at `SkeletonData.deform_at[m]`). Keys carry a time
in milliseconds and a curve to the next key: linear, stepped, or a cubic Bezier from (0, 0) to (1, 1) as DragonBones
writes it (`curve: [x1, y1, x2, y2]`).

Pose (`Pose2D`): the local transform of every bone and the attachment and colour of every slot. `setup_pose`,
`sample(data, anim, t_ms, pose)`, `blend(a, b, w)` (angles the short way, attachments switch at w = 1/2).
`world(data, pose, root)` composes parents first. Scale is inherited per axis, without skew: a child of a bone with
non-uniform scale is not sheared (DragonBones and Spine shear it); for characters that scale uniformly the results
match.

Playing (`SkelPlayer`): fixed ticks, time from integers (ticks * 1000 / tick_hz ms), loops or a count of plays,
`play(anim, fade_ticks)` crossfades from the current animation over that many ticks.

Drawing: `push_sprites(data, world, slot_state, ...)` appends one `Sprite` per visible slot with an image attachment;
`push_skeleton(..., sprites, meshes)` does the same and also skins mesh attachments into `SpriteMeshes` (each vertex
is the weighted sum of its bones' world transforms applied to its bone-space position plus the pose's deform offset,
linear blend skinning; `skin` without deform, `skin_pose` with it), with
a sprite per mesh at the root so it keeps its place in the draw order. The parts of one skeleton
share `sort_y` (the root's y) and take ids `id_base + slot`, so in a y-sorted layer the skeleton sorts as one object
and its parts keep slot order (keep `id_base` of two skeletons at least the slot count apart). Flipping the root on x
mirrors positions, negates angles and flips every part's image.

Determinism: sin and cos come from ludens-core geometry/trig.mojo (no libm), the Bezier is solved by 30 bisection
steps, everything else is + - * /; the same calls give the same sprites on native and wasm64
(`pixi run -e wasm sprites-same`)."""
from std.memory import bitcast

from geometry.trig import cos as tcos, sin as tsin
from game.sprite_atlas import SpriteAtlas
from game.sprites import Blend, Sprite, SpriteMeshes

comptime LSKEL_VERSION = 1
comptime LSKEL_VERSION_MESH = 2
comptime LSKEL_VERSION_DEFORM = 3
comptime TL_TRANSLATE = 0
comptime TL_ROTATE = 1
comptime TL_SCALE = 2
comptime TL_ATTACHMENT = 3
comptime TL_COLOR = 4
comptime TL_DEFORM = 5
comptime CURVE_LINEAR = 0
comptime CURVE_STEP = 1
comptime CURVE_BEZIER = 2
comptime _PI = 3.141592653589793


@fieldwise_init
struct Bone2D(Copyable, Movable):
    var name: String
    var parent: Int  # -1: the root
    var x: Float64
    var y: Float64
    var rot: Float64
    var sx: Float64
    var sy: Float64


@fieldwise_init
struct Slot2D(Copyable, Movable):
    var name: String
    var bone: Int
    var attachment: Int  # setup attachment index, -1: empty
    var r: Float32
    var g: Float32
    var b: Float32
    var a: Float32
    var blend: Blend


@fieldwise_init
struct Attachment2D(Copyable, Movable):
    var name: String  # the atlas frame
    var slot: Int
    var x: Float64  # image centre in the bone's space
    var y: Float64
    var rot: Float64
    var sx: Float64
    var sy: Float64
    var frame: Int  # atlas frame index after `bind`; -1 before
    var mesh: Int  # index into SkeletonData.meshes; -1: an image placed by x, y, rot, sx, sy


struct Mesh2D(Copyable, Movable):
    """A mesh attachment: vertex k has influences start[k] ..< start[k + 1] (bone, x, y in that bone's space,
    weight), texture coordinates u[k], v[k] across the frame (0..1, v down); `tris` lists vertices, three per
    triangle."""

    var attachment: Int
    var start: List[Int]
    var bone: List[Int]
    var x: List[Float64]
    var y: List[Float64]
    var w: List[Float64]
    var u: List[Float32]
    var v: List[Float32]
    var tris: List[Int]

    def __init__(out self, attachment: Int):
        self.attachment = attachment
        self.start = [0]
        self.bone = List[Int]()
        self.x = List[Float64]()
        self.y = List[Float64]()
        self.w = List[Float64]()
        self.u = List[Float32]()
        self.v = List[Float32]()
        self.tris = List[Int]()

    def vertex_count(self) -> Int:
        return len(self.start) - 1

    def add_influence(mut self, bone: Int, x: Float64, y: Float64, w: Float64):
        """To the vertex being built (ended by `end_vertex`)."""
        self.bone.append(bone)
        self.x.append(x)
        self.y.append(y)
        self.w.append(w)

    def end_vertex(mut self, u: Float32, v: Float32):
        self.start.append(len(self.bone))
        self.u.append(u)
        self.v.append(v)


@fieldwise_init
struct Key2D(Copyable, ImplicitlyCopyable, Movable):
    var time: Int  # ms
    var curve: Int
    var c0: Float32  # Bezier x1, y1, x2, y2
    var c1: Float32
    var c2: Float32
    var c3: Float32
    var v0: Float64  # translate x / rotation / scale x / attachment / r
    var v1: Float64  # translate y / - / scale y / - / g
    var v2: Float64  # b
    var v3: Float64  # a


struct Timeline2D(Copyable, Movable):
    """`target` is a bone (translate, rotate, scale), a slot (attachment, colour) or a mesh attachment (deform).
    A deform timeline keeps 2 offsets (x, y) per influence of its mesh for every key in `deform`, key after key."""

    var kind: Int
    var target: Int
    var keys: List[Key2D]
    var deform: List[Float64]

    def __init__(out self, kind: Int, target: Int, var keys: List[Key2D], var deform: List[Float64] = List[Float64]()):
        self.kind = kind
        self.target = target
        self.keys = keys^
        self.deform = deform^


@fieldwise_init
struct SkelAnim(Copyable, Movable):
    var name: String
    var duration: Int  # ms
    var plays: Int  # 0: loop forever
    var timelines: List[Timeline2D]


struct SkeletonData(Copyable, Movable):
    var name: String
    var bones: List[Bone2D]
    var slots: List[Slot2D]
    var attachments: List[Attachment2D]
    var anims: List[SkelAnim]
    var meshes: List[Mesh2D]
    var deform_at: List[Int]  # mesh m's deform offsets are Pose2D.deform[deform_at[m] ..< deform_at[m + 1]]
    var atlas: Int  # the atlas index the sprites use (SpriteBatch.build's list)

    def __init__(out self, var name: String):
        self.name = name^
        self.bones = List[Bone2D]()
        self.slots = List[Slot2D]()
        self.attachments = List[Attachment2D]()
        self.anims = List[SkelAnim]()
        self.meshes = List[Mesh2D]()
        self.deform_at = [0]
        self.atlas = 0

    def add_mesh(mut self, var m: Mesh2D) raises:
        """Make attachment m.attachment draw as this mesh. Raises on an index out of range."""
        if m.attachment < 0 or m.attachment >= len(self.attachments):
            raise Error("skeleton: mesh names attachment " + String(m.attachment))
        if len(m.tris) % 3 != 0:
            raise Error("skeleton: mesh of '" + self.attachments[m.attachment].name + "' has a partial triangle")
        for i in m.tris:
            if i < 0 or i >= m.vertex_count():
                raise Error("skeleton: mesh of '" + self.attachments[m.attachment].name + "' names vertex " + String(i))
        for b in m.bone:
            if b < 0 or b >= len(self.bones):
                raise Error("skeleton: mesh of '" + self.attachments[m.attachment].name + "' names bone " + String(b))
        self.attachments[m.attachment].mesh = len(self.meshes)
        self.deform_at.append(self.deform_at[len(self.deform_at) - 1] + 2 * len(m.bone))
        self.meshes.append(m^)

    def add_deform(mut self, anim: Int, attachment: Int, var keys: List[Key2D], var offsets: List[Float64]) raises:
        """A deform timeline on mesh attachment `attachment`: `offsets` holds 2 per influence of the mesh per key.
        Raises when the attachment is not a mesh or the count is wrong."""
        if attachment < 0 or attachment >= len(self.attachments) or self.attachments[attachment].mesh < 0:
            raise Error("skeleton: deform on attachment " + String(attachment) + ", which is not a mesh")
        var mi = self.attachments[attachment].mesh
        var n = self.deform_at[mi + 1] - self.deform_at[mi]
        if len(offsets) != n * len(keys):
            raise Error("skeleton: deform of '" + self.attachments[attachment].name + "' has " + String(len(offsets))
                        + " offsets, want " + String(n) + " per key for " + String(len(keys)) + " keys")
        self.anims[anim].timelines.append(Timeline2D(TL_DEFORM, attachment, keys^, offsets^))

    def bone_index(self, name: String) raises -> Int:
        for i in range(len(self.bones)):
            if self.bones[i].name == name:
                return i
        raise Error("skeleton: no bone named '" + name + "'")

    def slot_index(self, name: String) raises -> Int:
        for i in range(len(self.slots)):
            if self.slots[i].name == name:
                return i
        raise Error("skeleton: no slot named '" + name + "'")

    def anim_index(self, name: String) raises -> Int:
        for i in range(len(self.anims)):
            if self.anims[i].name == name:
                return i
        raise Error("skeleton: no animation named '" + name + "'")

    def bind(mut self, atlas: SpriteAtlas, atlas_index: Int) raises:
        """Resolve every attachment's frame by name in `atlas`; raises naming the first one missing."""
        self.atlas = atlas_index
        for i in range(len(self.attachments)):
            self.attachments[i].frame = atlas.frame_index(self.attachments[i].name)


struct Pose2D(Copyable, Movable):
    var x: List[Float64]
    var y: List[Float64]
    var rot: List[Float64]
    var sx: List[Float64]
    var sy: List[Float64]
    var attachment: List[Int]
    var r: List[Float32]
    var g: List[Float32]
    var b: List[Float32]
    var a: List[Float32]
    var deform: List[Float64]  # per mesh influence: x, y offset in that bone's space (SkeletonData.deform_at)

    def __init__(out self):
        self.x = List[Float64]()
        self.y = List[Float64]()
        self.rot = List[Float64]()
        self.sx = List[Float64]()
        self.sy = List[Float64]()
        self.attachment = List[Int]()
        self.r = List[Float32]()
        self.g = List[Float32]()
        self.b = List[Float32]()
        self.a = List[Float32]()
        self.deform = List[Float64]()


def setup_pose(data: SkeletonData) -> Pose2D:
    var p = Pose2D()
    for i in range(len(data.bones)):
        ref bo = data.bones[i]
        p.x.append(bo.x)
        p.y.append(bo.y)
        p.rot.append(bo.rot)
        p.sx.append(bo.sx)
        p.sy.append(bo.sy)
    for i in range(len(data.slots)):
        ref s = data.slots[i]
        p.attachment.append(s.attachment)
        p.r.append(s.r)
        p.g.append(s.g)
        p.b.append(s.b)
        p.a.append(s.a)
    p.deform = List[Float64](length=data.deform_at[len(data.deform_at) - 1], fill=0.0)
    return p^


def reset_pose(data: SkeletonData, mut p: Pose2D):
    """`p` back to the setup pose without allocating (same skeleton)."""
    for i in range(len(data.bones)):
        ref bo = data.bones[i]
        p.x[i] = bo.x
        p.y[i] = bo.y
        p.rot[i] = bo.rot
        p.sx[i] = bo.sx
        p.sy[i] = bo.sy
    for i in range(len(data.slots)):
        ref s = data.slots[i]
        p.attachment[i] = s.attachment
        p.r[i] = s.r
        p.g[i] = s.g
        p.b[i] = s.b
        p.a[i] = s.a
    var nd = data.deform_at[len(data.deform_at) - 1]
    if len(p.deform) != nd:
        p.deform = List[Float64](length=nd, fill=0.0)
    else:
        for i in range(nd):
            p.deform[i] = 0.0


def bezier_ease(u: Float64, x1: Float64, y1: Float64, x2: Float64, y2: Float64) -> Float64:
    """y at x = u on the cubic Bezier (0, 0), (x1, y1), (x2, y2), (1, 1); x1, x2 in [0, 1]. 30 bisection steps on t
    (x(t) is monotone for those control points): |x(t) - u| < 1e-9."""
    var lo = 0.0
    var hi = 1.0
    var t = u
    for _ in range(30):
        t = (lo + hi) * 0.5
        var s = 1.0 - t
        var x = 3.0 * s * s * t * x1 + 3.0 * s * t * t * x2 + t * t * t
        if x < u:
            lo = t
        else:
            hi = t
    t = (lo + hi) * 0.5
    var s = 1.0 - t
    return 3.0 * s * s * t * y1 + 3.0 * s * t * t * y2 + t * t * t


def _frac(k0: Key2D, k1: Key2D, t: Float64) -> Float64:
    if k0.curve == CURVE_STEP or k1.time <= k0.time:
        return 0.0
    var u = (t - Float64(k0.time)) / Float64(k1.time - k0.time)
    if k0.curve == CURVE_BEZIER:
        return bezier_ease(u, Float64(k0.c0), Float64(k0.c1), Float64(k0.c2), Float64(k0.c3))
    return u


def _find(keys: List[Key2D], t: Float64) -> Int:
    """The last key at or before t (0 when t is before the first)."""
    var lo = 0
    var hi = len(keys) - 1
    while lo < hi:
        var mid = (lo + hi + 1) // 2
        if Float64(keys[mid].time) <= t:
            lo = mid
        else:
            hi = mid - 1
    return lo


def sample(data: SkeletonData, anim: Int, t_ms: Float64, mut p: Pose2D):
    """The pose of `anim` at `t_ms` (0 .. duration) into `p`, starting from the setup pose."""
    reset_pose(data, p)
    ref an = data.anims[anim]
    for ti in range(len(an.timelines)):
        ref tl = an.timelines[ti]
        if len(tl.keys) == 0:
            continue
        var k = _find(tl.keys, t_ms)
        var k0 = tl.keys[k]
        var f = 0.0
        var k1 = k0
        if k + 1 < len(tl.keys) and t_ms >= Float64(k0.time):
            k1 = tl.keys[k + 1]
            f = _frac(k0, k1, t_ms)
        var v0 = k0.v0 + (k1.v0 - k0.v0) * f
        var v1 = k0.v1 + (k1.v1 - k0.v1) * f
        var i = tl.target
        if tl.kind == TL_DEFORM:
            var mi = data.attachments[i].mesh
            var base = data.deform_at[mi]
            var n = data.deform_at[mi + 1] - base
            var o0 = k * n
            var o1 = o0 + n if f > 0.0 else o0
            for j in range(n):
                var d0 = tl.deform[o0 + j]
                p.deform[base + j] = d0 + (tl.deform[o1 + j] - d0) * f
        elif tl.kind == TL_TRANSLATE:
            p.x[i] += v0
            p.y[i] += v1
        elif tl.kind == TL_ROTATE:
            p.rot[i] += v0
        elif tl.kind == TL_SCALE:
            p.sx[i] *= v0
            p.sy[i] *= v1
        elif tl.kind == TL_ATTACHMENT:
            p.attachment[i] = Int(k0.v0)
        elif tl.kind == TL_COLOR:
            p.r[i] *= Float32(v0)
            p.g[i] *= Float32(v1)
            p.b[i] *= Float32(k0.v2 + (k1.v2 - k0.v2) * f)
            p.a[i] *= Float32(k0.v3 + (k1.v3 - k0.v3) * f)


def _wrap(a: Float64) -> Float64:
    var r = a
    while r > _PI:
        r -= 2.0 * _PI
    while r <= -_PI:
        r += 2.0 * _PI
    return r


def blend(a: Pose2D, b: Pose2D, w: Float64, mut out: Pose2D):
    """(1 - w) a + w b into `out` (same skeleton); rotations the short way, attachments from b once w >= 1/2."""
    for i in range(len(a.x)):
        out.x[i] = a.x[i] + (b.x[i] - a.x[i]) * w
        out.y[i] = a.y[i] + (b.y[i] - a.y[i]) * w
        out.rot[i] = a.rot[i] + _wrap(b.rot[i] - a.rot[i]) * w
        out.sx[i] = a.sx[i] + (b.sx[i] - a.sx[i]) * w
        out.sy[i] = a.sy[i] + (b.sy[i] - a.sy[i]) * w
    var wf = Float32(w)
    for i in range(len(a.attachment)):
        out.attachment[i] = b.attachment[i] if w >= 0.5 else a.attachment[i]
        out.r[i] = a.r[i] + (b.r[i] - a.r[i]) * wf
        out.g[i] = a.g[i] + (b.g[i] - a.g[i]) * wf
        out.b[i] = a.b[i] + (b.b[i] - a.b[i]) * wf
        out.a[i] = a.a[i] + (b.a[i] - a.a[i]) * wf
    for i in range(len(a.deform)):
        out.deform[i] = a.deform[i] + (b.deform[i] - a.deform[i]) * w


@fieldwise_init
struct Root2D(Copyable, ImplicitlyCopyable, Movable):
    """Where the skeleton stands: world position, uniform scale, mirrored on x."""

    var x: Float64
    var y: Float64
    var scale: Float64
    var flip_x: Bool


struct World2D(Copyable, Movable):
    """Every bone in world space (after the root): position, rotation, scale per axis."""

    var x: List[Float64]
    var y: List[Float64]
    var rot: List[Float64]
    var sx: List[Float64]
    var sy: List[Float64]
    var flip: Bool

    def __init__(out self):
        self.x = List[Float64]()
        self.y = List[Float64]()
        self.rot = List[Float64]()
        self.sx = List[Float64]()
        self.sy = List[Float64]()
        self.flip = False


def _sincos(a: Float64) -> Tuple[Float64, Float64]:
    var f = Float32(a)
    return (Float64(tsin(f)), Float64(tcos(f)))


def world(data: SkeletonData, p: Pose2D, root: Root2D, mut w: World2D):
    """Compose the pose's local transforms parents first into `w` (bones are stored parent-first)."""
    var n = len(data.bones)
    if len(w.x) != n:
        w.x = List[Float64](length=n, fill=0.0)
        w.y = List[Float64](length=n, fill=0.0)
        w.rot = List[Float64](length=n, fill=0.0)
        w.sx = List[Float64](length=n, fill=0.0)
        w.sy = List[Float64](length=n, fill=0.0)
    w.flip = root.flip_x
    for i in range(n):
        var par = data.bones[i].parent
        var px = 0.0
        var py = 0.0
        var pr = 0.0
        var psx = root.scale
        var psy = root.scale
        if par >= 0:
            px = w.x[par]
            py = w.y[par]
            pr = w.rot[par]
            psx = w.sx[par]
            psy = w.sy[par]
        var sc = _sincos(pr)
        var lx = psx * p.x[i]
        var ly = psy * p.y[i]
        w.x[i] = px + sc[1] * lx - sc[0] * ly
        w.y[i] = py + sc[0] * lx + sc[1] * ly
        w.rot[i] = pr + p.rot[i]
        w.sx[i] = psx * p.sx[i]
        w.sy[i] = psy * p.sy[i]


def _push_region(data: SkeletonData, atlas: SpriteAtlas, p: Pose2D, w: World2D, root: Root2D, ppu: Float64, layer: Int,
                 order: Int, id_base: Int, s: Int, ai: Int, mut sprites: List[Sprite]) -> Bool:
    var sgn = -1.0 if root.flip_x else 1.0
    ref at = data.attachments[ai]
    if at.mesh >= 0:
        return False
    var bone = data.slots[s].bone
    var fr = atlas.frames[at.frame]
    # the frame's pivot, relative to the image centre, y up, in world units, in the attachment's space
    var qx = (Float64(fr.pivot_x) - Float64(fr.w) * 0.5) / ppu * at.sx
    var qy = (Float64(fr.h) * 0.5 - Float64(fr.pivot_y)) / ppu * at.sy
    var ac = _sincos(at.rot)
    var bx = at.x + ac[1] * qx - ac[0] * qy  # in the bone's space
    var by = at.y + ac[0] * qx + ac[1] * qy
    var bsc = _sincos(w.rot[bone])
    var lx = w.sx[bone] * bx
    var ly = w.sy[bone] * by
    var wx = w.x[bone] + bsc[1] * lx - bsc[0] * ly
    var wy = w.y[bone] + bsc[0] * lx + bsc[1] * ly
    var sp = Sprite(id_base + s, root.x + sgn * wx, root.y + wy, layer, data.atlas, at.frame, order)
    sp.scale_x = w.sx[bone] * at.sx
    sp.scale_y = w.sy[bone] * at.sy
    sp.angle = sgn * (w.rot[bone] + at.rot)
    sp.flip_x = root.flip_x
    sp.r = p.r[s]
    sp.g = p.g[s]
    sp.b = p.b[s]
    sp.a = p.a[s]
    sp.blend = data.slots[s].blend
    sp.use_sort_y = True
    sp.sort_y = root.y
    sprites.append(sp)
    return True


def push_sprites(data: SkeletonData, atlas: SpriteAtlas, p: Pose2D, w: World2D, root: Root2D, ppu: Float64, layer: Int,
                 order: Int, id_base: Int, mut sprites: List[Sprite]) -> Int:
    """Append one sprite per slot with an image attachment, in slot order; returns how many. Positions are the atlas
    frame's pivot carried through attachment, bone and root. Mesh attachments are skipped (`push_skeleton` draws
    them)."""
    var added = 0
    for s in range(len(data.slots)):
        var ai = p.attachment[s]
        if ai < 0 or ai >= len(data.attachments) or p.a[s] <= 0.0:
            continue
        if _push_region(data, atlas, p, w, root, ppu, layer, order, id_base, s, ai, sprites):
            added += 1
    return added


def skin(data: SkeletonData, m: Mesh2D, w: World2D, root: Root2D, mut xs: List[Float64], mut ys: List[Float64]):
    """The mesh's vertices in world space (after the root, mirrored when it flips): each the sum over its influences of
    weight x (bone world transform applied to the influence's x, y). No deform (`skin_pose` adds the pose's)."""
    _skin(m, w, root, xs, ys, List[Float64](), -1)


def skin_pose(data: SkeletonData, mesh: Int, p: Pose2D, w: World2D, root: Root2D, mut xs: List[Float64],
              mut ys: List[Float64]):
    """`skin` of mesh `mesh` with the pose's deform offsets added to each influence's x, y before the bone
    transform."""
    _skin(data.meshes[mesh], w, root, xs, ys, p.deform, data.deform_at[mesh])


def _skin(m: Mesh2D, w: World2D, root: Root2D, mut xs: List[Float64], mut ys: List[Float64], deform: List[Float64],
          base: Int):
    var n = m.vertex_count()
    xs.clear()
    ys.clear()
    var sgn = -1.0 if root.flip_x else 1.0
    for k in range(n):
        var ax = 0.0
        var ay = 0.0
        for i in range(m.start[k], m.start[k + 1]):
            var b = m.bone[i]
            var sc = _sincos(w.rot[b])
            var mx = m.x[i]
            var my = m.y[i]
            if base >= 0:
                mx += deform[base + 2 * i]
                my += deform[base + 2 * i + 1]
            var lx = w.sx[b] * mx
            var ly = w.sy[b] * my
            ax += m.w[i] * (w.x[b] + sc[1] * lx - sc[0] * ly)
            ay += m.w[i] * (w.y[b] + sc[0] * lx + sc[1] * ly)
        xs.append(root.x + sgn * ax)
        ys.append(root.y + ay)


def push_skeleton(data: SkeletonData, atlas: SpriteAtlas, p: Pose2D, w: World2D, root: Root2D, ppu: Float64,
                  layer: Int, order: Int, id_base: Int, mut sprites: List[Sprite], mut meshes: SpriteMeshes) -> Int:
    """`push_sprites` for every slot, mesh attachments included: a mesh slot appends its triangles to `meshes` and a
    sprite (`mesh` set, x, y at the root) in its slot's place. Returns how many sprites were added."""
    var added = 0
    var xs = List[Float64]()
    var ys = List[Float64]()
    var iw = 1.0 / Float64(atlas.width)
    var ih = 1.0 / Float64(atlas.height)
    for s in range(len(data.slots)):
        var ai = p.attachment[s]
        if ai < 0 or ai >= len(data.attachments) or p.a[s] <= 0.0:
            continue
        ref at = data.attachments[ai]
        if at.mesh < 0:
            if _push_region(data, atlas, p, w, root, ppu, layer, order, id_base, s, ai, sprites):
                added += 1
            continue
        ref m = data.meshes[at.mesh]
        skin_pose(data, at.mesh, p, w, root, xs, ys)
        var fr = atlas.frames[at.frame]
        var mi = meshes.begin()
        for t in m.tris:
            var u = Float32((Float64(fr.x) + Float64(m.u[t]) * Float64(fr.w)) * iw)
            var v = Float32((Float64(fr.y) + Float64(m.v[t]) * Float64(fr.h)) * ih)
            meshes.add(xs[t], ys[t], u, v)
        var sp = Sprite(id_base + s, root.x, root.y, layer, data.atlas, at.frame, order)
        sp.mesh = mi
        sp.r = p.r[s]
        sp.g = p.g[s]
        sp.b = p.b[s]
        sp.a = p.a[s]
        sp.blend = data.slots[s].blend
        sp.use_sort_y = True
        sp.sort_y = root.y
        sprites.append(sp)
        added += 1
    return added


struct SkelPlayer(Copyable, Movable):
    """Plays animations of one skeleton in fixed ticks, with a crossfade when the animation changes."""

    var tick_hz: Int
    var anim: Int
    var ticks: Int
    var prev_anim: Int  # -1: no fade
    var prev_ticks: Int
    var fade: Int  # fade length in ticks
    var fade_at: Int  # ticks into the fade

    def __init__(out self, anim: Int, tick_hz: Int = 60):
        self.tick_hz = max(tick_hz, 1)
        self.anim = anim
        self.ticks = 0
        self.prev_anim = -1
        self.prev_ticks = 0
        self.fade = 0
        self.fade_at = 0

    def play(mut self, anim: Int, fade_ticks: Int = 0):
        """Switch to `anim` from its start; with fade_ticks > 0 the old animation keeps playing underneath and fades out."""
        if fade_ticks > 0:
            self.prev_anim = self.anim
            self.prev_ticks = self.ticks
            self.fade = fade_ticks
            self.fade_at = 0
        else:
            self.prev_anim = -1
        self.anim = anim
        self.ticks = 0

    def tick(mut self):
        self.ticks += 1
        if self.prev_anim >= 0:
            self.prev_ticks += 1
            self.fade_at += 1
            if self.fade_at >= self.fade:
                self.prev_anim = -1

    def time_ms(self, data: SkeletonData, anim: Int, ticks: Int) -> Float64:
        """Where in the animation `ticks` ticks after its start is, in ms: wrapped when it loops, held at the end after
        its last play."""
        ref an = data.anims[anim]
        if an.duration <= 0:
            return 0.0
        var num = ticks * 1000  # time = num / tick_hz ms
        var span = an.duration * self.tick_hz
        if an.plays > 0 and num >= span * an.plays:
            return Float64(an.duration)
        return Float64(num % span) / Float64(self.tick_hz)

    def done(self, data: SkeletonData) -> Bool:
        ref an = data.anims[self.anim]
        return an.plays > 0 and self.ticks * 1000 >= an.duration * self.tick_hz * an.plays

    def pose(self, data: SkeletonData, mut out: Pose2D, mut scratch_a: Pose2D, mut scratch_b: Pose2D):
        """The pose now into `out` (scratch poses are reused buffers of the same skeleton)."""
        if self.prev_anim < 0:
            sample(data, self.anim, self.time_ms(data, self.anim, self.ticks), out)
            return
        sample(data, self.prev_anim, self.time_ms(data, self.prev_anim, self.prev_ticks), scratch_a)
        sample(data, self.anim, self.time_ms(data, self.anim, self.ticks), scratch_b)
        blend(scratch_a, scratch_b, Float64(self.fade_at) / Float64(self.fade), out)


# --- .lskel v1 / v2 / v3 reader -------------------------------------------------------------------------------------------------


struct _Reader:
    var pos: Int

    def __init__(out self):
        self.pos = 0

    def need(self, b: List[UInt8], n: Int) raises:
        if self.pos + n > len(b):
            raise Error("lskel: read past the end at byte " + String(self.pos))

    def u8(mut self, b: List[UInt8]) raises -> Int:
        self.need(b, 1)
        self.pos += 1
        return Int(b[self.pos - 1])

    def u32(mut self, b: List[UInt8]) raises -> Int:
        self.need(b, 4)
        var o = self.pos
        self.pos += 4
        return Int(UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24))

    def i32(mut self, b: List[UInt8]) raises -> Int:
        var u = self.u32(b)
        return u - 4294967296 if u >= 2147483648 else u

    def u64(mut self, b: List[UInt8]) raises -> UInt64:
        self.need(b, 8)
        var v = UInt64(0)
        for i in range(8):
            v |= UInt64(b[self.pos + i]) << UInt64(8 * i)
        self.pos += 8
        return v

    def f64(mut self, b: List[UInt8]) raises -> Float64:
        return bitcast[DType.float64](self.u64(b))

    def f32(mut self, b: List[UInt8]) raises -> Float32:
        return bitcast[DType.float32](UInt32(self.u32(b)))

    def name(mut self, b: List[UInt8]) raises -> String:
        var n = self.u32(b)
        self.need(b, n)
        var s = String()
        for i in range(n):
            s += chr(Int(b[self.pos + i]))
        self.pos += n
        return s^


def parse_lskel(b: List[UInt8]) raises -> SkeletonData:
    """The skeleton in a `.lskel` v1, v2 or v3 file (layout in scripts/assets/lskel.py). Raises on a bad magic or
    version, an index out of range, a bone listed before its parent, a deform timeline on an attachment that is not a
    mesh or with the wrong number of offsets, or a truncated file."""
    if len(b) < 8 or b[0] != UInt8(76) or b[1] != UInt8(83) or b[2] != UInt8(75) or b[3] != UInt8(76):
        raise Error("lskel: bad magic (want LSKL)")
    var r = _Reader()
    r.pos = 4
    var ver = r.u32(b)
    if ver != LSKEL_VERSION and ver != LSKEL_VERSION_MESH and ver != LSKEL_VERSION_DEFORM:
        raise Error("lskel: version " + String(ver) + ", this reader knows 1, 2 and 3")
    var d = SkeletonData(r.name(b))
    var nb = r.u32(b)
    for i in range(nb):
        var name = r.name(b)
        var parent = r.i32(b)
        if parent >= i or parent < -1:
            raise Error("lskel: bone '" + name + "' comes before its parent")
        d.bones.append(Bone2D(name^, parent, r.f64(b), r.f64(b), r.f64(b), r.f64(b), r.f64(b)))
    var ns = r.u32(b)
    for _ in range(ns):
        var name = r.name(b)
        var bone = r.u32(b)
        var att = r.i32(b)
        if bone >= nb:
            raise Error("lskel: slot '" + name + "' names bone " + String(bone))
        d.slots.append(Slot2D(name^, bone, att, r.f32(b), r.f32(b), r.f32(b), r.f32(b), Blend.from_code(r.u32(b))))
    var na = r.u32(b)
    for _ in range(na):
        var name = r.name(b)
        var slot = r.u32(b)
        if slot >= ns:
            raise Error("lskel: attachment '" + name + "' names slot " + String(slot))
        d.attachments.append(Attachment2D(name^, slot, r.f64(b), r.f64(b), r.f64(b), r.f64(b), r.f64(b), -1, -1))
    for s in range(ns):
        if d.slots[s].attachment >= na:
            raise Error("lskel: slot '" + d.slots[s].name + "' has attachment " + String(d.slots[s].attachment))
    var nanim = r.u32(b)
    var pending = List[Timeline2D]()  # deform timelines: checked against their meshes, which come later in the file
    var pending_anim = List[Int]()
    var offs = List[Float64]()
    for _ in range(nanim):
        var name = r.name(b)
        var dur = r.u32(b)
        var plays = r.u32(b)
        var nt = r.u32(b)
        var tls = List[Timeline2D]()
        for _ in range(nt):
            var kind = r.u8(b)
            var target = r.u32(b)
            if kind > TL_DEFORM or (kind == TL_DEFORM and ver < LSKEL_VERSION_DEFORM):
                raise Error("lskel: timeline kind " + String(kind))
            if (kind <= TL_SCALE and target >= nb) or (kind > TL_SCALE and kind < TL_DEFORM and target >= ns) or (
                kind == TL_DEFORM and target >= na
            ):
                raise Error("lskel: animation '" + name + "' timeline target " + String(target) + " out of range")
            var nk = r.u32(b)
            var keys = List[Key2D](capacity=nk)
            var last = -1
            for _ in range(nk):
                var t = r.u32(b)
                if t < last:
                    raise Error("lskel: animation '" + name + "' keys out of time order")
                last = t
                var curve = r.u8(b)
                var c0 = r.f32(b)
                var c1 = r.f32(b)
                var c2 = r.f32(b)
                var c3 = r.f32(b)
                keys.append(Key2D(t, curve, c0, c1, c2, c3, r.f64(b), r.f64(b), r.f64(b), r.f64(b)))
                if kind == TL_DEFORM:
                    var nd = r.u32(b)
                    r.need(b, 8 * nd)
                    for _ in range(nd):
                        offs.append(r.f64(b))
            if kind == TL_DEFORM:
                pending.append(Timeline2D(kind, target, keys^, offs^))
                pending_anim.append(len(d.anims))
                offs = List[Float64]()
                continue
            tls.append(Timeline2D(kind, target, keys^))
        d.anims.append(SkelAnim(name^, dur, plays, tls^))
    if ver >= LSKEL_VERSION_MESH:
        var nm = r.u32(b)
        for _ in range(nm):
            var m = Mesh2D(r.u32(b))
            var nv = r.u32(b)
            for _ in range(nv):
                var ni = r.u32(b)
                if ni == 0:
                    raise Error("lskel: a mesh vertex without bones")
                for _ in range(ni):
                    var bone = r.u32(b)
                    m.add_influence(bone, r.f64(b), r.f64(b), r.f64(b))
                m.end_vertex(r.f32(b), r.f32(b))
            var nt = r.u32(b)
            for _ in range(nt):
                m.tris.append(r.u32(b))
            d.add_mesh(m^)
    for i in range(len(pending)):
        ref tl = pending[i]
        d.add_deform(pending_anim[i], tl.target, tl.keys.copy(), tl.deform.copy())
    if r.pos != len(b):
        raise Error("lskel: " + String(len(b) - r.pos) + " bytes after the end")
    return d^
