"""Native / wasm64 parity probe and cost of 2D skeletons (#218): 1000 skeletons of 10 bones each (10 000 bones, 10 000
sprites), built in code: a chain whose bones rotate on Bezier keys, move on linear keys and scale, one slot per bone with
a colour timeline and a stepped image swap. Each skeleton starts at its own tick and the even ones crossfade into a
second animation at tick 40. 120 ticks; every tick samples, composes and emits sprites. Returns the hash of every
tick's sprite frame, a `ParityStream` of every tick's sprite x, y, angle, scale and alpha (presentation output: bit for
bit or within scripts/parity_tol.py's tolerance), the sprite count, and the tick count. `main` also prints the CPU time
per tick for the 10 000 bones (native).

The mesh variant (`skeleton2d_mesh_run`) gives every attachment a 4-vertex mesh (two triangles) whose two vertices at
the bone's start are weighted half on the parent bone, and draws with `push_skeleton`: 10 000 meshes, 40 000 skinned
vertices, 60 000 triangle vertices per tick, two influences of each mesh moved by a deform timeline in every animation; its
stream holds every mesh vertex as well as the sprites."""
from std.time import perf_counter_ns
from diag.bytes import FNV_OFFSET, fold

from game.skeleton2d import (
    Attachment2D, Bone2D, CURVE_BEZIER, Mesh2D, CURVE_LINEAR, CURVE_STEP, Key2D, Pose2D, Root2D, SkelAnim, SkelPlayer,
    SkeletonData, Slot2D, TL_ATTACHMENT, TL_COLOR, TL_ROTATE, TL_SCALE, TL_TRANSLATE, Timeline2D, World2D, push_skeleton,
    push_sprites, setup_pose, world,
)
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import Sprite, SpriteMeshes
from ui.testing import STREAM_VALUES, ParityStream

comptime BONES = 10
comptime SKELETONS = 1000
comptime TICKS = 120


def _fnv(h: UInt64, x: UInt64) -> UInt64:
    return fold(h, x)


def key(t: Int, curve: Int, v0: Float64, v1: Float64 = 0.0) -> Key2D:
    return Key2D(t, curve, 0.42, 0.0, 0.58, 1.0, v0, v1, 1.0, 1.0)


def make_atlas() -> SpriteAtlas:
    var a = SpriteAtlas(64, 16)
    _ = a.add_frame("seg", AtlasFrame(0, 0, 16, 8, 0, 4, 100))
    _ = a.add_frame("seg_hot", AtlasFrame(16, 0, 16, 8, 0, 4, 100))
    return a^


def add_meshes(mut d: SkeletonData) raises:
    for ai in range(len(d.attachments)):
        var bone = d.attachments[ai].slot
        var m = Mesh2D(ai)
        for k in range(4):
            var x = 1.0 if k == 1 or k == 2 else 0.0
            var y = 0.25 if k < 2 else -0.25
            if x == 0.0 and bone > 0:
                m.add_influence(bone, x, y, 0.5)
                m.add_influence(bone - 1, 1.0 + x, y, 0.5)  # the same point in the parent's space at setup
            else:
                m.add_influence(bone, x, y, 1.0)
            m.end_vertex(Float32(x), Float32(0.0) if k < 2 else Float32(1.0))
        for i in [0, 1, 2, 2, 3, 0]:
            m.tris.append(i)
        var ninf = len(m.bone)
        d.add_mesh(m^)
        # deform: in every animation influences 1 and 2 move up and back on Bezier keys
        for an in range(len(d.anims)):
            var keys = List[Key2D]()
            var offs = List[Float64]()
            for j in range(3):
                keys.append(key(j * 500, CURVE_BEZIER if j < 2 else CURVE_STEP, 0.0))
                for i in range(ninf):
                    var tip = i == 1 or i == 2
                    var amt = 0.1 * Float64(1 + (ai + an) % 3) if tip and j == 1 else 0.0
                    offs.append(0.05 * amt)
                    offs.append(amt)
            d.add_deform(an, ai, keys^, offs^)


def make_skeleton() raises -> SkeletonData:
    var d = SkeletonData("chain")
    for i in range(BONES):
        d.bones.append(Bone2D("b" + String(i), i - 1, 1.0 if i > 0 else 0.0, 0.0, 0.1, 1.0, 1.0))
        d.slots.append(Slot2D("s" + String(i), i, i * 2, 1.0, 1.0, 1.0, 1.0, .alpha))
        d.attachments.append(Attachment2D("seg", i, 0.5, 0.0, 0.0, 1.0, 1.0, -1, -1))
        d.attachments.append(Attachment2D("seg_hot", i, 0.5, 0.0, 0.0, 1.0, 1.0, -1, -1))
    for a in range(2):
        var tls = List[Timeline2D]()
        for i in range(BONES):
            var rk = List[Key2D]()
            rk.append(key(0, CURVE_BEZIER, 0.0))
            rk.append(key(400 + 50 * a, CURVE_BEZIER, 0.6 - 0.2 * Float64(i % 3)))
            rk.append(key(1000, CURVE_LINEAR, 0.0))
            tls.append(Timeline2D(TL_ROTATE, i, rk^))
            var tk = List[Key2D]()
            tk.append(key(0, CURVE_LINEAR, 0.0, 0.0))
            tk.append(key(500, CURVE_LINEAR, 0.1 * Float64(a + 1), -0.05))
            tk.append(key(1000, CURVE_LINEAR, 0.0, 0.0))
            tls.append(Timeline2D(TL_TRANSLATE, i, tk^))
            var sk = List[Key2D]()
            sk.append(key(0, CURVE_LINEAR, 1.0, 1.0))
            sk.append(key(700, CURVE_LINEAR, 1.1, 0.9))
            tls.append(Timeline2D(TL_SCALE, i, sk^))
            var ak = List[Key2D]()
            ak.append(key(0, CURVE_STEP, Float64(i * 2)))
            ak.append(key(300 + 20 * i, CURVE_STEP, Float64(i * 2 + 1)))
            tls.append(Timeline2D(TL_ATTACHMENT, i, ak^))
            var ck = List[Key2D]()
            ck.append(Key2D(0, CURVE_LINEAR, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0))
            ck.append(Key2D(1000, CURVE_LINEAR, 0.0, 0.0, 1.0, 1.0, 0.5, 0.8, 1.0, 0.6))
            tls.append(Timeline2D(TL_COLOR, i, ck^))
        d.anims.append(SkelAnim("a" + String(a), 1000, 0, tls^))
    return d^


comptime SKELETON_VALUES = 1 + STREAM_VALUES + 3


def run(mut ns: Int, mesh: Bool = False) raises -> List[UInt64]:
    """[every tick's sprite frame hash, every tick's sprite x / y / angle / scale / alpha and mesh vertex stream (6),
    sprites, ticks, mesh vertices of the last tick]."""
    var at = make_atlas()
    var d = make_skeleton()
    if mesh:
        add_meshes(d)
    d.bind(at, 0)
    var meshes = SpriteMeshes()
    var players = List[SkelPlayer]()
    var poses = List[Pose2D]()
    for s in range(SKELETONS):
        var pl = SkelPlayer(0, 60)
        for _ in range(s % 60):
            pl.tick()
        players.append(pl^)
        poses.append(setup_pose(d))
    var sa = setup_pose(d)
    var sb = setup_pose(d)
    var w = World2D()
    var sprites = List[Sprite](capacity=SKELETONS * BONES)
    var h = FNV_OFFSET
    var floats = ParityStream()
    ns = 0
    for t in range(TICKS):
        sprites.clear()
        meshes.clear()
        var t0 = perf_counter_ns()
        for s in range(SKELETONS):
            if t == 40 and s % 2 == 0:
                players[s].play(1, 12)
            players[s].tick()
            players[s].pose(d, poses[s], sa, sb)
            var root = Root2D(Float64(s % 40) * 3.0, Float64(s // 40) * 2.0, 0.5 + Float64(s % 3) * 0.25, s % 5 == 0)
            world(d, poses[s], root, w)
            if mesh:
                _ = push_skeleton(d, at, poses[s], w, root, 16.0, 1, 0, s * BONES, sprites, meshes)
            else:
                _ = push_sprites(d, at, poses[s], w, root, 16.0, 1, 0, s * BONES, sprites)
        ns += Int(perf_counter_ns() - t0)
        for i in range(len(meshes.verts)):
            floats.add(meshes.verts[i])
        for i in range(len(sprites)):
            ref p = sprites[i]
            floats.add64(Float64(p.x))
            floats.add64(Float64(p.y))
            floats.add64(Float64(p.angle))
            floats.add64(Float64(p.scale_x))
            floats.add64(Float64(p.a))
            h = _fnv(h, UInt64(p.frame))
    var out = List[UInt64]()
    out.append(h)
    floats.emit(out)
    out.append(UInt64(len(sprites)))
    out.append(UInt64(TICKS))
    out.append(UInt64(len(meshes.verts) // 4))
    return out^


@export
def skeleton2d_parity_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes SKELETON_VALUES u64 (see `run`) to out_ptr. 0 = ok."""
    try:
        var ns = 0
        var r = run(ns)
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(SKELETON_VALUES):
            out.unsafe_offset(i)[] = r[i]
        return 0
    except e:
        print("skeleton2d_parity_run:", e)
        return -1


@export
def skeleton2d_mesh_run(out_ptr: UInt64) abi("C") -> Int32:
    """The mesh variant: SKELETON_VALUES u64 (see `run`), then ns per tick, to out_ptr. 0 = ok."""
    try:
        var ns = 0
        var r = run(ns, True)
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        for i in range(SKELETON_VALUES):
            out.unsafe_offset(i)[] = r[i]
        out.unsafe_offset(SKELETON_VALUES)[] = UInt64(ns // TICKS)
        return 0
    except e:
        print("skeleton2d_mesh_run:", e)
        return -1


@export
def skeleton2d_cost_run(out_ptr: UInt64) abi("C") -> Int32:
    """Writes [ns per tick for the 10 000 bones, 0, 0, 0] to out_ptr (4 x u64). 0 = ok."""
    try:
        var ns = 0
        _ = run(ns)
        var out = Pointer[UInt64, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(out_ptr))
        out.unsafe_offset(0)[] = UInt64(ns // TICKS)
        out.unsafe_offset(1)[] = 0
        out.unsafe_offset(2)[] = 0
        out.unsafe_offset(3)[] = 0
        return 0
    except e:
        print("skeleton2d_cost_run:", e)
        return -1


def main() raises:
    var ns = 0
    var r = run(ns)
    var line = String("skeleton sprites")
    for i in range(len(r)):
        line += " " + String(r[i])
    print(line)
    print("skeleton_us_per_tick", ns // TICKS // 1000)
    var mns = 0
    var m = run(mns, True)
    var ml = String("skeleton meshes")
    for i in range(len(m)):
        ml += " " + String(m[i])
    print(ml)
    print("skeleton_mesh_us_per_tick", mns // TICKS // 1000)
