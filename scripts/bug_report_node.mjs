// Bug reports through the wasm module (#156), headless. usage: node --experimental-strip-types bug_report_node.mjs app.wasm host.mjs wgpu-dir ma-dir
// A tester's game runs with uneven frame times, keys, console commands and resets; its report is loaded in a second
// module, which must stand at the same hash, and then both run on with the same input and must stay equal.
import { writeFileSync } from "node:fs";

const [wasm, hostMjs, wgpuDir, maDir, keep] = process.argv.slice(2);
const { bootApp } = await import(new URL("./node_app.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));

let passed = 0, failed = 0;
const check = (ok, label) => { ok ? passed++ : failed++; console.log(`  [${ok ? "PASS" : "FAIL"}] ${label}`); };
const throws = (f) => { try { f(); return ""; } catch (e) { return String(e.message); } };
const boot = async () => {
  const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir });
  const [ptr, len] = rt.str_in("#canvas");
  const app = rt.call("app_init", ptr, len, 640, 480);
  if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
  const [b, n] = rt.str_in("build-under-test");
  rt.call("app_set_build_id", app, b, n);
  return { rt, app, game: createGameHook({ rt, app, keyCode }) };
};
// xorshift, so both games get the same script
const rng = (seed) => { let s = seed >>> 0; return (n) => { s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0; return s % n; }; };
const play = (g, r, frames, step = () => {}) => {
  for (let i = 0; i < frames; i++) {
    const k = ["KeyW", "KeyA", "KeyS", "KeyD", "Space", "KeyP"][r(12)];
    if (k === "KeyP" ? r(20) === 0 : k) (r(2) ? g.game.hold(k) : g.game.release(k));
    if (r(90) === 0) g.game.console(["spawn", "teleport 1 3 2", "cam.distance 9", "god"][r(4)]);
    const dt = [1 / 60, 1 / 144, 0.0171, 0.1, 0, 0.0331][r(6)];
    if (g.rt.call("app_step", g.app, dt) < 0) throw new Error("app_step failed");
    step(i);
  }
};

const a = await boot();
check(throws(() => a.game.bugReport()).includes("recording is off"), "no report while recording is off");
a.game.configure("5", "arena");
a.game.bugRecord(600, 120);
check(throws(() => a.game.bugReport()).includes("nothing recorded"), "no report before the first frame");
let same = 0, late = 0;
for (let run = 0; run < 8; run++) {
  a.game.releaseAll();
  if (run % 2 === 0) a.game.configure(String(run), "arena");
  play(a, rng(run + 1), 400 + 331 * run);
  if (run === 3) { a.game.suspend(1); a.game.resume(5000); play(a, rng(77), 50); }
  if (run === 6) { a.game.suspend(1); a.game.resume(0.1 + run / 3); } // the key right after the page came back, before a frame
  const at = a.game.hash();
  const png = new Uint8Array([137, 80, 78, 71, run]);
  const file = a.game.bugReport(`stuck in the crate, run ${run} 卡住`, png);
  if (keep && run === 0) writeFileSync(keep, file);
  const b = await boot();
  const r = b.game.bugLoad(file);
  late += r.start > 0 ? 1 : 0;
  const stands = r.same && r.hash === at && b.game.hash() === at && r.note === `stuck in the crate, run ${run} 卡住` && r.sameBuild && r.screenshot.length === 5 && r.screenshot[4] === run;
  b.game.step(30, false);
  const held = b.game.bugHold() && b.game.hash() === at;
  b.game.bugHold(false);
  a.game.releaseAll();
  // a's released keys end their hold in its next frame; b never had them down, so compare from a frame with no input
  const r1 = rng(run + 100), r2 = rng(run + 100);
  a.rt.call("app_step", a.app, 0); b.rt.call("app_step", b.app, 0);
  play(a, r1, 300); play(b, r2, 300);
  const on = a.game.hash() === b.game.hash();
  if (stands && held && on) same++;
  else console.log(`    run ${run}: same ${r.same} stands ${stands} held ${held} runs on ${on}`, r.start, r.end);
}
check(same === 8, `8 runs: the loaded report stands at the tester's hash, holds, and 300 more frames of the same input stay equal (${same})`);
check(late >= 4, `${late} of them start at a snapshot in the middle`);

const file = a.game.bugReport("x");
const before = a.game.hash();
const cut = throws(() => a.game.bugLoad(file.slice(0, file.length - 9)));
const flipped = file.slice(); flipped[100] ^= 4;
check(cut.includes("checksum") && throws(() => a.game.bugLoad(flipped)).includes("checksum") && throws(() => a.game.bugLoad(new Uint8Array(0))).includes("too short"), "a cut, a changed and an empty file are refused");
check(a.game.hash() === before && !a.game.bugHold(), "the running game is unchanged by a refused file");
a.game.bugLoad(file);
a.game.bugHold(false);
play(a, rng(5), 200);
check(a.game.bugLoad(a.game.bugReport("again")).same, "a report of a game that was itself loaded from a report");
// an opened report while its tab is hidden; input while held; a trap
a.game.bugHold(false);
play(a, rng(6), 1500);
const c = await boot();
const files = async () => { for (let i = 0; i < 4; i++) { c.game.step(1, false); await new Promise((r) => setTimeout(r, 0)); } }; // the store's file reads answer between frames
await files();
check(c.game.suspend(2) === 1, "the player's own game autosaves");
await files();
c.game.bugLoad(a.game.bugReport());
const at = c.game.hash();
check(c.game.suspend(1) === 0 && (c.game.resume(1000), c.game.hash()) === at, "an opened report: hiding the tab changes nothing and saves nothing");
c.game.bugHold(false);
await files();
check(c.game.suspend(2) === 0, "nor does its game autosave after it runs on");
const d = await boot();
d.game.hold("KeyW");
d.rt.call("app_step", d.app, 1 / 60);
d.game.bugRecord(0, 100);
d.game.step(5, false);
const counts = () => BigInt.asUintN(64, d.rt.call("app_touch_counts", d.app));
d.rt.call("app_touch", d.app, 7, 1, 100, 100, 0);
d.game.step(1, false);
const down = counts();
d.game.bugHold(true);
check(counts() !== down, "a finger that is down when the game is held is cancelled");
d.game.press("KeyP"); // dropped: the game is held
d.game.step(5, false);
d.game.bugHold(false);
d.game.step(5, false);
check(!d.game.state().paused, "a key pressed while the game is held does nothing");
const still = d.game.state().tick;
d.game.step(60, false);
check(d.game.state().tick === still + 60, "and the game runs on");
d.game.console("crash");
const trap = throws(() => d.game.step(1, false));
check(trap !== "", "a trap: " + trap);
const broke = d.game.bugFreeze(trap) ?? d.game.bugFinish("it crashed");
const e = await boot();
const rep = e.game.bugLoad(broke);
check(rep.error === trap && rep.note === "it crashed" && e.game.bugHold(), "the report of a trap opens before the frame: " + rep.error);
e.game.bugHold(false);
e.game.step(1, false);
check(e.game.state().tick > 60, "and runs that frame");
a.game.bugRecord(-1);
check(throws(() => a.game.bugFreeze()).includes("recording is off"), "recording stops");
console.log(`bug_report_node: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
