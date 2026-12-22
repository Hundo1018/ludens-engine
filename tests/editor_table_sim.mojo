"""Editor step 14b: the drop simulation (editor/table_sim.mojo) against the geometric distribution it must follow."""

from editor.table_sim import SIM_CAP, geometric_percentile, loot_sequence, loot_sim, loot_sim_start, loot_table, run_seed
from std.time import perf_counter_ns

comptime WEB_WORST_RUN = 114  # native, 2026-12-22; scripts/editor_web_check.mjs wants the same from wasm64


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def weights_of(*w: Int) -> List[Int]:
    var out = List[Int]()
    for x in w:
        out.append(x)
    return out^


def main() raises:
    var c = Check()
    print("a 10 % drop, 10000 runs")
    var w = weights_of(10, 30, 60)  # target 0: 10 %
    var t0 = perf_counter_ns()
    var s = loot_sim(w, 0, 10000, 7)
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    var p50 = s.percentile(0.5)
    var p90 = s.percentile(0.9)
    var p99 = s.percentile(0.99)
    var g50 = geometric_percentile(0.1, 0.5)
    var g90 = geometric_percentile(0.1, 0.9)
    var g99 = geometric_percentile(0.1, 0.99)
    c.ok(abs(s.chance - 0.1) < 1e-12, "chance 10 / 100 = " + String(s.chance))
    c.ok(abs(s.mean - 10.0) < 0.3, "mean kills " + String(s.mean) + " (theory 10)")
    c.ok(abs(p50 - g50) <= 1 and abs(p90 - g90) <= 2 and abs(p99 - g99) <= 4,
        "median / 90 % / 99 %: " + String(p50) + " / " + String(p90) + " / " + String(p99) + " (theory " + String(g50) + " / " + String(g90) + " / " + String(g99) + ")")
    c.ok(ms < 1000, "10000 runs in " + String(ms) + " ms")
    var seq = loot_sequence(w, 7, s.worst_run, s.kills[s.worst_run])
    var others = 0
    for i in range(len(seq) - 1):
        if seq[i] != 0:
            others += 1
    c.ok(s.kills[s.worst_run] == p99 and len(seq) == p99 and seq[len(seq) - 1] == 0 and others == p99 - 1,
        "the worst 1 % run replays from its seed: " + String(len(seq)) + " drops, the target last and only there")
    var again = loot_sim(w, 0, 10000, 7)
    var same = True
    for i in range(10000):
        if again.kills[i] != s.kills[i]:
            same = False
            break
    c.ok(same, "the same seed gives the same 10000 runs")
    var other = loot_sim(w, 0, 10000, 8)
    c.ok(abs(other.percentile(0.99) - g99) <= 4, "another seed: 99 % " + String(other.percentile(0.99)))

    print("the draws are LootTable.roll's")
    var big = List[Int]()
    var bsum = 0
    for i in range(600):
        big.append((i * 37) % 101)
        bsum += (i * 37) % 101
    var lt = loot_table(big)
    var diff = 0
    for r in range(50):
        var a = lt.roll(run_seed(9, r), 200)
        var b = loot_sequence(big, 9, r, 200)
        for i in range(200):
            if a[i][0] != b[i]:
                diff += 1
    c.ok(diff == 0, "600 entries, 50 runs x 200 draws: the same entries as LootTable.roll (" + String(diff) + " differ)")
    t0 = perf_counter_ns()
    var slow = loot_sim(big, 1, 10000, 1)  # w001: 37 of the sum, about 0.12 %
    ms = Float64(perf_counter_ns() - t0) / 1e6
    var gb = geometric_percentile(slow.chance, 0.99)
    c.ok(abs(slow.percentile(0.99) - gb) <= gb // 20, "a 0.12 % drop in 600 entries: 99 % " + String(slow.percentile(0.99)) + " (theory " + String(gb) + "), mean " + String(slow.mean) + ", 10000 runs in " + String(ms) + " ms")
    var stepped = loot_sim_start(big, 1, 10000, 1)
    var frames = 0
    var worst_frame = 0.0
    while not stepped.finished():
        var f0 = perf_counter_ns()
        stepped.step(200000)
        worst_frame = max(worst_frame, Float64(perf_counter_ns() - f0) / 1e6)
        frames += 1
    var same_steps = stepped.worst_run == slow.worst_run and stepped.mean == slow.mean
    for i in range(10000):
        if stepped.kills[i] != slow.kills[i]:
            same_steps = False
    c.ok(same_steps and frames > 1, "the same runs in " + String(frames) + " steps of 200000 draws (slowest step " + String(worst_frame) + " ms)")
    var web = List[Int]()
    for i in range(600):
        web.append(i % 10 + 1)
    var ws = loot_sim(web, 2, 1000, 1)
    var wseq = loot_sequence(web, 1, ws.worst_run, ws.kills[ws.worst_run])
    var h = UInt64(14695981039346656037)
    for x in wseq:
        h = (h ^ UInt64(x)) * 1099511628211
    print("  web check numbers: p50", ws.percentile(0.5), "p90", ws.percentile(0.9), "p99", ws.percentile(0.99), "worst run", ws.worst_run, "sequence fnv", h)
    c.ok(ws.percentile(0.99) == 4650 and ws.worst_run == WEB_WORST_RUN and h == 12465064226923101748, "the editor_web_check table (weights i % 10 + 1, w002, 1000 runs, seed 1): 99 % " + String(ws.percentile(0.99)) + ", worst run " + String(ws.worst_run))
    print("edges")
    var one = loot_sim(weights_of(5), 0, 100, 1)
    c.ok(one.percentile(0.99) == 1 and one.mean == 1.0, "a single entry drops on the first kill")
    var rare = loot_sim(weights_of(1, 999999), 0, 20, 3)
    c.ok(rare.capped >= 0 and rare.percentile(0.5) > 1000, "a 1 in a million drop: median " + String(rare.percentile(0.5)) + ", " + String(rare.capped) + " of 20 runs past " + String(SIM_CAP))
    var refused = 0
    try:
        _ = loot_sim(weights_of(0, 10), 0, 10, 1)
    except:
        refused += 1
    try:
        _ = loot_sim(weights_of(10), 3, 10, 1)
    except:
        refused += 1
    try:
        _ = loot_sim(weights_of(10), 0, 0, 1)
    except:
        refused += 1
    try:
        _ = loot_sim(weights_of(10, -5), 0, 10, 1)
    except:
        refused += 1
    c.ok(refused == 4, "weight 0, no such entry, 0 runs, a negative weight: refused (" + String(refused) + " of 4)")

    print("editor_table_sim:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_table_sim failed")
