// Mods in the real module, headless (#148, docs/mods.md "On the page"). usage: node --experimental-strip-types mods_node.mjs app.wasm
// host.mjs wgpu-dir ma-dir mods-dir [release]. mods-dir holds what scripts/build_mod.py built: director, loop, counter.
// A run with mods is saved, loaded in a second module and run on; replayed from a bug report without any mod; run at other
// display rates; and a mod that never returns is stopped while the game and the other mods go on.
import { readFileSync } from "node:fs";

const [wasm, hostMjs, wgpuDir, maDir, modsDir, config] = process.argv.slice(2);
const release = config === "release";
const { bootApp } = await import(new URL("./node_app.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { memoryStorage } = await import(new URL("../shell/web/os_host.mjs", import.meta.url));
const { createPageMods } = await import(new URL("../shell/web/mods_page.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));

let passed = 0, failed = 0;
const check = (ok, label) => { ok ? passed++ : failed++; console.log(`  [${ok ? "PASS" : "FAIL"}] ${label}`); };
const readMod = (n) => [JSON.parse(readFileSync(`${modsDir}/${n}/mod.json`, "utf8")), new Uint8Array(readFileSync(`${modsDir}/${n}/${n}.wasm`))];
const settle = () => new Promise((r) => setTimeout(r, 5)); // the storage answers in microtasks
const boot = async (mods, storage) => {
  const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage });
  const [ptr, len] = rt.str_in("#canvas");
  const app = rt.call("app_init", ptr, len, 640, 480);
  if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
  const game = createGameHook({ rt, app, keyCode });
  const page = createPageMods({ rt, app, sendAsset: () => {}, warn: () => {} });
  game.afterFrame = page.afterFrame;
  for (let i = 0; i < 5; i++) { await settle(); if (rt.call("app_step", app, 0) < 0) throw new Error("app_step failed"); } // the store looks at its slot before it writes
  for (const m of mods) await page.add(...readMod(m));
  return { rt, app, game, page, v: (m, k) => page.runtime.mods[m].vars.get(k) };
};
const step = (g, dt) => { if (g.rt.call("app_step", g.app, dt) < 0) throw new Error("app_step failed"); g.page.afterFrame(); };
// W held, a jump every 45 frames; uneven frame times
const DTS = [1 / 60, 1 / 144, 0.0171, 0.0331, 0, 1 / 60];
const play = (g, from, to, each = () => {}) => {
  for (let i = from; i < to; i++) {
    if (i % 90 === 0) g.game.hold("KeyW");
    if (i % 90 === 60) g.game.release("KeyW");
    if (i % 45 === 10) g.game.press("Space");
    step(g, DTS[(i * 7) % 6]);
    each(i);
  }
};
const mark = (g) => `${g.game.hash()} ${g.page.runtime.hash()}`;

// one run of 900 frames, hidden and shown again at 400, against one that is closed there and opened in a new module
const store = memoryStorage();
const a = await boot(["director", "counter"], store);
play(a, 0, 400);
check(a.v(0, 2) > 3n && a.game.state().spawned > 0, `the director heard ${a.v(0, 2)} jumps and ${a.game.state().spawned} crates fell`);
check(a.v(0, 3) !== 1469598103934665603n, `impacts arrive with all their digits (mix ${a.v(0, 3)})`);
const said = a.page.refusals.map((x) => x.reason);
check(said.some((t) => /offers mods no `god`/.test(t)) && said.some((t) => /no `give`/.test(t)) && !said.some((t) => /spawn|cam/.test(t)), `commands the game does not offer to mods are refused: ${said[0]}`);
check(a.v(0, 1) === a.v(1, 1), `both mods ran the same ${a.v(0, 1)} ticks`);
check(a.game.suspend(1) === 1, "hiding the page saves");
await settle();
a.game.resume(0);
const b = await boot(["director", "counter"], store);
b.game.loadAutosave();
let waited = 0;
while (b.game.autosaveState() === 1 && waited++ < 50) { await settle(); if (b.game.autosaveState() === 1) step(b, 0); }
check(b.game.autosaveState() === 2, "the save loads in a new module");
const sa = [], sb = [];
step(a, 0);
step(b, 0);
check(mark(a) === mark(b), `the loaded run stands where the saved one did: ${mark(b)}`);
for (const g of [a, b]) { g.game.press("KeyP"); step(g, 0); } // the demo pauses itself when it is hidden
play(a, 450, 900, () => sa.push(mark(a)));
play(b, 450, 900, () => sb.push(mark(b)));
const split = sa.findIndex((h, i) => h !== sb[i]);
check(split < 0 && new Set(sa).size > 300, `450 more frames: game and mods equal in every frame (${split < 0 ? sa.at(-1) : `differ from frame ${split}`})`);

// a mod the player removed keeps its variables in the save; a start over empties them
const c = await boot(["counter"], store);
c.game.loadAutosave();
for (let i = 0; i < 50 && c.game.autosaveState() !== 2; i++) { await settle(); step(c, 0); }
step(c, 0);
check(c.page.runtime.absent.length === 1 && c.page.runtime.absent[0].name === "director", "a mod that is not installed any more: its variables wait for the next save");
c.game.configure("3", "");
step(c, 1 / 60);
check(c.v(0, 1) === 1n && c.page.runtime.absent.length === 0, "a game that starts over starts its mods over");

// the bug report replays without the mods
const d = await boot(["director", "counter"]);
d.game.configure("5", "arena");
d.game.bugRecord(300, 120);
play(d, 0, 700);
const report = d.game.bugReport("with mods");
const e = await boot([]);
const r = e.game.bugLoad(report);
check(r.same && r.start > 0 && e.game.hash() === d.game.hash() && d.game.state().spawned > 2, `a bug report of a run with mods replays without them to the same hash (frames ${r.start} to ${r.end}, ${d.game.state().spawned} crates)`);
const f = await boot(["director"]);
f.game.bugLoad(report);
f.game.bugHold(false);
const was = f.v(0, 1);
play(f, 0, 30);
check(f.v(0, 1) === was, "mods do not run in a loaded report");

// the mods' clock is the game's fixed tick, not the display
const ticks = [];
for (const hz of [30, 60, 144, 240]) {
  const g = await boot(["counter"]);
  for (let i = 0; i < hz * 5; i++) step(g, 1 / hz);
  ticks.push(Number(g.v(0, 1)));
}
check(ticks.every((t) => Math.abs(t - 300) <= 1), `5 s at 30, 60, 144 and 240 Hz: ${ticks.join(", ")} ticks`);
const p = await boot(["counter"]);
play(p, 0, 30);
const before = p.v(0, 1);
p.game.photo(true); play(p, 0, 20); p.game.photo(false);
p.game.suspend(1); play(p, 0, 20); p.game.resume(1000);
check(p.v(0, 1) === before, "no ticks in photo mode or while the page is hidden");

// a mod that never returns
const g = await boot(["loop", "counter"]);
const t0 = performance.now();
step(g, 1 / 60); step(g, 1 / 60); step(g, 1 / 60);
const ms = performance.now() - t0;
play(g, 0, 60);
check(g.page.reports.length === 1 && /step limit/.test(g.page.reports[0].error) && g.v(1, 1) > 50n, `an endless loop: the mod is off after ${ms.toFixed(1)} ms, the game and the other mod ran on`);
const again = await g.page.add(...readMod("counter"));
check(/loaded already/.test(again.error), "the same mod twice is refused");
const torn = await g.page.add({ ...readMod("director")[0], assets: ["gone.lmesh"] }, readMod("director")[1], () => { throw new Error("HTTP 404"); });
check(/404/.test(torn.error) && g.page.runtime.mods.length === 2, "a mod with a missing asset is not half loaded");

if (release) check(a.game.console("spawn crate") === "" && a.game.consoleLog() === "", "this is a release build: the console takes nothing, the mods' commands work");
// what the wiring costs a page
const cost = async (mods) => {
  const q = await boot(mods), s = [];
  for (let i = 0; i < 400; i++) { const t = performance.now(); q.page.afterFrame(); const u = performance.now(); q.rt.call("app_step", q.app, 1 / 60); s.push(u - t); }
  return s.slice(100).sort((m, n) => m - n)[150] * 1000;
};
console.log(`   after a frame: ${(await cost([])).toFixed(1)} us without mods, ${(await cost(["director", "counter"])).toFixed(0)} us with two`);
console.log(`mods in the app${release ? " (release)" : ""}: ${passed} / ${passed + failed} checks`);
process.exitCode = failed ? 1 : 0;
