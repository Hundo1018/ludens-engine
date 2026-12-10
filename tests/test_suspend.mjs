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

async function boot(storage, prefs) {
  const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage });
  const [ptr, len] = rt.str_in("#canvas");
  const app = rt.call("app_init", ptr, len, 640, 480);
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

console.log(`test_suspend: ${passed} / ${passed + failed} checks`);
process.exitCode = failed ? 1 : 0;  // not process.exit: node 24 can deadlock in it (scripts/node_app.mjs)
