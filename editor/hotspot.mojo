"""Hotspots of the editor (#10, step 5b): which groups of touching bodies carry the physics work.

`heat_groups(world)` joins the dynamic bodies of the last tick's contact pairs (the solver's warm-start cache) into
groups, as islands are joined: a static body touches many groups and joins none. Each group counts its contact points
(the points of every pair it is in, a pair with a static body included) and is ranked by them, most first. The ranking
is a count, the same on every build; the milliseconds the editor shows next to it are the physics step's measured time
split by contact points, an estimate (the solver has no per-group timer).

Standard library, ludens-core embed/ and physics/."""
from embed.world import EmbedWorld, pack_body
from geometry.vec import Real, Vec3


@fieldwise_init
struct HeatGroup(Copyable, Movable):
    var bodies: List[Int64]  # handles, smallest slot first
    var points: Int  # contact points of the group's pairs
    var pairs: Int  # contact pairs the group is in
    var center: Vec3  # mean position of its bodies


def _find(mut parent: List[Int], i: Int) -> Int:
    var r = i
    while parent[r] != r:
        r = parent[r]
    var j = i
    while parent[j] != r:  # every node on the path points at the root
        var next = parent[j]
        parent[j] = r
        j = next
    return r


struct HeatReport(Movable):
    var groups: List[HeatGroup]  # the groups with the most contact points, most first
    var points: Int  # contact points of every group, the ones not kept included
    var count: Int  # how many groups there are

    def __init__(out self, var groups: List[HeatGroup], points: Int, count: Int):
        self.groups = groups^
        self.points = points
        self.count = count


def heat_groups(world: EmbedWorld, limit: Int = 5) raises -> List[HeatGroup]:
    """The `limit` groups with the most contact points after the latest tick (ties: the group whose first body has the
    smaller slot first). Empty when no dynamic body touches anything."""
    return heat_report(world, limit).groups.copy()


def heat_report(world: EmbedWorld, limit: Int = 5) raises -> HeatReport:
    """`heat_groups` with the points of all groups and their number (to split a measured time by points)."""
    ref scene = world.scene
    var n = len(scene.bset)
    var parent = List[Int](capacity=n)
    for i in range(n):
        parent.append(i)
    for c in scene.cache:
        if c.m.count <= 0:
            continue
        var sa = scene.bset.is_static(c.a)
        var sb = c.b < 0 or scene.bset.is_static(c.b)
        if sa or sb:
            continue
        var ra = _find(parent, c.a)
        var rb = _find(parent, c.b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb
    var points = List[Int](length=n, fill=0)
    var pairs = List[Int](length=n, fill=0)
    for c in scene.cache:
        if c.m.count <= 0:
            continue
        var a_dyn = not scene.bset.is_static(c.a)
        var b_dyn = c.b >= 0 and not scene.bset.is_static(c.b)
        var r = _find(parent, c.a) if a_dyn else (_find(parent, c.b) if b_dyn else -1)
        if r < 0:
            continue
        points[r] += c.m.count
        pairs[r] += 1
    var roots = List[Int]()
    var total = 0
    for i in range(n):
        if points[i] > 0 and _find(parent, i) == i:
            roots.append(i)
            total += points[i]
    # the `limit` roots with the most points, kept sorted (insertion: limit is small)
    var top = List[Int]()
    for r in roots:
        var at = len(top)
        while at > 0 and (points[top[at - 1]] < points[r] or (points[top[at - 1]] == points[r] and top[at - 1] > r)):
            at -= 1
        if at < limit:
            top.insert(at, r)
            if len(top) > limit:
                _ = top.pop()
    var out = List[HeatGroup]()
    for r in top:
        var hs = List[Int64]()
        var sum = Vec3(0.0, 0.0, 0.0, 0.0)
        for i in range(n):
            if not scene.bset.is_static(i) and _find(parent, i) == r:
                var h = pack_body(scene.bset.id_of(i))
                hs.append(h)
                sum = sum + world.state(h).pos
        var center = sum * (Real(1.0) / Real(max(len(hs), 1)))
        out.append(HeatGroup(hs^, points[r], pairs[r], center))
    return HeatReport(out^, total, len(roots))
