// Drive the editor module (#10, build/editor-web) in headless Chrome through its command lines, then save its frames and
// journal. usage: node scripts/editor_web_check.mjs <chrome> <url> <out-prefix> [timeout_s]
// The page runs with ?manual: a frame happens only on window.game.step, so each line runs in a known frame. Lines go in
// through window.game.console (editor/editor_mode.mojo makes every editor command a console command); the A2 screens
// (later steps) send the same lines with ed.request. The window is a phone held in landscape, 844 x 390 CSS px; the
// shell's canvas is still its fixed 960 x 540 backing store (the A2 layout, step 3 of the plan, sizes it to the screen).
// Steps: select, move, add a box and a sphere, rotate, resize, delete, undo and redo each, a refused line, play 120
// frames, seek back to frame 40, 10 more frames, stop, save. Writes <prefix>_start.png, _edited.png, _playing.png,
// <prefix>_state.json (the final window.game.state(): hash, selection, journal), <prefix>_journal.txt (the journal as
// a `ludens script` file) and <prefix>_saved.scene. Exits non-zero when a step does not do what it should, the frames
// are blank, or the page logs an error. scripts/editor_web_check.py runs it and replays the journal natively.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';

const [chrome, url, prefix, timeoutS = '180'] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'editor-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--window-size=844,390', '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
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
  if (colours.size < 30) problems.push(`${name}: only ${colours.size} colours, not a drawn scene`);
  console.log(`${name}: ${r.w}x${r.h}, ${colours.size} colours`);
}

for (let i = 0; i < 200; i++) { if (await js('!!(window.game && window.shell && window.shell.app)')) break; await sleep(250); }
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
const sEnd = await state();
const differ = (a, b) => { let n = 0; for (let q = 0; q < a.length; q += 4) if (Math.abs(a[q] - b[q]) + Math.abs(a[q + 1] - b[q + 1]) + Math.abs(a[q + 2] - b[q + 2]) > 30) n++; return n; };
if (shots.start && shots.edited) {
  const n = differ(shots.start.rgba, shots.edited.rgba);
  console.log(`start vs edited: ${n} pixels differ`);
  if (n < 200) problems.push(`moving, adding and deleting bodies changed only ${n} pixels`);
}
console.log('journal:', JSON.stringify(sEnd.journal));
console.log('refused:', sEnd.refused, JSON.stringify(sEnd.messages));
writeFileSync(`${prefix}_state.json`, JSON.stringify({ ...sEnd, trail }, null, 1));
writeFileSync(`${prefix}_journal.txt`, sEnd.journal.join('\n') + '\n');
for (const p of problems) console.log('PROBLEM:', p);
console.log(problems.length ? `editor_web_check: FAIL (${problems.length})` : 'editor_web_check: PASS');
done(problems.length ? 1 : 0);
