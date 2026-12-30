// Debug drawing in a real page (#314, docs/debug-tools.md): the same 91 frames with and without `debug`, hashes and frame bytes.
// usage: node scripts/debug_draw_web.mjs <chrome> <base url> <out-prefix>
// The page runs with ?offscreen (headless Chrome loses the WebGPU device when a page draws to its canvas) and ?manual (frames
// come from window.game.step only); a picture is the frame read back from the module.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, base, prefix] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'debug-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check',
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader', '--window-size=1100,800',
  '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('debug_draw_web: timed out'); done(1); }, 240000);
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
  if (m.method === 'Runtime.exceptionThrown') need(false, 'page exception: ' + m.params.exceptionDetails.exception?.description);
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
// Play from the seed: 90 frames with the stick held, `at` = { frame: console line }, then one more frame, captured.
const PLAY = `async (at) => {
  const g = window.game, s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
  g.releaseAll(); g.configure('4', 'arena'); g.hold('w');
  const said = [];
  for (let i = 0; i < 90; i++) { if (at[i]) said.push(g.console(at[i])); g.step(1); }
  if (at[90]) said.push(g.console(at[90]));
  x.app_request_capture(app);
  const hash = String(g.step(1));
  for (let i = 0; i < 300 && x.app_capture_ptr(app) === 0n; i++) { await new Promise((r) => setTimeout(r, 10)); g.step(1); } // a later frame takes the finished copy
  const p = x.app_capture_ptr(app); if (p === 0n) throw new Error('no capture');
  const pitch = x.app_capture_pitch(app), w = c.width, h = c.height, d = s.rt.bytes(p, pitch * h).slice();
  x.app_capture_release(app);
  const out = new OffscreenCanvas(w, h), img = new ImageData(w, h);
  for (let y = 0; y < h; y++) img.data.set(d.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
  for (let q = 3; q < img.data.length; q += 4) img.data[q] = 255;
  out.getContext('2d').putImageData(img, 0, 0);
  const b = new Uint8Array(await (await out.convertToBlob({ type: 'image/png' })).arrayBuffer());
  let t = ''; for (let i = 0; i < b.length; i += 8192) t += String.fromCharCode(...b.subarray(i, i + 8192));
  const sha = [...new Uint8Array(await crypto.subtle.digest('SHA-256', img.data))].map((v) => v.toString(16).padStart(2, '0')).join('');
  return JSON.stringify({ hash, sha, said, w, h, png: btoa(t) });
}`;
const play = async (at, name) => {
  const r = JSON.parse(await js(`(${PLAY})(${JSON.stringify(at)})`));
  writeFileSync(`${prefix}_${name}.png`, Buffer.from(r.png, 'base64'));
  return r;
};

await send('Runtime.enable');
await send('Page.enable');
await send('Emulation.setDeviceMetricsOverride', { width: 1000, height: 640, deviceScaleFactor: 2, mobile: false });
await send('Page.navigate', { url: `${base}/index.html?offscreen&manual&seed=4&scene=arena` });
for (let i = 0; i < 600 && !(await js('Boolean(window.shell && (window.shell.error || (window.game && window.shell.x)))')); i++) await new Promise((r) => setTimeout(r, 100));
const err = await js('window.shell && window.shell.error');
if (err) { console.log('page error: ' + err); done(1); }

// the page's own first frames leave the loop between two ticks, and `configure` keeps that; the runs compared all follow one
await play({}, 'off');
const plain = await play({}, 'off');
const again = await play({}, 'off');
need(plain.hash === again.hash && plain.sha === again.sha, `without debug, twice: hash ${plain.hash}, ${plain.w} x ${plain.h}, the same bytes`);
const all = await play({ 0: 'debug all' }, 'all');
need(all.hash === plain.hash, `debug all over 91 frames: the game's hash is the same`);
need(all.sha !== plain.sha, 'and the picture is not');
const off = await play({ 0: 'debug all', 90: 'debug off' }, 'after');
need(off.hash === plain.hash && off.sha === plain.sha, 'turned off for the last frame: the bytes of the frame that never had it');
const shapes = await play({ 90: 'debug shapes' }, 'shapes');
need(shapes.sha !== plain.sha && shapes.sha !== all.sha, 'debug shapes for one frame');
const refused = await js(`(() => { try { return window.game.console('debug nosuch'); } catch (e) { return 'threw ' + e.message; } })()`);
console.log('  debug nosuch: ' + refused);
console.log(`test-debug-draw-web: ${passed} passed, ${failed} failed`);
done(failed ? 1 : 0);
