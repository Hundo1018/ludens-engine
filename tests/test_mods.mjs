// shell/web/mod_host.mjs (issue #148) on mods built from tests/data/mods/*.c by scripts/build_mod.py.
// usage: node tests/test_mods.mjs   (run from the repo root under `pixi run -e wasm`, which has clang)
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DEFAULT_STEPS, ModRuntime, importSignatures, loadMod } from "../shell/web/mod_host.mjs";
import { MAX_MEMORY_PAGES, STEPS_EXPORT } from "../shell/web/mod_meter.mjs";

let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };

const out = mkdtempSync(join(tmpdir(), "mods-"));
const build = (name) => {
  const r = spawnSync("python3", ["scripts/build_mod.py", `tests/data/mods/${name}.c`, "--name", name, "--version", "1.0.0", "--out", join(out, name)], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(r.stdout + r.stderr);
  const manifest = JSON.parse(readFileSync(join(out, name, "mod.json"), "utf8"));
  return { manifest, bytes: readFileSync(join(out, name, manifest.wasm)) };
};
const mods = Object.fromEntries(["counter", "oob", "bad_import", "bad_sig", "spin", "loop", "work"].map((n) => [n, build(n)]));

// ---- load checks ----
const sigs = importSignatures(mods.counter.bytes);
check(sigs.some((s) => s.name === "set_var" && s.params.join() === "i32,i64" && s.results.length === 0), "import signatures read from the binary: set_var (i32, i64)");
let r = loadMod(mods.bad_import.manifest, mods.bad_import.bytes);
check(r.error && /env\.system/.test(r.error), `an import outside the API is refused at load: ${r.error}`);
r = loadMod(mods.bad_sig.manifest, mods.bad_sig.bytes);
check(r.error && /set_var as \(i32\)/.test(r.error), `an API import with the wrong signature is refused: ${r.error}`);
r = loadMod({ ...mods.counter.manifest, api: 2 }, mods.counter.bytes);
check(r.error && /api 2/.test(r.error), "a mod for another API version is refused");
r = loadMod({ ...mods.counter.manifest, name: "Bad Name" }, mods.counter.bytes);
check(r.error && /name/.test(r.error), "a bad mod name is refused");
r = loadMod(mods.counter.manifest, new Uint8Array([0, 97, 115, 109, 9, 9, 9, 9]));
check(r.error && /not a valid wasm module/.test(r.error), "bytes that are not wasm are refused");

// ---- running: a trap disables one mod, the rest carry on ----
const engineMemory = new WebAssembly.Memory({ initial: 4 }); // stands in for the engine module's memory
new Uint8Array(engineMemory.buffer).fill(0xab);
const engineHash = () => { let h = 0; for (const b of new Uint8Array(engineMemory.buffer)) h = (h * 31 + b) | 0; return h; };
const before = engineHash();
const reports = [];
const rt = new ModRuntime({ onReport: (x) => reports.push(x) });
const counter = rt.add(loadMod(mods.counter.manifest, mods.counter.bytes).mod);
const oob = rt.add(loadMod(mods.oob.manifest, mods.oob.bytes).mod);
const spin = rt.add(loadMod(mods.spin.manifest, mods.spin.bytes).mod);
check(counter.vars.get(3) === 1n, "on_load ran (variable 3 = 1)");
const lines = [];
const t0 = performance.now();
for (let t = 0; t < 300; t++) {
  const events = t % 10 === 0 ? [{ kind: 3, values: [2n] }, { kind: 4, values: [100n] }] : [];
  lines.push(...rt.tick(t, events));
}
const ms = (performance.now() - t0) / 300;
check(!oob.enabled && reports.some((x) => x.mod === "oob" && x.tick === 5 && /out of bounds/.test(x.error)), `the out-of-bounds write traps at tick 5: ${JSON.stringify(reports.find((x) => x.mod === "oob"))}`);
check(oob.vars.get(1) === 4n, "the trapping call's set_var(1, 5) was dropped: variable 1 stays 4");
check(!spin.enabled && reports.some((x) => x.mod === "spin" && /fuel/.test(x.error)), "an endless loop of API calls runs out of fuel");
check(counter.enabled && counter.vars.get(1) === 300n, "the counter mod ran all 300 ticks");
check(counter.vars.get(2) === 60n, "it summed the kind-3 events only: 30 events x 2 = 60");
check(lines.length === 5 && lines.every((l) => l.mod === "counter" && l.line === "give coins 1"), "5 commands queued (ticks 59, 119, ... 299)");
check(engineHash() === before, "the engine's memory is unchanged");
console.log(`   ${ms.toFixed(3)} ms per tick for 3 mods (a fresh instance per mod per tick)`);

// ---- determinism: save half way, restore into a new runtime, finish; same state as one straight run ----
const run = (rt2, from, to) => { const l = []; for (let t = from; t < to; t++) l.push(...rt2.tick(t, t % 7 === 0 ? [{ kind: 3, values: [BigInt(t)] }] : [])); return l; };
const straight = new ModRuntime();
straight.add(loadMod(mods.counter.manifest, mods.counter.bytes).mod);
const l1 = run(straight, 0, 400);
const first = new ModRuntime();
first.add(loadMod(mods.counter.manifest, mods.counter.bytes).mod);
const la = run(first, 0, 173);
const saved = first.snapshot();
const second = new ModRuntime();
second.add(loadMod(mods.counter.manifest, mods.counter.bytes).mod);
second.restore(saved);
const lb = run(second, 173, 400);
check(second.hash() === straight.hash(), `restored at tick 173 then run to 400: hash ${second.hash()} equals the straight run's`);
check(JSON.stringify([...la, ...lb]) === JSON.stringify(l1), "the same commands in the same order");
const again = new ModRuntime();
again.add(loadMod(mods.counter.manifest, mods.counter.bytes).mod);
run(again, 0, 400);
check(again.hash() === straight.hash(), "two straight runs: the same hash");

// ---- the step limit: loops that never call the API ----
const calm = { manifest: mods.counter.manifest, bytes: mods.counter.bytes };
const ways = ["", "an empty loop", "a loop that writes", "nested loops", "recursion that branches", "memset for ever", "memcpy for ever"];
for (let tick = 1; tick < ways.length; tick++) {
  const stops = [0, 1].map(() => {
    const r2 = new ModRuntime();
    const bad = r2.add(loadMod(mods.loop.manifest, mods.loop.bytes).mod), good = r2.add(loadMod(calm.manifest, calm.bytes).mod);
    const t1 = performance.now();
    for (const t of [0, tick, 7, 8]) r2.tick(t); // `loop` picks its endless loop by the tick's number
    return { ms: performance.now() - t1, ok: !bad.enabled && good.enabled && good.vars.get(1) === 4n, at: r2.reports[0], last: bad.vars.get(1), hash: r2.hash() };
  });
  const [a, b] = stops;
  check(a.ok && a.at.tick === tick && /step limit/.test(a.at.error) && a.last === 0n && a.hash === b.hash && a.ms < 1000,
    `${ways[tick]}: stopped at its tick, its changes dropped, the other mod ran on (${a.ms.toFixed(1)} ms)`);
}

// ---- the count changes no result, and costs the same every time ----
const runWork = (module) => {
  const values = [], left = [];
  for (let t = 0; t < 40; t++) {
    const inst = new WebAssembly.Instance(module, { ludens: { set_var: (k, v) => values.push(v) } });
    inst.exports.on_tick(BigInt(t));
    left.push(inst.exports[STEPS_EXPORT]?.value);
  }
  return { values: values.join(), left };
};
const plainWork = new WebAssembly.Module(mods.work.bytes), meteredWork = loadMod(mods.work.manifest, mods.work.bytes).mod.module;
const pw = runWork(plainWork), mw = runWork(meteredWork), mw2 = runWork(meteredWork);
check(pw.values === mw.values && new Set(pw.values.split(",")).size === 40, "a mod with a jump table, a function table, SIMD, moved blocks and recursion: 40 ticks, the same values with and without the count");
check(mw.left.join() === mw2.left.join() && mw.left.every((v) => v > DEFAULT_STEPS * 0.5 && v < DEFAULT_STEPS), `a tick of it costs ${DEFAULT_STEPS - mw.left[0]} of ${DEFAULT_STEPS} steps, the same in a second run`);
const median = (module) => {
  const inst = new WebAssembly.Instance(module, { ludens: { set_var: () => {} } });
  const s = inst.exports[STEPS_EXPORT], times = [];
  for (let t = 0; t < 600; t++) {
    if (s) s.value = DEFAULT_STEPS;
    const t1 = performance.now();
    inst.exports.on_tick(BigInt(t));
    times.push(performance.now() - t1);
  }
  return times.slice(200).sort((x, y) => x - y)[200];
};
const mp = median(plainWork), mm = median(meteredWork);
console.log(`   work per tick: ${(mp * 1000).toFixed(0)} us without the count, ${(mm * 1000).toFixed(0)} us with it`);

// ---- what the loader refuses for the limit's sake, in modules put together by hand ----
const sec = (id, ...body) => [id, body.length, ...body];
const wasm = (...sections) => new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, ...sections.flat()]);
const onTick = [7, ...new TextEncoder().encode("on_tick"), 0, 0];
const withCode = (code, ...before) => wasm(sec(1, 1, 0x60, 1, 0x7e, 0), sec(3, 1, 0), ...before, sec(7, 1, ...onTick), sec(10, 1, code.length + 2, 0, ...code, 0x0b));
const load = (bytes, options) => loadMod({ name: "hand", version: "1.0.0", api: 1, wasm: "hand.wasm" }, bytes, options);
check(load(withCode([1])).mod, "a module put together by hand loads");
const big = load(withCode([1], sec(5, 1, 0, 0x81, 0x08)));
check(/1025 pages/.test(big.error ?? ""), `too much memory: ${big.error}`);
const grower = load(withCode([0x41, 0xff, 0x07, 0x40, 0, 0x1a, 0x41, 1, 0x40, 0, 0x41, 0x7f, 0x47, 0x04, 0x40, 0x00, 0x0b], sec(5, 1, 0, 1)));
const gr = new ModRuntime();
const grown = gr.add(grower.mod);
gr.tick(0);
check(grown.enabled, `memory grows to ${MAX_MEMORY_PAGES} pages and no further`);
const atomic = load(withCode([0xfe, 0x03, 0x00]));
check(/0xfe/.test(atomic.error ?? "") || /not a valid/.test(atomic.error ?? ""), `threads: ${atomic.error}`);
const relaxed = load(withCode([...[0, 1, 2].flatMap(() => [0x41, 0, 0xfd, 0x0f]), 0xfd, 0x85, 0x02, 0x1a]));
check(/relaxed SIMD/.test(relaxed.error ?? "") || /not a valid/.test(relaxed.error ?? ""), `relaxed SIMD: ${relaxed.error}`);
const start = wasm(sec(1, 2, 0x60, 1, 0x7e, 0, 0x60, 0, 0), sec(3, 2, 0, 1), sec(7, 1, ...onTick), sec(8, 1), sec(10, 2, 2, 0, 0x0b, 7, 0, 0x03, 0x40, 0x0c, 0, 0x0b, 0x0b));
const sr = new ModRuntime();
const starting = sr.add(load(start).mod);
sr.tick(0);
check(!starting.enabled && sr.reports.length === 1, `an endless loop in the module's start function: ${sr.reports[0]?.error}`);
const taken = wasm(sec(1, 1, 0x60, 1, 0x7e, 0), sec(3, 1, 0), sec(7, 2, ...onTick, 12, ...new TextEncoder().encode(STEPS_EXPORT), 0, 0), sec(10, 1, 2, 0, 0x0b));
check(/a name the host uses/.test(load(taken).error ?? ""), "a module that exports the count's name is refused");
let cutOk = true;
for (let n = 8; n < mods.work.bytes.length; n += 7) {
  const cut = loadMod(mods.work.manifest, mods.work.bytes.subarray(0, n));
  cutOk &&= Boolean(cut.error);
}
check(cutOk, "a module cut short is refused at every length tried");

console.log(`mods: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
