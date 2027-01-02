// The streaming example (app/shell_stream) on the built page in headless Chrome (#154): each scene's frame times, the game's
// own record of every picture, and a capture. scripts/stream_scene.py runs it and judges the numbers.
// usage: node scripts/stream_web.mjs <chrome> <url> <frames> <out.json> <picture prefix>
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, url, count, outFile, prefix] = process.argv.slice(2);
const frames = Number(count), profile = mkdtempSync(join(tmpdir(), 'stream-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`, '--window-size=700,560',
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader', '--remote-debugging-port=0', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.error('stream_web: timed out'); done(1); }, 400000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map();
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') console.error('page:', m.params.exceptionDetails.exception?.description ?? m.params.exceptionDetails.text);
  // the slow and the broken server: every picture of the pack late, or gone
  if (m.method === 'Fetch.requestPaused') {
    const q = { requestId: m.params.requestId }, pack = /\/assets\/[ds]\d+\.ltexture$/.test(m.params.request.url);
    if (pack && mode === 'gone') send('Fetch.fulfillRequest', { ...q, responseCode: 404 });
    else setTimeout(() => send('Fetch.continueRequest', q), pack && mode === 'late' ? 100 : 0);
  }
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const js = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
let mode = 'plain';
// the page draws by itself until it is told to hold; then this script calls the frames, 1/60 s each
await send('Page.enable');
await send('Page.addScriptToEvaluateOnNewDocument', { source: `{ const raf = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = (f) => window.__hold ? 0 : raf((t) => { if (!window.__hold) f(t); }); }` });
await send('Runtime.enable'); await send('Page.enable'); await send('Network.enable'); await send('Network.setCacheDisabled', { cacheDisabled: true });
const out = {};
for (const [name, scene, how] of [['web flat', 'flat', 'plain'], ['web fly', 'fly', 'plain'], ['web fast', 'fast', 'plain'],
  ['web fly, 100 ms server', 'fly', 'late'], ['web fly, no files', 'fly', 'gone']]) {
  mode = how;
  const began = Date.now();
  if (how === 'plain') await send('Fetch.disable'); else await send('Fetch.enable', { patterns: [{ urlPattern: '*.ltexture' }] });
  await send('Page.navigate', { url: 'about:blank' });
  await send('Page.navigate', { url: `${url}/?offscreen&seed=0&scene=flat` });
  for (let i = 0; i < 300; i++) { await sleep(100); if (await js('Boolean(window.shell && (window.shell.error || window.shell.started))').catch(() => false)) break; }
  const err = await js('window.shell.error ?? null'); if (err) { console.error('stream_web: page error:', err); done(1); }
  out[name] = JSON.parse(await js(`(async () => {
    const s = shell, x = s.x, app = s.app, t = [];
    // first the scene that loads nothing, until the GPU has every pipeline
    x.app_request_capture(app);
    for (let i = 0; x.app_capture_ptr(app) === 0n; i++) {
      if (i > 3000) throw new Error('nothing drawn in 30 s');
      await new Promise((r) => setTimeout(r, 10));
    }
    x.app_capture_release(app);
    window.__hold = true;
    game.configure('0', '${scene}');
    const t0 = performance.now();
    let due = t0, busy = false, drawn = 0;
    x.app_resize(app, 240, 136);
    for (let f = 0; f < ${frames}; f++) {
      await new Promise((r) => setTimeout(r, Math.max(0, due - performance.now())));
      const a = performance.now(); due = (a > due + 1000 / 60 ? a : due) + 1000 / 60; // a late frame is not caught up with a burst
      // ?offscreen draws a frame only for a capture, one at a time: the software GPU draws about 9 a second here while the
      // game runs 60, as on a machine whose GPU is too slow
      if (x.app_capture_ptr(app) !== 0n) { x.app_capture_release(app); busy = false; drawn++; }
      if (!busy) { x.app_request_capture(app); busy = true; }
      x.app_frame(app, 1 / 60);
      t.push([Math.round((a - t0) * 1000), Math.round((performance.now() - a) * 1000)]);
    }
    return JSON.stringify({ frames: t, drawn, hash: String(x.app_game_hash(app)), state: game.state() });
  })()`));
  console.error(`${name}: ${((Date.now() - began) / 1000).toFixed(1)} s`);
  if (how === 'plain') writeFileSync(`${prefix}_${scene}.png`, Buffer.from(await js(`(async () => {
    const s = shell, x = s.x, app = s.app, c = document.querySelector('canvas'), w = c.width, h = c.height;
    for (let i = 0; i < 600 && x.app_capture_ptr(app) === 0n; i++) { x.app_frame(app, 0); await new Promise((r) => setTimeout(r, 5)); }
    x.app_capture_release(app);  // the last small one
    x.app_resize(app, w, h); x.app_request_capture(app);
    for (let i = 0; i < 900 && x.app_capture_ptr(app) === 0n; i++) { x.app_frame(app, 0); await new Promise((r) => setTimeout(r, 5)); }
    if (x.app_capture_ptr(app) === 0n) throw new Error('no picture');
    const pitch = x.app_capture_pitch(app), d = s.rt.bytes(x.app_capture_ptr(app), pitch * h).slice(), px = new Uint8ClampedArray(w * h * 4);
    x.app_capture_release(app);
    for (let y = 0; y < h; y++) px.set(d.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
    for (let q = 3; q < px.length; q += 4) px[q] = 255;
    const o = new OffscreenCanvas(w, h); o.getContext('2d').putImageData(new ImageData(px, w, h), 0, 0);
    const b = new Uint8Array(await (await o.convertToBlob({ type: 'image/png' })).arrayBuffer());
    let r = ''; for (let i = 0; i < b.length; i += 8192) r += String.fromCharCode(...b.subarray(i, i + 8192));
    return btoa(r);
  })()`), 'base64'));
}
writeFileSync(outFile, JSON.stringify(out));
done(0);
