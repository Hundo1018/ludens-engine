# tier: unit
"""Run-time asset streaming (ludens-engine #154): game/streaming.mojo `StreamSet` with `LatencyLoader`.

- Order: placeholders first, then visible before hidden, near before far; the full level only within `full_within`.
- Budgets: bytes in flight never above `inflight_cap` (except one request alone), bytes applied per tick never above
  `apply_cap` (except one delivery alone), resident bytes back under `memory_cap` after each tick.
- Eviction: only assets not wanted this tick, least recently wanted first, full before placeholder.
- A stale delivery (for a request that was evicted) is dropped.
- A large scene: 4 096 assets on a 64 x 64 grid, the camera flying across in 1 200 ticks; latency from request to
  visible, bytes per tick, resident bytes, and the cost of `plan` + `apply` per tick, measured. The same run twice gives
  the same hash.
`pixi run -e wasm test-streaming`."""
from std.time import perf_counter_ns
from game.asset_files import ASSET_FAILED, ASSET_MISSING, ASSET_OK, MAX_ASSET_BYTES, AssetRequest, AssetResult
from game.streaming import StreamLevel, LatencyLoader, StreamRequest, StreamSet


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
        else:
            self.failed += 1
            print("  [FAIL]", label)


def test_order(mut c: Check) raises:
    var s = StreamSet(inflight_cap=1 << 30, apply_cap=1 << 30, memory_cap=1 << 30)
    var far = s.add("far", 10, 100, full_within=50)
    var near = s.add("near", 10, 100, full_within=50)
    var hidden = s.add("hidden", 10, 100, full_within=50)
    s.apply(0)
    s.want(far, 40, True)
    s.want(near, 5, True)
    s.want(hidden, 1, False)
    var r = s.plan()
    c.ok(len(r) == 3 and r[0].id == near and r[1].id == far and r[2].id == hidden, "visible near, visible far, hidden")
    c.ok(r[0].level == StreamLevel.low and r[0].bytes == 10, "placeholders first")
    for q in r:
        s.deliver(q.seq, q.id, q.level, List[UInt8](length=q.bytes, fill=1))
    s.apply(1)
    c.ok(s.level(near) == StreamLevel.low and s.level(far) == StreamLevel.low, "placeholders applied at the tick boundary")
    s.want(far, 60, True)
    s.want(near, 5, True)
    s.want(hidden, 1, False)
    var r2 = s.plan()
    c.ok(len(r2) == 2 and r2[0].id == near and r2[1].id == hidden and r2[0].level == StreamLevel.full, "full only within full_within")
    var again = s.plan()
    c.ok(len(again) == 0, "a pending request is not sent twice")


def test_budgets(mut c: Check) raises:
    var s = StreamSet(inflight_cap=250, apply_cap=150, memory_cap=400)
    for i in range(8):
        _ = s.add("a" + String(i), 100, 100, full_within=-1)  # placeholders only
    s.apply(0)
    for i in range(8):
        s.want(i, i, True)
    var r = s.plan()
    c.ok(len(r) == 2, "two of 100 bytes fit 250 in flight, got " + String(len(r)))
    for q in r:
        s.deliver(q.seq, q.id, q.level, List[UInt8](length=q.bytes, fill=1))
    s.apply(1)
    c.ok(s.level(0) == StreamLevel.low and s.level(1) == StreamLevel.none, "150 a tick: one applied, one waits")
    s.apply(2)
    c.ok(s.level(1) == StreamLevel.low and s.stats.max_applied_per_tick == 100, "the other on the next tick")
    # one request larger than the cap still goes alone
    var big = StreamSet(inflight_cap=50, apply_cap=50, memory_cap=1000)
    _ = big.add("big", 300, 300, full_within=-1)
    big.apply(0)
    big.want(0, 0, True)
    var rb = big.plan()
    c.ok(len(rb) == 1, "a request above the cap goes when nothing is in flight")
    big.deliver(rb[0].seq, 0, StreamLevel.low, List[UInt8](length=300, fill=1))
    big.apply(1)
    c.ok(big.level(0) == StreamLevel.low, "and is applied alone")


def test_evict(mut c: Check) raises:
    var s = StreamSet(inflight_cap=1 << 30, apply_cap=1 << 30, memory_cap=250)
    for i in range(3):
        _ = s.add("a" + String(i), 10, 100, full_within=100)
    # tick 0: load a0 and a1 fully; tick 5: only a2 wanted
    for t in range(4):
        s.apply(t)
        s.want(0, 0, True)
        s.want(1, 0, True)
        for q in s.plan():
            s.deliver(q.seq, q.id, q.level, List[UInt8](length=q.bytes, fill=1))
    c.ok(s.level(0) == StreamLevel.full and s.level(1) == StreamLevel.full and s.resident == 220, "two full, 220 bytes")
    s.apply(4)
    s.want(1, 0, True)
    s.want(2, 0, True)
    for q in s.plan():
        s.deliver(q.seq, q.id, q.level, List[UInt8](length=q.bytes, fill=1))
    s.apply(5)
    s.want(1, 0, True)
    s.want(2, 0, True)
    for q in s.plan():
        s.deliver(q.seq, q.id, q.level, List[UInt8](length=q.bytes, fill=1))
    s.apply(6)
    c.ok(s.level(2) == StreamLevel.full and s.level(0) == StreamLevel.low and s.level(1) == StreamLevel.full, "the one not wanted drops to its placeholder")
    c.ok(s.resident <= 250 and s.stats.evicted_full == 1, "under the cap, one eviction; resident " + String(s.resident))
    # stale delivery: request a0's full, evict a0 before it arrives
    s.want(0, 0, True)
    var r = s.plan()
    var seq0 = -1
    for q in r:
        if q.id == 0:
            seq0 = q.seq
    s.apply(7)  # a0 not wanted at 7 -> it is evicted to NONE when over cap; force it:
    s.assets[0].pending = StreamLevel.none
    s.deliver(seq0, 0, StreamLevel.full, List[UInt8](length=100, fill=1))
    s.apply(8)
    c.ok(s.stats.dropped == 1 and s.level(0) != StreamLevel.full, "a delivery for a request no longer pending is dropped")


def _scene(mut c: Check, report: Bool) raises -> UInt64:
    comptime N = 64
    comptime LOW = 4 * 1024
    comptime FULL = 256 * 1024
    var s = StreamSet(inflight_cap=4 * 1024 * 1024, apply_cap=1024 * 1024, memory_cap=48 * 1024 * 1024)
    for i in range(N * N):
        _ = s.add("tile" + String(i), LOW, FULL, full_within=8)
    var loader = LatencyLoader(bandwidth=2 * 1024 * 1024, latency=3)  # 2 MB a tick: 120 MB/s at 60 Hz
    var cost = List[Int]()
    var max_inflight = 0
    var over = 0
    var missing = 0  # visible tiles drawn with nothing (no placeholder yet)
    for t in range(1200):
        loader.tick(t, s)
        var t0 = perf_counter_ns()
        s.apply(t)
        var cx = t * N // 1200
        var cy = N // 2
        for y in range(max(0, cy - 12), min(N, cy + 13)):
            for x in range(max(0, cx - 12), min(N, cx + 13)):
                var d = max(abs(x - cx), abs(y - cy))
                var vis = x >= cx - 2  # looking along +x
                s.want(y * N + x, d, vis)
        var r = s.plan()
        var t1 = perf_counter_ns()
        cost.append(Int(t1 - t0))
        loader.submit(r)
        max_inflight = max(max_inflight, s.inflight)
        if s.resident > s.memory_cap:
            over += 1
        if t > 120:
            for y in range(cy - 2, cy + 3):
                for x in range(cx, min(N, cx + 3)):
                    if s.level(y * N + x) == StreamLevel.none:
                        missing += 1
    c.ok(s.stats.max_applied_per_tick <= 1024 * 1024, "applied per tick <= 1 MB, max " + String(s.stats.max_applied_per_tick))
    c.ok(max_inflight <= 4 * 1024 * 1024, "in flight <= 4 MB, max " + String(max_inflight))
    c.ok(over == 0, "resident under 48 MB after every tick")
    c.ok(s.stats.evicted_full > 0, "the flight evicts behind the camera")
    if report:
        sort(cost)
        var ll = s.stats.latency_low.copy()
        var lf = s.stats.latency_full.copy()
        sort(ll)
        sort(lf)
        print("streaming: 4096 tiles, 1200 ticks: requests", s.stats.requests, "applied", s.stats.applied,
              "evicted full", s.stats.evicted_full, "low", s.stats.evicted_low)
        print("streaming: placeholder latency ticks p50", ll[len(ll) // 2], "p95", ll[len(ll) * 95 // 100], "max", ll[len(ll) - 1])
        print("streaming: full latency ticks p50", lf[len(lf) // 2], "p95", lf[len(lf) * 95 // 100], "max", lf[len(lf) - 1])
        print("streaming: max applied a tick", s.stats.max_applied_per_tick, "bytes, max resident", s.stats.max_resident, "held back for memory", s.stats.skipped_memory,
              "max in flight", max_inflight)
        print("streaming: visible near tiles with nothing drawn (after tick 120):", missing)
        print("streaming: plan + apply per tick us p50", cost[len(cost) // 2] // 1000, "p99", cost[len(cost) * 99 // 100] // 1000,
              "max", cost[len(cost) - 1] // 1000)
    return s.hash()


def _answer(mut s: StreamSet, reqs: List[AssetRequest], status: Int, size: Int) raises:
    for r in reqs:
        s.deliver_file(AssetResult(r.id, status, List[UInt8](length=size if status == ASSET_OK else 0, fill=7)))


def _step(mut s: StreamSet, t: Int) raises -> List[AssetRequest]:
    s.apply(t)
    s.want(0, 0, True)
    return s.plan_files()


def _one() raises -> StreamSet:
    var s = StreamSet(inflight_cap=1000, apply_cap=1000, memory_cap=1000)
    _ = s.add_files("a_s.bin", 10, "a.bin", 100, full_within=5)
    return s^


def test_files(mut c: Check) raises:
    """Assets that are files of the pack: names, and what happens when a file is gone, broken or comes late."""
    var s = _one()
    var r = _step(s, 0)
    c.ok(len(r) == 1 and r[0].name == "a_s.bin", "the stand-in is asked for first")
    _answer(s, r, ASSET_OK, 10)
    r = _step(s, 1)
    c.ok(s.level(0) == .low and len(r) == 1 and r[0].name == "a.bin", "then the full file")
    _answer(s, r, ASSET_OK, 100)
    r = _step(s, 2)
    c.ok(s.level(0) == .full and len(r) == 0 and s.inflight == 0 and s.resident == 110, "both held, nothing more asked")
    # a read that fails: asked again after 60 ticks, then 120, 240 ... 3840 at most, and no more often
    s = _one()
    var at = List[Int]()
    for t in range(20000):
        r = _step(s, t)
        if len(r) > 0:
            at.append(t)
        _answer(s, r, ASSET_FAILED, 0)
    var gaps = List[Int]()
    for i in range(1, len(at)):
        gaps.append(at[i] - at[i - 1])
    var want: List[Int] = [61, 121, 241, 481, 961, 1921, 3841, 3841, 3841, 3841]
    c.ok(gaps == want, "a failing read backs off, got " + String(gaps))
    c.ok(s.inflight == 0 and s.stats.failed == len(at) and s.level(0) == .none, "nothing stays in flight")
    _answer(s, _step(s, 30000), ASSET_OK, 10)
    s.apply(30001)
    c.ok(s.level(0) == .low and s.assets[0].fails == 0, "and recovers when the file can be read again")
    # a file that is gone is not asked for again: the other level serves alone
    s = _one()
    _answer(s, _step(s, 0), ASSET_MISSING, 0)
    r = _step(s, 1)
    c.ok(len(r) == 1 and r[0].name == "a.bin", "no stand-in in the pack: the full file at once")
    _answer(s, r, ASSET_OK, 100)
    r = _step(s, 2)
    c.ok(s.level(0) == .full and len(r) == 0, "shown without a stand-in")
    for t in range(3, 6):  # unwanted and over the cap: dropped to nothing, not to a stand-in that is not there
        s.memory_cap = 50
        s.apply(t)
    c.ok(s.level(0) == .none and s.resident == 0, "evicted to nothing, resident " + String(s.resident))
    s = _one()
    _answer(s, _step(s, 0), ASSET_OK, 10)
    _answer(s, _step(s, 1), ASSET_MISSING, 0)
    var more = 0
    for t in range(2, 500):
        more += len(_step(s, t))
    c.ok(more == 0 and s.level(0) == .low, "no full file: the stand-in stays, asked " + String(more) + " times more")
    # both gone
    s = _one()
    _answer(s, _step(s, 0), ASSET_MISSING, 0)
    _answer(s, _step(s, 1), ASSET_MISSING, 0)
    more = 0
    for t in range(2, 500):
        more += len(_step(s, t))
    c.ok(more == 0 and s.level(0) == .none and s.inflight == 0, "neither file: nothing is asked for again")
    # an answer nobody asked for, and the same answer twice
    s = _one()
    r = _step(s, 0)
    _answer(s, r, ASSET_OK, 10)
    var raised = 0
    for id in [r[0].id, 999, -1]:
        try:
            s.deliver_file(AssetResult(id, ASSET_OK, List[UInt8](length=10, fill=0)))
        except:
            raised += 1
    c.ok(raised == 3, "an answer without a request raises")
    raised = 0
    try:
        _ = s.add_files("b_s.bin", 10, "b.bin", MAX_ASSET_BYTES + 1, full_within=1)
    except:
        raised = 1
    _ = s.add_files("c_s.bin", 10, "c.bin", MAX_ASSET_BYTES, full_within=1)
    c.ok(raised == 1, "a file no host can bring is refused when it is added")


def main() raises:
    var c = Check()
    test_order(c)
    test_budgets(c)
    test_evict(c)
    test_files(c)
    var h1 = _scene(c, True)
    var h2 = _scene(c, False)
    c.ok(h1 == h2, "the same flight twice hashes the same")
    print("streaming: hash", h1)
    print("streaming: ", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("streaming: " + String(c.failed) + " checks failed")
