// The memory report through the wasm64 app under node (ludens-engine #219, app/memory_report.mojo): linear memory in pages
// equals the module's buffer, the peak never drops, and loading a font and an audio clip of known size raises those
// categories by exactly their bytes (the clip: frames x 2 channels x 4 bytes).
// usage: node --experimental-strip-types tests/test_memory.mjs build/app.wasm <ludens-wasm-rt host.mjs> <wgpu-mojo dir> <miniaudio-mojo dir>
import { readFileSync } from "node:fs";

const [wasm, hostMjs, wgpuDir, maDir] = process.argv.slice(2);
const { bootApp } = await import(new URL("../scripts/node_app.mjs", import.meta.url));
const { memoryStorage } = await import(new URL("../shell/web/os_host.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };

const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage: memoryStorage() });
const [ptr, len] = rt.str_in("#canvas");
const app = rt.call("app_init", ptr, len, 640, 480);
const game = createGameHook({ rt, app, keyCode });
if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
game.configure(7, "arena");
for (let i = 0; i < 3; i++) game.step(1, false);

const m0 = game.memory();
check(m0.pages > 0 && m0.linear_bytes === rt.memory.buffer.byteLength, `linear memory ${m0.linear_bytes} bytes = the buffer (${m0.pages} pages)`);
check(m0.peak_pages >= m0.pages, `peak ${m0.peak_pages} >= ${m0.pages} pages`);

const load = (name, bytes) => {
  const [np, nl] = rt.str_in(name);
  const p = rt.alloc(bytes.length);
  rt.put(p, bytes);
  const rc = rt.call("app_load_audio", app, np, nl, p, BigInt(bytes.length));
  rt.free(p);
  return rc;
};
const clip = new Uint8Array(readFileSync(new URL("../assets/audio/calm_pad.lsound", import.meta.url)));
const headerLen = new DataView(clip.buffer).getUint32(8, true);
const frames = JSON.parse(new TextDecoder().decode(clip.subarray(12, 12 + headerLen))).frames;
check(load("probe.lsound", clip) === 0, `loaded a ${clip.length}-byte .lsound of ${frames} frames`);
const m1 = game.memory();
check(m1.audio - m0.audio === frames * 8, `audio rose by ${m1.audio - m0.audio} bytes, expected ${frames} x 8 = ${frames * 8}`);

const font = new Uint8Array(readFileSync(new URL("../assets/fonts/NotoSansTC-Regular-24.lfont", import.meta.url)));
const fp = rt.alloc(font.length);
rt.put(fp, font);
check(rt.call("app_load_font", app, fp, BigInt(font.length)) === 0, `loaded a ${font.length}-byte .lfont`);
rt.free(fp);
const m2 = game.memory();
check(m2.font === font.length, `font is ${m2.font} bytes, the file's ${font.length}`);
check(m2.peak_pages >= m1.peak_pages && m2.pages * 65536 === rt.memory.buffer.byteLength, `after the loads: ${m2.pages} pages, peak ${m2.peak_pages}, grew in ${m2.grows} of the reads`);
check(m2.other === m2.linear_bytes - m2.font - m2.audio, `other = linear - font - audio = ${m2.other}`);
console.log(`memory: ${JSON.stringify(m2)}`);
console.log(`test_memory: ${passed} passed, ${failed} failed`);
process.exitCode = failed ? 1 : 0;  // not process.exit: node 24 can deadlock in it (scripts/node_app.mjs)
