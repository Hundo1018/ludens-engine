// Web side of the 2D draw-cost bench (#191): runs every scene of app/sprite_bench.mojo through app_sprite_bench_start /
// app_sprite_bench_poll in headless Chrome and prints one JSON line: { adapter, scenes: [{ r: [9 numbers] }] }.
//   node scripts/sprite_bench_web.mjs <chrome> <url> <frames> [timeout_s]
// Chrome runs with the SwiftShader WebGPU adapter (what CI has); set SPRITE_BENCH_GPU=1 to let it pick a hardware one.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, url, frames = '60', timeoutS = '600'] = process.argv.slice(2);
const SCENES = 4, FIELDS = 9;
const profile = mkdtempSync(join(tmpdir(), 'sprite-bench-'));
const gpu = process.env.SPRITE_BENCH_GPU === '1' ? [] : ['--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader'];
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', ...gpu, '--window-size=700,500', '--remote-debugging-port=0', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.error('sprite_bench_web: timed out'); done(1); }, Number(timeoutS) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${url.replaceAll('&', '%26')}`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map(); const problems = [];
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.consoleAPICalled') {
    const text = m.params.args.map((a) => a.value ?? a.description).join(' ');
    if (/wgpu uncaptured error|app_sprite_bench|unimplemented on web/.test(text)) problems.push('browser console: ' + text.split('\n')[0]);
  }
  if (m.method === 'Runtime.exceptionThrown') problems.push('page exception: ' + m.params.exceptionDetails.exception?.description);
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
await send('Runtime.enable');

for (let i = 0; i < 400; i++) { if ((await js('window.shell && window.shell.frames')) > 10) break; await sleep(250); }
const adapter = await js(`(async () => { const a = await navigator.gpu.requestAdapter(); const i = a.info || {};
  return [i.vendor, i.architecture, i.device, i.description].filter(Boolean).join(' / ') || 'unknown'; })()`);
const scenes = [];
for (let s = 0; s < SCENES; s++) {
  const r = await js(`(async () => {
    const sh = window.shell, x = sh.x, app = sh.app;
    let ok = 0;
    for (let i = 0; i < 400 && !ok; i++) { ok = x.app_sprite_bench_start(app, ${s}, ${Number(frames)}); if (!ok) await new Promise((r) => setTimeout(r, 50)); }
    if (!ok) return null;
    let p = 0n;
    for (let i = 0; i < 1e6 && p === 0n; i++) { p = x.app_sprite_bench_poll(app); if (p === 0n) await new Promise((r) => setTimeout(r, 0)); }
    if (p === 0n) return null;
    return Array.from(new BigUint64Array(sh.rt.mem().buffer ?? sh.rt.mem(), Number(p), ${FIELDS}), Number);
  })()`);
  if (!r) { problems.push(`scene ${s}: the bench did not start or never finished`); break; }
  scenes.push({ r });
}
if (problems.length) { console.error('problems:\n  ' + problems.join('\n  ')); done(1); }
console.log(JSON.stringify({ adapter, scenes }));
done(0);
