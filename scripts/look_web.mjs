// The example game of docs/game-look.md (app/shell_look) in a real page (#321): every `Look` item left out in turn, photo mode,
// a pause, and what the mixer renders after each request of `GameMode.sound`.
// usage: node scripts/look_web.mjs <chrome> <base url> <out-prefix>
// The page runs with ?offscreen (headless Chrome loses the WebGPU device when a page draws to its canvas) and ?manual (frames
// come from window.game.step only); a picture is the frame read back from the module, the sound is app_audio_render's samples.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, base, prefix] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'look-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check',
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader', '--window-size=1100,800',
  '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('look_web: timed out'); done(1); }, 900000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0, failed = 0, passed = 0; const pending = new Map();
const need = (cond, what) => { console.log(`  [${cond ? 'PASS' : 'FAIL'}] ${what}`); cond ? passed++ : failed++; };
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result ?? m.error); pending.delete(m.id); }
  if (m.method === 'Runtime.consoleAPICalled' && process.env.VERBOSE) console.log('console:', m.params.args.map((a) => a.value ?? a.description).join(' ').slice(0, 600));
  if (m.method === 'Log.entryAdded' && process.env.VERBOSE) console.log('log:', m.params.entry.text.slice(0, 900));
  if (m.method === 'Runtime.exceptionThrown') need(false, 'page exception: ' + m.params.exceptionDetails.exception?.description);
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
// LOOK_ALL=1: every item, 5 minutes; otherwise five, one per kind of path (a uniform, a
// photo, a table, a file, the particles). tests/look_native.mojo judges each of them on the renderer alone.
const EVERY = 'sun,atmosphere,environment,photo,box,contact,atlas,point,spot,dir,area,cookie,ies,lut,bloom,fog,user,texture,particles,samples'.split(',');
const ITEMS = process.env.LOOK_ALL ? EVERY : ['sun', 'photo', 'lut', 'texture', 'particles'];
await send('Runtime.enable');
await send('Log.enable');
await send('Page.enable');
await send('Emulation.setDeviceMetricsOverride', { width: 640, height: 400, deviceScaleFactor: 1, mobile: false });
const HELPERS = `window.lookTest = {
  async frame() {
    const g = window.game, s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
    x.app_request_capture(app); const hash = String(g.step(1));
    for (let i = 0; i < 100 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => setTimeout(r, 10));
    // the pixels are fetched in a frame, so a frame that must not count (the hash below is the captured frame's)
    for (let i = 0; i < 300 && x.app_capture_ptr(app) === 0n; i++) { await new Promise((r) => setTimeout(r, 100)); g.step(1); }
    const p = x.app_capture_ptr(app); if (p === 0n) throw new Error('no capture');
    const pitch = x.app_capture_pitch(app), w = c.width, h = c.height, d = s.rt.bytes(p, pitch * h).slice();
    x.app_capture_release(app);
    const out = new Uint8ClampedArray(w * h * 4);
    for (let y = 0; y < h; y++) out.set(d.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
    for (let q = 3; q < out.length; q += 4) out[q] = 255;
    return { w, h, px: out, hash };
  },
  async png(f) {
    const o = new OffscreenCanvas(f.w, f.h); o.getContext('2d').putImageData(new ImageData(f.px, f.w, f.h), 0, 0);
    const b = new Uint8Array(await (await o.convertToBlob({ type: 'image/png' })).arrayBuffer());
    let t = ''; for (let i = 0; i < b.length; i += 8192) t += String.fromCharCode(...b.subarray(i, i + 8192));
    return btoa(t);
  },
  // loudness of the next \`n\` blocks of 480 frames each
  sound(n) {
    const s = window.shell, x = s.x, p = s.rt.alloc(480 * 8), out = [];
    for (let i = 0; i < n; i++) { x.app_audio_render(s.app, p, 480); let e = 0; const v = s.rt.f32(p, 960); for (const a of v) e += a * a; out.push(Math.sqrt(e / 960)); }
    s.rt.free(p); return out;
  },
  // the same without the constant part of each channel: the test stream is a constant 0.5, so this hears only the rest
  moving(n) {
    const s = window.shell, x = s.x, p = s.rt.alloc(480 * 8); let sum = 0;
    for (let i = 0; i < n; i++) {
      x.app_audio_render(s.app, p, 480); const v = s.rt.f32(p, 960);
      for (const c of [0, 1]) { let m = 0, q = 0; for (let k = c; k < 960; k += 2) { m += v[k]; q += v[k] * v[k]; } sum += Math.max(q / 480 - (m / 480) ** 2, 0); }
    }
    s.rt.free(p); return Math.sqrt(sum / n / 2);
  },
};`;
const open = async (scene, extra = '') => {
  await send('Page.navigate', { url: `${base}/index.html?offscreen&manual&seed=0&scene=${scene}${extra || '&nomusic'}` });
  await new Promise((r) => setTimeout(r, 200));
  for (let i = 0; i < 600 && !(await js('Boolean(window.shell && (window.shell.error || (window.game && window.shell.x)))')); i++) await new Promise((r) => setTimeout(r, 100));
  const err = await js('window.shell && window.shell.error');
  if (err) { console.log('page error: ' + err); done(1); }
  await js(HELPERS);
  // the GPU is ready after some frames; the game stands still for them, or a picture would be of a later step on a slow machine
  await js('(async () => { game.suspend(1); await lookTest.frame(); game.resume(0); })()');
};
const pixels = async (name) => {
  const r = JSON.parse(await js(`(async () => { const f = await lookTest.frame(); return JSON.stringify({ png: await lookTest.png(f), px: btoa(Array.from(f.px, (v) => String.fromCharCode(v)).join('')), hash: f.hash }); })()`));
  if (name) writeFileSync(`${prefix}_${name}.png`, Buffer.from(r.png, 'base64'));
  return { px: Buffer.from(r.px, 'base64'), hash: r.hash };
};
const differ = (a, b, by = 2) => { let n = 0; for (let i = 0; i < a.length; i += 4) if (Math.abs(a[i] - b[i]) > by || Math.abs(a[i + 1] - b[i + 1]) > by || Math.abs(a[i + 2] - b[i + 2]) > by) n++; return n; };
const mean = (a, b) => { let s = 0; for (let i = 0; i < a.length; i++) s += Math.abs(a[i] - b[i]); return s / (a.length * 0.75); };
const play = async (scene, name) => { await open(scene); await js('for (let i = 0; i < 6; i++) { game.step(9, false); game.step(1); }'); return pixels(name); };

// ---- the picture
const all = await play('all', 'all');
need(await js('JSON.stringify(shell.packed ?? null)').then((p) => { console.log('packed:', p); return true; }), 'the page loaded');
const again = await play('all');
need(all.hash === '10147181573180664063', `the page's hash after 61 steps is the native one (tests/look_native.mojo): ${all.hash}`);
need(differ(all.px, again.px, 0) === 0 && all.hash === again.hash, `the example twice: hash ${all.hash}, the same bytes`);
const none = await play('none', 'none');
need(differ(all.px, none.px) > all.px.length / 8 && none.hash === all.hash, `without all of it: another picture, the same game hash`);
const dusk = ITEMS.includes('environment') ? await play('-photo') : all;  // the photo, when it is there, is the environment
for (const item of ITEMS) {
  const r = await play((item === 'environment' ? '-photo,-' : '-') + item);
  const n = differ((item === 'environment' ? dusk : all).px, r.px);
  need(n > 40 && r.hash === all.hash, `without ${item}: ${n} of ${all.px.length / 4} pixels change, the game's hash does not`);
}
const casc = await play('-box'), flat = await play('-box,-cascades');
need(differ(casc.px, flat.px) > 40, `without cascades (and the box): ${differ(casc.px, flat.px)} pixels change`);

// ---- a compressed texture (#312): the wall from wall.ktx2, on a device that samples only one of the formats, then on one with none.
// The page's own WebGPU is asked as on such a device: a request for a feature it lacks is refused, as the standard says.
const only = (feature) => `(() => {
  const P = GPUAdapter.prototype, ask = P.requestDevice, make = GPUDevice.prototype.createTexture; window.sceneTextures = [];
  P.requestDevice = function (d = {}) { const bad = [...(d.requiredFeatures ?? [])].filter((f) => f !== '${feature}'); return bad.length ? Promise.reject(new TypeError('no ' + bad)) : ask.call(this, d); };
  GPUDevice.prototype.createTexture = function (d) { if (d.label === 'scene_textures') window.sceneTextures.push(d.format); return make.call(this, d); };
})()`;
const walls = {};
for (const [name, want] of [['none', 'rgba8unorm'], ['texture-compression-astc', 'astc-4x4-unorm'], ['texture-compression-bc', 'bc7-rgba-unorm'], ['texture-compression-etc2', 'etc2-rgba8unorm']]) {
  const { identifier } = await send('Page.addScriptToEvaluateOnNewDocument', { source: only(name) });
  const r = walls[name] = await play('%2Bktx2', `ktx2_${want}`);
  const made = await js('sceneTextures.at(-1)');
  need(made === want && r.hash === all.hash, `a .ktx2 wall on a device with ${name}: the textures are ${made}`);
  let sum = 0; for (let i = 0; i < r.px.length; i++) sum += (r.px[i] - walls.none.px[i]) ** 2;
  if (name !== 'none') need(sum > 0 && 10 * Math.log10(65025 * r.px.length / sum) > 38, `drawn from ${want}: PSNR ${(10 * Math.log10(65025 * r.px.length / sum)).toFixed(1)} dB against RGBA8`);
  // the white and the checker the renderer makes itself are converted too: the sparks are drawn with the white one
  need(differ(r.px, walls.none.px, 60) < 40, `${differ(r.px, walls.none.px, 60)} pixels are more than 60 of 255 off (125 are sparks; ETC2 has 5 at the hard edges of the picture)`);
  await send('Page.removeScriptToEvaluateOnNewDocument', { identifier });
}
need(differ(walls.none.px, all.px) > 2000, 'and it is not the .ltexture wall');

// ---- photo mode and what is changed while it runs
await play('all');
const X = 'shell.x', APP = 'shell.app';
need(await js(`${X}.app_photo(${APP}, 1)`) >= 0, 'photo mode opens');
const p1 = await pixels('photo'), p2 = await pixels();
const before = await pixels();
need(p1.hash === p2.hash && p2.hash === before.hash, 'the game stands still in photo mode');
need(differ(p2.px, before.px, 0) === 0, 'and so do its particles: two photo frames are the same bytes');
await js(`${X}.app_photo(${APP}, 0)`);
const back = await pixels('back');
need(mean(p1.px, back.px) < 12 && differ(p1.px, none.px) > all.px.length / 8, `the photo has the game's look: ${mean(p1.px, back.px).toFixed(2)} of 255 from the frame after it (${mean(none.px, back.px).toFixed(2)} without the look)`);
await js(`game.console('without bloom'), game.console('without point')`);
const live = await pixels();
need(differ(live.px, back.px) > 2000, 'changed while it runs (no bloom, no lamps): the next frame shows it');

// ---- a restart, a report and a page in the background
const steps = 'for (let i = 0; i < 6; i++) { game.step(9, false); game.step(1); }';
await play('-sun');
const noSun = await play('-sun');
await play('all');
await js(`game.configure(0, '-sun'); ${steps}`);
const restarted = await pixels();
need(differ(restarted.px, noSun.px, 0) === 0 && restarted.hash === noSun.hash, `all, then restarted without the sun: ${differ(restarted.px, noSun.px, 0)} pixels differ from a page opened without it`);
await js(`game.configure(0, 'all'); ${steps}`);
const full = await pixels();
need(differ(full.px, all.px, 0) === 0, `and restarted with everything: ${differ(full.px, all.px, 0)} pixels differ from a page opened with it`);
await open('-particles');
await js(`game.bugRecord(); game.console('without bloom'); ${steps} game.bugHold(true);`);  // held: reading the picture back takes frames
const was = await pixels();
await js(`window.__report = game.bugReport('look'); game.configure(0, 'none'); game.step(3); window.__same = game.bugLoad(window.__report).same; 0`);
const opened = await pixels('report');
need(await js('window.__same') && opened.hash === was.hash && differ(opened.px, was.px, 0) === 0, `an opened report has the look of its frame: ${differ(opened.px, was.px, 0)} pixels differ`);
await play('all');
await js('game.suspend(1)');
const hid1 = await pixels(), hid2 = await pixels();
need(hid1.hash === hid2.hash && differ(hid1.px, hid2.px, 0) === 0, 'suspended: the same frame, the particles stand still');

// ---- the sound: every step renders 10 ms blocks
await open('all');
const say = (line) => js(`(game.console(${JSON.stringify(line)}), game.step(1), 0)`);
const loud = async (blocks) => { const v = JSON.parse(await js(`JSON.stringify(lookTest.sound(${blocks}))`)); return v.reduce((a, b) => a + b, 0) / v.length; };
await js('game.step(5)');
const silent = await loud(50);
need(silent < 1e-6, `nothing asked for: silence (${silent})`);
await say('music tense');
const music = await loud(200);
need(music > 1e-3, `music tense: rms ${music.toFixed(4)}`);
await say('quiet');
await loud(100);
const quiet = await loud(200);
need(quiet < music * 0.05, `the music bus at -40 dB: ${quiet.toFixed(5)}`);
await say('music off');
await loud(400);
need(await loud(50) < 1e-6, 'music off: silence');
await say('horn');
const horn = await loud(20);
await js('game.step(1)');
need(horn > 0.05 && (await js('game.state().horn')) === true, `the stream: rms ${horn.toFixed(3)}, and the game sees it playing`);
await loud(200);
await js('game.step(1)');
const ended = await loud(20);
need(ended < 1e-3 && (await js('game.state().horn')) === false, `which ends by itself: rms ${ended}, playing ${await js('game.state().horn')}`);
await say('cave');
await loud(20);
await say('horn');
await loud(30);
const tail = await loud(20);
need(tail > 1e-4, `in the cave its echo stays after it ends: ${tail.toFixed(4)}`);

// ducking, layers, restart and report
await open('all');
await js('game.step(5)');
const moving = (blocks) => js(`lookTest.moving(${blocks})`);
await say('music tense');
await loud(100);
const plain = await moving(200);
await say('duck');
await say('horn');
await loud(5);
const under = await moving(15);
need(plain > 1e-3 && under < plain * 0.2, `the music while the horn plays: ${plain.toFixed(4)} without ducking, ${under.toFixed(4)} with`);
await loud(300);
await say('layer 0 0');
await loud(600);
const thin = await moving(400);
await say('layer 0 1');
await loud(600);
const thick = await moving(400);
need(Math.abs(thin - thick) > thick * 0.05, `layer 0 off ${thin.toFixed(4)}, on ${thick.toFixed(4)}`);
await say('quiet');
await js(`game.configure(0, 'all'); game.step(2)`);
await loud(400);
need(await loud(50) < 1e-6, 'a restart ends the music');
await say('music tense');
await loud(100);
const anew = await loud(200);
need(anew > music * 0.7, `and gives the music bus back: rms ${anew.toFixed(4)}`);
await open('all', '&music');
await js('game.bugRecord(); game.step(5)');
const calm = await loud(300);
await js(`game.bugLoad(game.bugReport('calm')); game.bugHold(false); game.step(2)`);
const after = await loud(300);
need(calm > 1e-3 && after > calm * 0.3, `the page's own music goes on when a report is opened: ${calm.toFixed(4)}, ${after.toFixed(4)}`);
await js(`game.configure(0, 'all'); game.step(1)`);  // a new recording
await say('music tense');
await loud(300);
await js(`window.__r = game.bugReport('tense'); game.configure(0, 'all'); game.step(1); game.bugLoad(window.__r); game.bugHold(false); game.step(2)`);
await loud(300);
need((await loud(200)) > 1e-3, 'a report of a game that asked for a track plays it');

console.log(`look_web: ${passed} / ${passed + failed} checks`);
done(failed ? 1 : 0);
