// Player-made mods on the built page in headless Chrome (#148): what the page loads from mods/, the frames around a mod that
// never returns, and the mods' variables after a save and a reload. Prints one JSON line; scripts/mods_web_check.py judges it.
// usage: node scripts/mods_web.mjs <chrome> <url> [screenshot.png]
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, url, shot] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'mods-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`, '--window-size=1000,700',
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader', '--remote-debugging-port=0', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.error('mods_web: timed out'); done(1); }, 100000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map(), out = { thrown: [], said: [] };
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') out.thrown.push(m.params.exceptionDetails.exception?.description ?? m.params.exceptionDetails.text);
  if (m.method === 'Runtime.consoleAPICalled' && m.params.args[0]?.value?.startsWith?.('[mod ')) out.said.push(m.params.args[0].value);
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const js = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
await send('Runtime.enable'); await send('Page.enable');
// the time of every animation frame, from before the page's own script
await send('Page.addScriptToEvaluateOnNewDocument', { source: '(() => { window.__at = []; (function f(t) { __at.push(t); requestAnimationFrame(f); })(performance.now()); })()' });
const open = async () => {
  await send('Page.navigate', { url });
  for (let i = 0; i < 600; i++) { await sleep(100); if (await js('Boolean(window.shell && (window.shell.error || (window.shell.mods && window.game && window.shell.started)))').catch(() => false)) break; }
  const err = await js('window.shell.error'); if (err) { console.error('mods_web: page error:', err); done(1); }
};
const look = () => js(`(() => { const m = shell.mods; return { state: game.state(), ms: m.lastMs(), reports: m.reports, refusals: m.refusals,
  mods: m.runtime.mods.map((x) => ({ name: x.manifest.name, enabled: x.enabled, vars: Object.fromEntries([...x.vars].map(([k, v]) => [k, String(v)])) })) }; })()`);

await open();
await js(`game.hold('KeyW')`);
for (let i = 0; i < 6; i++) { await js(`game.press('Space')`); await sleep(900); }
out.played = await look();
out.frames = await js('__at.length');
// a loop mod handed over while the game runs: the frames just before and after
out.hang = await js(`(async () => {
  const get = async (f) => new Uint8Array(await (await fetch('./late/' + f)).arrayBuffer());
  const manifest = JSON.parse(new TextDecoder().decode(await get('mod.json'))), wasm = await get(manifest.wasm);
  const n = __at.length, tick = game.state().tick;
  await shell.mods.add(manifest, wasm);
  const costs = []; for (let i = 0; i < 20; i++) { await new Promise((r) => requestAnimationFrame(r)); costs.push(shell.mods.lastMs()); }
  const gaps = (a) => a.slice(1).map((t, i) => t - a[i]);
  return { before: gaps(__at.slice(n - 40, n)), after: gaps(__at.slice(n)), costs, ticks: game.state().tick - tick, report: shell.mods.reports.at(-1) };
})()`);
// ?offscreen draws nothing to the canvas: the picture comes from the module's own frame capture
if (shot) writeFileSync(shot, Buffer.from(await js(`(async () => {
  const s = shell, x = s.x, app = s.app, c = document.querySelector('canvas'), w = c.width, h = c.height;
  x.app_request_capture(app);
  for (let i = 0; i < 300 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const pitch = x.app_capture_pitch(app), d = s.rt.bytes(x.app_capture_ptr(app), pitch * h).slice(), out = new Uint8ClampedArray(w * h * 4);
  x.app_capture_release(app);
  for (let y = 0; y < h; y++) out.set(d.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
  for (let q = 3; q < out.length; q += 4) out[q] = 255;
  const o = new OffscreenCanvas(w, h); o.getContext('2d').putImageData(new ImageData(out, w, h), 0, 0);
  const b = new Uint8Array(await (await o.convertToBlob({ type: 'image/png' })).arrayBuffer());
  let t = ''; for (let i = 0; i < b.length; i += 8192) t += String.fromCharCode(...b.subarray(i, i + 8192));
  return btoa(t);
})()`), 'base64'));
await js(`game.releaseAll(); game.suspend(1)`);
await sleep(500);
out.saved = await look();
await open();
out.fresh = await look();
await js('game.loadAutosave()');
for (let i = 0; i < 100 && (await js('game.autosaveState()')) === 1; i++) await sleep(30);
await sleep(200);
out.loaded = await look();
out.loadedState = await js('game.autosaveState()');
console.log(JSON.stringify(out));
done(0);
