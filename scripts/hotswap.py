#!/usr/bin/env python3
"""Code hot swap (ludens-engine #14): rebuild a wasm64 module, start it beside the running one, hand the world over at a
tick boundary, keep the old module when the build, the instantiation or the load fails.

    python3 scripts/hotswap.py test                 # the checks (pixi run -e wasm test-hotswap)
    python3 scripts/hotswap.py timing               # edit one line of Mojo -> new version running, split in parts
    python3 scripts/hotswap.py watch [--ticks-per-poll N] [--polls N] [-D NAME=VALUE ...]
                                                    # run the module, rebuild and swap whenever a source file changes
    ludens hotswap ...                              # the same, through the ludens command line

The module is `app/hotswap_mod.mojo` (the program in `app/hotswap.mojo`); the host is `scripts/hotswap_host.mjs`, a
node process that takes one command per line (`tick`, `tick_with`, `hash`, `swap <file>`, `quit`) and answers each with
one `@ {json}` line. `Session` below drives it, so an editor (#10) can use the same calls: `swap(path)` returns
`{ok, stage, error, version, ms}` and the world keeps running on the old module whenever `ok` is false."""
import argparse
import json
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import ludens_wasm_rt

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "build/deps/ludens-core"
OUT = ROOT / "build/hotswap"
ENTRY = "hotswap_mod.mojo"
SOURCES = ("hotswap_mod.mojo", "hotswap.mojo", "xfer.mojo")  # the module's own files, under app/


def build(out: Path, defines: dict[str, str], src_dir: Path = ROOT / "app", exports: tuple[str, ...] = ("hs_*",)) -> tuple[bool, float, str]:
    """Build the module from `src_dir` with `-D` defines, exporting `exports` (patterns). Returns (ok, seconds, compiler
    output on failure)."""
    out.parent.mkdir(parents=True, exist_ok=True)
    lib = out.parent / (out.stem + "-defines")
    lib.mkdir(exist_ok=True)
    items = ", ".join(f'"{k}={v}"' if v != "" else f'"{k}"' for k, v in defines.items())
    (lib / "wasm.toml").write_text(f'[lib]\nname = "hotswap-defines"\nmojo_defines = [{items}]\n', encoding="utf-8")
    cmd = [sys.executable, "-m", "ludens_wasm_rt.build_wasm", "--lib", str(CORE), "--lib", str(lib),
           "-I", str(CORE), "-I", str(src_dir), str(src_dir / ENTRY), "--target", "wasm64", "-o", str(out)]
    for e in exports:
        cmd += ["--export", e]
    t0 = time.perf_counter()
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False)
    return proc.returncode == 0, time.perf_counter() - t0, (proc.stdout + proc.stderr)[-2000:]


class Session:
    """One node host running one module. Every call returns the host's JSON reply."""

    def __init__(self, first: Path):
        self.p = subprocess.Popen(["node", str(ROOT / "scripts/hotswap_host.mjs"), str(ludens_wasm_rt.HOST_MJS), str(first)],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, cwd=ROOT)
        self.log: list[str] = []  # the module's own printing (e.g. why hs_load refused)

    def send(self, line: str) -> dict:
        assert self.p.stdin and self.p.stdout
        self.p.stdin.write(line + "\n")
        self.p.stdin.flush()
        while True:
            out = self.p.stdout.readline()
            if not out:
                raise RuntimeError(f"hotswap host exited during `{line}`")
            if out.startswith("@ "):
                return json.loads(out[2:])
            self.log.append(out.rstrip())

    def tick(self, n: int) -> dict:
        return self.send(f"tick {n}")

    def tick_with(self, n: int, kick: int) -> dict:
        return self.send(f"tick_with {n} {kick}")

    def swap(self, path: Path) -> dict:
        return self.send(f"swap {path}")

    def close(self) -> None:
        try:
            self.send("quit")
        finally:
            self.p.wait(timeout=10)


def cmd_test(_a) -> int:
    fails = 0

    def check(cond: bool, label: str) -> None:
        nonlocal fails
        print(f"  [{'PASS' if cond else 'FAIL'}] {label}")
        fails += 0 if cond else 1

    builds = {"a": {"HOTSWAP_KICK": "0", "HOTSWAP_VERSION": "1"},
              "b": {"HOTSWAP_KICK": "50", "HOTSWAP_VERSION": "2"},
              "c": {"HOTSWAP_KICK": "50", "HOTSWAP_VERSION": "3", "HOTSWAP_EXTRA_SYSTEM": ""}}
    for name, d in builds.items():
        ok, secs, log = build(OUT / f"hs_{name}.wasm", d)
        print(f"build {name}: {'ok' if ok else 'FAILED'} in {secs:.1f} s")
        if not ok:
            print(log)
            return 1
    a, b, c = (OUT / f"hs_{n}.wasm" for n in "abc")
    T, N, KICK = 60, 60, 50

    s = Session(a)  # the reference: one module, the rule switched at tick T
    s.tick(T)
    ref = s.tick_with(N, KICK)["hash"]
    s.close()
    s = Session(a)  # no swap at all
    plain = s.tick(T + N)["hash"]
    s.close()
    s = Session(a)  # the real thing: module A to tick T, swap to module B, N more ticks with B's rule
    s.tick(T)
    r = s.swap(b)
    after = s.tick(N)
    s.close()
    check(r["ok"] and r["version"] == 2 and r["ticks"] == str(T), f"swap at tick {T}: module B took the world (version {r.get('version')}, tick {r.get('ticks')}, blob {r.get('blob')} bytes)")
    check(after["hash"] == ref, f"swap at tick {T} then {N} ticks == switching the rule at tick {T} in one module ({after['hash']} vs {ref})")
    check(ref != plain, f"the new rule changes the world (without the swap: {plain})")

    s = Session(a)  # load failure: C registers a system A does not, so it refuses A's world
    s.tick(T)
    r = s.swap(c)
    after = s.tick(N)
    s.close()
    check(not r["ok"] and r["stage"] == "load" and r["version"] == 1, f"a build that refuses the world: old module kept (stage {r.get('stage')}, version {r.get('version')})")
    check(any("hs_load" in line for line in s.log), f"the refusal is logged ({next((x for x in s.log if 'hs_load' in x), 'nothing')!r})")
    check(after["hash"] == plain, "the old module runs on as if nothing happened")

    bad = OUT / "garbage.wasm"
    bad.write_bytes(b"not a wasm module")
    s = Session(a)
    s.tick(T)
    r = s.swap(bad)
    after = s.tick(N)
    s.close()
    check(not r["ok"] and r["stage"] == "instantiate", f"a file that does not instantiate: old module kept ({r.get('error', '')[:60]})")
    check(after["hash"] == plain, "  ... and runs on unchanged")

    with tempfile.TemporaryDirectory() as tmp:  # build failure: a syntax error in the edited source
        src = Path(tmp)
        for f in SOURCES:
            shutil.copy(ROOT / "app" / f, src / f)
        text = (src / "hotswap.mojo").read_text(encoding="utf-8")  # a type error in code the module uses (an unused bad def is never compiled)
        (src / "hotswap.mojo").write_text(text.replace("    w.physics_tick()\n", "    w.physics_tick()\n    var broken: Int = \"one\"\n", 1), encoding="utf-8")
        s = Session(a)
        s.tick(T)
        ok, _, log = build(OUT / "hs_broken.wasm", builds["b"], src)
        after = s.tick(N)
        s.close()
        where = next((x.strip() for x in log.splitlines() if "hotswap.mojo:" in x and "error" in x), "")
        check(not ok and bool(where), f"a build that fails names the file and line; nothing is swapped ({where[-60:]})")
        check(after["hash"] == plain and after["version"] == 1, "  ... and the old module runs on")
    # ---- edges: files that are not a module of this program, swaps at tick 0 and onto itself, and 24 swaps in a row
    ok, _, log = build(OUT / "hs_no_ticks.wasm", builds["b"], exports=("hs_new", "hs_empty", "hs_tick", "hs_tick_with", "hs_hash", "hs_save", "hs_load", "hs_version"))
    if not ok:
        print(log)
        return 1
    half = OUT / "hs_half.wasm"
    half.write_bytes(b.read_bytes()[: len(b.read_bytes()) // 2])
    empty = OUT / "hs_empty.wasm"
    empty.write_bytes(b"")
    wasm32 = OUT / "hs_wasm32.wasm"  # a valid module with a 32-bit memory and no exports
    wasm32.write_bytes(bytes([0, 0x61, 0x73, 0x6D, 1, 0, 0, 0, 5, 3, 1, 0, 1]))
    cases = [("a file that does not exist", OUT / "no-such.wasm"), ("an empty file", empty), ("half of module B", half),
             ("a wasm32 module with no exports", wasm32), ("module B without hs_ticks", OUT / "hs_no_ticks.wasm"), ("a directory", OUT)]
    for label, path in cases:
        s = Session(a)
        s.tick(T)
        r = s.swap(path)
        after = s.tick(N)
        again = s.send("hash")
        s.close()
        check(not r["ok"] and r.get("version") == 1 and after["hash"] == plain and again["ok"],
              f"swap to {label}: refused at `{r.get('stage', '?')}`, old module runs on ({str(r.get('error', ''))[:70]})")
    s = Session(a)  # at tick 0, before any tick
    r = s.swap(b)
    zero = s.tick(T + N)["hash"]
    s.close()
    s = Session(a)
    zref = s.tick_with(T + N, KICK)["hash"]
    s.close()
    check(r["ok"] and zero == zref, f"swap at tick 0 == module A with B's rule from the start ({zero})")
    s = Session(a)  # onto the same build: a swap that changes no code changes nothing
    s.tick(T)
    r = s.swap(a)
    same = s.tick(N)["hash"]
    s.close()
    check(r["ok"] and same == plain, f"swap onto the same build at tick {T}: same hash as no swap ({same})")
    # 24 swaps between A (kick 0) and B (kick 5 m/s) after 0 .. 37 ticks each, against one module told the kick per span
    import random
    rng = random.Random(14)
    spans = [rng.randint(0, 37) for _ in range(24)]
    s = Session(a)
    t0 = time.perf_counter()
    worst = 0.0
    for i, n in enumerate(spans):
        s.tick(n)
        r = s.swap(b if i % 2 == 0 else a)
        worst = max(worst, sum(r.get("ms", {}).values()))
        if not r["ok"]:
            break
    end = s.tick(N)
    s.close()
    s = Session(a)
    s.tick(spans[0])
    for i, n in enumerate(spans[1:], 1):
        s.tick_with(n, KICK if i % 2 == 1 else 0)
    ref24 = s.tick_with(N, 0)["hash"]
    s.close()
    check(end["hash"] == ref24 and end["version"] == 1,
          f"24 swaps A <-> B after {sum(spans)} ticks in spans of 0 .. 37: same hash as one module switching its rule ({end['hash']}; "
          f"slowest swap {worst:.1f} ms, {time.perf_counter() - t0:.1f} s in all)")
    print(f"hotswap: {fails} failed" if fails else "hotswap: all checks passed")
    return 1 if fails else 0


def cmd_timing(a) -> int:
    """Edit one line of the game rule (the kick period) in a copy of the sources, rebuild, swap; report each part."""
    first = OUT / "hs_a.wasm"
    if not first.exists() or a.rebuild_first:
        ok, secs, log = build(first, {"HOTSWAP_KICK": "50", "HOTSWAP_VERSION": "1"})
        if not ok:
            print(log)
            return 1
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp)
        for f in SOURCES:
            shutil.copy(ROOT / "app" / f, src / f)
        s = Session(first)
        s.tick(60)
        for i in range(a.runs):
            text = (ROOT / "app/hotswap.mojo").read_text(encoding="utf-8")
            (src / "hotswap.mojo").write_text(text.replace("comptime PERIOD = 20", f"comptime PERIOD = {21 + i}"), encoding="utf-8")
            out = OUT / f"hs_edit{i}.wasm"
            ok, secs, log = build(out, {"HOTSWAP_KICK": "50", "HOTSWAP_VERSION": str(10 + i)}, src)
            if not ok:
                print(log)
                return 1
            r = s.swap(out)
            s.tick(60)
            rows.append((secs * 1000.0, r["ms"]["instantiate"], r["ms"]["handover"], r["blob"], out.stat().st_size))
        s.close()
    print("| run | rebuild ms | instantiate ms | hand-over ms | total ms | blob bytes | module bytes |")
    print("|---:|---:|---:|---:|---:|---:|---:|")
    for i, (b, inst, ho, blob, size) in enumerate(rows):
        print(f"| {i + 1} | {b:.0f} | {inst:.1f} | {ho:.2f} | {b + inst + ho:.0f} | {blob} | {size:,} |")
    return 0


def cmd_watch(a) -> int:
    defines = dict(d.split("=", 1) if "=" in d else (d, "") for d in a.define)
    defines.setdefault("HOTSWAP_VERSION", "1")
    files = [ROOT / "app" / f for f in SOURCES]
    stamp = lambda: max(f.stat().st_mtime for f in files)  # noqa: E731
    first = OUT / "watch_0.wasm"
    ok, secs, log = build(first, defines)
    if not ok:
        print(log)
        return 1
    s = Session(first)
    seen, n = stamp(), 0
    pending: list = []  # [thread, result] of the build in flight: the old module keeps ticking while it runs
    for _ in range(a.polls if a.polls > 0 else 1 << 62):
        r = s.tick(a.ticks_per_poll)
        if not pending and stamp() != seen:
            seen = stamp()
            n += 1
            out = OUT / f"watch_{n}.wasm"
            res: list = []
            t = threading.Thread(target=lambda o=out, v=n + 1, rr=res: rr.append(build(o, {**defines, "HOTSWAP_VERSION": str(v)})), daemon=True)
            t.start()
            pending = [t, res, out, r["ticks"]]
            print(f"watch: tick {r['ticks']}: source changed, rebuilding (the running version keeps ticking)")
        if pending and not pending[0].is_alive():
            _, res, out, started = pending
            pending = []
            ok, secs, log = res[0]
            if not ok:
                print(f"watch: tick {r['ticks']}: build failed in {secs:.1f} s, still running version {r['version']}\n{log}")
            else:
                r = s.swap(out)
                print(f"watch: tick {r['ticks']} (build started at tick {started}): " + (
                    f"now version {r['version']} (rebuild {secs * 1000:.0f} ms, instantiate {r['ms']['instantiate']} ms, hand-over {r['ms']['handover']} ms)"
                    if r["ok"] else f"swap refused at {r['stage']}: {r['error']}; still version {r['version']}"))
            for line in s.log:
                print("  module:", line)
            s.log.clear()
        time.sleep(a.sleep)
    print(f"watch: stopped at tick {s.send('hash')['ticks']}")
    s.close()
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="ludens hotswap", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="sub", required=True)
    sp.add_parser("test", help="the hot-swap checks").set_defaults(fn=cmd_test)
    p = sp.add_parser("timing", help="edit one line of Mojo, rebuild and swap; time each part")
    p.add_argument("--runs", type=int, default=3)
    p.add_argument("--rebuild-first", action="store_true")
    p.set_defaults(fn=cmd_timing)
    p = sp.add_parser("watch", help="run the module; rebuild and swap when app/hotswap*.mojo or app/xfer.mojo changes")
    p.add_argument("--ticks-per-poll", type=int, default=60)
    p.add_argument("--polls", type=int, default=0, help="stop after this many polls (0 = run until interrupted)")
    p.add_argument("--sleep", type=float, default=0.5)
    p.add_argument("-D", "--define", action="append", default=[], help="NAME=VALUE for the build")
    p.set_defaults(fn=cmd_watch)
    a = ap.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
