// A really hidden tab in headless Chrome (ludens-engine #126): the page is opened in one tab, a second tab is brought to the
// front (CDP Target.activateTarget), so the first gets `visibilitychange` and document.hidden, then it is brought back.
// Prints one JSON line with what the page's game did; scripts/hidden_web_check.py judges it.
// usage: node scripts/hidden_web.mjs <chrome> <url> [timeout_s]
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, url, timeoutS = '120'] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), 'hidden-web-'));
const proc = spawn(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu-sandbox', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--use-webgpu-adapter=swiftshader', '--remote-debugging-port=0', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'] });
const done = (c) => { proc.kill(); try { rmSync(profile, { recursive: true, force: true }); } catch {} process.exit(c); };
setTimeout(() => { console.error('hidden_web: timed out'); done(1); }, Number(timeoutS) * 1000);
const port = await new Promise((res) => { let b = ''; proc.stderr.on('data', (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const ver = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
const ws = new WebSocket(ver.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map();
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') console.error('page exception:', m.params.exceptionDetails.exception?.description);
});
const send = (method, params = {}, sessionId) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params, sessionId })); });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const page = (await send('Target.createTarget', { url })).result.targetId;
const session = (await send('Target.attachToTarget', { targetId: page, flatten: true })).result.sessionId;
await send('Runtime.enable', {}, session);
const js = async (expression) => {
  const r = (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, session)).result;
  if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  return r?.result?.value;
};
for (let i = 0; i < 600 && !(await js('Boolean(window.game) || Boolean(window.shell && window.shell.error)')); i++) await sleep(100);
const err = await js('window.shell && window.shell.error');
if (err) { console.error('hidden_web: page error:', err); done(1); }
let other = null;
const hide = async () => {
  if (!other) other = (await send('Target.createTarget', { url: 'about:blank' })).result.targetId;
  await send('Target.activateTarget', { targetId: other });
};
const show = async () => { await send('Target.activateTarget', { targetId: page }); };
const waitVis = async (want) => { for (let i = 0; i < 100; i++) { if ((await js('document.visibilityState')) === want) return true; await sleep(20); } return false; };

// every animation frame's tick, and a P press when the tab comes back (the demo pauses itself on suspend: on_suspend)
await js(`(() => {
  window.__t = []; window.__at = []; window.__vis = [];
  document.addEventListener('visibilitychange', () => { __vis.push([document.visibilityState, __t.length]); if (!document.hidden) window.game.press('KeyP'); });
  (function f(now) { __t.push(window.game.state().tick); __at.push(now); requestAnimationFrame(f); })(performance.now());
  return 0;
})()`);
await sleep(1000);
const out = { url };
out.before = await js('({ tick: game.state().tick, frames: __t.length })');
await hide();
out.hidden = await waitVis('hidden');
await sleep(3000);
out.whileHidden = await js(`(() => {
  const a = { tick: game.state().tick, play: game.playMs(), frames: __t.length };
  game.step(30, false); // frames that still come while hidden (automation, an attached session): the loop runs none
  const b = { tick: game.state().tick, play: game.playMs() };
  return { a, b };
})()`);
const showAt = await js('__t.length');
await show();
out.shown = await waitVis('visible');
await sleep(1500);
out.after = await js(`__t.slice(${showAt}, ${showAt} + 90)`);
out.afterAt = await js(`__at.slice(${showAt}, ${showAt} + 90)`);
// five quick hide / show cycles, then a second of play
const cycleAt = await js('__t.length');
for (let i = 0; i < 5; i++) { await hide(); await waitVis('hidden'); await sleep(50); await show(); await waitVis('visible'); await sleep(50); }
await sleep(1500);
[out.cycles, out.cyclesAt] = await js(`[__t.slice(${cycleAt}), __at.slice(${cycleAt})]`);
out.vis = await js('__vis');
out.paused = await js('game.state().paused');
Object.assign(out, { showAt, cycleAt });
console.log(JSON.stringify(out));
done(0);
