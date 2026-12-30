"""Debug drawing (#314): a physics world, rays, paths and ludens-core's `DrawQueue` as the line segments of `game/lines.mojo`.

    # GameMode (game/mode.mojo)
    def lines(mut self, mut out: LineList, debug: DebugWhat) raises:
        draw_world(out, self.world, debug)                        # shapes, contacts, joints: what `debug` asks for
        if debug.rays:
            draw_ray(out, self.eye, self.aim, 30.0, self.hit_t)   # hit_t < 0: nothing hit
        if debug.paths:
            draw_path(out, self.path)

What is shown is chosen in the console: `debug shapes contacts`, `debug all`, `debug` (says what is on), `debug off`;
`debug reach 80` sets how far from the camera a triangle mesh or a height field is drawn. Everything is off at the start.
The host draws the lights' shadow volumes itself (`debug lights`).

Colours: a body that does not move is grey, a kinematic one purple, an awake dynamic one green, a sleeping one blue, a sensor
yellow; contact points and normals are red, joints orange, a ray is white up to its hit and dark red past it, a path cyan
with its off-mesh links orange, shadow volumes pink.

Bodies are drawn where the last tick left them. A picture blended between two ticks (`GameMode.tick_alpha`) shows the
mesh up to one tick behind its shape."""
from std.collections import Set
from collision.broadphase import BroadPhase
from collision.collider_set import ColliderSet, ShapeDesc, ShapeKind
from diag.draw import DrawQueue, Kind
from embed.world import EmbedWorldOf
from game.lines import DebugWhat, LineDepth, LineList, Rgba
from geometry.aabb import AABB
from geometry.quat import Quat
from geometry.vec import Real, Vec3, WorldType, dot, normalize
from nav.path import NavPath, PathLink
from physics.joints6 import JointKind

comptime STILL = Rgba(0.75, 0.75, 0.75, 0.9)
comptime CARRIED = Rgba(0.8, 0.4, 1.0, 1.0)
comptime AWAKE = Rgba(0.2, 1.0, 0.3, 1.0)
comptime ASLEEP = Rgba(0.3, 0.6, 1.0, 1.0)
comptime SENSOR = Rgba(1.0, 0.95, 0.2, 1.0)
comptime CONTACT = Rgba(1.0, 0.15, 0.1, 1.0)
comptime JOINT = Rgba(1.0, 0.6, 0.1, 1.0)
comptime RAY = Rgba(1.0, 1.0, 1.0, 1.0)
comptime RAY_PAST = Rgba(0.6, 0.1, 0.1, 0.6)
comptime PATH = Rgba(0.1, 0.9, 1.0, 1.0)
comptime LIGHT = Rgba(1.0, 0.45, 0.75, 0.9)


def draw_world[BP: BroadPhase](mut out: LineList, w: EmbedWorldOf[BP], debug: DebugWhat):
    """The colliders, contacts and joints of a physics world, as `debug` asks. Reads the world only."""
    ref sc = w.scene
    if debug.shapes:
        for i in range(len(sc.bset.bodies)):
            if sc.bset.is_removed(i):
                continue
            var color = STILL
            if sc.colliders.sensor[i]:
                color = SENSOR
            elif sc.bset.is_dynamic(i):
                color = ASLEEP if sc.bset.sleeping[i] else AWAKE
            elif not sc.bset.is_static(i):
                color = CARRIED
            draw_collider(out, sc.colliders, i, sc.bset.bodies[i].position(), sc.bset.bodies[i].rotation(), color, debug)
    if debug.contacts:
        for c in sc.cache:
            for k in range(c.m.count):
                out.point(c.m.points[k], 0.05, CONTACT, 2.0, LineDepth.on_top)
                out.arrow(c.m.points[k], c.m.points[k] + c.m.normal * 0.3, CONTACT, 2.0, LineDepth.on_top)
    if debug.joints:
        for j in sc.joints:
            if j.kind == JointKind.broken:
                continue
            var a = sc.bset.bodies[j.a].act(j.la)
            var b = sc.bset.bodies[j.b].act(j.lb)
            if sc.bset.moves(j.a):
                out.line(sc.bset.bodies[j.a].position(), a, JOINT, 2.0, LineDepth.on_top)
            if sc.bset.moves(j.b):
                out.line(sc.bset.bodies[j.b].position(), b, JOINT, 2.0, LineDepth.on_top)
            out.line(a, b, JOINT, 2.0, LineDepth.on_top)
            out.point(a, 0.08, JOINT, 2.0, LineDepth.on_top)


def draw_collider(
    mut out: LineList, cs: ColliderSet, i: Int, pos: Vec3, rot: Quat, color: Rgba, debug: DebugWhat, px: Float32 = 1.5,
):
    """Collider `i` with its body at `pos`, `rot`. Meshes, height fields and distance grids are in world space, their body's
    pose does not count; of the first two only the triangles within `debug.reach` of `debug.eye` are drawn, of a grid its
    box."""
    var r = Vec3(debug.reach, debug.reach, debug.reach, 0)
    var near = AABB[3](debug.eye - r, debug.eye + r)
    match cs.shape[i]:
        case .trimesh:
            ref m = cs.meshes[cs.mesh_id[i]]
            var found = List[Int]()
            m.candidates(near, found)
            var seen = Set[Int]()  # an edge of two triangles once
            for t in found:
                for k in range(3):
                    var a = m.idx[3 * t + k]
                    var b = m.idx[3 * t + (k + 1) % 3]
                    var key = (min(a, b) << 32) | max(a, b)
                    if key not in seen:
                        seen.add(key)
                        _ground(out, _at(m.v, a), _at(m.v, b), color, px)
        case .heightfield:
            _heights(out, cs, i, near, color, px)
        case .sdf:
            ref g = cs.sdfs[cs.mesh_id[i]]
            var half = Real(g.res - 1) * g.cell * 0.5
            var h = Vec3(half, half, half, 0)
            out.box(g.origin + h, h, Quat.identity(), color, px, LineDepth.ghost)
        case .compound:
            var c = cs.mesh_id[i]
            for k in range(cs.comp_first[c], cs.comp_first[c] + cs.comp_n[c]):
                _convex(out, cs, cs.kid_desc[k], pos + rot.rotate(cs.kid_pos[k]), rot * cs.kid_rot[k], color, px)
        case _:
            _convex(out, cs, cs.desc(i), pos, rot, color, px)


def _ground(mut out: LineList, a: Vec3, b: Vec3, color: Rgba, px: Float32):
    """An edge of a mesh or a height field. They get three quarters of the list, so the bodies on them are drawn too."""
    if len(out.lines) >= out.capacity * 3 // 4:
        out.dropped += 1
        return
    out.line(a, b, color, px, LineDepth.ghost)


def _at(v: List[Real], i: Int) -> Vec3:
    return Vec3(v[3 * i], v[3 * i + 1], v[3 * i + 2], 0)


def _convex(mut out: LineList, cs: ColliderSet, d: ShapeDesc, pos: Vec3, rot: Quat, color: Rgba, px: Float32):
    match d.kind:
        case .box:
            out.box(pos, d.half, rot, color, px, LineDepth.ghost)
        case .sphere:
            out.sphere(pos, d.half[0], color, px, LineDepth.ghost, rot)
        case .capsule:
            out.capsule(pos, d.half[0], d.half[1], rot, color, px, LineDepth.ghost)
        case .ellipsoid:
            out.ellipsoid(pos, d.half, rot, color, px, LineDepth.ghost)
        case .hull:
            _hull(out, cs, d.hid, pos, rot, color, px)
        case _:
            pass


def _hull(mut out: LineList, cs: ColliderSet, hid: Int, pos: Vec3, rot: Quat, color: Rgba, px: Float32):
    """The edges: the pairs of corners that lie on two faces together."""
    ref h = cs.hulls[hid]
    var nv = h.nv()
    var nf = h.nf()
    var words = (nf + 63) // 64
    var on = List[UInt64](length=nv * words, fill=0)
    var size = Real(0)
    for i in range(nv):
        size = max(size, dot(h.vert(i), h.vert(i)))
    var eps = size ** 0.5 * 1e-4
    for i in range(nv):
        for f in range(nf):
            if h.face_offset(f) - dot(h.vert(i), h.face(f)) <= eps:
                on[i * words + f // 64] |= UInt64(1) << UInt64(f % 64)
    for i in range(nv):
        for j in range(i + 1, nv):
            var shared = 0
            for w in range(words):
                var both = on[i * words + w] & on[j * words + w]
                while both != 0 and shared < 2:
                    shared += 1
                    both &= both - 1
            if shared >= 2:
                out.line(pos + rot.rotate(h.vert(i)), pos + rot.rotate(h.vert(j)), color, px, LineDepth.ghost)


def _heights(mut out: LineList, cs: ColliderSet, i: Int, near: AABB[3], color: Rgba, px: Float32):
    """The grid's edges and each cell's diagonal, inside `near`."""
    ref h = cs.fields[cs.mesh_id[i]]
    if h.nx < 2 or h.nz < 2:
        return
    if near.max[0] < h.ox or near.max[2] < h.oz or near.min[0] > h.ox + Real(h.nx - 1) * h.cell or near.min[2] > h.oz + Real(h.nz - 1) * h.cell:
        return
    var x0 = _cell(near.min[0], h.ox, h.cell, h.nx)
    var x1 = _cell(near.max[0], h.ox, h.cell, h.nx)
    var z0 = _cell(near.min[2], h.oz, h.cell, h.nz)
    var z1 = _cell(near.max[2], h.oz, h.cell, h.nz)

    def corner(ix: Int, iz: Int) {imm} -> Vec3:
        return Vec3(h.ox + Real(ix) * h.cell, h.height_at(ix, iz), h.oz + Real(iz) * h.cell, 0)

    for iz in range(z0, z1 + 1):
        for ix in range(x0, x1 + 1):
            var p = corner(ix, iz)
            if ix < x1:
                _ground(out, p, corner(ix + 1, iz), color, px)
            if iz < z1:
                _ground(out, p, corner(ix, iz + 1), color, px)
            if ix < x1 and iz < z1:
                if (ix + iz) & 1 == 0:  # as HeightField cuts its cells
                    _ground(out, p, corner(ix + 1, iz + 1), color, px)
                else:
                    _ground(out, corner(ix + 1, iz), corner(ix, iz + 1), color, px)


def _cell(at: Real, origin: Real, cell: Real, n: Int) -> Int:
    """The grid corner nearest to `at`, kept on the grid."""
    return Int(min(max((at - origin) / cell, Real(0)), Real(n - 1)) + 0.5)


def draw_ray(mut out: LineList, origin: Vec3, dir: Vec3, max_t: Real, hit_t: Real = -1.0):
    """A ray of `max_t` metres; with a hit at `hit_t` (>= 0) a cross there, and dark red past it."""
    var d = normalize(dir)
    if hit_t < 0:
        out.arrow(origin, origin + d * max_t, RAY, 2.0, LineDepth.ghost)
        return
    var at = origin + d * hit_t
    out.line(origin, at, RAY, 2.0, LineDepth.ghost)
    out.point(at, 0.1, CONTACT, 3.0, LineDepth.on_top)
    out.line(at, origin + d * max_t, RAY_PAST, 1.0, LineDepth.ghost)


def draw_path(mut out: LineList, path: NavPath, lift: Real = 0.05):
    """A path of ludens-core's navigation, `lift` metres above the ground it was found on; nothing for one not found."""
    if not path.found:
        return
    var up = Vec3(0, lift, 0, 0)
    for i in range(len(path.points)):
        out.point(path.points[i] + up, 0.08, PATH, 2.0, LineDepth.ghost)
        if i > 0:
            var walked = path.flags[i] == PathLink.walk
            out.line(path.points[i - 1] + up, path.points[i] + up, PATH if walked else JOINT, 3.0, LineDepth.ghost)


def draw_queue(mut out: LineList, q: DrawQueue[WorldType]):
    """What a system put into ludens-core's debug-draw queue (`diag.draw`). The caller ticks the queue."""
    for c in q.commands:
        if c.kind == Kind.LINE:
            out.line(c.p0, c.p1, c.color, 2.0, LineDepth.ghost)
        elif c.kind == Kind.SPHERE:
            out.sphere(c.p0, c.radius, c.color, 2.0, LineDepth.ghost)
        elif c.kind == Kind.BOX:
            out.box((c.p0 + c.p1) * 0.5, (c.p1 - c.p0) * 0.5, Quat.identity(), c.color, 2.0, LineDepth.ghost)
        elif c.kind == Kind.ARROW:
            out.arrow(c.p0, c.p1, c.color, 2.0, LineDepth.ghost)
        elif c.kind == Kind.POINT:
            out.point(c.p0, max(c.radius, Real(0.05)), c.color, 2.0, LineDepth.ghost)
        elif c.kind == Kind.TEXT:
            out.label(c.p0, c.text, c.color)
