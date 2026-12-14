// Telemetry and crash reports end to end in the web shell (#147, docs/telemetry.md), headless Chrome on SwiftShader WebGPU.
//   node scripts/telemetry_shot.mjs <chrome> <base-url> <out-prefix> [timeout_s]
// <base-url> serves build/web and takes POSTs at /collect (scripts/telemetry_web.py, which reads what arrived afterwards).
// One Chrome profile for the whole run, so the page's origin-private files (the consent record, the crash slot) outlive
// the reloads. Steps, each checked:
//   1. first launch with ?collector: the consent screen opens by itself and the game stands still under it
//   2. Escape ("Not now"): closed, no answer, nothing sent; a reload asks again
//   3. Enter on the focused "Send": opted in; restarts and a volume change go out as batches within ~1 s
//   4. the console's `crash`: a wasm trap in app_frame; the page writes the report (no call back into the module)
//   5. reload: no question (the record says sending), the report is sent on launch and the slot emptied
//   6. I opens the screen with the focus on "Don't send"; Enter withdraws: queue and id gone, nothing sent afterwards
//   7. reload after withdrawing: no question, nothing sent; a new crash is not even written
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, base, prefix, timeoutS = '600'] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'telemetry-shot-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--window-size=900,600', '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('telemetry_shot: timed out'); done(1); }, Number(timeoutS) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const url = `${base}/index.html?offscreen&collector=${encodeURIComponent(base + '/collect')}`;
// /json/new takes its URL unescaped up to the first '&', so the page is opened blank and then navigated
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map(); const problems = []; let exceptions = [];
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') exceptions.push(m.params.exceptionDetails.exception?.description ?? 'exception');
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
await send('Runtime.enable');
await send('Page.enable');
await send('Page.navigate', { url });
await sleep(1000);

const INFO = `(() => { const s = window.shell, x = s.x, n = x.app_telemetry_info(s.app);
  return JSON.parse(new TextDecoder().decode(s.rt.bytes(x.app_text_ptr(s.app), n).slice())); })()`;
const info = () => js(INFO);
const net = () => js('JSON.parse(JSON.stringify(window.shell.telemetry))');
const count = async () => (await (await fetch(base + '/collect/count')).json());
const key = async (code) => {
  await js(`window.dispatchEvent(new KeyboardEvent('keydown', { code: '${code}', bubbles: true }))`);
  await sleep(120);
  await js(`window.dispatchEvent(new KeyboardEvent('keyup', { code: '${code}', bubbles: true }))`);
  await sleep(120);
};
const GRAB = `(async () => {
  const s = window.shell, x = s.x, app = s.app;
  x.app_request_capture(app);
  for (let i = 0; i < 900 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const p = x.app_capture_ptr(app); if (p === 0n) return null;
  const pitch = x.app_capture_pitch(app), c = document.querySelector('canvas'), w = c.width, h = c.height;
  const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);
  let bin = ''; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
  return { w, h, pitch, b64: btoa(bin) };
})()`;
async function shot(name) {
  const r = await js(GRAB);
  if (!r) { problems.push(`${name}: capture never completed`); return; }
  writeFileSync(`${prefix}_${name}.rgba`, Buffer.from(r.b64, 'base64'));
  writeFileSync(`${prefix}_${name}.json`, JSON.stringify({ w: r.w, h: r.h, pitch: r.pitch }));
}
async function ready(label) {
  for (let i = 0; i < 240; i++) { if ((await js('window.shell && window.shell.frames')) > 10) break; await sleep(250); }
  const f = await js('window.shell.frames');
  if (!(f > 10)) problems.push(`${label}: the page never ran (${f} frames, error ${await js('window.shell.error')})`);
  for (let i = 0; i < 30; i++) await js(GRAB); // frames go by (offscreen draws on capture requests)
}
async function reload(label) {
  exceptions = [];
  await send('Page.reload', { ignoreCache: true });
  await sleep(1500);
  await ready(label);
}
const want = (ok, what) => { if (!ok) problems.push(what); console.log(`  [${ok ? 'PASS' : 'FAIL'}] ${what}`); };
const gameHash = () => js('String(window.shell.x.app_game_hash(window.shell.app))');

// 1. first launch
await ready('launch 1');
let st = await info();
console.log('launch 1:', JSON.stringify(st));
want(st.consentOpen && st.consentOpened === 1 && st.state === 0, 'first launch with a collector: the consent screen is open, no answer');
want(st.collector.endsWith('/collect') && st.consentGlyphs > 200 && st.consentGlyphs < 8192, `the screen names the collector and draws ${st.consentGlyphs} glyph bytes`);
await shot('consent');
const h1 = await gameHash(); for (let i = 0; i < 20; i++) await js(GRAB); const h2 = await gameHash();
want(h1 === h2, 'the game stands still under the question');

// 2. Not now
await key('Escape');
st = await info();
want(!st.consentOpen && st.state === 0, 'Escape closes without an answer');
await sleep(1500);
want((await count()).total === 0, 'nothing sent without an answer');
await reload('launch 2');
st = await info();
want(st.consentOpen && st.state === 0 && st.recordStatus === 1, 'after "Not now" a reload asks again (no record: status 1 not found)');

// 3. Send, by the pointer: down and up between two frames, as a finger's tap reaches a slow phone (the Android pad sends
// the up 50 ms after the down; an emulator frame takes 80 ms). EV.MOUSE_BUTTON 2, EV.CURSOR_POS 3 (shell/web/keys.ts)
const [sx, sy, sw, sh] = st.consentSend;
await js(`(() => { const s = window.shell, x = s.x, cx = ${sx + sw / 2}, cy = ${sy + sh / 2};
  x.app_input(s.app, 3, 0, 0, 0, cx, cy); x.app_input(s.app, 2, 0, 1, 0, cx, cy); x.app_input(s.app, 2, 0, 0, 0, cx, cy); })()`);
for (let i = 0; i < 10; i++) await js(GRAB);
st = await info();
want(!st.consentOpen && st.state === 1 && /^[0-9a-f]{32}$/.test(st.installId) && st.installId[12] === '4', `a click on "Send" inside one frame: opted in, install id ${st.installId} (UUID v4)`);
const installId = st.installId;
await key('KeyR'); for (let i = 0; i < 40; i++) await js(GRAB);
await key('KeyR'); for (let i = 0; i < 40; i++) await js(GRAB);
await js('window.shell.x.app_set_bus(window.shell.app, 1, -6, 0)');
for (let i = 0; i < 90; i++) await js(GRAB);
await sleep(1500);
st = await info();
let n = await net(); let c = await count();
console.log('after opting in:', JSON.stringify(st), JSON.stringify(n), JSON.stringify(c));
want(st.queued >= 5 && st.sentEvents >= 5 && st.batches >= 1, `restarts and a volume change: ${st.queued} queued, ${st.sentEvents} sent in ${st.batches} batches`);
want(c.batches >= 1 && n.failed === 0, `the collector received ${c.batches} batches, ${n.failed} failed POSTs`);
want(st.arms >= 1 && st.context > 0 && st.blackbox > 0, `crash context armed ${st.arms} times, ${st.context} bytes, black box ${st.blackbox} bytes`);
await shot('game');

// 4. crash
const crashAnswer = await js(`(() => { try { return String(window.game.console('crash')); } catch (e) { return 'refused: ' + e; } })()`);
for (let i = 0; i < 20; i++) { if (await js('window.shell.error')) break; await sleep(100); await js('new Promise((r) => requestAnimationFrame(r))'); }
const err = await js('window.shell.error');
console.log('crash: console answered', JSON.stringify(crashAnswer), 'page error', JSON.stringify(err));
want(/RuntimeError|memory access out of bounds|unreachable/.test(err ?? ''), `the console's crash trapped: ${err}`);
await sleep(1500); // crash.capture writes saves/crash/pending in the origin-private file system
const crashFile = await js(`(async () => { try { let d = await navigator.storage.getDirectory(); for (const p of ['saves', 'crash']) d = await d.getDirectoryHandle(p);
  const f = await (await d.getFileHandle('pending')).getFile(); return f.size; } catch (e) { return -1; } })()`);
want(crashFile > 100, `the report was written to saves/crash/pending: ${crashFile} bytes`);

// 5. next launch: sent
const before = await count();
await reload('launch 3');
for (let i = 0; i < 60; i++) await js(GRAB);
await sleep(1500);
st = await info();
c = await count();
console.log('launch 3:', JSON.stringify(st), JSON.stringify(c));
want(!st.consentOpen && st.state === 1 && st.installId === installId, 'reload: no question, same install id');
want(st.upload === 3 && st.uploadBytes === crashFile, `the report was sent on launch (upload ${st.upload}, ${st.uploadBytes} bytes)`);
want(c.reports === before.reports + 1, `the collector received the report (${c.reports})`);
const slot = await js(`(async () => { try { let d = await navigator.storage.getDirectory(); for (const p of ['saves', 'crash']) d = await d.getDirectoryHandle(p);
  const f = await (await d.getFileHandle('pending')).getFile(); return f.size; } catch (e) { return -1; } })()`);
want(slot === 0, `the slot was emptied after sending (${slot} bytes)`);

// 6. withdraw
await key('KeyO');
st = await info();
want(st.consentOpen, 'O opens the screen again');
await shot('consent_sending');
await key('Enter'); // the focus starts on "Don't send" while sending
for (let i = 0; i < 10; i++) await js(GRAB);
st = await info();
want(st.state === 2 && st.pending === 0 && /^0+$/.test(st.installId) && st.context === 0, `Enter on "Don't send": withdrawn, ${st.pending} pending, id zeroed, context ${st.context}`);
const afterWithdraw = await count();
await key('KeyR'); for (let i = 0; i < 120; i++) await js(GRAB);
await sleep(1500);
const later = await count();
want(later.total === afterWithdraw.total, `nothing sent after withdrawing (${later.total - afterWithdraw.total} new)`);

// 7. reload after withdrawing, and a crash then
await reload('launch 4');
for (let i = 0; i < 40; i++) await js(GRAB);
st = await info();
want(!st.consentOpen && st.state === 2, 'reload after withdrawing: no question, not sending');
await js(`(() => { try { window.game.console('crash'); } catch (e) {} })()`);
for (let i = 0; i < 20; i++) { if (await js('window.shell.error')) break; await sleep(100); }
await sleep(1500);
const crash2 = await js(`(async () => { try { let d = await navigator.storage.getDirectory(); for (const p of ['saves', 'crash']) d = await d.getDirectoryHandle(p);
  const f = await (await d.getFileHandle('pending')).getFile(); return f.size; } catch (e) { return -1; } })()`);
want(crash2 <= 0, `a crash without consent writes no report (${crash2} bytes)`);
const end = await count();
want(end.total === later.total, 'and nothing more reached the collector');

console.log(problems.length ? 'telemetry_shot: FAIL\n  ' + problems.join('\n  ') : 'telemetry_shot: PASS');
done(problems.length ? 1 : 0);
