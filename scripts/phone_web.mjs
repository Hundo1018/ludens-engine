// Route A of ludens-engine #21 / #25 in a real Chrome over the DevTools protocol: a phone's Chrome reached through
// `adb forward tcp:<port> localabstract:chrome_devtools_remote` (scripts/phone_check.py web), or a desktop Chrome this
// script starts (--chrome <path>, to check the script itself).
// usage: node scripts/phone_web.mjs (--port <devtools port> | --chrome <path>) <site url> <bench query> <out.json>
// <site url> serves build/phones/site (the web build, bench.html, bench.wasm). Prints and writes one JSON object:
//   userAgent, memory64 (true or the error), adapter (vendor, architecture, device, description, or null),
//   game: hash after 300 ticks of `?manual&seed=0` (no drawing), drawn frames: CPU ms per frame p50 / p95 of 600,
//   paced: frames counted over 10 s of the normal page (requestAnimationFrame), bench: what bench.html measured.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const args = process.argv.slice(2);
let port = 0, chrome = '';
if (args[0] === '--port') port = Number(args[1]);
else if (args[0] === '--chrome') chrome = args[1];
else { console.error('usage: phone_web.mjs (--port N | --chrome PATH) <site url> <bench query> <out.json>'); process.exit(2); }
const [site, benchQuery, outFile] = args.slice(2);
let proc = null, profile = '';
const done = (c) => { if (proc) proc.kill(); if (profile) try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.error('phone_web: timed out after 20 minutes'); done(1); }, 20 * 60 * 1000);
if (chrome) {
  profile = mkdtempSync(join(tmpdir(), 'phone-web-'));
  proc = spawn(chrome, ['--no-sandbox', `--user-data-dir=${profile}`, '--enable-unsafe-webgpu', '--window-size=1280,800',
    '--remote-debugging-port=0', '--no-first-run', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function open(url) {
  // Chrome (desktop and Android) opens a tab with PUT /json/new?<url>
  // the URL goes after /json/new? as it is, so its own & would end it: written %26 (the way editor_web_check does)
  const t = await (await fetch(`http://127.0.0.1:${port}/json/new?${url.replaceAll('&', '%26')}`, { method: 'PUT' })).json();
  const ws = new WebSocket(t.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener('open', r));
  let id = 0; const pending = new Map(); const errors = [];
  ws.addEventListener('message', (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
    if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description ?? 'exception');
  });
  const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  await send('Runtime.enable');
  const js = async (expression) => {
    const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r?.exceptionDetails) throw new Error(`${expression.slice(0, 60)}: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r?.result?.value;
  };
  const close = async () => { try { await fetch(`http://127.0.0.1:${port}/json/close/${t.id}`); } catch {} ws.close(); };
  return { js, close, errors };
}

const out = {};
const page = await open(`${site}/index.html?manual&nomusic&seed=0`);
out.userAgent = await page.js('navigator.userAgent');
out.memory64 = await page.js(`(() => { try { new WebAssembly.Memory({ initial: 1n, maximum: 2n, address: 'i64' }); return true; } catch (e) { return String(e); } })()`);
out.adapter = await page.js(`(async () => { const a = await navigator.gpu?.requestAdapter(); if (!a) return null; const i = a.info || {};
  return { vendor: i.vendor, architecture: i.architecture, device: i.device, description: i.description }; })()`);
let ready = false;
for (let i = 0; i < 240 && !ready; i++) { ready = await page.js('!!(window.game && window.shell && window.shell.app)'); if (!ready) await sleep(250); }
if (!ready) {
  out.game = { error: `the page did not start: ${await page.js('window.shell && window.shell.error')} ${page.errors.join(' | ')}` };
} else {
  await page.js(`document.getElementById('splash')?.classList.add('gone')`);
  const hash = await page.js('String(window.game.step(300, false))');
  // drawn frames: what app_frame costs on the main thread (encode and submit; the GPU runs after it). app_frame returns 0
  // and draws nothing until the WebGPU device has arrived, which needs the event loop: frames with a yield between them
  // until one is drawn (up to 20 s), then 600 timed frames, each followed by a yield so the canvas is presented.
  const ms = await page.js(`(async () => { const s = window.shell, yieldNow = () => new Promise((r) => setTimeout(r, 0));
    let drawn = 0; const t0 = performance.now();
    while (drawn === 0 && performance.now() - t0 < 20000) { drawn = s.x.app_frame(s.app, 1 / 60); await new Promise((r) => setTimeout(r, 16)); }
    if (drawn === 0) return null;
    const v = []; for (let i = 0; i < 600; i++) { const t = performance.now(); window.game.step(1, true); v.push(performance.now() - t); await yieldNow(); }
    v.sort((a, b) => a - b); return [v[300], v[570]]; })()`);
  out.game = { hash300: hash, frameCpuMsP50: ms ? ms[0] : null, frameCpuMsP95: ms ? ms[1] : null, drawn: !!ms, errors: page.errors.slice(0, 5) };
}
await page.close();

// paced: the normal page with its animation loop, frames over 10 s (vsync-paced: about the display's refresh rate)
const paced = await open(`${site}/index.html?nomusic&seed=0`);
for (let i = 0; i < 240; i++) { if (await paced.js('!!(window.shell && window.shell.frames > 30)')) break; await sleep(250); }
await paced.js(`document.getElementById('splash')?.classList.add('gone')`);
const f0 = await paced.js('window.shell.frames'); const t0 = Date.now();
await sleep(10000);
const f1 = await paced.js('window.shell.frames');
out.paced = { fps: ((f1 - f0) * 1000) / (Date.now() - t0), error: await paced.js('window.shell.error') || '' };
await paced.close();

// the B3 and #25 scenes (app/bench.mojo) in the page's wasm64: bench.html sets window.result
const bench = await open(`${site}/bench.html?${benchQuery}`);
let result = null;
for (let i = 0; i < 2400 && !result; i++) { result = await bench.js('window.result ?? null'); if (!result) await sleep(500); }
out.bench = result ?? { error: `no result: ${bench.errors.join(' | ')}` };
await bench.close();

console.log(JSON.stringify(out, null, 1));
writeFileSync(outFile, JSON.stringify(out, null, 1));
done(0);
