// Repeats telemetry_shot.mjs step 3 (#147): a click on the consent screen's "Send" with the down and the up inside one
// frame, many times, in headless Chrome on SwiftShader WebGPU with ?offscreen (where a frame draws only when a capture
// is asked for). Each round: withdraw (state 2), open the screen, wait a random 0..waitMs, send cursor + down + up at
// the centre of the button, let `frames` capture round trips go by, read the state; 1 = the click opted in.
//   node scripts/consent_tap_probe.mjs <chrome> <base-url> <rounds> [waitMs=40] [frames=10] [afterMs=0]
// afterMs: a random 0..afterMs pause between the click and the next capture (a slow runner's gap), frames run undrawn.
// <base-url> serves build/web and /collect (scripts/telemetry_web.py --tap-rounds N runs it). Prints one JSON line:
// {"rounds", "missed", "missRate", "misses": [round, waited ms, gap ms, state]...}; exit 1 if any round missed.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, base, roundsArg, waitArg = '40', framesArg = '10', afterArg = '0'] = process.argv.slice(2);
const rounds = Number(roundsArg), waitMs = Number(waitArg), frames = Number(framesArg), afterMs = Number(afterArg);
const profile = mkdtempSync(join(tmpdir(), 'consent-tap-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader',
  '--window-size=900,600', '--remote-debugging-port=0', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.log('consent_tap_probe: timed out'); done(2); }, (120 + rounds * 10) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const url = `${base}/index.html?offscreen&collector=${encodeURIComponent(base + '/collect')}`;
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map();
ws.addEventListener('message', (e) => { const m = JSON.parse(e.data); if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); } });
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const js = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
await send('Runtime.enable');
await send('Page.navigate', { url });
await sleep(1000);
const INFO = `(() => { const s = window.shell, x = s.x, n = x.app_telemetry_info(s.app);
  return JSON.parse(new TextDecoder().decode(s.rt.bytes(x.app_text_ptr(s.app), n).slice())); })()`;
// as telemetry_shot.mjs: ask for a capture, wait until it is read back, release it
const GRAB = `(async () => {
  const s = window.shell, x = s.x, app = s.app;
  x.app_request_capture(app);
  for (let i = 0; i < 600; i++) { await new Promise((r) => requestAnimationFrame(r)); if (x.app_capture_ptr(app) !== 0n) break; }
  if (x.app_capture_ptr(app) !== 0n) x.app_capture_release(app);
})()`;
for (let i = 0; i < 240; i++) { if ((await js('window.shell && window.shell.frames')) > 10) break; await sleep(250); }
for (let i = 0; i < 30; i++) await js(GRAB);

const misses = [];
for (let r = 0; r < rounds; r++) {
  await js('window.shell.x.app_telemetry(window.shell.app, 0)'); // withdraw: state 2, screen closed
  await js('window.shell.x.app_telemetry(window.shell.app, 2)'); // open it again
  for (let i = 0; i < 2; i++) await js(GRAB);
  const st = await js(INFO);
  const [sx, sy, sw, sh] = st.consentSend;
  const waited = Math.floor(Math.random() * (waitMs + 1));
  await sleep(waited);
  await js(`(() => { const s = window.shell, x = s.x, cx = ${sx + sw / 2}, cy = ${sy + sh / 2};
    x.app_input(s.app, 3, 0, 0, 0, cx, cy); x.app_input(s.app, 2, 0, 1, 0, cx, cy); x.app_input(s.app, 2, 0, 0, 0, cx, cy); })()`);
  const gap = Math.floor(Math.random() * (afterMs + 1));
  if (gap) await sleep(gap); // frames go by undrawn before the next capture asks for a drawn one
  for (let i = 0; i < frames; i++) await js(GRAB);
  const after = await js(INFO);
  if (after.state !== 1 || after.consentOpen) misses.push([r, waited, gap, after.state]);
}
const out = { rounds, missed: misses.length, missRate: misses.length / rounds, misses: misses.slice(0, 50) };
console.log(JSON.stringify(out));
done(misses.length ? 1 : 0);
