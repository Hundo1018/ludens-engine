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
import { deflateSync } from 'node:zlib';

function png(w, h, rgba) {
  const crcT = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcT[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (t, d) => { const b = Buffer.alloc(12 + d.length); b.writeUInt32BE(d.length, 0); b.write(t, 4); d.copy(b, 8); b.writeUInt32BE(crc(b.subarray(4, 8 + d.length)), 8 + d.length); return b; };
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) { raw[y * (w * 4 + 1)] = 0; Buffer.from(rgba.buffer, rgba.byteOffset + y * w * 4, w * 4).copy(raw, y * (w * 4 + 1) + 1); }
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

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
  const r = await js(`(async () => {
    const s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
    x.app_request_capture(app);
    for (let i = 0; i < 400 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => setTimeout(r, 30));
    const p = x.app_capture_ptr(app); if (p === 0n) return null;
    const pitch = x.app_capture_pitch(app), w = c.width, h = c.height;
    const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);
    let bin = ''; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
    return { w, h, pitch, format: Number(x.app_format(app)), b64: btoa(bin) };
  })()`);
  if (r) {
    const bytes = Buffer.from(r.b64, 'base64'), rgba = new Uint8Array(r.w * r.h * 4), bgr = r.format === 27 || r.format === 28;
    for (let y = 0; y < r.h; y++) for (let xx = 0; xx < r.w; xx++) {
      const o = y * r.pitch + xx * 4, q = (y * r.w + xx) * 4;
      rgba[q] = bytes[o + (bgr ? 2 : 0)]; rgba[q + 1] = bytes[o + 1]; rgba[q + 2] = bytes[o + (bgr ? 0 : 2)]; rgba[q + 3] = 255;
    }
    writeFileSync(args[shotAt + 1], png(r.w, r.h, rgba));
  } else console.error('panel_spike: the capture never completed');
}
if (error || (await js('window.shell ? window.shell.error : ""'))) out.error = error || (await js('window.shell.error'));
console.log(JSON.stringify(out));
done(out.error ? 1 : 0);
