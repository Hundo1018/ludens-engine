// scripts/hook_web.mjs for Firefox: open the built page in headless Firefox through geckodriver (W3C WebDriver over HTTP),
// wait for window.game, evaluate a JS expression (a promise is awaited) in it and print the result as JSON (#15).
// usage: node scripts/hook_firefox.mjs <geckodriver> <url> <expression-file> [timeout_s]
// FIREFOX names the browser binary when it is not the one geckodriver finds on PATH.
import { spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';

const [gecko, url, exprFile, timeoutS = '120'] = process.argv.slice(2);
// 4900..5049: undici refuses to fetch 5060 and 5061 ("bad port"), so the range stops below them.
const port = 4900 + Math.floor(Math.random() * 150);
const driver = spawn(gecko, ['--port', String(port)], { stdio: 'ignore' });
const base = `http://127.0.0.1:${port}`;
let session = null;
const done = async (code) => {
  if (session) await fetch(`${base}/session/${session}`, { method: 'DELETE' }).catch(() => {});
  try { driver.kill(); } catch {}
  process.exit(code);
};
setTimeout(() => { console.error('hook_firefox: timed out'); done(1); }, Number(timeoutS) * 1000);
const call = async (method, path, body) => {
  const r = await fetch(base + path, { method, headers: { 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined });
  return (await r.json()).value;
};
for (let i = 0; i < 100; i++) {
  try { await fetch(base + '/status'); break; } catch { await new Promise((r) => setTimeout(r, 100)); }
}
const opts = { args: ['-headless'], prefs: { 'dom.webgpu.enabled': true, 'gfx.webgpu.ignore-blocklist': true } };
if (process.env.FIREFOX) opts.binary = process.env.FIREFOX;
const s = await call('POST', '/session', { capabilities: { alwaysMatch: { 'moz:firefoxOptions': opts, timeouts: { script: Number(timeoutS) * 1000 } } } });
session = s?.sessionId;
if (!session) { console.error('hook_firefox: no session', JSON.stringify(s)); await done(1); }
console.error('firefox', s.capabilities.browserVersion);
await call('POST', `/session/${session}/url`, { url });
const sync = (script) => call('POST', `/session/${session}/execute/sync`, { script, args: [] });
for (let i = 0; i < 600 && !(await sync('return Boolean(window.game) || Boolean(window.shell && window.shell.error)')); i++) {
  await new Promise((r) => setTimeout(r, 100));
}
const err = await sync('return window.shell ? window.shell.error ?? null : null');
if (err) { console.error('hook_firefox: page error:', err); await done(1); }
const expr = readFileSync(exprFile, 'utf8');
const r = await call('POST', `/session/${session}/execute/async`, {
  script: `const cb = arguments[arguments.length - 1]; Promise.resolve(${expr}).then((v) => cb({ ok: v }), (e) => cb({ error: String(e) }));`,
  args: [],
});
if (!r || r.error !== undefined && !('ok' in r)) { console.error('hook_firefox:', JSON.stringify(r)); await done(1); }
console.log(JSON.stringify(r.ok));
await done(0);
