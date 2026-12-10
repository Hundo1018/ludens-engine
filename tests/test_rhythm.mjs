// Rhythm timing through the wasm64 app under node (ludens-engine #217, game/rhythm.mojo): the beat events of 60 s at 60 Hz
// with 128 bpm hash to the value the native build prints (tests/game_rhythm.mojo PROBE_HASH), and the audio clock export
// takes the shell's numbers while the game runs.
// usage: node --experimental-strip-types tests/test_rhythm.mjs build/app.wasm <ludens-wasm-rt host.mjs> <wgpu-mojo dir> <miniaudio-mojo dir>

const [wasm, hostMjs, wgpuDir, maDir] = process.argv.slice(2);
const { bootApp } = await import(new URL("../scripts/node_app.mjs", import.meta.url));
const { memoryStorage } = await import(new URL("../shell/web/os_host.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const NATIVE = 17474192215274666454n; // tests/game_rhythm.mojo PROBE_HASH

const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage: memoryStorage() });
const h = BigInt.asUintN(64, BigInt(rt.call("app_beat_probe", 128000, 4, 37, 16667, 3600)));
check(h === NATIVE, `beat probe 128 bpm, 3,600 frames of 16.667 ms: wasm64 ${h}, native ${NATIVE}`);
const [ptr, len] = rt.str_in("#canvas");
const app = rt.call("app_init", ptr, len, 640, 480);
const game = createGameHook({ rt, app, keyCode });
if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
game.configure(7, "arena");
let ok = true;
for (let i = 0; i < 30; i++) {
  rt.call("app_audio_clock", app, BigInt(i * 800), 48000, 20000);
  try { game.step(1, false); } catch (e) { ok = false; console.log(String(e)); }
}
check(ok, "30 frames with app_audio_clock before each run");
console.log(`test_rhythm: ${passed} passed, ${failed} failed`);
process.exitCode = failed ? 1 : 0;  // not process.exit: node 24 can deadlock in it (scripts/node_app.mjs)
