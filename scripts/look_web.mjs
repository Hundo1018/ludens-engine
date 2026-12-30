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
setTimeout(() => { console.log('look_web: timed out'); done(1); }, 540000);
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
// LOOK_ALL=1: every item, 5 minutes; otherwise four, one per kind of path (a uniform, a
// table, a file, the particles). tests/look_native.mojo judges each of them on the renderer alone.
const EVERY = 'sun,atmosphere,environment,box,contact,atlas,point,spot,dir,area,cookie,ies,lut,bloom,fog,user,texture,particles,samples'.split(',');
const ITEMS = process.env.LOOK_ALL ? EVERY : ['sun', 'lut', 'texture', 'particles'];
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
};`;
const open = async (scene, extra = '') => {
  await send('Page.navigate', { url: `${base}/index.html?offscreen&manual&nomusic&seed=0&scene=${scene}${extra}` });
  await new Promise((r) => setTimeout(r, 200));
  for (let i = 0; i < 600 && !(await js('Boolean(window.shell && (window.shell.error || (window.game && window.shell.x)))')); i++) await new Promise((r) => setTimeout(r, 100));
  const err = await js('window.shell && window.shell.error');
  if (err) { console.log('page error: ' + err); done(1); }
  await js(HELPERS);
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
need(differ(all.px, again.px, 0) === 0 && all.hash === again.hash, `the example twice: hash ${all.hash}, the same bytes`);
const none = await play('none', 'none');
need(differ(all.px, none.px) > all.px.length / 8 && none.hash === all.hash, `without all of it: another picture, the same game hash`);
for (const item of ITEMS) {
  const r = await play('-' + item);
  const n = differ(all.px, r.px);
  need(n > 40 && r.hash === all.hash, `without ${item}: ${n} of ${all.px.length / 4} pixels change, the game's hash does not`);
}
const casc = await play('-box'), flat = await play('-box,-cascades');
need(differ(casc.px, flat.px) > 40, `without cascades (and the box): ${differ(casc.px, flat.px)} pixels change`);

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

console.log(`look_web: ${passed} / ${passed + failed} checks`);
done(failed ? 1 : 0);
