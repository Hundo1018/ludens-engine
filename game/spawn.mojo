"""Object pools and spawning prefabs at run time (ludens-engine #144): projectiles, enemies, pickups.

A `Prefab` is what one copy is: a collision shape for ludens-core's `EmbedWorld` (box, sphere or none), mass and
collision layer, what to draw (a `DrawItem` primitive or mesh with a colour and material), a sound cue played where it
appears, and an optional lifetime in ticks. `Spawner.add_prefab(p, capacity)` gives the prefab a pool of `capacity` slots.

- `spawn(world, prefab, pos, rot, vel)` takes the lowest free slot of that pool, adds the body and returns a handle.
  When the pool is full the spawn is dropped and counted in `dropped` (the project's capacity policy: drop the newest),
  and the handle is `NO_HANDLE`.
- `despawn(world, handle)` removes the body and frees the slot. A handle is (prefab, slot, generation); the slot's
  generation moves on with every despawn, so a stale handle is refused (False), never taken for the slot's next occupant.
- `tick(world)` once per simulation tick: copies with a lifetime that ran out are despawned, in (prefab, slot) order.
- `draw_items(world, out)` appends one `DrawItem` per live copy, at its body's pose; `take_cues()` hands over the spawn
  sounds (`GameMode.positioned_cues`).

Everything is decided by the order of the calls (lowest free slot, no clock, no hash map), so a replay or a rollback
(core `gameplay/netcode`) that makes the same calls gets the same handles, bodies and `hash()`. Parked bodies are not
kept: a despawned copy's body is removed, and core's body set reuses its slot (measured cost in `docs/spawning.md`).
A spawn with a rotation other than identity costs one `teleport`, which is linear in the world's body count.

Standard library, game/draw_item.mojo, game/cue.mojo and ludens-core's `embed/world.mojo`."""
from embed.world import EmbedWorld
from game.cue import SoundCue
from game.draw_item import DrawItem, MAT_COLOR
from geometry.quat import Quat
from geometry.vec import Real, Vec3

comptime SHAPE_NONE = 0  # no body: drawn at the pose given to spawn, moved with `set_pose`
comptime SHAPE_BOX = 1  # size = half extents
comptime SHAPE_SPHERE = 2  # size[0] = radius

comptime NO_HANDLE = UInt64(0)
comptime _GEN_BITS = 24
comptime _SLOT_BITS = 24


struct Prefab(Copyable, Movable):
    var name: String
    var shape: Int
    var size: Vec3
    var mass: Real  # 0 = static
    var category: UInt32  # collision layer bits (EmbedWorld.set_layer); 0 keeps the world's default
    var mask: UInt32
    var color: Vec3
    var mesh_id: Int  # -1 = the primitive of `shape`
    var material: Int
    var cue: Int  # sound played where it spawns, numbered like GameMode.cues(); 0 = none
    var lifetime: Int  # ticks until it despawns by itself; 0 = until despawned

    def __init__(
        out self,
        name: String,
        shape: Int,
        size: Vec3,
        mass: Real = 1.0,
        color: Vec3 = Vec3(0.8, 0.8, 0.8, 0.0),
        lifetime: Int = 0,
        cue: Int = 0,
        mesh_id: Int = -1,
        material: Int = MAT_COLOR,
        category: UInt32 = 0,
        mask: UInt32 = 0,
    ):
        self.name = name
        self.shape = shape
        self.size = size
        self.mass = mass
        self.category = category
        self.mask = mask
        self.color = color
        self.mesh_id = mesh_id
        self.material = material
        self.cue = cue
        self.lifetime = lifetime


@fieldwise_init
struct _Slot(Copyable, Movable):
    var alive: Bool
    var gen: Int  # 1 .. 2^24 - 1, moves on at every despawn
    var body: Int64  # -1 for SHAPE_NONE
    var left: Int  # lifetime ticks left (0 = none)
    var pos: Vec3  # SHAPE_NONE only
    var rot: Quat


struct _Pool(Movable):
    var prefab: Prefab
    var slots: List[_Slot]
    var live: Int
    var low: Int  # no free slot below this index

    def __init__(out self, var prefab: Prefab, capacity: Int):
        self.prefab = prefab^
        self.slots = List[_Slot]()
        for _ in range(capacity):
            self.slots.append(_Slot(False, 1, -1, 0, Vec3(0.0, 0.0, 0.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0)))
        self.live = 0
        self.low = 0


def pack_handle(prefab: Int, slot: Int, gen: Int) -> UInt64:
    return (UInt64(prefab + 1) << (_SLOT_BITS + _GEN_BITS)) | (UInt64(slot) << _GEN_BITS) | UInt64(gen)


struct Spawner(Movable):
    var pools: List[_Pool]
    var dropped: Int  # spawns refused because the pool was full
    var spawned: Int  # spawns accepted, ever
    var despawned: Int
    var cues: List[SoundCue]

    def __init__(out self):
        self.pools = List[_Pool]()
        self.dropped = 0
        self.spawned = 0
        self.despawned = 0
        self.cues = List[SoundCue]()

    def add_prefab(mut self, var prefab: Prefab, capacity: Int) raises -> Int:
        """Register a prefab with a pool of `capacity` slots (1 .. 2^24 - 1); returns its id for `spawn`."""
        if capacity < 1 or capacity >= (1 << _SLOT_BITS):
            raise Error("Spawner.add_prefab " + prefab.name + ": capacity must be 1 .. 16777215")
        if prefab.shape != SHAPE_NONE and prefab.shape != SHAPE_BOX and prefab.shape != SHAPE_SPHERE:
            raise Error("Spawner.add_prefab " + prefab.name + ": unknown shape")
        self.pools.append(_Pool(prefab^, capacity))
        return len(self.pools) - 1

    def find(self, name: String) -> Int:
        for i in range(len(self.pools)):
            if self.pools[i].prefab.name == name:
                return i
        return -1

    def live(self, prefab: Int) -> Int:
        return self.pools[prefab].live

    def capacity(self, prefab: Int) -> Int:
        return len(self.pools[prefab].slots)

    def _unpack(self, h: UInt64) -> Tuple[Int, Int, Int]:
        """(prefab, slot, gen), or prefab -1 when the handle names no slot."""
        var p = Int(h >> (_SLOT_BITS + _GEN_BITS)) - 1
        var s = Int((h >> _GEN_BITS) & UInt64((1 << _SLOT_BITS) - 1))
        var g = Int(h & UInt64((1 << _GEN_BITS) - 1))
        if p < 0 or p >= len(self.pools) or s >= len(self.pools[p].slots):
            return (-1, 0, 0)
        return (p, s, g)

    def is_live(self, h: UInt64) -> Bool:
        var u = self._unpack(h)
        if u[0] < 0:
            return False
        ref sl = self.pools[u[0]].slots[u[1]]
        return sl.alive and sl.gen == u[2]

    def spawn(mut self, mut world: EmbedWorld, prefab: Int, pos: Vec3, rot: Quat = Quat(0.0, 0.0, 0.0, 1.0), vel: Vec3 = Vec3(0.0, 0.0, 0.0, 0.0)) raises -> UInt64:
        """A copy of `prefab` at `pos`; NO_HANDLE (and `dropped` + 1) when its pool is full."""
        if prefab < 0 or prefab >= len(self.pools):
            raise Error("Spawner.spawn: no prefab " + String(prefab))
        var slot = -1
        for i in range(self.pools[prefab].low, len(self.pools[prefab].slots)):
            if not self.pools[prefab].slots[i].alive:
                slot = i
                break
        if slot < 0:
            self.pools[prefab].low = len(self.pools[prefab].slots)
            self.dropped += 1
            return NO_HANDLE
        self.pools[prefab].low = slot + 1
        ref p = self.pools[prefab].prefab
        var body = Int64(-1)
        if p.shape == SHAPE_BOX:
            body = world.add_box(pos, p.size, p.mass, p.mass == 0)
        elif p.shape == SHAPE_SPHERE:
            body = world.add_sphere(pos, p.size[0], p.mass, p.mass == 0)
        if body >= 0:
            if rot.w != 1.0 or rot.x != 0.0 or rot.y != 0.0 or rot.z != 0.0:
                world.teleport(body, pos, rot)
            if p.category != 0:
                world.set_layer(body, p.category, p.mask)
            if p.mass > 0 and (vel[0] != 0.0 or vel[1] != 0.0 or vel[2] != 0.0):
                # An impulse, not set_velocity: a new body is awake already, and set_velocity / teleport wake the
                # island with a pass over every body (22 us each at 10 000 bodies; docs/spawning.md).
                world.apply_impulse(body, vel * p.mass)
        if p.cue > 0:
            self.cues.append(SoundCue(p.cue, Float32(pos[0]), Float32(pos[1]), Float32(pos[2])))
        ref sl = self.pools[prefab].slots[slot]
        sl.alive = True
        sl.body = body
        sl.left = p.lifetime
        sl.pos = pos
        sl.rot = rot
        self.pools[prefab].live += 1
        self.spawned += 1
        return pack_handle(prefab, slot, sl.gen)

    def despawn(mut self, mut world: EmbedWorld, h: UInt64) raises -> Bool:
        """Remove the copy `h` names. False for a stale or unknown handle (nothing changes)."""
        if not self.is_live(h):
            return False
        var u = self._unpack(h)
        ref sl = self.pools[u[0]].slots[u[1]]
        if sl.body >= 0:
            world.remove(sl.body)
        sl.alive = False
        sl.body = -1
        sl.left = 0
        sl.gen = sl.gen + 1 if sl.gen + 1 < (1 << _GEN_BITS) else 1
        self.pools[u[0]].live -= 1
        if u[1] < self.pools[u[0]].low:
            self.pools[u[0]].low = u[1]
        self.despawned += 1
        return True

    def body(self, h: UInt64) -> Int64:
        """The world body of a live copy; -1 for SHAPE_NONE or a stale handle."""
        if not self.is_live(h):
            return -1
        var u = self._unpack(h)
        return self.pools[u[0]].slots[u[1]].body

    def set_pose(mut self, h: UInt64, pos: Vec3, rot: Quat) -> Bool:
        """Move a SHAPE_NONE copy (a body-less one is drawn where this puts it). False otherwise."""
        if not self.is_live(h):
            return False
        var u = self._unpack(h)
        ref sl = self.pools[u[0]].slots[u[1]]
        if sl.body >= 0:
            return False
        sl.pos = pos
        sl.rot = rot
        return True

    def handles(self, prefab: Int) -> List[UInt64]:
        """The live copies of `prefab`, by slot."""
        var out = List[UInt64]()
        for i in range(len(self.pools[prefab].slots)):
            ref sl = self.pools[prefab].slots[i]
            if sl.alive:
                out.append(pack_handle(prefab, i, sl.gen))
        return out^

    def tick(mut self, mut world: EmbedWorld) raises -> Int:
        """One simulation tick of lifetimes; returns how many copies expired (despawned in prefab, slot order)."""
        var n = 0
        for p in range(len(self.pools)):
            for i in range(len(self.pools[p].slots)):
                ref sl = self.pools[p].slots[i]
                if sl.alive and sl.left > 0:
                    sl.left -= 1
                    if sl.left == 0:
                        _ = self.despawn(world, pack_handle(p, i, sl.gen))
                        n += 1
        return n

    def draw_items(self, world: EmbedWorld, mut out: List[DrawItem]) raises:
        """One DrawItem per live copy, in (prefab, slot) order."""
        for p in range(len(self.pools)):
            ref pf = self.pools[p].prefab
            var kind = 1 if pf.shape == SHAPE_SPHERE else 0
            var half = Vec3(pf.size[0], 0.0, 0.0, 0.0) if pf.shape == SHAPE_SPHERE else pf.size
            for i in range(len(self.pools[p].slots)):
                ref sl = self.pools[p].slots[i]
                if not sl.alive:
                    continue
                var pos = sl.pos
                var rot = sl.rot
                if sl.body >= 0:
                    var st = world.state(sl.body)
                    pos = st.pos
                    rot = st.rot
                out.append(DrawItem(kind, pos, Float64(rot.x), Float64(rot.y), Float64(rot.z), Float64(rot.w), half, pf.color, pf.mesh_id, -1, pf.material))

    def take_cues(mut self) -> List[SoundCue]:
        var out = self.cues^
        self.cues = List[SoundCue]()
        return out^

    def hash(self) -> UInt64:
        """Over every slot's state and the counters (bodies are in the world's own hash)."""
        var h = UInt64(0xCBF29CE484222325)
        for p in range(len(self.pools)):
            for i in range(len(self.pools[p].slots)):
                ref sl = self.pools[p].slots[i]
                h = (h ^ UInt64(1 if sl.alive else 0)) * UInt64(0x100000001B3)
                h = (h ^ UInt64(sl.gen)) * UInt64(0x100000001B3)
                h = (h ^ UInt64(sl.body)) * UInt64(0x100000001B3)
                h = (h ^ UInt64(sl.left)) * UInt64(0x100000001B3)
        for v in [self.dropped, self.spawned, self.despawned]:
            h = (h ^ UInt64(v)) * UInt64(0x100000001B3)
        return h
