// The third-party licenses screen (#370, ui/licenses.mojo) in the web shell, headless Chrome on SwiftShader WebGPU. usage:
//   node scripts/licenses_shot.mjs <chrome> <url> <out-prefix> [timeout_s]
// Exits non-zero unless: the page loaded THIRD_PARTY_NOTICES.txt and the two license files beside it; L opens the screen and
// it covers the frame; Page Down, the wheel, End and Home scroll it; Escape closes it and the frame is the game's again;
// a 2 MB notices file added from the page (twice the APK's) is laid out and the first page of each of its sections draws
// fewer than the HUD's 8192 glyphs; the layout and page frames are timed.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, url, prefix, timeoutS = '240'] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'licenses-shot-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--window-size=900,600', '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('licenses_shot: timed out'); done(1); }, Number(timeoutS) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${url.replaceAll('&', '%26')}`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map(); const problems = []; const warnings = [];
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.consoleAPICalled') {
    const text = m.params.args.map((a) => a.value ?? a.description).join(' ');
    if (/wgpu uncaptured error|app_frame:|unimplemented on web/.test(text)) problems.push('browser console: ' + text.split('\n')[0]);
    if (/licenses screen/.test(text)) warnings.push(text);
  }
  if (m.method === 'Runtime.exceptionThrown') { console.log('exception:', m.params.exceptionDetails.exception?.description); problems.push('page exception'); }
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
await send('Runtime.enable');

// one drawn frame (?offscreen draws on capture requests only), its pixels and the time the capture took
const GRAB = `(async () => {
  const s = window.shell, x = s.x, app = s.app, t0 = performance.now();
  x.app_request_capture(app);
  for (let i = 0; i < 900 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const p = x.app_capture_ptr(app); if (p === 0n) return null;
  const ms = performance.now() - t0;
  const pitch = x.app_capture_pitch(app), c = document.querySelector('canvas'), w = c.width, h = c.height;
  const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);
  let bin = ''; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
  return { w, h, pitch, ms, b64: btoa(bin) };
})()`;
async function shot(name) {
  const r = await js(GRAB);
  if (!r) { problems.push(`${name}: capture never completed`); return null; }
  const bytes = Buffer.from(r.b64, 'base64');
  writeFileSync(`${prefix}_${name}.rgba`, bytes);
  return { bytes, ...r };
}
const INFO = `(() => { const s = window.shell, x = s.x, n = x.app_licenses_info(s.app);
  return JSON.parse(new TextDecoder().decode(s.rt.bytes(x.app_text_ptr(s.app), n).slice())); })()`;
const info = () => js(INFO);
const key = async (code) => {
  await js(`window.dispatchEvent(new KeyboardEvent('keydown', { code: '${code}', bubbles: true }))`);
  await js(`window.dispatchEvent(new KeyboardEvent('keyup', { code: '${code}', bubbles: true }))`);
};
const differ = (a, b) => { // pixels whose colour differs by more than 60 (sum of channels), over the whole frame
  let n = 0;
  for (let y = 0; y < a.h; y++) for (let x = 0; x < a.w; x++) {
    const o = y * a.pitch + x * 4;
    if (Math.abs(a.bytes[o] - b.bytes[o]) + Math.abs(a.bytes[o + 1] - b.bytes[o + 1]) + Math.abs(a.bytes[o + 2] - b.bytes[o + 2]) > 60) n++;
  }
  return n;
};

for (let i = 0; i < 200; i++) { if ((await js('window.shell && window.shell.frames')) > 10) break; await sleep(250); }
console.log('frames', await js('window.shell.frames'), 'error', await js('window.shell.error'));
for (let i = 0; i < 120; i++) await js(GRAB); // the demo settles
const loaded = await info();
console.log('loaded', JSON.stringify(loaded), warnings.length ? 'warnings: ' + warnings.join(' | ') : '');
if (loaded.files !== 3 || loaded.sections < 10) problems.push(`the page did not load the 3 notice files: ${JSON.stringify(loaded)}`);
const closed = await shot('closed');

await key('KeyL');
const open = await shot('open');
let st = await info();
console.log('L:', JSON.stringify(st), `first frame ${open?.ms.toFixed(1)} ms`);
const covered = differ(closed, open), all = closed.w * closed.h;
console.log(`open: ${covered} of ${all} pixels differ from the game's frame`);
if (!st.open) problems.push('L did not open the licenses screen');
if (covered < all * 0.4) problems.push(`the open screen changed only ${covered} of ${all} pixels`);
if (st.glyphs <= 0 || st.glyphs >= 8192 || st.lines < 5) problems.push(`the open screen drew ${st.lines} lines, ${st.glyphs} glyph bytes`);

await key('PageDown'); await key('PageDown'); await key('PageDown');
await shot('pagedown');
const pd = await info();
console.log('Page Down x3:', JSON.stringify(pd));
if (!(pd.pos > 0)) problems.push(`Page Down did not scroll: ${JSON.stringify(pd)}`);
await js(`document.querySelector('canvas').dispatchEvent(new WheelEvent('wheel', { deltaY: 300, bubbles: true }))`);
await shot('wheel');
const wh = await info();
console.log('wheel 3 notches:', wh.pos - pd.pos, 'px');
if (Math.abs(wh.pos - pd.pos - 120) > 0.5 && wh.pos !== wh.max) problems.push(`3 wheel notches scrolled ${wh.pos - pd.pos} px, not 120`);
await key('End'); await shot('end');
const end = await info();
if (end.pos !== end.max || end.section !== end.sections - 1) problems.push(`End: ${JSON.stringify(end)}`);
await key('Home'); await shot('home');
const home = await info();
if (home.pos !== 0) problems.push(`Home: ${JSON.stringify(home)}`);
console.log('End:', JSON.stringify(end), 'Home pos', home.pos);

await key('Escape');
const after = await shot('closed_again');
st = await info();
const left = differ(closed, after);
console.log(`Escape: open ${st.open}; ${left} pixels differ from the frame before opening`);
if (st.open) problems.push('Escape did not close the licenses screen');
if (left > all * 0.05) problems.push(`after closing, ${left} pixels differ from the game's frame before`);

const hash = () => js(`(() => { const s = window.shell; return s.x.app_game_hash(s.app).toString(); })()`);
// 2 MB more: 160 components of 7.5 KB, a 200 KB word and CJK text, added from the page; every page from top to bottom
const big = await js(`(() => {
  const rule = '='.repeat(100), parts = [];
  for (let i = 0; i < 160; i++) {
    let body = '';
    for (let k = 0; k < 60; k++) body += '   ' + (k + 1) + '. Definitions of component ' + i + '. "License" shall mean the terms and conditions for use, reproduction, and distribution as defined by Sections 1 through 9 of this document.\\n';
    parts.push(rule + '\\ncomponent-' + i + '\\nLicense: Apache-2.0\\nSource: https://example.org/' + i + '\\n' + rule + '\\n' + body + '\\n');
  }
  let word = ''; for (let i = 0; i < 200000; i++) word += String.fromCharCode(97 + i % 26);
  parts.push(rule + '\\none long word\\nLicense: none\\n' + rule + '\\n' + word + '\\n');
  parts.push(rule + '\\n中文段落\\nLicense: none\\n' + rule + '\\n' + '本授權條款適用於所有元件，「著作權」聲明必須保留。'.repeat(2000) + '\\n');
  const data = new TextEncoder().encode(parts.join('')), s = window.shell, x = s.x, rt = s.rt;
  const name = new TextEncoder().encode('stress.txt'), np = rt.alloc(name.length), dp = rt.alloc(data.length);
  rt.put(np, name); rt.put(dp, data);
  const n = x.app_load_notices(s.app, np, BigInt(name.length), dp, BigInt(data.length));
  rt.free(np); rt.free(dp);
  return { bytes: data.length, sections: n };
})()`);
console.log('stress file:', JSON.stringify(big));
if (big.sections !== 162) problems.push(`the 2 MB file gave ${big.sections} sections, not 162`);
await key('KeyL');
const first = await shot('stress_open');
const game = await hash();
st = await info();
console.log(`2 MB open: ${st.rows} rows, first frame (layout) ${first?.ms.toFixed(1)} ms`);
// one drawn frame per section (the first page of each of the 162, Right arrow), then the end; every page of the same
// file is checked natively by tests/ui_licenses.mojo, a page here costs a SwiftShader frame and a capture
let worst = 0, pages = 0, slowest = 0, sum = 0;
while (pages < 400) {
  await key('ArrowRight');
  const r = await js(GRAB);
  const i = await info();
  worst = Math.max(worst, i.glyphs); slowest = Math.max(slowest, r.ms); sum += r.ms; pages++;
  if (i.section === i.sections - 1) break;
}
await key('End');
const endShot = await js(GRAB);
worst = Math.max(worst, (await info()).glyphs); slowest = Math.max(slowest, endShot.ms); sum += endShot.ms; pages++;
const last = await info();
console.log(`2 MB: ${pages} frames (each section's first page and the end), worst ${worst} glyph bytes, capture ${(sum / pages).toFixed(1)} ms average, ${slowest.toFixed(1)} ms slowest`);
if (last.pos !== last.max || last.section !== last.sections - 1) problems.push(`the pass did not reach the end in ${pages} frames: ${JSON.stringify(last)}`);
if (worst >= 8192) problems.push(`a page drew ${worst} glyph bytes, over the HUD's 8192 glyphs`);
const game2 = await hash();
await key('Escape'); await shot('stress_closed');
if ((await info()).open) problems.push('Escape did not close the stress screen');
console.log('game hash at the first and the last of the 178 frames with the screen open:', game, game2);
if (game !== game2) problems.push('the game moved while the licenses screen was open');
if (problems.length) { console.log('problems:\n  ' + problems.join('\n  ')); done(1); }
console.log('licenses_shot: PASS');
done(0);
