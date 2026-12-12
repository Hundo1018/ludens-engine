// Drive the editor GUI (#10, build/editor-web) in headless Chrome with real pointer events, then save its frames and journal.
// usage: node scripts/editor_web_check.mjs <chrome> <url> <out-prefix> [timeout_s]
// The page runs with ?manual: a frame happens only on window.game.step, so each pointer event lands in a known frame.
// Steps: click scene-tree row 2 (select), drag the inspector's x field 50 canvas px right (move), Undo, Redo, Play,
// 120 frames, Stop, a typed field, a material, the tile painter, Box, Save. Writes <prefix>_start.png, _moved.png, _playing.png, <prefix>_state.json (the final
// window.game.state(): hash, selection, journal) and <prefix>_journal.txt (the journal as a `ludens script` file).
// Exits non-zero when a step does not do what it should, the frames are blank, or the page logs an error.
// scripts/editor_web_check.py runs it and replays the journal with `ludens-core script`.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';

const [chrome, url, prefix, timeoutS = '180'] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'editor-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--window-size=1280,800', '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('editor_web_check: timed out'); done(1); }, Number(timeoutS) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${url}`, { method: 'PUT' })).json();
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
const js = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
await send('Runtime.enable');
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
  if (colours.size < 30) problems.push(`${name}: only ${colours.size} colours, not a scene with panels`);
  console.log(`${name}: ${r.w}x${r.h}, ${colours.size} colours`);
}

for (let i = 0; i < 200; i++) { if (await js('!!(window.game && window.shell && window.shell.app)')) break; await sleep(250); }
const state = async () => JSON.parse(await js('JSON.stringify(window.game.state())'));
const step = (n = 1) => js(`window.game.step(${n})`);
// The first frames only set the GPU up (app_frame returns 0) and drop their input: a captured frame means it is drawing.
await shot('start');
// With ?manual the page's animation loop never runs, so nothing takes the start screen (#215) away; it would take the pointer.
await js(`document.getElementById('splash')?.classList.add('gone')`);
const canvas = await js(`(() => { const c = document.querySelector('canvas'), r = c.getBoundingClientRect(); return { w: c.width, h: c.height, left: r.left, top: r.top, cw: r.width, ch: r.height }; })()`);
console.log('canvas', JSON.stringify(canvas));
// canvas pixels -> page CSS pixels (the shell maps them back with offsetX * width / clientWidth)
const css = (x, y) => ({ x: canvas.left + (x * canvas.cw) / canvas.w, y: canvas.top + (y * canvas.ch) / canvas.h });
const mouse = async (type, x, y) => { const p = css(x, y); await send('Input.dispatchMouseEvent', { type, x: p.x, y: p.y, button: 'left', buttons: type === 'mouseReleased' ? 0 : 1, clickCount: 1 }); };
const hover = async (x, y) => { const p = css(x, y); await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: p.x, y: p.y, button: 'none', buttons: 0 }); await step(); };
const click = async (x, y) => { await hover(x, y); await mouse('mousePressed', x, y); await step(); await mouse('mouseReleased', x, y); await step(); };
// The layout of editor/gui.mojo (dock_rect) and editor/builtin_panels.mojo, in canvas pixels.
const W = canvas.w, H = canvas.h, LEFT = 240, RIGHT = 300, TOP = 44;
const BAR_Y = 22, PLAY_X = 40, UNDO_X = 110, REDO_X = 180, BOX_X = 250, SAVE_X = 460;
// the timeline strip (editor/gui.mojo DOCK_STRIP, editor/builtin_panels.mojo Timeline): above the 96 px log
const STRIP_Y = H - 96 - 36 + 18, PAUSE_X = LEFT + 8 + 40, TRACK_X = LEFT + 8 + 80 + 8, TRACK_W = (W - LEFT - RIGHT) - 104 - 120;
const treeRow = (i) => TOP + 30 + 13 + 26 * i;
const field = { x: W - RIGHT + 8 + 24 + (RIGHT - 16 - 24) / 2, y: TOP + 34 + 24 + 24 + 32 + 26 + 13 };

const s0 = await state();
console.log('bodies', JSON.stringify(s0.bodies), 'hash', s0.hash);
await click(LEFT / 2, treeRow(2));
let s = await state();
if (!(s.selection.length === 1 && s.selection[0] === s0.bodies[2])) problems.push(`tree click: selection ${JSON.stringify(s.selection)}, want [${s0.bodies[2]}]`);
// drag the x field 50 px right over 5 frames: +1.0 m, one undo step
await hover(field.x, field.y);
await mouse('mousePressed', field.x, field.y); await step();
for (let i = 1; i <= 5; i++) {
  const p = css(field.x + 10 * i, field.y);
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: p.x, y: p.y, button: 'left', buttons: 1 });
  await step();
}
await mouse('mouseReleased', field.x + 50, field.y); await step();
const sMoved = await state();
const moveLines = sMoved.journal.filter((l) => l.startsWith('move_body '));
if (moveLines.length !== 1) problems.push(`drag: ${moveLines.length} move_body lines in the journal, want 1 (${JSON.stringify(sMoved.journal)})`);
if (sMoved.hash === s0.hash) problems.push('drag: the world hash did not change');
await shot('moved');
await click(UNDO_X, BAR_Y);
if ((await state()).hash !== s0.hash) problems.push('Undo: the hash is not the one before the drag');
await click(REDO_X, BAR_Y);
if ((await state()).hash !== sMoved.hash) problems.push('Redo: the hash is not the one after the drag');
await click(PLAY_X, BAR_Y);
if (!(await state()).playing) problems.push('Play: not playing');
await step(120);
await shot('playing');
if ((await state()).hash === sMoved.hash) problems.push('playing: the world did not move');
// Pause, then drag the timeline back to frame 40: the world must be the one play passed at frame 40
await click(PAUSE_X, STRIP_Y);
const sPaused = await state();
const n = sPaused.play_len;
await step(10);
if (!sPaused.paused || (await state()).play_frame !== sPaused.play_frame) problems.push(`Pause: paused ${sPaused.paused}, frames went on`);
const tx = (k) => TRACK_X + (TRACK_W * k) / n;
await hover(tx(n - 5), STRIP_Y);
await mouse('mousePressed', tx(n - 5), STRIP_Y); await step();
for (let i = 1; i <= 6; i++) { const p = css(tx(n - 5) + ((tx(40) - tx(n - 5)) * i) / 6, STRIP_Y); await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: p.x, y: p.y, button: 'left', buttons: 1 }); await step(); }
await mouse('mouseReleased', tx(40), STRIP_Y); await step();
const sSeek = await state();
if (sSeek.play_frame !== 40) problems.push(`timeline drag: frame ${sSeek.play_frame}, want 40`);
await shot('seek');
// Resume: frames run on from frame 40
await click(PAUSE_X, STRIP_Y);
if ((await state()).paused) problems.push('Resume: still paused');
await click(PLAY_X, BAR_Y);
const sEnd = await state();
if (sEnd.playing || sEnd.hash !== sMoved.hash) problems.push(`Stop: playing ${sEnd.playing}, hash ${sEnd.hash}, want ${sMoved.hash}`);
// type a number into the inspector: click the x field (no drag), the keys 3 . 2 5, Enter
await click(LEFT / 2, treeRow(2));
await click(field.x, field.y);
const key = async (code, key, vk) => { await send('Input.dispatchKeyEvent', { type: 'keyDown', code, key, windowsVirtualKeyCode: vk }); await step(); await send('Input.dispatchKeyEvent', { type: 'keyUp', code, key, windowsVirtualKeyCode: vk }); await step(); };
await key('Digit3', '3', 51); await key('Period', '.', 190); await key('Digit2', '2', 50); await key('Digit5', '5', 53); await key('Enter', 'Enter', 13);
const sTyped = await state();
const typedLine = sTyped.journal[sTyped.journal.length - 1] || '';
if (!typedLine.startsWith(`move_body ${s0.bodies[2]} 3.25 `) || sTyped.journal.length !== sEnd.journal.length + 1) problems.push(`typing 3.25 + Enter: last journal line ${JSON.stringify(typedLine)}, ${sTyped.journal.length - sEnd.journal.length} new lines (want 1)`);
// materials (#16): New in the inspector (a pbr material for body 2), the kind button once (pbr -> color), the red field
// dragged 10 px left (0.8 -> 0.6, one line). editor_web_check.py compares the saved material rows with the native replay's.
const insp = { x: W - RIGHT + 8, w: RIGHT - 16 }, MAT_ROW_Y = TOP + 333, MAT_KIND_Y = MAT_ROW_Y + 32, MAT_RED_Y = MAT_KIND_Y + 30;
const nBefore = (await state()).journal.length;
await click(insp.x + insp.w - 30, MAT_ROW_Y);
await click(insp.x + insp.w / 2, MAT_KIND_Y);
const red = { x: insp.x + 46 + (insp.w - 46 - 8) / 6, y: MAT_RED_Y };  // red, green, blue share one row
await hover(red.x, red.y);
await mouse('mousePressed', red.x, red.y); await step();
for (let i = 1; i <= 5; i++) {
  const p = css(red.x - 2 * i, red.y);
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: p.x, y: p.y, button: 'left', buttons: 1 });
  await step();
}
await mouse('mouseReleased', red.x - 10, red.y); await step();
const matLines = (await state()).journal.slice(nBefore);
const wantMat = ['material_new mat1 pbr', `body_material ${s0.bodies[2]} mat1`, 'material_set mat1 kind color', 'material_set mat1 color 0.6 0.8 0.8'];
if (JSON.stringify(matLines) !== JSON.stringify(wantMat)) problems.push(`materials: journal ${JSON.stringify(matLines)}, want ${JSON.stringify(wantMat)}`);
await shot('material');
// the tile painter (#150): Tiles, New 20 x 12, brick from the palette, a stroke over cells (0, 0) .. (4, 0), Grass, a
// stroke over (2, 5) .. (6, 5), back to 3D. editor_web_check.py compares the saved `tiles.` rows with the native replay's.
const TILES_X = 8 + 7 * 70 + 32, MID_W = W - LEFT - RIGHT, MID_H = H - TOP - 96 - 36;
const cell = Math.max(6, Math.min(48, Math.floor(Math.min((MID_W - 16) / 20, (MID_H - 16) / 12))));
const ox = Math.floor(LEFT + (MID_W - cell * 20) / 2), oy = Math.floor(TOP + (MID_H - cell * 12) / 2);
const cellAt = (c, r) => ({ x: ox + cell * c + cell / 2, y: oy + cell * r + cell / 2 });
const tileStroke = async (c0, r0, c1, r1, frames) => {
  const a = cellAt(c0, r0), b = cellAt(c1, r1);
  await hover(a.x, a.y);
  await mouse('mousePressed', a.x, a.y); await step();
  for (let i = 1; i <= frames; i++) {
    const p = css(a.x + ((b.x - a.x) * i) / frames, a.y + ((b.y - a.y) * i) / frames);
    await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: p.x, y: p.y, button: 'left', buttons: 1 });
    await step();
  }
  await mouse('mouseReleased', b.x, b.y); await step();
};
const nTiles = (await state()).journal.length;
await click(TILES_X, BAR_Y);
await click(LEFT + 8 + 80, TOP + 36 + 14);
await click(W - RIGHT + 8 + 44 + 20, TOP + 4 + 28 + 34 + 20);
await tileStroke(0, 0, 4, 0, 8);
await click(W - RIGHT + 8 + 70, TOP + 4 + 28 + 34 + 6 * 44 + 4 + 13);
await tileStroke(2, 5, 6, 5, 8);
await shot('tiles');
await click(TILES_X, BAR_Y);
const tileLines = (await state()).journal.slice(nTiles);
const wantTiles = ['tiles_new 20 12', 'tile_paint 1 0 0 1 0 2 0 3 0 4 0', 'terrain_paint grass 2 5 3 5 4 5 5 5 6 5'];
if (JSON.stringify(tileLines) !== JSON.stringify(wantTiles)) problems.push(`tiles: journal ${JSON.stringify(tileLines)}, want ${JSON.stringify(wantTiles)}`);
await click(BOX_X, BAR_Y);
const sBox = await state();
if (sBox.bodies.length !== sEnd.bodies.length + 1) problems.push(`Box: ${sBox.bodies.length} bodies, want ${sEnd.bodies.length + 1}`);
// Save hands the scene text to the shell (app_take_export); with ?manual no animation frame takes it, so take it here.
await click(SAVE_X, BAR_Y);
const saved = await js(`(() => { const s = window.shell, cap = 1 << 20, buf = s.rt.alloc(cap); const n = s.x.app_take_export(s.app, buf, BigInt(cap)); return n > 0 ? new TextDecoder().decode(s.rt.bytes(buf, n).slice()) : String(n); })()`);
if (!saved.startsWith('world.scene\n')) problems.push(`Save: export is ${JSON.stringify(saved.slice(0, 40))}, want world.scene and its text`);
else { writeFileSync(`${prefix}_saved.scene`, saved.slice(saved.indexOf('\n') + 1)); console.log(`saved: ${saved.split('\n').length - 1} lines`); }
const differ = (a, b) => { let n = 0; for (let q = 0; q < a.length; q += 4) if (Math.abs(a[q] - b[q]) + Math.abs(a[q + 1] - b[q + 1]) + Math.abs(a[q + 2] - b[q + 2]) > 30) n++; return n; };
if (shots.start && shots.moved) {
  const n = differ(shots.start.rgba, shots.moved.rgba);
  console.log(`start vs moved: ${n} pixels differ`);
  if (n < 200) problems.push(`selecting and moving a body changed only ${n} pixels`);
}
console.log('journal:', JSON.stringify(sBox.journal));
console.log('refused:', sBox.refused, JSON.stringify(sBox.messages));
writeFileSync(`${prefix}_state.json`, JSON.stringify(sBox, null, 1));
writeFileSync(`${prefix}_journal.txt`, sBox.journal.join('\n') + '\n');
for (const p of problems) console.log('PROBLEM:', p);
console.log(problems.length ? `editor_web_check: FAIL (${problems.length})` : 'editor_web_check: PASS');
done(problems.length ? 1 : 0);
