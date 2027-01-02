"""Run-time asset streaming (ludens-engine #154): what to load next by distance and visibility, a placeholder until the
full asset arrives, per-tick byte budgets, a memory cap with eviction, and results applied only at tick boundaries.

`StreamSet` keeps, per asset, two levels: a small placeholder (`StreamLevel.low`: a low mip, a low LOD) and the full asset
(`StreamLevel.full`). Each frame the game says which assets it would draw and how far they are (`want`), then:

1. `plan()` returns the requests to send now: placeholders before full assets, visible before hidden, near before far,
   lower id first on a tie; at most `inflight_cap` bytes in flight (one request may exceed it when nothing is in
   flight, so a large asset is not starved), and only what fits `memory_cap` beside the assets wanted this tick and
   those on their way (a full level that does not fit is skipped; the placeholder stays).
2. The loader fetches in the background. In a game that is the host: `plan_files()` gives the plan as the requests of
   `GameMode.asset_requests`, and `deliver_file(result)` takes what `GameMode.asset_result` brings (game/asset_files.mojo). In
   tests it is `LatencyLoader` (a fixed bandwidth and latency, deterministic), which calls `deliver`. A level that could not be
   read (`fail`) is asked for again after 1 s, then 2, 4, up to 64 s; one the pack does not have, never.
3. `apply(tick)` moves delivered data into the set at the tick boundary, in request order, up to `apply_cap` bytes a
   tick (the upload budget: what spreads frame-time spikes); the rest waits for the next tick.
4. When the resident bytes exceed `memory_cap`, assets not wanted this frame are evicted, the least recently wanted
   first: full assets drop to their placeholder, then placeholders go. If that is not enough, wanted assets drop from
   full to their placeholder, hidden and far first: a placeholder for every wanted asset comes before full detail.

`level(id)` is what the renderer draws (0 = nothing yet). Nothing here is read by the simulation, so streaming timing
cannot change the game's numbers; with `LatencyLoader` the whole sequence is reproducible and `hash()` covers it.
`stats` holds the measurements: request to visible in ticks, bytes applied per tick, resident bytes, evictions.

Standard library and game/asset_files.mojo only."""
from std.collections import Dict
from game.asset_files import ASSET_FAILED, ASSET_MISSING, ASSET_OK, MAX_ASSET_BYTES, AssetRequest, AssetResult

comptime RETRY_TICKS = 60  # before a failed level is asked for again; doubled with every failure in a row, 64 times this at most


enum StreamLevel(Equatable, ImplicitlyCopyable, Writable):
    """How much of an asset is loaded."""

    case none
    case low
    case full

    def code(self) -> Int:
        match self:
            case .none:
                return 0
            case .low:
                return 1
            case .full:
                return 2

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .none
            case 1:
                return .low
            case 2:
                return .full
            case _:
                raise Error(String("stream level ", code))



@fieldwise_init
struct StreamRequest(Copyable, ImplicitlyCopyable, Movable):
    var seq: Int  # request order; delivery is applied in this order
    var id: Int
    var level: StreamLevel
    var bytes: Int  # the expected size


struct _Asset(Copyable, Movable):
    var name: String
    var low_bytes: Int
    var full_bytes: Int
    var level: StreamLevel
    var pending: StreamLevel  # level requested and not yet applied
    var pending_seq: Int
    var requested_tick: Int
    var low_data: List[UInt8]
    var full_data: List[UInt8]
    var wanted_tick: Int  # last tick `want` named it, -1 = never
    var distance: Int  # from the last `want`
    var visible: Bool
    var full_within: Int  # load the full level within this distance
    var low_file: String  # the packed files of `add_files`
    var full_file: String
    var fails: Int  # failures in a row
    var retry_at: Int  # not asked for before this tick
    var no_low: Bool  # the pack has no such file: never asked for again
    var no_full: Bool

    def __init__(out self, name: String, low_bytes: Int, full_bytes: Int, full_within: Int):
        self.name = name
        self.low_bytes = low_bytes
        self.full_bytes = full_bytes
        self.level = .none
        self.pending = .none
        self.pending_seq = -1
        self.requested_tick = -1
        self.low_data = List[UInt8]()
        self.full_data = List[UInt8]()
        self.wanted_tick = -1
        self.distance = 0
        self.visible = False
        self.full_within = full_within
        self.low_file = String()
        self.full_file = String()
        self.fails = 0
        self.retry_at = 0
        self.no_low = False
        self.no_full = False

    def drop_full(mut self):
        self.full_data = List[UInt8]()
        self.level = .low if len(self.low_data) > 0 else .none


struct _Delivery(Copyable, Movable):
    var seq: Int
    var id: Int
    var level: StreamLevel
    var data: List[UInt8]
    var status: Int  # ASSET_OK, or why there is no data

    def __init__(out self, seq: Int, id: Int, level: StreamLevel, var data: List[UInt8], status: Int = ASSET_OK):
        self.seq = seq
        self.id = id
        self.level = level
        self.data = data^
        self.status = status


struct StreamStats(Copyable, Movable):
    var requests: Int
    var applied: Int
    var evicted_full: Int
    var evicted_low: Int
    var over_cap_ticks: Int  # ticks the wanted assets alone exceeded the memory cap
    var max_applied_per_tick: Int
    var max_resident: Int
    var latency_low: List[Int]  # request to applied, in ticks, per placeholder
    var latency_full: List[Int]
    var dropped: Int  # deliveries for a request that is no longer pending (evicted or replaced)
    var skipped_memory: Int  # requests `plan` held back because they would not fit the memory cap
    var failed: Int  # requests that brought nothing (`fail`)

    def __init__(out self):
        self.requests = 0
        self.applied = 0
        self.evicted_full = 0
        self.evicted_low = 0
        self.over_cap_ticks = 0
        self.max_applied_per_tick = 0
        self.max_resident = 0
        self.latency_low = List[Int]()
        self.latency_full = List[Int]()
        self.dropped = 0
        self.skipped_memory = 0
        self.failed = 0


def _key(visible: Bool, level: StreamLevel, distance: Int) -> Int:
    """Smaller first: placeholders before full, visible before hidden, near before far."""
    return (0 if level == .low else 2) * (1 << 50) + (0 if visible else 1) * (1 << 49) + max(0, distance)


def _before(keys: List[Int], a: Int, b: Int) -> Bool:
    return keys[a] < keys[b] or (keys[a] == keys[b] and a < b)


def _sort_by_key(mut idx: List[Int], keys: List[Int]):
    """Sort `idx` by (keys[i], i): a bottom-up merge sort, the same order everywhere, O(n log n)."""
    var n = len(idx)
    var tmp = List[Int](length=n, fill=0)
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var i = lo
            var j = mid
            var k = lo
            while i < mid and j < hi:
                if _before(keys, idx[j], idx[i]):
                    tmp[k] = idx[j]
                    j += 1
                else:
                    tmp[k] = idx[i]
                    i += 1
                k += 1
            while i < mid:
                tmp[k] = idx[i]
                i += 1
                k += 1
            while j < hi:
                tmp[k] = idx[j]
                j += 1
                k += 1
            lo = hi
        for x in range(n):
            idx[x] = tmp[x]
        width *= 2


struct StreamSet(Movable):
    var assets: List[_Asset]
    var inflight_cap: Int  # bytes requested and not yet delivered
    var apply_cap: Int  # bytes applied per tick
    var memory_cap: Int  # resident bytes
    var tick_now: Int
    var seq: Int
    var inflight: Int
    var resident: Int
    var queue: List[_Delivery]
    var asked: Dict[Int, Int]  # `plan_files`: request -> asset
    var stats: StreamStats

    def __init__(out self, inflight_cap: Int, apply_cap: Int, memory_cap: Int):
        self.assets = List[_Asset]()
        self.inflight_cap = inflight_cap
        self.apply_cap = apply_cap
        self.memory_cap = memory_cap
        self.tick_now = 0
        self.seq = 0
        self.inflight = 0
        self.resident = 0
        self.queue = List[_Delivery]()
        self.asked = Dict[Int, Int]()
        self.stats = StreamStats()

    def add(mut self, name: String, low_bytes: Int, full_bytes: Int, full_within: Int) raises -> Int:
        """Register an asset: its placeholder and full sizes, and the distance within which the full level is wanted."""
        if low_bytes <= 0 or full_bytes < low_bytes:
            raise Error("StreamSet.add " + name + ": need 0 < low_bytes <= full_bytes")
        self.assets.append(_Asset(name, low_bytes, full_bytes, full_within))
        return len(self.assets) - 1

    def add_files(mut self, low_file: String, low_bytes: Int, full_file: String, full_bytes: Int, full_within: Int) raises -> Int:
        """`add` for an asset whose levels are two packed files, as `GameMode.on_listed` named them, with their sizes.
        Raises for a file over MAX_ASSET_BYTES: no host would bring it."""
        if max(low_bytes, full_bytes) > MAX_ASSET_BYTES:
            raise Error("StreamSet: " + (full_file if full_bytes > MAX_ASSET_BYTES else low_file) + " is over " + String(MAX_ASSET_BYTES) + " bytes")
        var id = self.add(full_file, low_bytes, full_bytes, full_within)
        self.assets[id].low_file = low_file
        self.assets[id].full_file = full_file
        return id

    def want(mut self, id: Int, distance: Int, visible: Bool):
        """The game would draw `id` this tick, `distance` away (any integer unit, the same as `full_within`)."""
        ref a = self.assets[id]
        a.wanted_tick = self.tick_now
        a.distance = distance
        a.visible = visible

    def level(self, id: Int) -> StreamLevel:
        return self.assets[id].level

    def data(self, id: Int) -> List[UInt8]:
        """A copy of the bytes of the level `level(id)` shows."""
        ref a = self.assets[id]
        return a.full_data.copy() if a.level == .full else a.low_data.copy()

    def name(self, id: Int) -> String:
        return self.assets[id].name

    def plan(mut self) -> List[StreamRequest]:
        """Requests to send now (see the module docstring); each is pending until delivered and applied."""
        var cand = List[Int]()  # asset ids
        var lv = List[StreamLevel]()  # per asset: the level to request
        var keys = List[Int](length=len(self.assets), fill=0)
        for i in range(len(self.assets)):
            ref a = self.assets[i]
            var want_level = StreamLevel.none
            if a.wanted_tick == self.tick_now and a.pending == .none and self.tick_now >= a.retry_at:
                if a.level == .none and not a.no_low:
                    want_level = .low
                elif a.level != .full and a.distance <= a.full_within and not a.no_full:
                    want_level = .full
            lv.append(want_level)
            if want_level != .none:
                keys[i] = _key(a.visible, want_level, a.distance)
                cand.append(i)
        _sort_by_key(cand, keys)
        # room: the cap less what stays (resident and wanted now) and what is on its way
        # (placeholders may push out full levels of wanted assets, see `_evict`; full levels may not)
        var room = self.memory_cap - self.inflight
        var room_low = room
        for i in range(len(self.assets)):
            ref a = self.assets[i]
            if a.wanted_tick == self.tick_now:
                room -= len(a.full_data) + len(a.low_data)
                room_low -= len(a.low_data)
        var out = List[StreamRequest]()
        for i in cand:
            ref a = self.assets[i]
            var b = a.low_bytes if lv[i] == .low else a.full_bytes
            if self.inflight + b > self.inflight_cap and self.inflight > 0:
                break
            if b > (room_low if lv[i] == .low else room):
                self.stats.skipped_memory += 1
                continue  # a smaller placeholder further on may still fit
            room -= b
            room_low -= b
            a.pending = lv[i]
            a.pending_seq = self.seq
            a.requested_tick = self.tick_now
            out.append(StreamRequest(self.seq, i, lv[i], b))
            self.seq += 1
            self.inflight += b
            self.stats.requests += 1
        return out^

    def plan_files(mut self) -> List[AssetRequest]:
        """`plan()` as the requests `GameMode.asset_requests` returns, for assets made with `add_files`."""
        var out = List[AssetRequest]()
        for r in self.plan():
            ref a = self.assets[r.id]
            self.asked[r.seq] = r.id
            out.append(AssetRequest(r.seq, a.low_file if r.level == .low else a.full_file))
        return out^

    def deliver_file(mut self, var result: AssetResult) raises:
        """What `GameMode.asset_result` brought for a request of `plan_files`; applied at the next `apply`."""
        if result.id not in self.asked:
            raise Error("StreamSet: no request " + String(result.id))
        var id = self.asked.pop(result.id)
        var level = self.assets[id].pending
        if result.status == ASSET_OK:
            self.deliver(result.id, id, level, result.take())
        else:
            self.fail(result.id, id, level, missing=result.status == ASSET_MISSING)

    def fail(mut self, seq: Int, id: Int, level: StreamLevel, missing: Bool = False):
        """Request `seq` brought nothing: the asset stays at the level it has, and is asked for again later unless `missing`."""
        self.queue.append(_Delivery(seq, id, level, List[UInt8](), ASSET_MISSING if missing else ASSET_FAILED))

    def deliver(mut self, seq: Int, id: Int, level: StreamLevel, var data: List[UInt8]):
        """The loader has the bytes of request `seq`; they are applied at the next `apply`. Call it from the thread
        that runs the ticks (the page's event loop, between ticks), never from a worker."""
        self.queue.append(_Delivery(seq, id, level, data^))

    def apply(mut self, tick: Int):
        """The tick boundary: apply delivered data in request order within `apply_cap`, evict over the memory cap, and
        start tick `tick` (whose `want` calls follow)."""
        # deliveries in request order
        var order = List[Int]()
        var keys = List[Int](length=len(self.queue), fill=0)
        for i in range(len(self.queue)):
            order.append(i)
            keys[i] = self.queue[i].seq
        _sort_by_key(order, keys)
        var used = 0
        var keep = List[_Delivery]()
        var stop = False
        for i in order:
            ref d = self.queue[i]
            ref a = self.assets[d.id]
            if a.pending != d.level or a.pending_seq != d.seq:
                self.stats.dropped += 1
                continue
            if d.status != ASSET_OK:
                self.inflight -= a.low_bytes if d.level == .low else a.full_bytes
                a.pending = .none
                a.pending_seq = -1
                self.stats.failed += 1
                if d.status == ASSET_MISSING:
                    if d.level == .low:
                        a.no_low = True
                    else:
                        a.no_full = True
                else:
                    a.retry_at = tick + (RETRY_TICKS << min(a.fails, 6))
                    a.fails += 1
                continue
            var n = len(d.data)
            if stop or (used + n > self.apply_cap and used > 0):
                stop = True
                var later = _Delivery(d.seq, d.id, d.level, List[UInt8]())
                swap(later.data, d.data)
                keep.append(later^)
                continue
            used += n
            self.inflight -= a.low_bytes if d.level == .low else a.full_bytes
            if d.level == .low:
                swap(a.low_data, d.data)
                self.stats.latency_low.append(tick - a.requested_tick)
            else:
                swap(a.full_data, d.data)
                self.stats.latency_full.append(tick - a.requested_tick)
            self.resident += n
            a.level = d.level
            a.pending = .none
            a.pending_seq = -1
            a.fails = 0
            self.stats.applied += 1
        self.queue = keep^
        self.stats.max_applied_per_tick = max(self.stats.max_applied_per_tick, used)
        self._evict()
        self.stats.max_resident = max(self.stats.max_resident, self.resident)
        self.tick_now = tick

    def _evict(mut self):
        if self.resident <= self.memory_cap:
            return
        # not wanted last tick, least recently wanted first; full before low
        var cand = List[Int]()
        var keys = List[Int](length=len(self.assets), fill=0)
        for i in range(len(self.assets)):
            ref a = self.assets[i]
            if a.level != .none and a.wanted_tick < self.tick_now:
                cand.append(i)
                keys[i] = a.wanted_tick
        _sort_by_key(cand, keys)
        for pass_level in [StreamLevel.full, StreamLevel.low]:
            for i in cand:
                if self.resident <= self.memory_cap:
                    return
                ref a = self.assets[i]
                if a.level != pass_level:
                    continue
                if pass_level == .full:
                    self.resident -= len(a.full_data)
                    a.drop_full()
                    self.stats.evicted_full += 1
                else:
                    self.resident -= len(a.low_data)
                    a.low_data = List[UInt8]()
                    a.level = .none
                    self.stats.evicted_low += 1
        if self.resident <= self.memory_cap:
            return
        # still over: full levels of wanted assets, hidden and far first (the placeholders stay)
        var wanted = List[Int]()
        var wkeys = List[Int](length=len(self.assets), fill=0)
        for i in range(len(self.assets)):
            ref a = self.assets[i]
            if a.level == .full and a.wanted_tick >= self.tick_now:
                wanted.append(i)
                wkeys[i] = -_key(a.visible, .full, a.distance)
        _sort_by_key(wanted, wkeys)
        for i in wanted:
            if self.resident <= self.memory_cap:
                return
            ref a = self.assets[i]
            self.resident -= len(a.full_data)
            a.drop_full()
            self.stats.evicted_full += 1
        if self.resident > self.memory_cap:
            self.stats.over_cap_ticks += 1

    def hash(self) -> UInt64:
        var h = UInt64(0xCBF29CE484222325)
        for i in range(len(self.assets)):
            h = (h ^ UInt64(self.assets[i].level.code() * 4 + self.assets[i].pending.code())) * 0x100000001B3
        h = (h ^ UInt64(self.resident)) * 0x100000001B3
        h = (h ^ UInt64(self.seq)) * 0x100000001B3
        return h


struct LatencyLoader(Movable):
    """A loader with a fixed bandwidth (bytes per tick, shared by the requests in order) and a fixed latency (ticks), so a
    streaming run is reproducible. The data of a level is `bytes` copies of a byte made from the id and the level."""

    var bandwidth: Int
    var latency: Int
    var reqs: List[StreamRequest]
    var got: List[Int]  # bytes received per request
    var done_at: List[Int]  # tick its last byte arrived, -1 = not yet

    def __init__(out self, bandwidth: Int, latency: Int):
        self.bandwidth = bandwidth
        self.latency = latency
        self.reqs = List[StreamRequest]()
        self.got = List[Int]()
        self.done_at = List[Int]()

    def submit(mut self, reqs: List[StreamRequest]):
        for r in reqs:
            self.reqs.append(r)
            self.got.append(0)
            self.done_at.append(-1)

    def tick(mut self, tick: Int, mut set: StreamSet):
        """Download for one tick, then deliver what has waited out its latency."""
        var left = self.bandwidth
        for i in range(len(self.reqs)):
            if left <= 0:
                break
            if self.done_at[i] >= 0:
                continue
            var take = min(left, self.reqs[i].bytes - self.got[i])
            self.got[i] += take
            left -= take
            if self.got[i] == self.reqs[i].bytes:
                self.done_at[i] = tick
        var keep = List[StreamRequest]()
        var keep_got = List[Int]()
        var keep_done = List[Int]()
        for i in range(len(self.reqs)):
            ref r = self.reqs[i]
            if self.done_at[i] >= 0 and tick - self.done_at[i] >= self.latency:
                var b = UInt8((r.id * 7 + r.level.code()) & 0xFF)
                set.deliver(r.seq, r.id, r.level, List[UInt8](length=r.bytes, fill=b))
            else:
                keep.append(r)
                keep_got.append(self.got[i])
                keep_done.append(self.done_at[i])
        self.reqs = keep^
        self.got = keep_got^
        self.done_at = keep_done^

    def pending(self) -> Int:
        return len(self.reqs)
