"""Drop simulation for the data table page (editor step 14b, T37): one integer column of a table read as loot weights,
rolled the way the game rolls them, many times over, to see how many kills a drop takes.

A run is one stream of draws from its own seed, one draw per kill, until the target entry comes up. Each draw takes
the same two `Pcg32` numbers `LootTable.roll` (ludens-core `gameplay/inventory.mojo`) takes and picks the same entry
(`tests/editor_table_sim.mojo` compares them), but finds it by binary search over the running sums instead of a walk
over every entry: a 600-entry table with a 0.1 % drop would take minutes the other way. The simulation keeps every run's kill count; the page shows the chance of one
draw (the weight over the sum), the median, 90 % and 99 % of runs (the "worst 1 %" is the 99th percentile), the worst
run, and one run's whole sequence of drops (`loot_sequence` replays it from its seed). Nothing here changes a table:
it is a view, not a command. `LootTable` takes integer weights >= 0: a real or negative weight is refused with the
entry named."""

from gameplay.inventory import LootTable
from scheduler.rng import Pcg32


comptime SIM_CAP = 100000  # a run stops here (a drop that rare is listed as "over SIM_CAP kills")


def run_seed(seed: UInt64, run: Int) -> UInt64:
    """The seed of run `run`: runs are independent streams, and any one can be replayed alone."""
    return seed * 6364136223846793005 + UInt64(run) * 1442695040888963407 + 1


struct LootSim(Copyable, Movable):
    var runs: Int  # asked for
    var done: Int  # finished so far (`step` runs whole runs within a draw budget, so a page can spread them over frames)
    var seed: UInt64
    var cum: List[Int]  # running sums of the weights
    var draws: Int  # draws made so far
    var target: Int  # the entry (index into the weights)
    var chance: Float64  # target weight / sum of weights
    var kills: List[Int]  # per run, in run order; SIM_CAP + 1 when the run hit the cap
    var sorted: List[Int]
    var mean: Float64
    var worst_run: Int  # a run at the 99th percentile (the one the page replays for "最差 1 %")
    var capped: Int

    def __init__(out self):
        self.runs = 0
        self.done = 0
        self.seed = 0
        self.cum = List[Int]()
        self.draws = 0
        self.target = -1
        self.chance = 0
        self.kills = List[Int]()
        self.sorted = List[Int]()
        self.mean = 0
        self.worst_run = -1
        self.capped = 0

    def finished(self) -> Bool:
        return self.runs > 0 and self.done == self.runs

    def step(mut self, budget: Int):
        """Run whole runs until `budget` draws are used or all are done; the last one sorts and picks the worst run."""
        var used = 0
        while self.done < self.runs and used < budget:
            var k = _kills(self.cum, run_seed(self.seed, self.done), self.target)
            self.kills.append(k)
            used += min(k, SIM_CAP)
            self.mean += Float64(k)
            if k > SIM_CAP:
                self.capped += 1
            self.done += 1
        self.draws += used
        if self.done == self.runs and len(self.sorted) == 0:
            self.mean /= Float64(self.runs)
            self.sorted = self.kills.copy()
            _sort(self.sorted)
            var p99 = self.percentile(0.99)
            for r in range(self.runs):
                if self.kills[r] == p99:
                    self.worst_run = r
                    break

    def percentile(self, q: Float64) -> Int:
        """The kill count that `q` of the runs (0..1) need at most: nearest rank, so 0.99 of 10000 runs is the 9900th."""
        if len(self.sorted) == 0:
            return 0
        var rank = Int(q * Float64(len(self.sorted)) + 0.999999999)
        rank = max(1, min(rank, len(self.sorted)))
        return self.sorted[rank - 1]


def loot_table(weights: List[Int]) raises -> LootTable:
    var t = LootTable()
    for i in range(len(weights)):
        t.add(i, weights[i])
    return t^


def _sums(weights: List[Int]) -> List[Int]:
    var cum = List[Int]()
    var acc = 0
    for w in weights:
        acc += w
        cum.append(acc)
    return cum^


def _draw(cum: List[Int], mut rng: Pcg32) -> Int:
    """One `LootTable.roll` draw of a count-1 table: the entry, and the count's number taken and dropped."""
    var r = Int(rng.next_u32() % UInt32(cum[len(cum) - 1]))
    var lo = 0
    var hi = len(cum) - 1
    while lo < hi:  # the first entry whose running sum is above r
        var mid = (lo + hi) // 2
        if cum[mid] > r:
            hi = mid
        else:
            lo = mid + 1
    _ = rng.next_u32()  # roll draws the count (min 1, max 1) too
    return lo


def _kills(cum: List[Int], seed: UInt64, target: Int) -> Int:
    """Kills until `target` drops, rolling from `seed`; SIM_CAP + 1 when it does not within SIM_CAP."""
    var rng = Pcg32.seeded(seed)
    for k in range(1, SIM_CAP + 1):
        if _draw(cum, rng) == target:
            return k
    return SIM_CAP + 1


def _sort(mut v: List[Int]):
    """Counting sort: kill counts are small integers (at most SIM_CAP + 1)."""
    if len(v) == 0:
        return
    var hi = 0
    for x in v:
        hi = max(hi, x)
    var count = List[Int](length=hi + 1, fill=0)
    for x in v:
        count[x] += 1
    var at = 0
    for k in range(hi + 1):
        for _ in range(count[k]):
            v[at] = k
            at += 1


def loot_sim_start(weights: List[Int], target: Int, runs: Int, seed: UInt64) raises -> LootSim:
    """A simulation of `runs` runs of kills-until-`target`-drops over the weights, none run yet (`step` runs them)."""
    if target < 0 or target >= len(weights):
        raise Error("simulate: no entry " + String(target))
    if runs < 1 or runs > 1000000:
        raise Error("simulate: 1 to 1000000 runs")
    var total = 0
    for w in weights:
        total += w
    if weights[target] <= 0 or total <= 0:
        raise Error("simulate: the entry's weight is 0: it never drops")
    for w in weights:
        if w < 0:
            raise Error("simulate: a weight is negative")
    var out = LootSim()
    out.cum = _sums(weights)
    out.seed = seed
    out.runs = runs
    out.target = target
    out.chance = Float64(weights[target]) / Float64(total)
    return out^


def loot_sim(weights: List[Int], target: Int, runs: Int, seed: UInt64) raises -> LootSim:
    """All `runs` runs at once."""
    var out = loot_sim_start(weights, target, runs, seed)
    while not out.finished():
        out.step(1 << 62)
    return out^


def loot_sequence(weights: List[Int], seed: UInt64, run: Int, kills: Int) raises -> List[Int]:
    """The entries run `run` dropped, one per kill, `kills` kills (its last is the target)."""
    var cum = _sums(weights)
    var rng = Pcg32.seeded(run_seed(seed, run))
    var out = List[Int]()
    for _ in range(min(kills, SIM_CAP)):
        out.append(_draw(cum, rng))
    return out^


def geometric_percentile(chance: Float64, q: Float64) -> Int:
    """What theory says for `percentile(q)`: the smallest k with 1 - (1 - p)^k >= q."""
    from std.math import ceil, log

    if chance >= 1:
        return 1
    return Int(ceil(log(1 - q) / log(1 - chance) - 1e-9))
