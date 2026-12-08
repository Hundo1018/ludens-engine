// shell/web/mod_host.mjs (issue #148) on mods built from tests/data/mods/*.c by scripts/build_mod.py.
// usage: node tests/test_mods.mjs   (run from the repo root under `pixi run -e wasm`, which has clang)
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ModRuntime, importSignatures, loadMod } from "../shell/web/mod_host.mjs";

let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };

const out = mkdtempSync(join(tmpdir(), "mods-"));
const build = (name) => {
  const r = spawnSync("python3", ["scripts/build_mod.py", `tests/data/mods/${name}.c`, "--name", name, "--version", "1.0.0", "--out", join(out, name)], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(r.stdout + r.stderr);
  const manifest = JSON.parse(readFileSync(join(out, name, "mod.json"), "utf8"));
  return { manifest, bytes: readFileSync(join(out, name, manifest.wasm)) };
};
const mods = Object.fromEntries(["counter", "oob", "bad_import", "bad_sig", "spin"].map((n) => [n, build(n)]));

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

console.log(`mods: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
