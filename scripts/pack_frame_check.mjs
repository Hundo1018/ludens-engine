// A drawn frame of the packed game in headless Chrome (SwiftShader WebGPU), with and without its pack (#12): the game is
// stepped and drawn through window.game (?manual&offscreen), the frame read back with app_request_capture, and its RGBA
// hashed. Prints one JSON line: per run {packed, meshSceneHash, hash (world), sha256 (frame), colours}, and the pixels
// that differ between the run with the pack and the one without (`?nopack`), with their bounding box.
// usage: node scripts/pack_frame_check.mjs <chrome> <url> <frames> [out-prefix]   (scripts/target_parity.py runs it)
// With out-prefix, writes <out-prefix>_pack.png and _nopack.png.
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { deflateSync } from "node:zlib";

const [chrome, url, framesArg = "120", prefix = ""] = process.argv.slice(2);
const FRAMES = Number(framesArg);

function png(w, h, rgba) {
  const crcT = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcT[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (t, d) => { const b = Buffer.alloc(12 + d.length); b.writeUInt32BE(d.length, 0); b.write(t, 4); d.copy(b, 8); b.writeUInt32BE(crc(b.subarray(4, 8 + d.length)), 8 + d.length); return b; };
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) { raw[y * (w * 4 + 1)] = 0; Buffer.from(rgba.buffer, rgba.byteOffset + y * w * 4, w * 4).copy(raw, y * (w * 4 + 1) + 1); }
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", ihdr), chunk("IDAT", deflateSync(raw)), chunk("IEND", Buffer.alloc(0))]);
}

// Step and draw FRAMES frames, ask for a capture, then draw one frame at a time until its read-back lands.
const RUN = (frames) => `(async () => {
  const g = window.game, s = window.shell, x = s.x, app = s.app;
  g.step(${frames}, false);  // the simulation, undrawn: drawn frames back to back abort the shell's buffer maps
  g.step(1, true);
  await new Promise((r) => setTimeout(r, 30));
  x.app_request_capture(app);
  let n = 0;
  // the read-back maps between frames: one frame, then 30 ms for the map, as scripts/editor_web_check.mjs does (frames
  // back to back abort the map). The frames it took are reported (extraFrames).
  for (; n < 400 && x.app_capture_ptr(app) === 0n; n++) { g.step(1, true); await new Promise((r) => setTimeout(r, 30)); }
  const p = x.app_capture_ptr(app); if (p === 0n) return { error: "capture never completed" };
  const canvas = document.querySelector("canvas"), w = canvas.width, h = canvas.height, pitch = x.app_capture_pitch(app);
  const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);
  let bin = ""; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
  return { w, h, pitch, extra: n, packed: s.packed, meshSceneHash: s.meshSceneHash(), hash: g.hash(), b64: btoa(bin) };
})()`;

async function run(pageUrl) {
  const profile = mkdtempSync(join(tmpdir(), "pack-frame-"));
  const proc = spawn(chrome, ["--headless=new", "--no-sandbox", "--disable-gpu-sandbox", `--user-data-dir=${profile}`,
    "--enable-unsafe-webgpu", "--enable-unsafe-swiftshader", "--use-webgpu-adapter=swiftshader", "--window-size=960,600",
    "--remote-debugging-port=0", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
  try {
    const port = await new Promise((res) => { let b = ""; proc.stderr.on("data", (d) => { b += d; const m = b.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//); if (m) res(m[1]); }); });
    const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${pageUrl.replaceAll('&', '%26')}`, { method: "PUT" })).json();
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((r) => ws.addEventListener("open", r));
    let id = 0;
    const pending = new Map();
    const consoleLines = [];
    ws.addEventListener("message", (e) => {
      const m = JSON.parse(e.data);
      if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result); pending.delete(m.id); }
      if (m.method === "Runtime.consoleAPICalled") consoleLines.push(m.params.args.map((a) => a.value ?? a.description).join(" "));
    });
    const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
    await send("Runtime.enable");
    const js = async (expression) => (await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true }))?.result?.value;
    for (let i = 0; i < 240; i++) { if (await js("!!(window.game && window.shell && window.shell.meshSceneHash)")) break; await new Promise((r) => setTimeout(r, 250)); }
    const raw = await send("Runtime.evaluate", { expression: RUN(FRAMES), awaitPromise: true, returnByValue: true });
    const r = raw?.result?.value;
    if (process.env.PACK_FRAME_DEBUG) console.error(JSON.stringify(raw).slice(0, 1500));
    if (!r || r.error || !r.b64) {
      const why = raw?.exceptionDetails?.exception?.description ?? (r && r.error) ?? "no result (window.game never appeared?)";
      return { error: String(why).split("\n")[0], console: consoleLines.slice(-8) };
    }
    const bytes = Buffer.from(r.b64, "base64");
    const rgba = new Uint8Array(r.w * r.h * 4);
    for (let y = 0; y < r.h; y++) for (let x = 0; x < r.w; x++) {
      const o = y * r.pitch + x * 4, q = (y * r.w + x) * 4;
      rgba[q] = bytes[o]; rgba[q + 1] = bytes[o + 1]; rgba[q + 2] = bytes[o + 2]; rgba[q + 3] = 255; // ?offscreen: RGBA8
    }
    const colours = new Set();
    for (let q = 0; q < rgba.length; q += 4) colours.add((rgba[q] >> 3) << 10 | (rgba[q + 1] >> 3) << 5 | rgba[q + 2] >> 3);
    return { w: r.w, h: r.h, extraFrames: r.extra, packed: r.packed, meshSceneHash: r.meshSceneHash, hash: r.hash,
             sha256: createHash("sha256").update(rgba).digest("hex"), colours: colours.size, rgba };
  } finally {
    proc.kill();
    try { rmSync(profile, { recursive: true, force: true }); } catch { /* the browser may still hold it */ }
  }
}

const sep = url.includes("?") ? "&" : "?";
const pack = await run(url);
const again = await run(url);
const nopack = await run(url + sep + "nopack");
const out = { frames: FRAMES };
for (const [k, r] of Object.entries({ pack, again, nopack })) {
  const { rgba, ...rest } = r;
  out[k] = rest;
}
if (pack.rgba && nopack.rgba && pack.rgba.length === nopack.rgba.length) {
  let n = 0, x0 = 1e9, y0 = 1e9, x1 = -1, y1 = -1;
  for (let i = 0; i < pack.rgba.length; i += 4) {
    if (pack.rgba[i] !== nopack.rgba[i] || pack.rgba[i + 1] !== nopack.rgba[i + 1] || pack.rgba[i + 2] !== nopack.rgba[i + 2]) {
      n++;
      const p = i / 4, x = p % pack.w, y = Math.floor(p / pack.w);
      x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y);
    }
  }
  out.differing = { pixels: n, of: pack.w * pack.h, box: n ? [x0, y0, x1, y1] : null };
  if (prefix) {
    writeFileSync(`${prefix}_pack.png`, png(pack.w, pack.h, pack.rgba));
    writeFileSync(`${prefix}_nopack.png`, png(nopack.w, nopack.h, nopack.rgba));
  }
}
console.log(JSON.stringify(out));
process.exitCode = 0;
