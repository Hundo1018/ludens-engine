// Long music read in pieces while it plays (#142), through the real module under node and on the built page in headless Chrome.
// usage: node scripts/music_stream.mjs node <build/app.wasm> <host.mjs> <wgpu-dir> <ma-dir> <pack dir>
//        node scripts/music_stream.mjs web <chrome> <page url>
// Prints one JSON object of runs; scripts/music_stream.py makes the pack, runs it and judges the numbers.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { drive } from "./music_drive.mjs";

const [kind, ...args] = process.argv.slice(2);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const MINUTE = 60 * 48000;
// the sound of each run: both tracks to their end, and loops whose start is in the file's middle
const RUNS = [["long_mp3", -1, 5 * MINUTE], ["long_flac", -1, 5 * MINUTE], ["short_mp3", 48000 * 7 + 11, 2 * MINUTE], ["short_flac", 48000 * 7 + 11, 2 * MINUTE]];

async function underNode([wasm, hostMjs, wgpuDir, maDir, dir]) {
  const { bootApp, folderFetch } = await import("./node_app.mjs");
  const { createPackReader } = await import("../shell/web/stream_host.mjs");
  const index = readFileSync(`${dir}/index.txt`, "utf8").split("\n").filter(Boolean).map((l) => l.split(" "));
  const plain = folderFetch(dir);
  const start = async (whole, fetchFn) => {
    const pack = createPackReader({ base: "", fetch: fetchFn, retries: 1 });
    const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, pack });
    const [cp, cl] = rt.str_in("#canvas"), app = rt.call("app_init", cp, cl, 640, 480);
    if (app === 0n || rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_init failed");
    for (const [name, file, bytes] of index) {
      const label = `${name}.${file.slice(file.lastIndexOf(".") + 1)}`, [np, nl] = rt.str_in(label);
      if (whole) {
        const data = readFileSync(`${dir}/${file}`), p = rt.alloc(data.length);
        rt.put(p, data);
        if (rt.call("app_load_audio", app, np, nl, p, BigInt(data.length)) !== 0) throw new Error("app_load_audio " + label);
        rt.free(p);
      } else {
        if (rt.call("app_list_stream", app, np, nl, BigInt(bytes)) !== 0) throw new Error("app_list_stream " + label);
        pack.add(label, file, Number(bytes));
      }
    }
    const m = { call: (...a) => rt.call(...a), text: (s) => rt.str_in(s), alloc: (n) => rt.alloc(n),
      words: (p, n) => new Uint32Array(rt.mem(), Number(p), n), json: (n) => JSON.parse(rt.str(rt.call("app_text_ptr", app), BigInt(n))) };
    return { m, app, pack, memory: () => rt.mem().byteLength };
  };
  const out = {}, next = () => new Promise((r) => setImmediate(r));
  for (const whole of [true, false])
    for (const [name, loop, frames] of RUNS) {
      const s = await start(whole, plain);
      out[`${whole ? "whole" : "pieces"} ${name}`] = { ...(await drive(s.m, s.app, { name, loop, frames, pause: next })), memory: s.memory(), noRange: s.pack.status.noRange };
    }
  // a server that answers each read after 300 ms, one that knows no ranges, one that stops for a while, a file that goes away
  const late = async (...a) => { await sleep(300); return plain(...a); };
  const noRange = async (file) => plain(file);
  let stall = 0;
  const stalls = async (...a) => { while (stall) await sleep(1); return plain(...a); };
  let gone = false;
  const leaves = async (...a) => (gone ? new Response(null, { status: 404 }) : plain(...a));
  const real = () => sleep(1600 / 48); // at the speed of playback
  for (const [label, fetchFn, name, frames, pause] of [
    ["300 ms server, long_flac", late, "long_flac", MINUTE / 6, real],
    ["no ranges, long_flac", noRange, "long_flac", MINUTE, next],
    ["stalled, long_mp3", stalls, "long_mp3", 2 * MINUTE, (heard) => { stall = heard > MINUTE && heard < 1.5 * MINUTE ? 1 : 0; return next(); }],
    ["gone, long_flac", leaves, "long_flac", MINUTE, (heard) => { gone = heard > MINUTE / 2; return next(); }],
  ]) {
    const s = await start(false, fetchFn);
    const r = await drive(s.m, s.app, { name, loop: -1, frames, pause });
    while (!s.pack.idle()) await sleep(5);
    out[label] = { ...r, noRange: s.pack.status.noRange, hashOfWorld: String(BigInt.asUintN(64, s.m.call("app_game_hash", s.app))) };
  }
  return out;
}

async function inChrome([chrome, url]) {
  const profile = mkdtempSync(join(tmpdir(), "music-stream-"));
  const proc = spawn(chrome, ["--headless=new", "--no-sandbox", "--disable-gpu-sandbox", `--user-data-dir=${profile}`, "--enable-unsafe-webgpu",
    "--enable-unsafe-swiftshader", "--use-webgpu-adapter=swiftshader", "--remote-debugging-port=0", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
  try {
    const port = await new Promise((res) => { let b = ""; proc.stderr.on("data", (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
    const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: "PUT" })).json();
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((r) => ws.addEventListener("open", r));
    let id = 0;
    const pending = new Map();
    const reads = [];
    ws.addEventListener("message", (e) => {
      const m = JSON.parse(e.data);
      if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
      if (m.method === "Network.responseReceived" && /\.(mp3|flac)$/.test(m.params.response.url)) reads.push([m.params.response.url.split("/").pop(), m.params.response.status]);
    });
    const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
    const js = async (expression) => {
      const r = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
      if (r?.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
      return r?.result?.value;
    };
    await send("Runtime.enable"); await send("Page.enable"); await send("Network.enable");
    // the page draws by itself until it is told to hold; then `drive` calls the frames
    await send("Page.addScriptToEvaluateOnNewDocument", { source: `{ const raf = window.requestAnimationFrame.bind(window);
      window.requestAnimationFrame = (f) => window.__hold ? 0 : raf((t) => { if (!window.__hold) f(t); }); }` });
    const out = {};
    for (const [name, loop, frames] of RUNS) {
      await send("Page.navigate", { url: "about:blank" });
      await send("Page.navigate", { url: `${url}/?offscreen&seed=0` });
      for (let i = 0; i < 300; i++) { await sleep(100); if (await js("Boolean(window.shell && (window.shell.error || window.shell.started))").catch(() => false)) break; }
      const err = await js("window.shell.error ?? null");
      if (err) throw new Error("page error: " + err);
      const atStart = reads.length;
      out[`web ${name}`] = JSON.parse(await js(`(async () => {
        const { x, rt, app } = shell;
        window.__hold = true;
        const m = { call: (n, ...a) => x[n](...a), text: (s) => rt.str_in(s), alloc: (n) => rt.alloc(n),
          words: (p, n) => new Uint32Array(rt.mem(), Number(p), n), json: (n) => JSON.parse(rt.str(x.app_text_ptr(app), BigInt(n))) };
        const channel = new MessageChannel(); // a pause that lets answers in, without setTimeout's 4 ms
        const pause = () => new Promise((r) => { channel.port1.onmessage = r; channel.port2.postMessage(0); });
        const r = await (${drive})(m, app, { name: ${JSON.stringify(name)}, loop: ${loop}, frames: ${frames}, pause });
        return JSON.stringify({ ...r, memory: rt.mem().byteLength });
      })()`));
      out[`web ${name}`].atStart = reads.slice(0, atStart).length;
      out[`web ${name}`].reads = reads.splice(0).slice(atStart);
    }
    return out;
  } finally {
    proc.kill();
    await sleep(300);
    rmSync(profile, { recursive: true, force: true });
  }
}

console.log("MUSIC " + JSON.stringify(await (kind === "web" ? inChrome : underNode)(args)));
