// Drive the editor module (#10, build/editor-web) in headless Chrome through its command lines, then save its frames and
// journal. usage: node scripts/editor_web_check.mjs <chrome> <url> <out-prefix> [timeout_s]
// The page runs with ?manual: a frame happens only on window.game.step, so each line runs in a known frame. Lines go in
// through window.game.console (editor/editor_mode.mojo makes every editor command a console command); the A2 screens
// send the same lines with ed.request. The window is a phone held in landscape, 844 x 390 CSS px; the module fills it
// (GameMode.fills_window), so the canvas is 844 x 390 at density 1.
// Steps: select, move, add a box and a sphere, rotate, resize, delete, undo and redo each, a refused line, play 120
// frames, seek back to frame 40, 10 more frames, stop, save. Writes <prefix>_start.png, _edited.png, _playing.png,
// <prefix>_state.json (the final window.game.state(): hash, selection, journal), <prefix>_journal.txt (the journal as
// a `ludens script` file) and <prefix>_saved.scene. Exits non-zero when a step does not do what it should, the frames
// are blank, or the page logs an error. scripts/editor_web_check.py runs it and replays the journal natively.
// With a touch script (tests/data/touch/*.txt) and the report another shell made of it (scripts/touch_node.mjs), the
// script's fingers then go in as real touches (CDP Input.dispatchTouchEvent, so through the shell's pointer events and
// app_touch, step 2 of the A2 plan), one script frame per window.game.step, leaving out the events marked `raw`; the
// page's gestures and camera (state().touch) must be the other shell's. Writes <prefix>_touch.json and _touched.png.
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';

const HERO = 'assets/starter/src/humanoid.glb'; // picked as hero.glb by the step 6a block

const [chrome, url, prefix, timeoutS = '180', touchScript = '', touchExpect = ''] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'editor-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--window-size=844,390', '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('editor_web_check: timed out'); done(1); }, Number(timeoutS) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${url.replaceAll('&', '%26')}`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map();
const problems = [];
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.consoleAPICalled') {
    const text = m.params.args.map((a) => a.value ?? a.description).join(' ');
    console.log('console:', text);
    if (/wgpu uncaptured error|app_frame:|app_step:/.test(text)) problems.push('browser console: ' + text.split('\n')[0]);
  }
  if (m.method === 'Runtime.exceptionThrown') { console.log('exception:', m.params.exceptionDetails.exception?.description); problems.push('page exception'); }
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r?.exceptionDetails) { // a throw in the page: say what, instead of an undefined value further on
    const what = r.exceptionDetails.exception?.description ?? r.exceptionDetails.text;
    console.log('evaluate threw:', what);
    problems.push('page script threw: ' + String(what).split('\n')[0]);
    return undefined;
  }
  return r?.result?.value;
};
await send('Runtime.enable');
// --window-size is the window: headless Chrome's page under it was 844 x 247 CSS px. The viewport is set to the phone.
await send('Emulation.setDeviceMetricsOverride', { width: 844, height: 390, deviceScaleFactor: 1, mobile: false });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function png(w, h, rgba) {
  const crcT = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcT[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (t, d) => { const b = Buffer.alloc(12 + d.length); b.writeUInt32BE(d.length, 0); b.write(t, 4); d.copy(b, 8); b.writeUInt32BE(crc(b.subarray(4, 8 + d.length)), 8 + d.length); return b; };
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) { raw[y * (w * 4 + 1)] = 0; Buffer.from(rgba.buffer, rgba.byteOffset + y * w * 4, w * 4).copy(raw, y * (w * 4 + 1) + 1); }
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}
// One frame drawn and read back through the shell's frame capture (window.shell.capturePixels' path, kept as bytes).
const GRAB = `(async () => {
  const s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
  x.app_request_capture(app);
  for (let i = 0; i < 400 && x.app_capture_ptr(app) === 0n; i++) { window.game.step(1); await new Promise((r) => setTimeout(r, 30)); }
  const p = x.app_capture_ptr(app); if (p === 0n) return null;
  const pitch = x.app_capture_pitch(app), w = c.width, h = c.height;
  const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);

  let bin = ''; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
  return { w, h, pitch, format: Number(x.app_format(app)), b64: btoa(bin) };
})()`;
const shots = {};
async function shot(name) {
  const r = await js(GRAB);
  if (!r) { problems.push(`${name}: capture never completed`); return; }
  const bytes = Buffer.from(r.b64, 'base64'); const rgba = new Uint8Array(r.w * r.h * 4);
  const bgr = !url.includes('offscreen') && (r.format === 27 || r.format === 28);
  for (let y = 0; y < r.h; y++) for (let xx = 0; xx < r.w; xx++) {
    const o = y * r.pitch + xx * 4, q = (y * r.w + xx) * 4;
    rgba[q] = bytes[o + (bgr ? 2 : 0)]; rgba[q + 1] = bytes[o + 1]; rgba[q + 2] = bytes[o + (bgr ? 0 : 2)]; rgba[q + 3] = 255;
  }
  writeFileSync(`${prefix}_${name}.png`, png(r.w, r.h, rgba));
  const colours = new Set();
  for (let q = 0; q < rgba.length; q += 4) colours.add((rgba[q] >> 3) << 10 | (rgba[q + 1] >> 3) << 5 | rgba[q + 2] >> 3);
  shots[name] = { rgba, w: r.w, h: r.h };
  if (colours.size < 30) problems.push(`${name}: only ${colours.size} colours, not a drawn scene`);
  console.log(`${name}: ${r.w}x${r.h}, ${colours.size} colours`);
}

for (let i = 0; i < 200; i++) { if (await js('!!(window.game && window.shell && window.shell.app)')) break; await sleep(250); }
if (!(await js('!!(window.game && window.shell && window.shell.app)'))) {
  console.log('the page never started:', await js('window.shell && window.shell.error'));
  problems.push('the page never started: ' + (await js('window.shell && window.shell.error')));
}
const trail = []; // [journal length, hash] after each line: where the page and the native replay part, if they do
const state = async () => { const st = JSON.parse(await js('JSON.stringify(window.game.state())')); const n = st.journal.length; if (!trail.length || trail[trail.length - 1][0] !== n) trail.push([n, st.hash]); else trail[trail.length - 1][1] = st.hash; return st; };
const step = (n = 1) => js(`window.game.step(${n})`);
// One line through the console, run at the start of the next frame. Returns the error text for a refused line, else ''.
const line = async (text) => {
  const err = await js(`(() => { try { window.game.console(${JSON.stringify(text)}); return ''; } catch (e) { return String(e.message || e); } })()`);
  await step();
  return err;
};
const want = async (text, label) => { const err = await line(text); if (err) problems.push(`${label}: \`${text}\` refused: ${err}`); return state(); };
const needManual = async (when) => { if (!(await js("new URLSearchParams(location.search).has('manual')"))) problems.push(`the page is not in ?manual ${when}: its own animation frames run, and the shell takes a save's export before this script can (the URL needs a real &, scripts/editor_web_check.py)`); };
await needManual('at the start');
const vp = await js('[innerWidth, innerHeight]');
if (!vp || vp[0] !== 844 || vp[1] !== 390) problems.push(`viewport ${JSON.stringify(vp)}, want 844 x 390`);
await shot('start');
await js(`document.getElementById('splash')?.classList.add('gone')`);

const s0 = await state();
const [, , b2] = s0.bodies;
console.log('bodies', JSON.stringify(s0.bodies), 'hash', s0.hash);
let s = await want(`select ${b2}`, 'select');
if (!(s.selection.length === 1 && s.selection[0] === b2)) problems.push(`select: selection ${JSON.stringify(s.selection)}, want [${b2}]`);
const sMoved = await want(`move_body ${b2} 2.5 4 0`, 'move');
if (sMoved.hash === s0.hash) problems.push('move: the world hash did not change');
s = await want('undo', 'undo');
if (s.hash !== s0.hash) problems.push('undo: the hash is not the one before the move');
s = await want('redo', 'redo');
if (s.hash !== sMoved.hash) problems.push('redo: the hash is not the one after the move');
const sBox = await want('add_box 3 2 1 0.5 0.25 0.5 2', 'add_box');
if (sBox.bodies.length !== s0.bodies.length + 1 || sBox.selection.length !== 1) problems.push(`add_box: ${sBox.bodies.length} bodies, selection ${JSON.stringify(sBox.selection)}`);
const box = sBox.selection[0];
s = await want('undo', 'undo add_box'); s = await want('redo', 'redo add_box');
if (s.hash !== sBox.hash) problems.push('redo add_box: not the hash after the add');
await want('add_sphere -3 3 0 0.4 1', 'add_sphere');
await want(`rotate_body ${box} 0 0.3826834 0 0.9238795`, 'rotate_body');
const sSized = await want(`resize_body ${box} 1 0.5 1`, 'resize_body');
s = await want('undo', 'undo resize'); s = await want('redo', 'redo resize');
if (s.hash !== sSized.hash) problems.push('redo resize_body: not the hash after the resize');
s = await want(`delete_body ${s0.bodies[1]}`, 'delete_body');
if (s.bodies.includes(s0.bodies[1])) problems.push('delete_body: the body is still there');
// the console takes the line (its arity is fine) and the module refuses it in the next frame: counted, logged, no change
const refusedBefore = s.refused, hashBefore = s.hash;
await line('add_box 0 0 0 0 1 1 1');
s = await state();
const why = s.messages[s.messages.length - 1] || '';
if (s.refused !== refusedBefore + 1 || s.hash !== hashBefore || !why.includes('half extents')) problems.push(`a zero-size box: refused ${s.refused - refusedBefore}, hash changed ${s.hash !== hashBefore}, message ${JSON.stringify(why)}`);
const sEdited = s;
await shot('edited');
s = await want('play', 'play');
if (!s.playing) problems.push('play: not playing');
await step(120);
await shot('playing');
const sPlayed = await state();
if (sPlayed.hash === sEdited.hash) problems.push('playing: the world did not move');
// seek back to frame 40, then run on; the native replay runs the same lines, so its hash must match the page's
// the seek runs at the start of a frame and that frame then plays one tick: frame 41 when the step returns
s = await want('seek 40', 'seek');
if (s.play_frame !== 41) problems.push(`seek 40 and the frame's tick: frame ${s.play_frame}, want 41`);
await step(10);
s = await want('stop', 'stop');
if (s.playing || s.hash !== sEdited.hash) problems.push(`stop: playing ${s.playing}, hash ${s.hash}, want ${sEdited.hash}`);
// save hands the scene text to the shell (app_take_export); with ?manual no animation frame takes it, so take it here.
await want('save', 'save');
const saved = await js(`(() => { const s = window.shell, cap = 1 << 20, buf = s.rt.alloc(cap); const n = s.x.app_take_export(s.app, buf, BigInt(cap)); return n > 0 ? new TextDecoder().decode(s.rt.bytes(buf, n).slice()) : String(n); })()`);
if (!saved.startsWith('world.scene\n')) problems.push(`save: export is ${JSON.stringify(saved.slice(0, 40))}, want world.scene and its text`);
else { writeFileSync(`${prefix}_saved.scene`, saved.slice(saved.indexOf('\n') + 1)); console.log(`saved: ${saved.split('\n').length - 1} lines`); }
const differ = (a, b) => { let n = 0; for (let q = 0; q < a.length; q += 4) if (Math.abs(a[q] - b[q]) + Math.abs(a[q + 1] - b[q + 1]) + Math.abs(a[q + 2] - b[q + 2]) > 30) n++; return n; };
if (touchScript) {
  const { parseTouchScript } = await import(new URL('./touch_script.mjs', import.meta.url));
  const fingers = parseTouchScript(readFileSync(touchScript, 'utf8'), { screen: true });
  if (await js('window.shell.x.app_touch_input(window.shell.app)') !== 1) problems.push('touch: the module does not ask for raw touches');
  await send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 16 });
  // Step 3: the module fills the window (GameMode.fills_window), so at density 1 a script pixel is a CSS pixel is a canvas
  // pixel. The A2 controls with real touches, at the boards' 844 x 390 (rail x 10-66, 試玩 at y 306-362; the panel from
  // x 497: tabs 57 apart from x 499, the close button at x 784; step 3b's by `state().ui.rects`), then at density 2,
  // then in portrait.
  const tap = async (x, y, id = 40) => {
    await send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y, id, radiusX: 1, radiusY: 1, force: 1 }] });
    await step();
    await send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await step(25); // past the double-tap window
    return state();
  };
  // headless Chrome's emulated scale factor fires neither a resize nor the resolution media query the shell watches, so
  // the resize a real density change brings (a window moved to another screen, zoom) is sent here
  const metrics = async (width, height, dsf) => {
    await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: dsf, mobile: false });
    await sleep(200);
    await js(`window.dispatchEvent(new Event('resize'))`);
    await step(3);
    return state();
  };
  let u = (await state()).ui;
  if (u.w !== 844 || u.h !== 390 || u.k !== 1 || u.portrait || !u.fits) problems.push(`controls: window ${JSON.stringify(u)}, want 844 x 390 at 1`);
  let c = await tap(422, 195); // the middle of the view: the camera's target, the stack or the floor behind it
  if (c.selection.length !== 1 || !c.ui.panel || c.ui.tab !== 0) problems.push(`controls: a tap on the scene selected ${JSON.stringify(c.selection)}, panel ${c.ui.panel}, tab ${c.ui.tab}`);
  c = await tap(499 + 57 + 28, 34);
  if (c.ui.tab !== 1) problems.push(`controls: the 物件 tab: tab ${c.ui.tab}`);
  c = await tap(499 + 5 * 57 + 28, 34);
  if (c.ui.panel) problems.push('controls: the close button left the panel open');
  c = await tap(38, 334);
  if (!c.playing) problems.push('controls: 試玩 did not play');
  await step(10);
  c = await tap(38, 334);
  if (c.playing) problems.push('controls: 停止 did not stop');
  // step 3b, by the rects the module reports: the strip's 方塊 takes the brush, a tap on the floor places a box standing
  // on it, 復原 takes it back, a second tap on 方塊 returns to select; 更多 → left-hand mode, the rail's 試玩 at the right
  // edge plays and stops; 更多 → right-hand mode again
  const mid = (r) => [r[0] + r[2] / 2, r[1] + r[3] / 2];
  // a menu's item by its label (`state().ui.menu` is [label, rect] per item); 更多 opens in one level
  const menu = async (label) => {
    const st = await state(), hit = st.ui.menu.find((m) => m[0].startsWith(label));
    if (!hit) { problems.push(`menu: no item ${label} in ${JSON.stringify(st.ui.menu.map((m) => m[0]))}`); return st; }
    return tap(...mid(hit[1]));
  };
  const emptyOf = (st) => [st.ui.rects.panel[0] + st.ui.rects.panel[2] / 2, 375]; // below a short page's last row
  const more = async (label) => { await tap(...mid((await state()).ui.rects.top[3])); return menu(label); };
  c = await tap(...mid(c.ui.rects.strip[0]));
  if (c.ui.tool !== 1 || c.ui.asset !== 0) problems.push(`controls: 方塊 on the strip: tool ${c.ui.tool}, asset ${c.ui.asset}`);
  const nBodies = c.bodies.length;
  c = await tap(600, 330);
  const placed = c.journal[c.journal.length - 1] || '';
  if (c.bodies.length !== nBodies + 1 || !/^add_box \S+ 0\.50 \S+ 0\.5 0\.5 0\.5 1$/.test(placed)) problems.push(`controls: the brush on the floor: ${c.bodies.length - nBodies} bodies, line ${placed}`);
  c = await tap(...mid(c.ui.rects.rail[3]));
  if (c.bodies.length !== nBodies) problems.push('controls: 復原 left the placed box');
  c = await tap(...mid(c.ui.rects.strip[0]));
  if (c.ui.tool !== 0) problems.push(`controls: a second tap on 方塊: tool ${c.ui.tool}`);
  c = await tap(...mid(c.ui.rects.top[3]));
  if (c.ui.pop !== 4) problems.push(`controls: 更多 opened ${c.ui.pop}`);
  c = await menu('工具列放右邊');
  await step();
  c = await state();
  const mplay = c.ui.rects.rail[5];
  if (!c.ui.mirror || mplay[0] < 700) problems.push(`controls: left-hand mode: mirror ${c.ui.mirror}, 試玩 at ${JSON.stringify(mplay)}`);
  await shot('left_hand');
  c = await tap(...mid(mplay));
  if (!c.playing) problems.push('controls: the mirrored 試玩 did not play');
  c = await tap(...mid(mplay));
  if (c.playing) problems.push('controls: the mirrored 停止 did not stop');
  c = await more('工具列放左邊');
  await step();
  c = await state();
  if (c.ui.mirror) problems.push('controls: 工具列放左邊 left left-hand mode on');
  // step 4: 框選 on the rail, a drag across the scene with real touches selects the bodies whose centers it holds (one
  // select_many line) and opens 屬性; + on x moves every selected body (one nudge_body line), 復原 takes it back
  c = await tap(...mid(c.ui.rects.rail[2]));
  if (c.ui.tool !== 2) problems.push(`controls: 框選: tool ${c.ui.tool}`);
  const boxFrom = [100, 80], boxTo = [480, 380];
  await send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: boxFrom[0], y: boxFrom[1], id: 41, radiusX: 1, radiusY: 1, force: 1 }] });
  await step();
  for (let i = 1; i <= 12; i++) {
    const x = boxFrom[0] + (boxTo[0] - boxFrom[0]) * i / 12, y = boxFrom[1] + (boxTo[1] - boxFrom[1]) * i / 12;
    await send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x, y, id: 41, radiusX: 1, radiusY: 1, force: 1 }] });
    await step();
  }
  await send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  await step(25);
  c = await state();
  const boxLine = c.journal[c.journal.length - 1] || '';
  if (c.selection.length < 3 || !boxLine.startsWith('select_many ') || !c.ui.panel || c.ui.tab !== 0) problems.push(`controls: a box drag: ${c.selection.length} selected, line ${boxLine}, panel ${c.ui.panel}, tab ${c.ui.tab}`);
  await shot('marquee');
  const hashBox = c.hash;
  c = await tap(...mid(c.ui.rects.fields[1]));
  const nudge = c.journal[c.journal.length - 1] || '';
  if (nudge !== 'nudge_body x 0.50' || c.hash === hashBox) problems.push(`controls: + on x: line ${nudge}, hash changed ${c.hash !== hashBox}`);
  c = await tap(...mid(c.ui.rects.rail[3]));
  if (c.hash !== hashBox) problems.push('controls: 復原 after + on x: not the hash before');
  c = await tap(...mid(c.ui.rects.rail[2]));
  c = await tap(...mid(c.ui.rects.close));
  if (c.ui.tool !== 0 || c.ui.panel) problems.push(`controls: after 框選: tool ${c.ui.tool}, panel ${c.ui.panel}`);
  console.log(`marquee: ${c.selection.length} selected by ${boxLine.split(' ').length - 1} handles`);
  // step 5a: a tap selects a box and opens 屬性, 試玩, a tap on x pins it, + on x changes the running box, 停止 offers
  // to keep it, 保留 is one keep_tuned line, 復原 takes it back; then 120 frames and a drag on the timeline to its middle
  // (one seek line, play holds under the finger), 停止 gives the world from before play
  const hashPlay0 = c.hash;
  c = await tap(422, 195);
  if (!c.ui.panel || c.selection.length !== 1) problems.push(`play: a tap on the scene: panel ${c.ui.panel}, selection ${JSON.stringify(c.selection)}`);
  c = await tap(...mid(c.ui.rects.rail[5]));
  c = await tap(...mid(c.ui.rects.pins[0])); // while playing a tap on a value pins it
  if (!c.playing || !(c.ui.rects.timeline[2] > 0)) problems.push(`play: 試玩: playing ${c.playing}, timeline ${JSON.stringify(c.ui.rects.timeline)}`);
  c = await tap(...mid(c.ui.rects.fields[1]));
  if (!c.journal.includes('nudge_body x 0.50')) problems.push(`play: + on the pinned x: journal ends ${JSON.stringify(c.journal.slice(-3))}`);
  c = await tap(...mid(c.ui.rects.rail[5]));
  if (c.playing || c.ui.pop !== 5 || c.hash !== hashPlay0) problems.push(`play: 停止: playing ${c.playing}, menu ${c.ui.pop}, hash back ${c.hash === hashPlay0}`);
  c = await menu('保留');
  if (c.journal[c.journal.length - 1] !== 'keep_tuned' || c.hash === hashPlay0) problems.push(`play: 保留: last line ${c.journal[c.journal.length - 1]}`);
  await shot('kept');
  c = await tap(...mid(c.ui.rects.rail[3]));
  if (c.hash !== hashPlay0) problems.push('play: 復原 after 保留: not the hash from before play');
  c = await tap(...mid(c.ui.rects.close));
  c = await tap(...mid(c.ui.rects.rail[5]));
  await step(120);
  c = await state();
  const tl = c.ui.rects.timeline, framesPlayed = c.play_frame, linesBefore = c.journal.length;
  const bar = [tl[0] + 108, tl[2] - 130], ty = tl[1] + tl[3] / 2;
  await send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: bar[0] + bar[1] - 1, y: ty, id: 42, radiusX: 1, radiusY: 1, force: 1 }] });
  await step();
  for (let i = 1; i <= 10; i++) {
    await send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: bar[0] + bar[1] - 1 - i * bar[1] / 20, y: ty, id: 42, radiusX: 1, radiusY: 1, force: 1 }] });
    await step();
  }
  await new Promise((r) => setTimeout(r, 100)); // on a busy machine the last move can arrive a frame late
  await step();
  const held = (await state()).play_frame;
  await step(10);
  c = await state();
  if (c.play_frame !== held) problems.push(`timeline: play moved under the finger: ${held} -> ${c.play_frame}`);
  await shot('timeline');
  await send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  await step();
  c = await state();
  const seeks = c.journal.slice(linesBefore - 1).filter((l) => l.startsWith('seek ')).length;
  if (seeks !== 1 || Math.abs(held - framesPlayed / 2) > 8) problems.push(`timeline: ${seeks} seek lines, held at ${held} of ${framesPlayed}`);
  c = await tap(...mid(c.ui.rects.rail[5]));
  if (c.playing || c.hash !== hashPlay0) problems.push(`timeline: 停止: playing ${c.playing}, hash back ${c.hash === hashPlay0}`);
  console.log(`play: pinned x changed while playing, kept and undone; timeline held at frame ${held} of ${framesPlayed}`);
  // step 5b: 效能 from the status chip while playing, a group picked
  c = await tap(...mid(c.ui.rects.rail[5]));
  await step(60);
  c = await state();
  c = await tap(...mid(c.ui.rects.status));
  c = await tap(...mid(c.ui.rects.top[1])); // 暫停 (on the top row only while playing): the groups stay where they are
  if (!c.ui.heat_open || c.ui.heat_groups < 1 || !c.ui.rects.heat.length) problems.push(`heat: open ${c.ui.heat_open}, ${c.ui.heat_groups} groups, ${c.ui.rects.heat.length} rows`);
  else {
    const hashHeat = c.hash;
    c = await tap(...mid(c.ui.rects.heat[0]));
    if (!c.selection.length || c.hash !== hashHeat || !c.ui.clicks.includes('heat_pick 0')) problems.push(`heat: group 1 picked: ${c.selection.length} selected, hash kept ${c.hash === hashHeat}`);
    await shot('heat');
  }
  const heatGroups = c.ui.heat_groups, heatSel = c.selection.length;
  c = await tap(...mid(c.ui.rects.status));
  c = await tap(...mid(c.ui.rects.rail[5]));
  if (c.playing || c.ui.heat_open || c.hash !== hashPlay0) problems.push(`heat: close and 停止: playing ${c.playing}, open ${c.ui.heat_open}, hash back ${c.hash === hashPlay0}`);
  console.log(`heat: ${heatGroups} groups while playing, group 1 picked (${heatSel} bodies)`);
  // step 5c: a play saved as a bug report through the save picker, loaded again through the open picker, its error marks
  // and 下一個錯誤. The pickers are stand-ins (headless Chrome shows no dialog): the save one keeps the bytes, the open one
  // hands back what the check put in `__open` ('cancel': the user closed it).
  const nativePickers = await js(`typeof showOpenFilePicker === 'function' && typeof showSaveFilePicker === 'function'`);
  if (!nativePickers) problems.push('report: this Chrome has no showOpenFilePicker / showSaveFilePicker: the shell would use <input type=file>');
  await js(`(() => {
    window.__saved = null; window.__savedName = ''; window.__open = 'cancel';
    window.showSaveFilePicker = async ({ suggestedName }) => ({ name: suggestedName, createWritable: async () => {
      const parts = [];
      return { write: async (b) => { parts.push(new Uint8Array(b instanceof Blob ? await b.arrayBuffer() : b)); },
        close: async () => { const n = parts.reduce((a, q) => a + q.length, 0), all = new Uint8Array(n); let o = 0;
          for (const q of parts) { all.set(q, o); o += q.length; } window.__saved = all; window.__savedName = suggestedName; } };
    } });
    window.showOpenFilePicker = async () => {
      if (window.__open === 'cancel') throw new DOMException('closed', 'AbortError');
      return [{ getFile: async () => new File([window.__open], window.__openName || 'replay.ludensbug') }];
    };
    return 1; })()`);
  const settle = async (cond) => { for (let i = 0; i < 60; i++) { await step(); if (await js(cond)) return true; await sleep(50); } return false; };
  c = await state();
  const hashReport0 = c.hash;
  const rb = c.bodies.filter((h) => h !== c.bodies[0]); // the first is the floor
  c = await tap(...mid(c.ui.rects.rail[5])); // 試玩
  c = await tap(...mid(c.ui.rects.top[1])); // 暫停: only the lines below tick
  if (!(c.ui.rects.top[1][2] > 0)) problems.push(`report: no 暫停 on the top row while playing: ${JSON.stringify(c.ui.rects.top)}`);
  await want('tick 30', 'report');
  for (const [h, x] of [[rb[0], 6], [rb[1], 6.3]]) // two bodies put into each other 3 m up, away from the rest
    for (const [f, v] of [['x', x], ['y', 3], ['z', 6]]) await want(`set_body ${f} ${v} ${h}`, 'report');
  c = await want('tick 30', 'report');
  const hashSaved = c.hash, frameSaved = c.play_frame;
  c = await more('匯出 bug 回報');
  if (!(await settle('window.__saved !== null'))) problems.push('report: 匯出 bug 回報 never reached the save picker');
  const savedLen = await js('window.__saved ? window.__saved.length : 0'), savedName = await js('window.__savedName');
  c = await state();
  if (savedName !== `editor-play-${frameSaved}.ludensbug` || c.messages[c.messages.length - 1] !== `已匯出 ${savedName}`) problems.push(`report: saved as ${savedName}, log ${JSON.stringify(c.messages.slice(-1))}`);
  c = await tap(...mid(c.ui.rects.rail[5])); // 停止
  const saidReport = c.messages.length;
  c = await more('開啟 bug 回報'); // the picker is closed: nothing to say
  await settle('window.game.state().ui.open_id === -1');
  c = await state();
  if (c.playing || c.ui.open_id !== -1 || c.messages.length !== saidReport) problems.push(`report: a closed picker: playing ${c.playing}, log ${JSON.stringify(c.messages.slice(-1))}`);
  await js('window.__open = window.__saved');
  const linesReport = c.journal.length, selLoad = c.selection;
  c = await more('開啟 bug 回報');
  await settle('window.game.state().ui.replaying');
  c = await state();
  const marks = c.ui.marks ?? [];
  const m0 = marks[0] ?? [];
  const pairOk = c.selection.length >= 1 && c.selection.every((h) => h === m0[2] || h === m0[3]);
  if (!c.ui.replaying || c.ui.report_same !== 1 || !marks.length || c.ui.mark_at !== 0 || c.play_frame !== m0[0] || !pairOk || !(c.ui.rects.next_error[2] > 0))
    problems.push(`report: loaded: replaying ${c.ui.replaying}, same hash ${c.ui.report_same}, marks ${JSON.stringify(marks)}, at ${c.ui.mark_at}, frame ${c.play_frame}, selection ${JSON.stringify(c.selection)}`);
  if (!marks.some((m) => (m[2] === rb[0] && m[3] === rb[1]) || (m[2] === rb[1] && m[3] === rb[0]))) problems.push(`report: no mark names the two bodies put into each other (${rb[0]}, ${rb[1]}): ${JSON.stringify(marks)}`);
  await shot('report');
  c = await tap(...mid(c.ui.rects.next_error));
  if (c.ui.mark_at !== 1 % Math.max(marks.length, 1) || !c.ui.clicks.includes('next_error')) problems.push(`report: 下一個錯誤: mark ${c.ui.mark_at}`);
  c = await want(`seek ${frameSaved}`, 'report');
  if (c.hash !== hashSaved) problems.push(`report: seek ${frameSaved}: hash ${c.hash}, the play had ${hashSaved}`);
  const reportLines = c.journal.slice(linesReport);
  const selBefore = JSON.stringify(c.ui && (await state()).selection);
  c = await tap(...mid(c.ui.rects.rail[5])); // 停止: the selection from before the load comes back (a journaled line, as after a play)
  if (c.playing || c.ui.replaying || c.hash !== hashReport0) problems.push(`report: 停止: playing ${c.playing}, replaying ${c.ui.replaying}, hash back ${c.hash === hashReport0}`);
  if (JSON.stringify(c.selection) !== JSON.stringify(selLoad)) problems.push(`report: 停止: selection ${JSON.stringify(c.selection)}, before the load ${JSON.stringify(selLoad)} (at the error ${selBefore})`);
  if (reportLines.length) problems.push(`report: lines journaled while the report played: ${JSON.stringify(reportLines)}`);
  console.log(`report: ${savedLen} bytes saved as ${savedName}, loaded: ${marks.length} marks (first at frame ${m0[0]}, bodies ${m0[2]} ${m0[3]})`);
  // step 6a: a glTF picked through 匯入 on the strip is imported (one asset_import line), its collision budget halved on
  // its page (asset_settings), then removed (asset_remove, so the scene text still equals the one `save` wrote). The
  // artifact the page made goes to <prefix>_assets.json; editor_web_check.py imports the same file with `ludens-core
  // import` (and the same .import text) and compares, and replays the three lines natively from the file on disk.
  const heroB64 = readFileSync(HERO).toString('base64');
  await js(`(() => { window.__open = Uint8Array.from(atob('${heroB64}'), (ch) => ch.charCodeAt(0)); window.__openName = 'hero.glb'; return 1; })()`);
  c = await state();
  if (c.ui.panel) c = await tap(...mid(c.ui.rects.close));
  if (!c.ui.strip) problems.push('assets: the strip is not shown');
  else c = await tap(...mid(c.ui.rects.strip[5])); // 匯入
  if (!(await settle(`window.game.state().ui.assets.length === 1 && window.game.state().ui.rects.asset_buttons.length >= 7`))) problems.push('assets: 匯入 imported nothing or its page is not drawn');
  c = await state();
  const imported = c.ui.assets[0] ?? {};
  if (imported.path !== 'assets/hero.glb' || !imported.ok || c.ui.asset_open !== 'assets/hero.glb' || !c.journal.some((l) => l.startsWith('asset_import assets/hero.glb ')))
    problems.push(`assets: after 匯入: ${JSON.stringify(c.ui.assets)}, open ${c.ui.asset_open}, last line ${c.journal.slice(-1)}`);
  await shot('assets');
  c = await tap(...mid(c.ui.rects.asset_buttons[5])); // 返回, 移除, 碰撞面數, 平滑角度, 預設, -, +: - on the value chosen at first, 碰撞面數
  await settle(`window.game.state().ui.assets[0]?.settings !== '' && window.game.state().ui.rects.asset_buttons.length >= 7`);
  c = await state();
  const tuned = c.ui.assets[0] ?? {};
  if (tuned.settings !== 'simplify_tris = 90\n' || !tuned.ok || tuned.artifact === imported.artifact) problems.push(`assets: - on 碰撞面數: ${JSON.stringify(tuned)}`);
  const pageView = c.ui.view;
  writeFileSync(`${prefix}_assets.json`, JSON.stringify({ imported, tuned, view: pageView }, null, 1));
  c = await tap(...mid(c.ui.rects.asset_buttons[1])); // 移除
  await settle(`window.game.state().ui.assets.length === 0`);
  c = await state();
  if (c.ui.assets.length || c.journal[c.journal.length - 1] !== 'asset_remove assets/hero.glb') problems.push(`assets: 移除: ${JSON.stringify(c.ui.assets)}, last line ${c.journal.slice(-1)}`);
  console.log(`assets: hero.glb imported (${imported.bytes} bytes), collision budget 90 (${tuned.bytes} bytes), removed; page: ${JSON.stringify(pageView)}`);
  // step 6b: a draw material for the selected box from the 屬性 tab's 材質 group (新增, then 紅 +), kept: the scene text the
  // page saves at the end has its `draw_material.mat1.*` rows, and editor_web_check.py compares that text with the one
  // `ludens-core script` writes after the same journal.
  const drag = async (x0, y0, x1, y1, id = 41) => {
    await send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: x0, y: y0, id, radiusX: 1, radiusY: 1, force: 1 }] });
    await step();
    for (let q = 1; q <= 12; q++) {
      await send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: x0 + (x1 - x0) * q / 12, y: y0 + (y1 - y0) * q / 12, id, radiusX: 1, radiusY: 1, force: 1 }] });
      await step();
    }
    await send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await step(60); // the fling settles
    return state();
  };
  const matShown = (st, i) => { const r = st.ui.rects.material?.[i]; return r && r[2] > 0 && r[1] >= 64 && r[1] + r[3] <= st.ui.rects.step[0][1]; };
  const redShown = (st) => { const r = st.ui.rects.pins[10], bar = st.ui.rects.step[0]; return r && bar && r[2] > 0 && r[1] >= 64 && r[1] + r[3] <= bar[1]; };
  const scrollToMat = async (i) => {
    let st = await state();
    for (let q = 0; q < 10 && !matShown(st, i); q++) {
      const pnl = st.ui.rects.panel, mx = pnl[0] + pnl[2] / 2, r = st.ui.rects.material?.[i];
      st = (r && r[2] > 0 && r[1] < 64) ? await drag(mx, 120, mx, 260) : await drag(mx, 260, mx, 120);
    }
    return st;
  };
  c = await state();
  if (c.ui.panel) c = await tap(...mid(c.ui.rects.close));
  c = await tap(422, 195);
  if (c.selection.length !== 1 || !c.ui.panel) problems.push(`material: a tap on the scene selected ${JSON.stringify(c.selection)}, panel ${c.ui.panel}`);
  c = await scrollToMat(2);
  if (!matShown(c, 2)) problems.push(`material: 新增 never scrolled into view: ${JSON.stringify(c.ui.rects.material)}`);
  else c = await tap(...mid(c.ui.rects.material[2]));
  if (c.journal[c.journal.length - 1] !== 'material_new mat1 pbr selection') problems.push(`material: 新增 sent ${c.journal.slice(-1)}`);
  for (let q = 0; q < 10 && !redShown(c); q++) c = await drag(c.ui.rects.panel[0] + c.ui.rects.panel[2] / 2, 260, c.ui.rects.panel[0] + c.ui.rects.panel[2] / 2, 120);
  if (!redShown(c)) problems.push('material: 紅 never scrolled into view');
  else {
    c = await tap(...mid(c.ui.rects.pins[10])); // 紅: the - and + at the bottom now change it
    c = await tap(...mid(c.ui.rects.material[5]));
  }
  if (c.journal[c.journal.length - 1] !== 'material_set mat1 color 0.85 0.80 0.80') problems.push(`material: 紅 + sent ${c.journal.slice(-1)}`);
  await shot('material');
  console.log(`material: ${JSON.stringify(c.journal.slice(-2))}`);
  // step 10a: the curve page from 更多 > 路徑: three 新增點 taps, a + nudge, then a real finger drag of one
  // point. The journal's curve lines replay natively (the same final scene text), so editor_web_check.py's comparison
  // of the saved text with `ludens script` covers them.
  c = await state();
  if (c.ui.panel) c = await tap(...mid(c.ui.rects.close));
  c = await more('路徑');
  if (!(await settle(`window.game.state().ui.curve_open === true && window.game.state().ui.rects.curve.length === 9`))) problems.push('curve: 路徑 did not open the page');
  c = await state();
  for (let i = 0; i < 3; i++) c = await tap(...mid(c.ui.rects.curve[0])); // 新增點
  await settle(`window.game.state().ui.curve_points === 3`);
  c = await state();
  if (c.ui.curve_points !== 3 || c.ui.curve_sel !== 2) problems.push(`curve: after three 新增點: ${c.ui.curve_points} points, chosen ${c.ui.curve_sel}`);
  const curveButtonsOk = c.ui.rects.curve.slice(0, 8).every((r) => r[2] >= 55 * c.ui.k && r[3] >= 55 * c.ui.k); // 新增點 刪除點 x y z - + 步距
  if (!curveButtonsOk) problems.push(`curve: a button is smaller than 55 dp: ${JSON.stringify(c.ui.rects.curve)}`);
  c = await tap(...mid(c.ui.rects.curve[6])); // +, on x: the value chosen at first
  if (!c.journal[c.journal.length - 1].startsWith('curve_move 2 ')) problems.push(`curve: + sent ${c.journal.slice(-1)}`);
  const dot = mid(c.ui.rects.curve_dots[0]);
  await send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: dot[0], y: dot[1], id: 41 }] });
  await step();
  for (let i = 1; i <= 8; i++) {
    await send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: dot[0] + 5 * i, y: dot[1] + 3 * i, id: 41 }] });
    await step();
  }
  await send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  await step(); await step();
  c = await state();
  const dragLines = c.journal.filter((l) => l.startsWith('curve_move 0 '));
  if (dragLines.length !== 1 || !dragLines[0].includes(' drag ')) problems.push(`curve: a finger drag of point 1 journaled ${JSON.stringify(dragLines)}`);
  await shot('curve');
  console.log(`curve: ${c.ui.curve_points} points, drag line ${dragLines[0]}`);
  c = await tap(...mid(c.ui.rects.close));
  // step 10b: the node graph page from 更多 > 節點圖: a type, two nodes, one wire, all by taps. The
  // journal lines (graph_type, graph_add, graph_wire) replay natively like the rest.
  c = await more('節點圖');
  if (!(await settle(`window.game.state().ui.graph_open === true`))) problems.push('graph: 節點圖 did not open the page');
  c = await state();
  c = await tap(...mid(c.ui.rects.graph_buttons[1])); // 選擇類型
  c = await tap(...mid(c.ui.rects.graph_rows[0])); // animation
  for (const kind of [0, 1]) { // clip, blend2
    c = await tap(...mid(c.ui.rects.graph_buttons[0])); // 節點
    c = await tap(...mid(c.ui.rects.graph_rows[kind]));
    c = await tap(...mid(c.ui.rects.graph_buttons[0])); // 返回 (the node page's first button)
  }
  c = await tap(...mid(c.ui.rects.graph_rows[1])); // the blend's page
  c = await tap(...mid(c.ui.rects.graph_rows[0])); // its input a
  c = await tap(...mid(c.ui.rects.graph_rows[1])); // 0 clip.out
  c = await state();
  const gl = c.journal.filter((l) => l.startsWith('graph_'));
  if (JSON.stringify(gl) !== JSON.stringify(['graph_type animation', 'graph_add 0 clip', 'graph_add 1 blend2', 'graph_wire 0.out 1.a']))
    problems.push(`graph: journal ${JSON.stringify(gl)}`);
  if (c.ui.graph_nodes !== 2 || c.ui.graph_edges !== 1) problems.push(`graph: ${c.ui.graph_nodes} nodes, ${c.ui.graph_edges} edges`);
  const graphButtonsOk = [...c.ui.rects.graph_rows, ...c.ui.rects.graph_buttons].every((r) => r[3] >= 55 * c.ui.k);
  if (!graphButtonsOk) problems.push(`graph: a row or button is shorter than 55 dp`);
  await shot('graph');
  console.log(`graph: ${JSON.stringify(gl)}`);
  // step 10c: a clip's name typed with the system keyboard. The shell opens a hidden <textarea> where the field's caret is
  // (os_text_input_start); the check inserts text into it as the IME would (CDP Input.insertText) and taps outside the field,
  // which sends one graph_set.
  c = await tap(...mid(c.ui.rects.graph_buttons[0])); // 返回 from the blend's page (its weight is unset: no - and +)
  c = await tap(...mid(c.ui.rects.graph_rows[0])); // clip 0's page
  if (c.ui.rects.text.length !== 1) problems.push(`text: ${c.ui.rects.text.length} text fields on a clip's page`);
  c = await tap(...mid(c.ui.rects.text[0]));
  if (!(await settle(`window.game.state().ui.text_wants === true`))) problems.push('text: a tap on the field did not ask for the keyboard');
  const focused = await js(`document.activeElement ? document.activeElement.tagName : ''`);
  if (focused !== 'TEXTAREA') problems.push(`text: the host's text input is ${JSON.stringify(focused)}, not a TEXTAREA`);
  await send('Input.insertText', { text: 'run' });
  await step();
  c = await tap(...mid([c.ui.rects.graph_rows[0][0], c.ui.rects.graph_rows[0][1] + 150, 10, 10])); // elsewhere: the edit ends
  if (!(await settle(`window.game.state().ui.text_wants === false`))) problems.push('text: leaving the field did not close the keyboard');
  c = await state();
  const nameSet = c.journal.filter((l) => l.startsWith('graph_set'));
  if (JSON.stringify(nameSet) !== JSON.stringify(['graph_set 0 name run'])) problems.push(`text: journal ${JSON.stringify(nameSet)}`);
  console.log(`text: ${JSON.stringify(nameSet)}`);
  c = await tap(...mid(c.ui.rects.close));
  // step 10c-1: the event sheet page from 更多 > 事件表: an event, a condition picked from the list, the
  // condition's line edited with the system keyboard. Three journal lines, replayed natively like the rest.
  c = await more('事件表');
  if (!(await settle(`window.game.state().ui.sheet_open === true`))) problems.push('sheet: 事件表 did not open the page');
  c = await state();
  c = await tap(...mid(c.ui.rects.sheet_buttons[0])); // 事件
  if (!(await settle(`window.game.state().ui.sheet_mode === 1`))) problems.push('sheet: 事件 did not open the new event');
  c = await state();
  c = await tap(...mid(c.ui.rects.sheet_buttons[1])); // 刪除, 條件, 動作, 返回
  c = await tap(...mid(c.ui.rects.sheet_rows[0])); // tick_mod 30
  if (!(await settle(`window.game.state().ui.sheet_lines === 2`))) problems.push('sheet: the condition was not added');
  c = await state();
  c = await tap(...mid(c.ui.rects.sheet_rows[1])); // the condition (row 0 is the heading): its value and its buttons open under it
  c = await tap(...mid(c.ui.rects.sheet_fields[0]));
  if (!(await settle(`window.game.state().ui.text_wants === true`))) problems.push('sheet: a tap on the line did not ask for the keyboard');
  await send('Input.insertText', { text: '0' });
  await step();
  c = await tap(...emptyOf(c)); // elsewhere: the edit ends
  if (!(await settle(`window.game.state().ui.text_wants === false`))) problems.push('sheet: leaving the line did not close the keyboard');
  c = await state();
  const sheetLines = c.journal.filter((l) => l.startsWith('sheet_'));
  if (JSON.stringify(sheetLines) !== JSON.stringify(['sheet_insert 0 event 0', 'sheet_insert 1 when tick_mod 30', 'sheet_replace 1 when tick_mod 300']))
    problems.push(`sheet: journal ${JSON.stringify(sheetLines)}`);
  if (!c.ui.rects.sheet_buttons.every((r) => r[3] >= 55 * c.ui.k) || !c.ui.rects.sheet_rows.every((r) => r[3] >= 55 * c.ui.k))
    problems.push('sheet: a row or button is shorter than 55 dp');
  await shot('sheet');
  console.log(`sheet: ${JSON.stringify(sheetLines)}`);
  c = await tap(...mid(c.ui.rects.close));
  // step 10c-2: the dialogue page (更多 > 對話): a section, a line picked from the list, the line edited
  // with the system keyboard.
  c = await more('對話');
  if (!(await settle(`window.game.state().ui.sheet_open === true && window.game.state().ui.sheet_doc === 1`))) problems.push('dialogue: 對話 did not open the page');
  c = await state();
  c = await tap(...mid(c.ui.rects.sheet_buttons[0])); // 對話
  if (!(await settle(`window.game.state().ui.sheet_mode === 1`))) problems.push('dialogue: 對話 did not open the new section');
  c = await state();
  c = await tap(...mid(c.ui.rects.sheet_buttons[1])); // 刪除, 台詞, 選項, 動作, 返回
  c = await tap(...mid(c.ui.rects.sheet_rows[0])); // narrator: ...
  if (!(await settle(`window.game.state().ui.dialogue_lines === 2`))) problems.push('dialogue: the line was not added');
  c = await state();
  c = await tap(...mid(c.ui.rects.sheet_rows[1])); // the line: who speaks and the words open under it
  c = await tap(...mid(c.ui.rects.sheet_fields[1]));
  if (!(await settle(`window.game.state().ui.text_wants === true`))) problems.push('dialogue: a tap on the line did not ask for the keyboard');
  await send('Input.insertText', { text: ' Hello.' });
  await step();
  c = await tap(...emptyOf(c)); // elsewhere: the edit ends
  if (!(await settle(`window.game.state().ui.text_wants === false`))) problems.push('dialogue: leaving the line did not close the keyboard');
  c = await state();
  const dialogueLines = c.journal.filter((l) => l.startsWith('dialogue_'));
  if (JSON.stringify(dialogueLines) !== JSON.stringify(['dialogue_insert 0 === s1', 'dialogue_insert 1 narrator: ...', 'dialogue_replace 1 narrator: ... Hello.']))
    problems.push(`dialogue: journal ${JSON.stringify(dialogueLines)}`);
  if (!c.ui.rects.sheet_buttons.every((r) => r[2] >= 55 * c.ui.k && r[3] >= 55 * c.ui.k)) problems.push('dialogue: a button is smaller than 55 dp');
  await shot('dialogue');
  console.log(`dialogue: ${JSON.stringify(dialogueLines)}`);
  c = await tap(...mid(c.ui.rects.close));
  // step 14a: the data table page (更多 > 資料表): a .table, then its .schema (one tap each: a
  // browser opens a picker only right after a tap), a search, 問題 (only the rows with one), one cell stepped back into its range, 匯出.
  const kinds = ['sword', 'bow', 'axe', 'spear', 'staff'];
  let weaponsTable = 'ludens-table 1 schema 1\n# 600 weapons\n';
  for (let i = 0; i < 600; i++) {
    const p = `weapons.w${String(i).padStart(3, '0')}.`;
    weaponsTable += `${p}name = "${i % 7 === 0 ? '劍 ' : 'item '}${i}"\n${p}kind = ${kinds[i % 5]}\n${p}damage = ${i < 3 ? 250 : (i * 37) % 101}\n${p}weight = ${i % 10 + 1}\n`;
  }
  const weaponsSchema = 'ludens-schema 1\nweapons.schema.version = 1\nweapons.schema.name.kind = string\nweapons.schema.name.default = ""\n' +
    'weapons.schema.kind.kind = enumeration\nweapons.schema.kind.values = sword bow axe spear staff\nweapons.schema.kind.default = sword\n' +
    'weapons.schema.damage.kind = integer\nweapons.schema.damage.required = true\nweapons.schema.damage.min = 0\nweapons.schema.damage.max = 100\n' +
    'weapons.schema.weight.kind = integer\nweapons.schema.weight.min = 0\nweapons.schema.weight.default = 1\n';
  writeFileSync(`${prefix}_weapons.table`, weaponsTable); // editor_web_check.py puts both under data/ for `ludens-core script`
  writeFileSync(`${prefix}_weapons.schema`, weaponsSchema);
  await js(`window.__saved = null; window.__open = ${JSON.stringify(weaponsTable)}; window.__openName = 'weapons.table'; 1`);
  c = await more('資料表');
  if (!(await settle(`window.game.state().ui.table_open === true && window.game.state().ui.table_mode === 0`))) problems.push('table: 資料表 did not open the page');
  c = await state();
  c = await tap(...mid(c.ui.rects.table_buttons[0])); // 開啟資料表
  if (!(await settle(`window.game.state().ui.table_pick === -1`))) problems.push('table: the .table pick did not arrive');
  await js(`window.__open = ${JSON.stringify(weaponsSchema)}; window.__openName = 'weapons.schema'; 1`);
  c = await state();
  c = await tap(...mid(c.ui.rects.table_buttons[0])); // 開啟 weapons.schema
  if (!(await settle(`window.game.state().ui.tables === 1 && window.game.state().ui.table_mode === 1`))) problems.push('table: the pair did not open the table');
  await step(3); // the table takes the whole width from the next frame on
  c = await state();
  if (c.ui.table_listed !== 600 || c.ui.table_bad !== 3) problems.push(`table: listed ${c.ui.table_listed}, bad ${c.ui.table_bad}; want 600 and 3`);
  c = await tap(...mid(c.ui.rects.text[0])); // the search field
  if (!(await settle(`window.game.state().ui.text_wants === true`))) problems.push('table: the search field did not ask for the keyboard');
  await send('Input.insertText', { text: '劍' });
  if (!(await settle(`window.game.state().ui.table_listed === 86`))) problems.push(`table: searching 劍 lists ${(await state()).ui.table_listed}, want 86`);
  await shot('table_search');
  await send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Backspace', code: 'Backspace', windowsVirtualKeyCode: 8 });
  await send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Backspace', code: 'Backspace', windowsVirtualKeyCode: 8 });
  if (!(await settle(`window.game.state().ui.table_listed === 600`))) problems.push('table: Backspace did not clear the search');
  c = await state();
  const tb = c.ui.rects.table_buttons;
  c = await tap(...mid(tb[tb.length - 3])); // 問題 N
  if (!(await settle(`window.game.state().ui.table_listed === 3`))) problems.push(`table: 問題 lists ${(await state()).ui.table_listed}, want 3`);
  c = await state();
  c = await tap(...mid(c.ui.rects.table_rows[3])); // [search, then 4 cells a row]: the first row's damage (250)
  if (!(await settle(`window.game.state().ui.table_mode === 2`))) problems.push('table: a tap on a cell did not open it');
  c = await state();
  c = await tap(...mid(c.ui.rects.table_buttons[0])); // -: back into the range (100)
  if (!(await settle(`window.game.state().ui.table_bad === 2`))) problems.push(`table: - left ${(await state()).ui.table_bad} problems, want 2`);
  c = await state();
  if (!c.ui.rects.table_buttons.every((r) => r[2] >= 55 * c.ui.k && r[3] >= 55 * c.ui.k)) problems.push('table: a button is smaller than 55 dp');
  await shot('table_cell');
  c = await tap(...mid(c.ui.rects.table_buttons[c.ui.rects.table_buttons.length - 1])); // 返回
  c = await state();
  const tb2 = c.ui.rects.table_buttons;
  c = await tap(...mid(tb2[tb2.length - 2])); // 匯出
  if (!(await settle('window.__saved !== null'))) problems.push('table: 匯出 never reached the save picker');
  const exported = await js('window.__saved ? new TextDecoder().decode(window.__saved) : ""');
  c = await state();
  const tableLines = c.journal.filter((l) => l.startsWith('table_')).map((l) => l.replace(/[0-9a-f]{64}/g, '<sha>'));
  const wantTable = ['table_open data/weapons.schema <sha> data/weapons.table <sha>', 'table_set weapons w000 damage 100'];
  if (JSON.stringify(tableLines) !== JSON.stringify(wantTable)) problems.push(`table: journal ${JSON.stringify(tableLines)}`);
  if (await js('window.__savedName') !== 'weapons.table' || !exported.includes('weapons.w000.damage = 100\n') || !exported.startsWith('ludens-table 1 schema 1\n# 600 weapons\n'))
    problems.push(`table: exported ${await js('window.__savedName')}, ${exported.length} bytes`);
  console.log(`table: ${JSON.stringify(tableLines)}, exported ${exported.length} bytes`);
  // step 14b: w002's weight column as drop weights, 1000 runs from seed 1: the numbers tests/editor_table_sim.mojo gets natively
  c = await tap(...mid(c.ui.rects.table_rows[1 + 4 + 3])); // w002's weight (rows are listed by damage, so w002 is second)
  if (!(await settle(`window.game.state().ui.table_mode === 2`))) problems.push('table sim: the weight cell did not open');
  c = await state();
  c = await tap(...mid(c.ui.rects.table_buttons[3])); // -, +, 顯示 %, 模擬掉落
  c = await state();
  c = await tap(...mid(c.ui.rects.table_buttons[0])); // 1000 次
  c = await state();
  c = await tap(...mid(c.ui.rects.table_buttons[3])); // 執行
  if (!(await settle(`window.game.state().ui.table_sim_p99 >= 0`))) problems.push('table sim: 1000 runs did not finish');
  c = await state();
  c = await tap(...mid(c.ui.rects.table_rows[0])); // 99 %
  if (!(await settle(`window.game.state().ui.table_mode === 4`))) problems.push('table sim: 99 % did not show the run');
  c = await state();
  if (c.ui.table_entry !== 'w002') problems.push(`table sim: opened ${c.ui.table_entry}, not w002`);
  if (c.ui.table_sim_p99 !== 4650 || c.ui.table_sim_worst !== 114 || c.ui.table_seq_fnv !== '12465064226923101748')
    problems.push(`table sim: 99 % ${c.ui.table_sim_p99}, run ${c.ui.table_sim_worst}, sequence ${c.ui.table_seq_fnv}; native 4650, 114, 12465064226923101748`);
  await shot('table_sim');
  console.log(`table sim: 99 % ${c.ui.table_sim_p99} kills, worst run ${c.ui.table_sim_worst}, sequence fnv ${c.ui.table_seq_fnv}`);
  // step 14c (T38): a sheet line that names the last body, the body deleted, the status chip's 問題 page, 刪除
  c = await tap(...mid(c.ui.rects.close));
  c = await state();
  const checksBefore = c.ui.checks;
  const nbodies = c.bodies.length;
  c = await want(`sheet_insert 0 event 97 once`, 'checks');
  c = await want(`sheet_insert 1 when exists @${nbodies - 1}`, 'checks');
  c = await want(`delete_body ${c.bodies[nbodies - 1]}`, 'checks');
  c = await state();
  if (c.ui.checks !== checksBefore + 1) problems.push(`checks: ${c.ui.checks} after deleting the body a sheet line names, want ${checksBefore + 1}`);
  c = await tap(...mid(c.ui.rects.status));
  if (!(await settle(`window.game.state().ui.check_open === true`))) problems.push('checks: the status chip did not open 問題');
  c = await state();
  await shot('checks');
  console.log(`checks: ${checksBefore} before, ${c.ui.checks} after the delete (${c.ui.check_errors} errors), ${c.ui.rects.check_rows.length} rows drawn`);
  c = await tap(...mid(c.ui.rects.check_buttons[0])); // the sheet line's 刪除 (errors come first, and it is the only row with a fix)
  if (!(await settle(`window.game.state().ui.checks === ${checksBefore}`))) problems.push(`checks: 刪除 left ${(await state()).ui.checks}, want ${checksBefore}`);
  c = await state();
  c = await tap(...mid(c.ui.rects.close));
  c = await metrics(844, 390, 2);
  if (c.ui.w !== 1688 || c.ui.h !== 780 || c.ui.k !== 2 || c.ui.target !== 112) problems.push(`controls: at density 2 ${JSON.stringify(c.ui)}, want 1688 x 780, k 2, 112 px buttons`);
  await shot('controls_dpr2');
  c = await metrics(390, 844, 1);
  const before = c.selection.join();
  if (!c.ui.portrait) problems.push(`controls: 390 x 844 is not portrait: ${JSON.stringify(c.ui)}`);
  await shot('portrait');
  c = await tap(195, 400);
  if (c.selection.join() !== before) problems.push('controls: a tap in portrait changed the selection');
  c = await metrics(844, 390, 1);
  if (c.ui.portrait || c.ui.w !== 844) problems.push(`controls: back to landscape: ${JSON.stringify(c.ui)}`);
  console.log(`controls: ${JSON.stringify(c.ui.clicks)}, selection ${JSON.stringify(c.selection)}`);
  const gesturesBefore = c.touch.total; // the controls' taps on the scene are gestures too: the script's start after them
  await shot('untouched');
  if (process.env.TOUCH_DEBUG) await js(`(() => { const c = document.querySelector('canvas'); for (const t of ['pointerdown','pointermove','pointerup','pointercancel']) c.addEventListener(t, (e) => console.log('dbg', t, e.pointerType, e.pointerId, e.offsetX, e.offsetY)); return 1; })()`);
  const active = new Map(); // script id -> [x, y]
  const points = () => [...active].map(([id, [x, y]]) => ({ x, y, id, radiusX: 1, radiusY: 1, force: 1 }));
  const touch = (type, pts) => send('Input.dispatchTouchEvent', { type, touchPoints: pts });
  let k = 0, sent = 0;
  const last = fingers.length ? fingers[fingers.length - 1].frame : 0;
  for (let f = 0; f <= last + 30; f++) {
    while (k < fingers.length && fingers[k].frame === f) {
      const e = fingers[k++]; sent++;
      if (e.phase === 1) { active.set(e.id, [e.x, e.y]); await touch('touchStart', points()); continue; }
      if (!active.has(e.id)) continue;
      const [ox, oy] = active.get(e.id);
      if (e.phase === 2 || ox !== e.x || oy !== e.y) { active.set(e.id, [e.x, e.y]); await touch('touchMove', points()); }
      if (e.phase === 2) continue;
      if (e.phase === 3) { active.clear(); await touch('touchCancel', []); continue; }
      active.delete(e.id);
      await touch(active.size ? 'touchMove' : 'touchEnd', active.size ? points() : []); // a point left out of the list is lifted
    }
    await step();
  }
  const st = await state();
  writeFileSync(`${prefix}_touch.json`, JSON.stringify(st.touch, null, 1));
  console.log(`touch: ${sent} events sent, ${st.touch.total} gestures, camera ${JSON.stringify(st.touch.cam)}`);
  if (st.touch.fingers !== 0) problems.push(`touch: ${st.touch.fingers} fingers still down at the end`);
  if (touchExpect) {
    const want = JSON.parse(readFileSync(touchExpect, 'utf8'));
    const w = want.touch ?? want;
    const made = st.touch.gestures.slice(-w.gestures.length);
    if (st.touch.total - gesturesBefore !== w.total) problems.push(`touch: ${st.touch.total - gesturesBefore} gestures, the other shell made ${w.total}`);
    const n = Math.max(w.gestures.length, made.length);
    for (let i = 0; i < n; i++) if (w.gestures[i] !== made[i]) { problems.push(`touch: gesture ${i} is ${JSON.stringify(made[i])}, the other shell made ${JSON.stringify(w.gestures[i])}`); break; }
    if (JSON.stringify(w.cam) !== JSON.stringify(st.touch.cam)) problems.push(`touch: camera ${JSON.stringify(st.touch.cam)}, the other shell ${JSON.stringify(w.cam)}`);
    if (!problems.some((p) => p.startsWith('touch:'))) console.log(`touch: the same ${n} gestures and camera as ${touchExpect}`);
  }
  await shot('touched');
  if (shots.untouched && shots.touched) {
    const n = differ(shots.untouched.rgba, shots.touched.rgba);
    console.log(`untouched vs touched: ${n} pixels differ`);
    if (n < 200) problems.push(`touch: turning, zooming and panning the camera changed only ${n} pixels`);
  }
}
// step 9: the keyboard. Real key events (CDP Input.dispatchKeyEvent) through the shell's key listeners: Ctrl+Z undoes the last
// edit, Ctrl+Shift+Z redoes it, F5 plays and stops; the journal gets the same lines a tap on the rail's buttons gives.
const VK = { ControlLeft: 17, ShiftLeft: 16, KeyZ: 90, KeyB: 66, F5: 116 };
const KEYNAME = { ControlLeft: 'Control', ShiftLeft: 'Shift', KeyZ: 'z', KeyB: 'b', F5: 'F5' };
const keyEvent = (type, code, modifiers) => send('Input.dispatchKeyEvent', { type, code, key: KEYNAME[code], windowsVirtualKeyCode: VK[code], modifiers });
const chord = async (codes, modifiers) => { // hold every key but the last, press and release the last in the same frame order
  for (const c of codes) await keyEvent('keyDown', c, modifiers);
  await step(2);
  for (const c of [...codes].reverse()) await keyEvent('keyUp', c, 0);
  await step(2);
};
await want('add_box 8 1 8 0.3 0.3 0.3 1', 'keys: setup');
const hKeys0 = (await state()).hash;
const nJournal = (await state()).journal.length;
await chord(['ControlLeft', 'KeyZ'], 2);
const hUndone = (await state()).hash;
await chord(['ControlLeft', 'ShiftLeft', 'KeyZ'], 2 | 8);
const hRedone = (await state()).hash;
const jKeys = (await state()).journal.slice(nJournal);
console.log(`keys: Ctrl+Z ${hKeys0 === hUndone ? 'did nothing' : 'changed the world'}, Ctrl+Shift+Z ${hRedone === hKeys0 ? 'put it back' : 'did not put it back'}; journal ${JSON.stringify(jKeys)}`);
if (hUndone === hKeys0) problems.push('keys: Ctrl+Z did not change the world');
if (hRedone !== hKeys0) problems.push('keys: Ctrl+Shift+Z did not give back the world from before Ctrl+Z');
if (jKeys[0] !== 'undo' || jKeys[1] !== 'redo') problems.push(`keys: the journal lines are ${JSON.stringify(jKeys)}, want undo then redo (the rail's buttons write the same)`);
await chord(['KeyB'], 0);
if ((await js('window.game.state().ui.tool')) !== 1) problems.push('keys: B did not choose the brush');
await chord(['F5'], 0);
if (!(await state()).playing) problems.push('keys: F5 did not start the play');
await chord(['F5'], 0);
if ((await state()).playing) problems.push('keys: F5 again did not stop it');
// the scene as it ends (step 6b keeps a material): saved again and compared with ludens-core's text after the journal
await want('save', 'save at the end');
const savedEnd = await js(`(() => { const s = window.shell, cap = 1 << 20, buf = s.rt.alloc(cap); const n = s.x.app_take_export(s.app, buf, BigInt(cap)); return n > 0 ? new TextDecoder().decode(s.rt.bytes(buf, n).slice()) : String(n); })()`);
if (!savedEnd.startsWith('world.scene\n')) problems.push(`save at the end: export is ${JSON.stringify(savedEnd.slice(0, 40))}`);
else writeFileSync(`${prefix}_saved_end.scene`, savedEnd.slice(savedEnd.indexOf('\n') + 1));
if (touchScript && !savedEnd.includes('draw_material.mat1.color = 0.85 0.8 0.8')) problems.push('save at the end: no draw_material.mat1 rows');
const sEnd = await state();
if (shots.start && shots.edited) {
  const n = differ(shots.start.rgba, shots.edited.rgba);
  console.log(`start vs edited: ${n} pixels differ`);
  if (n < 200) problems.push(`moving, adding and deleting bodies changed only ${n} pixels`);
}
console.log('journal:', JSON.stringify(sEnd.journal));
console.log('refused:', sEnd.refused, JSON.stringify(sEnd.messages));
writeFileSync(`${prefix}_state.json`, JSON.stringify({ ...sEnd, trail }, null, 1));
writeFileSync(`${prefix}_journal.txt`, sEnd.journal.join('\n') + '\n');
// step 7: the autosave. The edits are over: the host writes the scene after 30 quiet frames (to OPFS), a reload of the page
// reads it back, and the scene taken out of the reloaded page is the one taken out before (same text, byte for byte).
await step(70);
await sleep(1500);
const before = savedEnd;
await send('Page.navigate', { url });
await sleep(1000);
for (let i = 0; i < 200; i++) { if (await js('!!(window.game && window.shell && window.shell.app)')) break; await sleep(250); }
await needManual('after the reload');
await step(4);
const reloaded = JSON.parse(await js('JSON.stringify(window.game.state())'));
await js(`window.game.console('save')`);
await step(1);
const after = await js(`(() => { const s = window.shell, cap = 1 << 20, buf = s.rt.alloc(cap); const n = s.x.app_take_export(s.app, buf, BigInt(cap)); return n > 0 ? new TextDecoder().decode(s.rt.bytes(buf, n).slice()) : String(n); })()`);
const restored = after === before;
console.log(`reload: ${restored ? 'the scene is back, ' + after.length + ' bytes, the same text' : 'the scene differs: ' + after.length + ' bytes against ' + before.length}; messages ${JSON.stringify((reloaded.messages || []).slice(-2))}`);
if (!restored) problems.push('reload: the scene read back from the autosave is not the scene that was saved');
// step 9: a phone that cannot run the page (an iPhone: no memory64, no WebGPU) is told why and given a way to take the link away.
await send('Emulation.setUserAgentOverride', { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1', platform: 'iPhone' });
await send('Page.enable');
const added = await send('Page.addScriptToEvaluateOnNewDocument', { source: 'delete Navigator.prototype.gpu; const v = WebAssembly.validate.bind(WebAssembly); WebAssembly.validate = (b) => (b.length === 13 ? false : v(b));' });
console.log('unsupported: script', JSON.stringify(added));
await send('Page.navigate', { url });
await sleep(2500);
const sorry = await js(`(() => { const b = document.getElementById('unsupported'); return b ? { text: b.innerText, buttons: [...b.querySelectorAll('button')].map((x) => x.textContent), h: [...b.querySelectorAll('button')].map((x) => x.getBoundingClientRect().height), top: b.getBoundingClientRect().top, vh: innerHeight, shown: getComputedStyle(document.getElementById('canvas')).display } : null; })()`);
if (!sorry) problems.push('unsupported: no #unsupported box on a page without WebGPU: ' + JSON.stringify(await js('document.body.innerText.slice(0, 300) + " | " + (window.shell ? "shell" : "no shell")')));
else {
  console.log(`unsupported: ${JSON.stringify(sorry.text.split('\n').filter(Boolean).slice(0, 4))} buttons ${JSON.stringify(sorry.buttons)} heights ${JSON.stringify(sorry.h)}`);
  if (!sorry.text.includes('memory64') || !sorry.text.includes('iPhone')) problems.push('unsupported: the text does not say iPhone and memory64');
  if (!sorry.buttons.includes('複製連結')) problems.push('unsupported: no 複製連結 button');
  if (sorry.top > 40 || sorry.shown !== 'none') problems.push(`unsupported: the box starts ${sorry.top} px down (canvas display ${sorry.shown}), not on the first screen`);
  if (sorry.h.some((x) => x < 48)) problems.push(`unsupported: a button under 48 px (${sorry.h})`);
}
const sorryPng = await send('Page.captureScreenshot', { format: 'png' });
if (sorryPng?.data) writeFileSync(`${prefix}_unsupported.png`, Buffer.from(sorryPng.data, 'base64'));
for (const p of problems) console.log('PROBLEM:', p);
console.log(problems.length ? `editor_web_check: FAIL (${problems.length})` : 'editor_web_check: PASS');
done(problems.length ? 1 : 0);
