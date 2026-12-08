# tier: integration
"""Live operations (issue #149, docs/live-ops.md): A/B buckets, the remote config text, its cells applied to the
demo game's tuner all or none, and the server-side run check (game/score_check.mojo) on the demo game."""
from std.time import perf_counter_ns
from game.demo_mode import DemoMode
from game.intent import Intent
from game.mode import GameMode
from game.remote_config import apply_config
from game.score_check import RunRecord, decode_run, encode_run, replay_hash, verify_run
from geometry.vec import Real
from platform.live_ops import RemoteConfig, ab_bucket
from platform.telemetry import install_id_from


struct Check:
    var passed: Int
    var total: Int

    def __init__(out self):
        self.passed = 0
        self.total = 0

    def ok(mut self, cond: Bool, label: String):
        self.total += 1
        if cond:
            self.passed += 1
        else:
            print("  FAIL", label)


def _has(errors: List[String], part: String) -> Bool:
    for e in errors:
        if e.find(part) >= 0:
            return True
    return False


def _intent(t: Int) -> Intent:
    """A scripted player: forward, a turn every 2 s, a jump every 45 ticks."""
    var right = Real(0.6) if (t // 120) % 2 == 1 else Real(0)
    return Intent(Real(1), right, Real(3) if t % 90 == 0 else Real(0), Real(0), t % 45 == 0, False, False, Real(120))


def main() raises:
    var c = Check()
    # ---- A/B buckets ----
    var id = install_id_from(0x0123456789ABCDEF, 0xFEDCBA9876543210)
    var b0 = ab_bucket(id, "shop_layout", 3)
    c.ok(b0 == ab_bucket(id, "shop_layout", 3) and b0 >= 0 and b0 < 3, "the same install gets the same bucket")
    var counts = List[Int](length=3, fill=0)
    var same = 0
    var n = 30000
    for i in range(n):
        var x = install_id_from(UInt64(i) * 0x9E3779B97F4A7C15, UInt64(i) ^ 0x5555)
        var a = ab_bucket(x, "shop_layout", 3)
        counts[a] += 1
        if a == ab_bucket(x, "tutorial_length", 3):
            same += 1
    print("   buckets over", n, "installs:", counts[0], counts[1], counts[2], "; same bucket in two experiments:", same)
    var even = True
    for k in range(3):
        even = even and abs(counts[k] - n // 3) < n // 50  # within 2 % of the install count
    c.ok(even, "3 buckets each within 2 % of a third")
    c.ok(abs(same - n // 3) < n // 50, "two experiments split independently (about a third share a bucket)")
    c.ok(ab_bucket(id, "x", 1) == 0 and ab_bucket(id, "x", 0) == 0, "one bucket or none: 0")

    # ---- config text ----
    var good = "ludens-config 1\nversion 7\nexperiment shop_layout 3 # three shops\ndemo.main.speed = 7.5\nweapons.sword.damage = 14\n"
    var cfg = RemoteConfig.parse(good)
    c.ok(cfg.ok() and cfg.version == 7 and len(cfg.overrides) == 2 and cfg.buckets_of("shop_layout") == 3, "a good config parses")
    c.ok(cfg.overrides[0].table == "demo" and cfg.overrides[0].entry == "main" and cfg.overrides[0].field == "speed" and cfg.overrides[0].value == "7.5", "a cell: table, entry, field, value")
    c.ok(_has(RemoteConfig.parse("version 7\n").errors, "first line must be"), "no header: refused")
    c.ok(_has(RemoteConfig.parse("ludens-config 1\ndemo.main.speed = 7\n").errors, "no `version` line"), "no version: refused")
    c.ok(_has(RemoteConfig.parse("ludens-config 1\nversion 2\nexperiment a 1\n").errors, "2 to 100 buckets"), "a one-bucket experiment: refused")
    c.ok(_has(RemoteConfig.parse("ludens-config 1\nversion 2\nspeed 7\n").errors, "config:3: unknown line"), "an unknown line names its line")
    c.ok(_has(RemoteConfig.parse("ludens-config 1\nversion x\n").errors, "not a whole number"), "a version that is not a number")

    # ---- cells into the demo game's tuner, all or none ----
    var m = DemoMode.create()
    _ = m.reset(1, "arena")
    var errs = apply_config(m.tuner, cfg)
    c.ok(len(errs) == 0 and m.tuner.pending() == 1, "the demo cell is queued, the weapons cell left for its own table")
    m.step(Intent.idle(), 1.0 / 60.0)
    c.ok(m.tuner.pending() == 0 and abs(m.tune.speed - 7.5) < 1e-12, "it applies at the next tick: speed 7.5")
    var bad = RemoteConfig.parse("ludens-config 1\nversion 8\ndemo.main.jump_speed = 9\ndemo.main.speed = 99\n")
    var berr = apply_config(m.tuner, bad)
    c.ok(len(berr) == 1 and berr[0].find("config:4") >= 0 and m.tuner.pending() == 0, "one cell out of range: nothing queued, the error names line 4")
    var unknown = RemoteConfig.parse("ludens-config 1\nversion 9\ndemo.boss.speed = 3\n")
    c.ok(_has(apply_config(m.tuner, unknown), "no entry `boss`"), "an unknown entry: refused")

    # ---- run check ----
    var ticks = 600
    var g = DemoMode.create()
    _ = g.reset(42, "arena")
    var intents = List[Intent]()
    for t in range(ticks):
        var it = _intent(t)
        intents.append(it)
        g.step(it, 1.0 / 60.0)
    var rec = RunRecord(42, "arena", intents.copy(), g.hash())
    var bytes = encode_run(rec)
    c.ok(len(bytes) == 4 + 2 + 8 + 2 + 5 + 8 + 4 + 21 * ticks, "record size: 21 bytes a tick, " + String(len(bytes)) + " for 600 ticks")
    var back = decode_run(bytes)
    c.ok(encode_run(back) == bytes and back.scene == "arena" and back.seed == 42, "decode then encode gives the same bytes")
    var t0 = perf_counter_ns()
    var res = verify_run[DemoMode](back)
    var dt = perf_counter_ns() - t0
    print("   run check: 600 ticks replayed in", Float64(dt) / 1e6, "ms; hash", res.hash)
    c.ok(res.ok and res.hash == g.hash(), "an honest run is accepted")
    var lie = back.copy()
    lie.claimed_hash ^= 1
    c.ok(not verify_run[DemoMode](lie).ok, "a changed claimed hash is refused")
    var edited = back.copy()
    edited.intents[300].forward = Real(-1)
    var er = verify_run[DemoMode](edited)
    c.ok(not er.ok and er.reason.find("inputs end on hash") >= 0, "one edited input tick is refused")
    var short = bytes.copy()
    _ = short.pop()
    var trunc = False
    try:
        _ = decode_run(short)
    except:
        trunc = True
    c.ok(trunc, "a truncated record raises")
    print("live_ops:", c.passed, "/", c.total, "checks")
    if c.passed != c.total:
        raise Error("live_ops failed")
