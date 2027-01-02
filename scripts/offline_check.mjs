// The offline web build in headless Chromium (ludens-engine #204), driven by scripts/offline_check.py.
//   node scripts/offline_check.mjs <chrome> <control-port> <site-port>
// The Python side starts and stops the static server on <site-port> when this script asks on the control port
// (GET /serve/1, /serve/2 serve build 1 or 2; /stop takes the server down, so every request fails as it does offline).
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [chrome, control, site] = process.argv.slice(2);
const ctl = (what) => fetch(`http://127.0.0.1:${control}/${what}`).then((r) => r.text());
const URL_ = `http://127.0.0.1:${site}/index.html`;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };

// Chrome over the DevTools protocol, as scripts/game_screenshot.mjs drives it; one profile, so the worker and storage stay.
const profile = mkdtempSync(join(tmpdir(), "ludens-offline-"));
const proc = spawn(chrome, ["--headless=new", "--no-sandbox", "--disable-gpu-sandbox", `--user-data-dir=${profile}`,
  "--enable-unsafe-webgpu", "--enable-unsafe-swiftshader", "--use-webgpu-adapter=swiftshader",
  "--remote-debugging-port=0", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
const port = await new Promise((res) => { let b = ""; proc.stderr.on("data", (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: "PUT" })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener("open", r));
let id = 0; const pending = new Map(); let loaded = null;
ws.addEventListener("message", (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
  if (m.method === "Page.loadEventFired" && loaded) { loaded(); loaded = null; }
  if (m.method === "Runtime.exceptionThrown") console.log("page error:", (m.params.exceptionDetails.exception?.description || "").split("\n")[0]);
});
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
await send("Page.enable"); await send("Runtime.enable");
const page = {
  evaluate: async (fn) => {
    const m = await send("Runtime.evaluate", { expression: `(${fn.toString()})()`, awaitPromise: true, returnByValue: true });
    if (m.result?.exceptionDetails) throw new Error(m.result.exceptionDetails.exception?.description || "evaluate failed");
    return m.result?.result?.value;
  },
  goto: async (url) => {
    const done = new Promise((r, j) => { loaded = r; setTimeout(() => j(new Error("load timeout")), 30000); });
    const m = await send("Page.navigate", { url });
    if (m.result?.errorText) throw new Error(m.result.errorText);
    await done;
  },
};
const frames = async () => {
  for (let i = 0; i < 160; i++) {
    const f = await page.evaluate(() => (window.shell && window.shell.frames) || 0).catch(() => 0);
    if (f > 10) return f;
    await sleep(250);
  }
  return 0;
};
const caches_ = () => page.evaluate(() => caches.keys());
const load = async () => { try { await page.goto(URL_); return true; } catch (e) { console.log("load:", String(e).split("\n")[0]); return false; } };

try {
  await ctl("serve/1");
  check(await load(), "build 1 loads from the server");
  await page.evaluate(() => navigator.serviceWorker.ready);
  for (let i = 0; i < 40 && !(await page.evaluate(() => !!navigator.serviceWorker.controller)); i++) await sleep(250);
  const v1 = await caches_();
  check(v1.length === 1 && v1[0].startsWith("ludens-"), `the worker controls the page and cached the build: ${JSON.stringify(v1)}`);
  check((await frames()) > 10, "the game runs");
  const rb = await page.evaluate(() => window.game.rebind("jump key:KeyJ"));
  check(rb && rb.ok, "jump rebound to J (written to the profile in origin storage)");
  await sleep(500);

  await ctl("stop");
  check(await load(), "with the server down the page reloads");
  check((await frames()) > 10, "and the game runs from the cache");
  const prompt = await page.evaluate(() => window.game.prompt("jump", "keyboard"));
  check(prompt === "J", `the profile is read back offline: jump shows ${JSON.stringify(prompt)}`);
  const part = await page.evaluate(async () => { // music is read in byte ranges while it plays (#142)
    const whole = new Uint8Array(await (await fetch("./app.wasm")).arrayBuffer()), n = whole.length, out = [];
    for (const [from, to] of [[0, 9], [65536, 131071], [n - 5, n - 1], [n - 5, n + 99]]) {
      const res = await fetch("./app.wasm", { headers: { Range: `bytes=${from}-${to}` } }), got = new Uint8Array(await res.arrayBuffer());
      const last = Math.min(to, n - 1);
      out.push(res.status === 206 && res.headers.get("Content-Range") === `bytes ${from}-${last}/${n}` && got.length === last - from + 1 && got.every((b, i) => b === whole[from + i]));
    }
    return out;
  });
  check(part.length === 4 && part.every(Boolean), `offline, byte ranges of a cached file are its bytes: ${JSON.stringify(part)}`);

  await ctl("serve/2");
  await load();
  let v2 = [];
  // The new worker activates (and deletes the old cache) once the old one has no fetch in flight: on a slow runner the
  // running game can keep one open, so every 5 s ask for an update and load the page again, which ends the old page's
  // requests. Up to 60 s.
  for (let i = 0; i < 240; i++) {
    v2 = await caches_();
    if (v2.length === 1 && v2[0] !== v1[0]) break;
    if (i % 20 === 19) {
      await page.evaluate(() => navigator.serviceWorker.getRegistration().then((r) => r && r.update()));
      await load();
    }
    await sleep(250);
  }
  check(v2.length === 1 && v2[0] !== v1[0], `build 2 replaced the cache on the next load: ${JSON.stringify(v1)} -> ${JSON.stringify(v2)}`);
  await ctl("stop");
  check(await load(), "server down again: the page reloads");
  const id = await page.evaluate(() => fetch("./build-id.txt").then((r) => r.text()).catch(() => "unreachable"));
  check(id.trim() === "2", `offline it is build 2 (build-id.txt says ${JSON.stringify(id.trim())})`);
  check((await frames()) > 10, "and the game runs");
} finally {
  ws.close();
  proc.kill();
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}
console.log(`offline_check: ${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
