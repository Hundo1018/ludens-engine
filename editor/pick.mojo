"""What lies under a finger in the editor's viewport (A2 step 3): every body the pixel's ray passes through, near to far.

`hits_along(world, view, px, py, width, height)` turns the canvas pixel into a ray (game/camera_view.mojo `View.unproject`)
and tests it against each body as the editor draws it (`EditorMode.scene`): a box by its oriented box, a sphere by its
sphere, a capsule by the box it is drawn as. A tap selects the nearest hit (`nearest`); a long press lists them all
(`Hit.t` is the distance along the ray), so a body behind another can be picked (task T10). The world's own ray query
(core `EmbedWorld.raycast`) returns one hit and uses the collision shapes, which is why this module exists."""
from embed.scene_io import BODY_CAPSULE, BODY_SPHERE, body_record
from embed.world import EmbedWorld
from game.camera_view import View, ViewRay
from geometry.vec import Real, Vec3, dot
from std.math import sqrt

comptime NO_HIT = Real(-1)
comptime MAX_T = Real(1e6)


@fieldwise_init
struct Hit(Copyable, ImplicitlyCopyable, Movable):
    var handle: Int64
    var t: Real  # distance from the eye along the ray


def ray_box(o: Vec3, d: Vec3, half: Vec3) -> Real:
    """Entry distance of the ray `o + t d` (box space) into the box of half extents `half` at the origin; the exit when
    `o` is inside; `NO_HIT` when it misses or the box is behind."""
    var t0 = Real(-MAX_T)
    var t1 = MAX_T
    for a in range(3):
        if abs(d[a]) < Real(1e-12):
            if o[a] < -half[a] or o[a] > half[a]:
                return NO_HIT
            continue
        var inv = 1 / d[a]
        var near = (-half[a] - o[a]) * inv
        var far = (half[a] - o[a]) * inv
        if near > far:
            var s = near
            near = far
            far = s
        t0 = max(t0, near)
        t1 = min(t1, far)
        if t0 > t1:
            return NO_HIT
    if t1 < 0:
        return NO_HIT
    return t0 if t0 >= 0 else t1


def ray_sphere(o: Vec3, d: Vec3, c: Vec3, r: Real) -> Real:
    """Entry distance of the ray (`d` of length 1) into the sphere; the exit when `o` is inside; `NO_HIT` when it misses."""
    var m = o - c
    var b = dot(m, d)
    var q = dot(m, m) - r * r
    var disc = b * b - q
    if disc < 0:
        return NO_HIT
    var s = sqrt(disc)
    var t = -b - s
    if t < 0:
        t = -b + s
    return t if t >= 0 else NO_HIT


def hits_along(world: EmbedWorld, ray: ViewRay) raises -> List[Hit]:
    """Every body the ray passes through, nearest first (equal distances: lower handle first)."""
    var out = List[Hit]()
    for h in world.bodies():
        var rec = body_record(world, h)
        var t: Real
        if rec.kind == BODY_SPHERE:
            t = ray_sphere(ray.origin, ray.dir, rec.pos, rec.size[0])
        else:
            var half = rec.size
            if rec.kind == BODY_CAPSULE:
                half = Vec3(rec.size[0], rec.size[1] + rec.size[0], rec.size[0], 0.0)
            var inv = rec.rot.conjugate()
            t = ray_box(inv.rotate(ray.origin - rec.pos), inv.rotate(ray.dir), half)
        if t < 0:
            continue
        var at = len(out)
        while at > 0 and (out[at - 1].t > t or (out[at - 1].t == t and out[at - 1].handle > h)):
            at -= 1
        out.insert(at, Hit(h, t))
    return out^


def pixel_hits(world: EmbedWorld, view: View, px: Real, py: Real, width: Real, height: Real) raises -> List[Hit]:
    """`hits_along` for the canvas pixel (px, py), origin top-left."""
    return hits_along(world, view.unproject(px, py, width, height))
