// One measurement of the #7 panel comparison in headless Chrome: load a page, wait, then measure a window of frames.
// usage: node scripts/panel_spike.mjs <chrome> <url> <window_ms> [--counts] [--warm ms] [--headed] [--shot out.png]
// Chrome runs with the frame rate limit and vsync off, so the page draws as fast as it can. Over the window: frames
// drawn (window.shell.frames in the shell, window.spike.state().frame in the page-element version), frames per second,
// and the renderer main thread's time per frame from the DevTools Performance metrics (TaskDuration: script, style,
// layout, paint recording; ScriptDuration; RecalcStyleDuration + LayoutDuration). Work in the GPU process (raster,
// SwiftShader's WebGPU) is not in them. Prints one JSON line. With --counts (the shell page needs ?countcalls): the
// wasm -> JS wgpu* imports and browser WebGPU calls of the last drawn frame (window.shell.boundary) and the state.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GRAB_BODY, png, rgbaOf } from './png_out.mjs';


const args = process.argv.slice(2);
const [chrome, url, windowS] = args;
const counts = args.includes('--counts');
const warm = Number(args[args.indexOf('--warm') + 1] || 4000) || 4000;
const windowMs = Number(windowS || 5000);
const profile = mkdtempSync(join(tmpdir(), 'panel-spike-'));
const headed = args.includes('--headed');  // a real window (run under xvfb-run): the shell draws to its canvas
const proc = spawn(chrome, [...(headed ? [] : ['--headless=new']), '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--disable-frame-rate-limit', '--disable-gpu-vsync', '--window-size=1280,720', '--remote-debugging-port=0', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('panel_spike: timed out'); done(1); }, 180000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(url)}`, { method: "PUT" })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map(); let error = '';
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') error = m.params.exceptionDetails.exception?.description ?? 'exception';
  if (m.method === 'Runtime.consoleAPICalled' && (m.params.type === 'error' || m.params.type === 'warning')) console.error('console:', m.params.args.map((a) => a.value ?? a.description).join(' ').slice(0, 400));
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
await send('Runtime.enable');
await new Promise((r) => setTimeout(r, warm));
await send('Performance.enable', { timeDomain: 'timeTicks' });
const FRAMES = '(window.shell && window.shell.app !== undefined ? window.shell.frames : window.spike.state().frame)';
const metrics = async () => Object.fromEntries((await send('Performance.getMetrics')).metrics.map((m) => [m.name, m.value]));
const m0 = await metrics(); const f0 = await js(FRAMES); const t0 = performance.now();
await new Promise((r) => setTimeout(r, windowMs));
const m1 = await metrics(); const f1 = await js(FRAMES); const t1 = performance.now();
const n = f1 - f0;
const per = (k) => Math.round(((m1[k] - m0[k]) * 1000 / Math.max(n, 1)) * 1000) / 1000;
const out = { frames: n, fps: Math.round(n / ((t1 - t0) / 1000) * 10) / 10, task_ms: per('TaskDuration'), script_ms: per('ScriptDuration'),
  layout_ms: Math.round((per('LayoutDuration') + per('RecalcStyleDuration')) * 1000) / 1000 };
if (counts) {
  out.boundary = await js('window.shell ? window.shell.boundary ?? null : null');
  out.state = await js('window.game ? window.game.state() : (window.spike ? window.spike.state() : null)');
}
// --shot: the shell's next frame read back through its frame capture (a page screenshot shows the WebGPU canvas blank)
const shotAt = args.indexOf('--shot');
if (shotAt >= 0) {
  const r = await js(`(async () => { ${GRAB_BODY} })()`);
  if (r) writeFileSync(args[shotAt + 1], png(r.w, r.h, rgbaOf(r)));
  else console.error('panel_spike: the capture never completed');
}
if (error || (await js('window.shell ? window.shell.error : ""'))) out.error = error || (await js('window.shell.error'));
console.log(JSON.stringify(out));
done(out.error ? 1 : 0);
