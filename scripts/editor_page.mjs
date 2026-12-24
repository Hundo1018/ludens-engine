// The editor page in headless Chrome, driven frame by frame (the page runs with ?manual): start it, run console lines,
// tap controls by the rects the module reports, save the window as PNG. scripts/editor_look.mjs and the checks use it.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Kept by the page for FREEZE: the GPU device that the shell asks for (it comes some time after the page has started).
const KEEP_GPU = `if (window.GPUAdapter) { const ask = GPUAdapter.prototype.requestDevice;
  GPUAdapter.prototype.requestDevice = async function (...a) { return (window.gpu = await ask.apply(this, a)); }; }`;
// Reads the module's next frame back and shows it as a picture where its canvas is, under the page's HTML; false: no frame came.
// Each frame waits until the GPU has done the ones before: on a slow machine that is long after they were asked for, and more
// frames meanwhile would only make it longer.
const FREEZE = `(async () => {
  const s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
  x.app_request_capture(app);
  const end = performance.now() + 180000;
  for (let i = 0; i < 60 && x.app_capture_ptr(app) === 0n && performance.now() < end;) {
    window.game.step(1);
    if (window.gpu) { i++; await window.gpu.queue.onSubmittedWorkDone(); }
    await new Promise((r) => setTimeout(r, window.gpu ? 0 : 30));
  }
  const p = x.app_capture_ptr(app); if (p === 0n) return false;
  const pitch = x.app_capture_pitch(app), w = c.width, h = c.height, d = s.rt.bytes(p, pitch * h).slice();
  x.app_capture_release(app);
  const still = Object.assign(document.createElement('canvas'), { id: 'still', width: w, height: h }), img = new ImageData(w, h), at = c.getBoundingClientRect();
  for (let y = 0; y < h; y++) img.data.set(d.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
  for (let q = 3; q < img.data.length; q += 4) img.data[q] = 255;
  still.getContext('2d').putImageData(img, 0, 0);
  still.style.cssText = \`position:fixed;z-index:1;pointer-events:none;margin:0;left:\${at.left}px;top:\${at.top}px;width:\${at.width}px;height:\${at.height}px\`;
  c.after(still);
  return true;
})()`;

/** Start Chrome on `url` (with ?offscreen&manual) in a `width` x `height` CSS px window at `density`. `phone`: as a phone's
 *  browser (mobile viewport, and screen.orientation.lock answered as Android does, reported in `locks`, where this Chrome can).
 *  `mouse`: as a computer's: the page's media queries see a mouse and no touch screen (`point` moves and presses it; `tap` still
 *  is a finger).
 *  `draw: false`: `step`, `tap` and `drag` run frames that draw nothing, for a check that looks at no picture. `block`: files
 *  (URL patterns) that do not load; a page that fails to start then ends the wait at once and is one of the `problems`.
 *  `files`: name -> text, for files that the server does not have (a scene for ?scenefile=).
 *  `style`: CSS added to the page before its scripts run. */
export async function openPage({ chrome, url, width = 844, height = 390, density = 1, phone = false, mouse = false, draw = true, block = [], files = {}, style = '' }) {
  const profile = mkdtempSync(join(tmpdir(), 'editor-page-'));
  const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
    '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
    ...(mouse ? ['--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4'] : []), // headless Chrome has no pointer of its own
    `--window-size=${width},${height}`, '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const close = () => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch { /* Chrome may still write */ } };
  const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
  const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener('open', r));
  let id = 0; const pending = new Map(), heard = new Map(), problems = [], locks = [];
  ws.addEventListener('message', (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
    heard.get(m.method)?.(m.params);
    if (m.method === 'Runtime.consoleAPICalled') {
      const text = m.params.args.map((a) => a.value ?? a.description).join(' ');
      if (/wgpu uncaptured error|app_frame:|app_step:/.test(text)) problems.push('browser console: ' + text.split('\n')[0]);
    }
    if (m.method === 'Fetch.requestPaused') {
      const text = files[Object.keys(files).find((name) => m.params.request.url.endsWith('/' + name))];
      send('Fetch.fulfillRequest', { requestId: m.params.requestId, responseCode: 200, body: Buffer.from(text).toString('base64') });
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
  const on = (method, act) => heard.set(method, act); // `act` gets the parameters of each such event of Chrome's
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  await send('Runtime.enable');
  await send('Page.enable');
  const resize = (w, h) => send('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: density, mobile: phone,
    ...(phone ? { screenOrientationLockEmulation: true, screenOrientation: w > h ? { type: 'landscapePrimary', angle: 90 } : { type: 'portraitPrimary', angle: 0 } } : {}) });
  await resize(width, height);
  if (!mouse) await send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 16 });
  if (block.length) { await send('Network.enable'); await send('Network.setBlockedURLs', { urls: block }); }
  if (Object.keys(files).length) await send('Fetch.enable', { patterns: Object.keys(files).map((name) => ({ urlPattern: `*/${name}` })) });
  await send('Page.addScriptToEvaluateOnNewDocument', { source: KEEP_GPU });
  if (style) await send('Page.addScriptToEvaluateOnNewDocument', { source: `document.addEventListener('readystatechange', () => document.head.append(Object.assign(document.createElement('style'), { textContent: ${JSON.stringify(style)} })), { once: true })` });
  await send('Page.navigate', { url });
  for (let i = 0; i < 240 && !(await js('!!(window.shell && (window.shell.error || (window.game && window.shell.app)))')); i++) await sleep(250);
  if (!(await js('!!(window.game && window.shell && window.shell.app)'))) { problems.push('the page never started: ' + (await js('window.shell && window.shell.error'))); }
  if (/[?&]manual\b/.test(url)) await js(`document.getElementById('splash')?.classList.add('gone')`); // no frame of the page's own ends it
  const step = (n = 1) => js(`window.game.step(${n}, ${draw})`);
  const state = async () => JSON.parse(await js('JSON.stringify(window.game.state())'));
  const line = async (text) => {
    const err = await js(`(() => { try { window.game.console(${JSON.stringify(text)}); return ''; } catch (e) { return String(e.message || e); } })()`);
    if (err) problems.push(`\`${text}\` refused: ${err}`);
  };
  // `points`: [x, y], [x, y, finger] or [x, y, finger, radius]; a thumb's radius is about 15 px. With a second finger down,
  // touchEnd names the ones that lift; [] lifts all. `at`: the event's time in seconds, for a flick as fast on a slow machine.
  // A list goes on moving after a finger only when the finger's number is below 32 (Chrome measures no speed for the others),
  // so not after `drag`
  const touch = (type, points, at) => send('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y, finger, r = 1], i) => ({ x, y, id: finger ?? 40 + i, radiusX: r, radiusY: r, force: 1 })), ...(at ? { timestamp: at } : {}) });
  /** The mouse: `type` is mouseMoved, mousePressed, mouseReleased or mouseWheel. A move names the button that is held, as a real
   *  one does: without it Chrome takes the button for lifted, and what had captured the mouse loses it. */
  let button = null;
  const point = (type, x, y, more = {}) => {
    const now = more.button ?? 'left', held = type === 'mouseMoved' && button ? { button, buttons: button === 'left' ? 1 : 2 } : {};
    if (type === 'mousePressed') button = now; else if (type === 'mouseReleased') button = null;
    return send('Input.dispatchMouseEvent', { type, x, y, ...held, ...(/(Pressed|Released)$/.test(type) ? { button: now, clickCount: 1 } : {}), ...more });
  };
  /** Where the open menu has its item `name` (the start of its label), brought into view; null: it has none. */
  const item = (name) => js(`(() => { const e = [...document.querySelectorAll('.menu:not([hidden]) button')].find((b) => b.textContent.startsWith(${JSON.stringify(name)})); e?.scrollIntoView({ block: 'nearest' }); const r = e?.getBoundingClientRect(); return r ? [r.x + r.width / 2, r.y + r.height / 2] : null; })()`);
  const tap = async (x, y) => { await touch('touchStart', [[x, y]]); await step(); await touch('touchEnd', []); await step(25); };
  const drag = async (from, to, frames = 12) => {
    await touch('touchStart', [from]); await step();
    for (let i = 1; i <= frames; i++) { await touch('touchMove', [[from[0] + (to[0] - from[0]) * i / frames, from[1] + (to[1] - from[1]) * i / frames]]); await step(); }
    await touch('touchEnd', []); await step(25);
  };
  const shot = async (path) => { // the window as a person sees it
    if (!(await js(FREEZE))) { problems.push(`${path}: capture never completed`); return; }
    const { data } = await send('Page.captureScreenshot', { format: 'png' });
    writeFileSync(path, Buffer.from(data, 'base64'));
    await js(`document.getElementById('still').remove()`);
  };
  const pixel = async (x, y) => { // [r, g, b] of what the module draws at a point (CSS px)
    if (!(await js(FREEZE))) { problems.push(`pixel ${x} ${y}: capture never completed`); return null; }
    return js(`(() => { const c = document.getElementById('still'), d = c.getContext('2d').getImageData(${Math.round(x * density)}, ${Math.round(y * density)}, 1, 1).data; c.remove(); return [d[0], d[1], d[2]]; })()`);
  };
  const seen = async (x, y) => { // [r, g, b] of the window at a point, as a person sees it: with the page's HTML
    if (!(await js(FREEZE))) { problems.push(`seen ${x} ${y}: capture never completed`); return null; }
    const { data } = await send('Page.captureScreenshot', { format: 'png', clip: { x, y, width: 1, height: 1, scale: 1 } });
    return js(`(async () => { document.getElementById('still').remove(); const c = new OffscreenCanvas(1, 1).getContext('2d'); c.drawImage(await createImageBitmap(await (await fetch('data:image/png;base64,${data}')).blob()), 0, 0); return [...c.getImageData(0, 0, 1, 1).data].slice(0, 3); })()`);
  };
  return { js, send, on, step, state, line, item, tap, drag, shot, pixel, seen, touch, point, sleep, resize, locks, problems, close, density };
}
