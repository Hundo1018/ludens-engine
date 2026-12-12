// The page going to the background (ludens-engine #199) through the wasm64 app under node, no WebGPU: the game pauses and its autosave
// is written; a second module instance on the same storage loads it back to the same hash. The system's preferences are the
// first run's settings when there is no profile file and lose to one when there is.
// usage: node --experimental-strip-types tests/test_suspend.mjs build/app.wasm <ludens-wasm-rt host.mjs> <wgpu-mojo dir> <miniaudio-mojo dir>

const [wasm, hostMjs, wgpuDir, maDir] = process.argv.slice(2);
const { bootApp } = await import(new URL("../scripts/node_app.mjs", import.meta.url));
const { memoryStorage } = await import(new URL("../shell/web/os_host.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));

let lastRt = null, lastApp = 0n; // the newest instance, for the #126 checks that call app_step with their own frame times
async function boot(storage, prefs) {
  const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage });
  lastRt = rt;
  const [ptr, len] = rt.str_in("#canvas");
  const app = rt.call("app_init", ptr, len, 640, 480);
  lastApp = app;
  const game = createGameHook({ rt, app, keyCode });
  if (prefs) game.systemPrefs(...prefs);
  if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
  game.configure(7, "arena");
  return game;
}
const run = async (game, n) => { for (let i = 0; i < n; i++) { game.step(1, false); await tick(); } };

// ---- suspend: pause and autosave; a second instance loads the autosave back to the same hash
const storage = memoryStorage();
let game = await boot(storage);
await run(game, 3);
game.hold("KeyD");
await run(game, 90);
game.release("KeyD");
check(game.state().paused === false, "running before the suspend");
const playBefore = game.playMs();
game.wallClock(1765180800000);
const wrote = game.suspend(1);
await run(game, 2);
const at = game.state();
const names = [...storage.files.keys()].filter((k) => k.includes("auto"));
check(wrote === 1 && at.paused === true, `suspend: the demo pauses and asks for its autosave (app_suspend = ${wrote})`);
check(names.length > 0, `the autosave file is written: ${JSON.stringify(names)}`);
await run(game, 30);
check(JSON.stringify(game.state()) === JSON.stringify(at), "paused: 30 more frames change nothing");
game.resume(5000);
const hash = at.hash;
const meta = game.autosaveMeta();
check(meta.present && meta.saved_at_ms === 1765180800000 && meta.generation === 1 && meta.thumb_w === 0, `the autosave carries metadata: ${JSON.stringify(meta)}`);
check(Math.abs(meta.play_ms - Math.trunc(playBefore)) <= 0 && playBefore > 1500, `play time is the game frames so far (${playBefore.toFixed(1)} ms)`);
check(meta.summary.startsWith("arena, tick "), `the game's summary: ${JSON.stringify(meta.summary)}`);
check([...storage.files.keys()].includes("saves/run/auto.m0") && ![...storage.files.keys()].some((k) => k.includes("auto.t")), "metadata in run/auto.m0, no thumbnail file (thumbnails are off by default)");

const second = await boot(storage);
await run(second, 3);
check(second.state().hash !== hash, "a fresh instance starts elsewhere");
check(second.loadAutosave() === 0, "the second instance asks for the autosave");
let st = 1;
for (let i = 0; i < 20 && st === 1; i++) { await run(second, 1); st = second.autosaveState(); }
const meta2 = second.autosaveMeta();
check(meta2.present && meta2.play_ms === meta.play_ms && meta2.summary === meta.summary, `a second instance reads the autosave's metadata at start: ${JSON.stringify(meta2)}`);
check(second.playMs() >= meta.play_ms, `and its play time goes on from it (${second.playMs().toFixed(1)} ms >= ${meta.play_ms})`);
check(st === 2 && second.state().hash === hash, `it loads to the same hash: state ${st}, ${second.state().hash} vs ${hash}`);

// ---- system preferences: first run (no profile) takes them; a profile wins
const fresh = memoryStorage();
const first = await boot(fresh, [true, 150, true]);
await run(first, 5);
check(first.accessText() === "access text_scale 150\naccess reduce_motion on\n", `first run with reduced motion and a 24 px root font: ${JSON.stringify(first.accessText())}`);
check(![...fresh.files.keys()].includes("profile/actions.txt"), "the preferences are not written to a profile");
const kept = memoryStorage();
await kept.write("profile/actions.txt", new TextEncoder().encode("ludens-profile 1\naccess shake 30\n"));
const later = await boot(kept, [true, 150, false]);
await run(later, 5);
check(later.accessText() === "access shake 30\n", `with a profile the system's preferences are not applied: ${JSON.stringify(later.accessText())}`);
const none = await boot(memoryStorage(), [false, 100, false]);
await run(none, 5);
check(none.accessText() === "", "no preferences: the defaults");

// ---- #126: a hidden tab stops the shell's loop (FrameLoop.background_pause), whatever the frames that still come
{
  const g = await boot(memoryStorage());
  const rt = lastRt, app = lastApp;
  const stepDt = (dt) => { const rc = rt.call("app_step", app, dt); if (rc < 0) throw new Error(`app_step(${dt}) = ${rc}`); };
  await run(g, 30);
  const play0 = g.playMs(), st0 = g.state();
  check(g.suspend(1) === 1, "hidden: the suspend is taken");
  g.hold("KeyD"); g.press("Escape"); g.press("Space");
  for (const dt of [0, 1 / 60, 0.1, 5, 3600, 1e9, Number.MAX_VALUE]) for (let i = 0; i < 20; i++) stepDt(dt);
  g.release("KeyD");
  check(g.playMs() === play0, `hidden: 140 frames of 0 s .. 1e308 s add no play time (${play0} ms before and after)`);
  const sim = ({ paused, hash, ...rest }) => JSON.stringify(rest); // the demo's own pause flag (and the hash over it) is its on_suspend's
  check(sim(g.state()) === sim(st0) && g.state().tick === st0.tick, `hidden: keys and frames change nothing in the simulation (tick ${g.state().tick})`);
  // two suspends then one resume; the demo pauses itself on suspend (game/demo_mode.mojo on_suspend), so P unpauses it
  g.suspend(1);
  g.resume(3_600_000);
  const t0 = g.state().tick;
  g.press("KeyP");
  stepDt(0.1); // the old clamp: 0.1 s = 6 ticks at once
  const first = g.state().tick - t0;
  check(first <= 1, `first frame back after 1 h hidden, 0.1 s long: ${first} tick (<= 1, not 6)`);
  for (let i = 0; i < 60; i++) stepDt(1 / 60);
  const later = g.state().tick - t0 - first;
  check(later === 60 && g.state().paused === false, `then 60 frames of 1/60 s run 60 ticks (${later})`);
  // pagehide (reason 2) does not stop the loop: the back/forward cache can show the page again without a resume
  const t1 = g.state().tick;
  g.suspend(2);
  g.press("KeyP"); // the demo paused itself again; the loop itself must still be running
  for (let i = 0; i < 10; i++) stepDt(1 / 60);
  check(g.state().tick - t1 === 10, `after pagehide the loop still runs: ${g.state().tick - t1} ticks in 10 frames`);
  // a restart while hidden stays stopped until the resume
  g.suspend(1);
  g.configure(3, "arena");
  const t2 = g.state().tick;
  for (let i = 0; i < 10; i++) stepDt(1 / 60);
  check(g.state().tick === t2, "a restart while hidden stays stopped");
  g.resume(10);
  for (let i = 0; i < 10; i++) stepDt(1 / 60);
  check(g.state().tick - t2 === 10, `and runs after the resume (${g.state().tick - t2} ticks in 10 frames)`);
}

console.log(`test_suspend: ${passed} / ${passed + failed} checks`);
process.exitCode = failed ? 1 : 0;  // not process.exit: node 24 can deadlock in it (scripts/node_app.mjs)
