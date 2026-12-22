// The editor page in headless Chrome, driven frame by frame (the page runs with ?manual): start it, run console lines,
// tap controls by the rects the module reports, save frames as PNG. scripts/editor_look.mjs uses it.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';

const CRC = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
export function png(w, h, rgba) {
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = CRC[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (t, d) => { const b = Buffer.alloc(12 + d.length); b.writeUInt32BE(d.length, 0); b.write(t, 4); d.copy(b, 8); b.writeUInt32BE(crc(b.subarray(4, 8 + d.length)), 8 + d.length); return b; };
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) Buffer.from(rgba.buffer, rgba.byteOffset + y * w * 4, w * 4).copy(raw, y * (w * 4 + 1) + 1);
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

const GRAB = `(async () => {
  const s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
  x.app_request_capture(app);
  for (let i = 0; i < 400 && x.app_capture_ptr(app) === 0n; i++) { window.game.step(1); await new Promise((r) => setTimeout(r, 30)); }
  const p = x.app_capture_ptr(app); if (p === 0n) return null;
  const pitch = x.app_capture_pitch(app), w = c.width, h = c.height;
  const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);
  let bin = ''; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
  return { w, h, pitch, b64: btoa(bin) };
})()`;

/** Start Chrome on `url` (with ?offscreen&manual) in a `width` x `height` CSS px window at `density`. `phone`: as a phone's
 *  browser (mobile viewport, and screen.orientation.lock answered as Android does, reported in `locks`, where this Chrome can). */
export async function openPage({ chrome, url, width = 844, height = 390, density = 1, phone = false }) {
  const profile = mkdtempSync(join(tmpdir(), 'editor-page-'));
  const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
    '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
    `--window-size=${width},${height}`, '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const close = () => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch { /* Chrome may still write */ } };
  const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
  const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener('open', r));
  let id = 0; const pending = new Map(), problems = [], locks = [];
  ws.addEventListener('message', (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
    if (m.method === 'Runtime.consoleAPICalled') {
      const text = m.params.args.map((a) => a.value ?? a.description).join(' ');
      if (/wgpu uncaptured error|app_frame:|app_step:/.test(text)) problems.push('browser console: ' + text.split('\n')[0]);
    }
    if (m.method === 'Emulation.screenOrientationLockChanged') locks.push(m.params.locked ? m.params.orientation?.type : 'unlocked');
    if (m.method === 'Runtime.exceptionThrown') problems.push('page exception: ' + String(m.params.exceptionDetails.exception?.description).split('\n')[0]);
  });
  const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  const js = async (expression) => {
    const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r?.exceptionDetails) problems.push('page script threw: ' + String(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text).split('\n')[0]);
    return r?.result?.value;
  };
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  await send('Runtime.enable');
  await send('Page.enable');
  const resize = (w, h) => send('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: density, mobile: phone,
    ...(phone ? { screenOrientationLockEmulation: true, screenOrientation: w > h ? { type: 'landscapePrimary', angle: 90 } : { type: 'portraitPrimary', angle: 0 } } : {}) });
  await resize(width, height);
  await send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 16 });
  await send('Page.navigate', { url });
  for (let i = 0; i < 240 && !(await js('!!(window.game && window.shell && window.shell.app)')); i++) await sleep(250);
  if (!(await js('!!(window.game && window.shell && window.shell.app)'))) { problems.push('the page never started: ' + (await js('window.shell && window.shell.error'))); }
  if (/[?&]manual\b/.test(url)) await js(`document.getElementById('splash')?.classList.add('gone')`); // no frame of the page's own ends it
  const step = (n = 1) => js(`window.game.step(${n})`);
  const state = async () => JSON.parse(await js('JSON.stringify(window.game.state())'));
  const line = async (text) => {
    const err = await js(`(() => { try { window.game.console(${JSON.stringify(text)}); return ''; } catch (e) { return String(e.message || e); } })()`);
    if (err) problems.push(`\`${text}\` refused: ${err}`);
  };
  const touch = (type, points) => send('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y], i) => ({ x, y, id: 40 + i, radiusX: 1, radiusY: 1, force: 1 })) });
  const tap = async (x, y) => { await touch('touchStart', [[x, y]]); await step(); await touch('touchEnd', []); await step(25); };
  const drag = async (from, to, frames = 12) => {
    await touch('touchStart', [from]); await step();
    for (let i = 1; i <= frames; i++) { await touch('touchMove', [[from[0] + (to[0] - from[0]) * i / frames, from[1] + (to[1] - from[1]) * i / frames]]); await step(); }
    await touch('touchEnd', []); await step(25);
  };
  const shot = async (path) => {
    const r = await js(GRAB);
    if (!r) { problems.push(`${path}: capture never completed`); return; }
    const bytes = Buffer.from(r.b64, 'base64'), rgba = new Uint8Array(r.w * r.h * 4);
    for (let y = 0; y < r.h; y++) for (let x = 0; x < r.w; x++) {
      const o = y * r.pitch + x * 4, q = (y * r.w + x) * 4;
      rgba[q] = bytes[o]; rgba[q + 1] = bytes[o + 1]; rgba[q + 2] = bytes[o + 2]; rgba[q + 3] = 255;
    }
    writeFileSync(path, png(r.w, r.h, rgba));
  };
  return { js, send, step, state, line, tap, drag, shot, touch, sleep, resize, locks, problems, close, density };
}
