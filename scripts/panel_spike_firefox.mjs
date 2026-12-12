// The #7 panel measurement in Firefox through geckodriver (W3C WebDriver over HTTP): load a page, wait, then count the
// frames drawn in a window. Firefox has no DevTools Performance metrics over WebDriver, so it gives frames per second
// with the frame rate limit off (`layout.frame_rate` 0: the next frame starts when the last is done).
// usage: node scripts/panel_spike_firefox.mjs <geckodriver> <firefox> <url> <window_ms> [--counts] [--warm ms] [--headed] [--shot out.png]
// Prints one JSON line like scripts/panel_spike.mjs: {"frames","fps"} (+ "boundary", "state" with --counts).
import { spawn } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { GRAB_BODY, png, rgbaOf } from './png_out.mjs';

const args = process.argv.slice(2);
const [gecko, firefox, url, windowS] = args;
const counts = args.includes('--counts');
const headed = args.includes('--headed');
const warm = Number(args[args.indexOf('--warm') + 1] || 5000) || 5000;
const windowMs = Number(windowS || 5000);
const port = 4400 + Math.floor(Math.random() * 500);
const driver = spawn(gecko, ['--port', String(port)], { stdio: 'ignore' });
const base = `http://127.0.0.1:${port}`;
let session = null;
const done = async (code) => {
  if (session) await fetch(`${base}/session/${session}`, { method: 'DELETE' }).catch(() => {});
  try { driver.kill(); } catch {}
  process.exit(code);
};
setTimeout(() => { console.log('panel_spike_firefox: timed out'); done(1); }, 180000);
const call = async (method, path, body) => {
  const r = await fetch(base + path, { method, headers: { 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined });
  return (await r.json()).value;
};
for (let i = 0; i < 100; i++) {
  try { await fetch(base + '/status'); break; } catch { await new Promise((r) => setTimeout(r, 100)); }
}
const s = await call('POST', '/session', { capabilities: { alwaysMatch: { 'moz:firefoxOptions': {
  binary: firefox,
  args: [...(headed ? [] : ['-headless']), '-width', '1280', '-height', '720'],
  prefs: { 'dom.webgpu.enabled': true, 'gfx.webgpu.ignore-blocklist': true, 'layout.frame_rate': 0 },
} } } });
session = s.sessionId;
if (!session) { console.log('panel_spike_firefox: no session', JSON.stringify(s)); await done(1); }
await call('POST', `/session/${session}/window/rect`, { width: 1280, height: 720 });
await call('POST', `/session/${session}/url`, { url });
const run = async (script) => call('POST', `/session/${session}/execute/sync`, { script, args: [] });
await new Promise((r) => setTimeout(r, warm));
const FRAMES = 'return (window.shell && window.shell.app !== undefined) ? window.shell.frames : window.spike.state().frame';
const f0 = await run(FRAMES); const t0 = performance.now();
await new Promise((r) => setTimeout(r, windowMs));
const f1 = await run(FRAMES); const t1 = performance.now();
const out = { browser: 'firefox ' + s.capabilities.browserVersion, frames: f1 - f0, fps: Math.round((f1 - f0) / ((t1 - t0) / 1000) * 10) / 10 };
if (counts) {
  out.boundary = await run('return window.shell ? window.shell.boundary ?? null : null');
  out.state = await run('return window.game ? window.game.state() : (window.spike ? window.spike.state() : null)');
}
const shotAt = args.indexOf('--shot');  // one frame through the shell's capture (use ?offscreen)
if (shotAt >= 0) {
  const r = await call('POST', `/session/${session}/execute/async`, { script: `const done = arguments[arguments.length - 1];
    (async () => { ${GRAB_BODY} })().then(done, (e) => done({ error: String(e) }));`, args: [] });
  if (r && r.b64) writeFileSync(args[shotAt + 1], png(r.w, r.h, rgbaOf(r)));
  else console.error('panel_spike_firefox: the capture never completed', JSON.stringify(r).slice(0, 200));
}
const err = await run('return window.shell ? window.shell.error : ""');
if (err) out.error = err;
console.log(JSON.stringify(out));
await done(err ? 1 : 0);
