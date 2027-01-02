// Drives the real app under node (no WebGPU: the game steps before the GPU check) with keyboard events, then prints
// the game's numbers and whether the sound effects came out. usage: node game_node.mjs app.wasm host.mjs wgpu-dir ma-dir [stats-frames]
// With stats-frames (scripts/frame_budget.py), that many more frames run after the scripted ones and the JSON also
// carries app_frame_stats: per segment [avg, p50, p95, p99, max ns, frames it ran in] (app/frame_stats.mojo).
// LUDENS_ASSETS=<dir with index.txt> (a `ludens pack` output's assets/) hands the packed assets over before the frames, as
// shell/web/app.ts and shell/native/w2c_host.c load_pack do, and the JSON carries `packed` and `meshSceneHash` (#12).

const [wasm, hostMjs, wgpuDir, maDir, statsFrames] = process.argv.slice(2);
const { bootApp } = await import(new URL("./node_app.mjs", import.meta.url));
// long music is read in pieces while it plays (#142), by the page's own reader with a fetch that reads the folder
const { createPackReader } = await import(new URL("../shell/web/stream_host.mjs", import.meta.url));
const { folderFetch } = await import(new URL("./node_app.mjs", import.meta.url));
const later = process.env.LUDENS_ASSETS ? createPackReader({ base: "", fetch: folderFetch(process.env.LUDENS_ASSETS) }) : null;
const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, pack: later });

const [ptr, len] = rt.str_in("#canvas");
const app = rt.call("app_init", ptr, len, 640, 480);
if (app === 0n) throw new Error("app_init returned 0");
if (rt.call("app_game_hash", app) !== 0n) throw new Error("a game before app_set_mode");
if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
let packed = null;
if (process.env.LUDENS_ASSETS) {
  const { existsSync, readFileSync } = await import("node:fs");
  const dir = process.env.LUDENS_ASSETS;
  if (existsSync(`${dir}/index.txt`)) {
    packed = { meshes: 0, sounds: 0, assets: 0, skipped: 0, failed: 0 };
    const put = (b) => { const p = rt.alloc(Math.max(1, b.length)); rt.put(p, b); return p; };
    for (const line of readFileSync(`${dir}/index.txt`, "utf8").split("\n").filter(Boolean)) {
      const [name, file, bytes] = line.split(" ");
      const kind = file.slice(file.lastIndexOf(".") + 1);
      const mesh = kind === "lmesh", sound = kind === "lsound" || kind === "mp3" || kind === "flac";
      const label = new TextEncoder().encode(mesh ? name : `${name}.${kind}`), np = put(label);
      if (!mesh && !sound && rt.call("app_wants_asset", app, np, BigInt(label.length)) !== 1) { packed.skipped++; continue; }
      if (kind === "mp3" || kind === "flac") {
        const how = rt.call("app_list_stream", app, np, BigInt(label.length), BigInt(bytes));
        if (how === 0) { later.add(`${name}.${kind}`, file, Number(bytes)); packed.sounds++; continue; }
        if (how < 0) { packed.failed++; continue; }
      }
      let data = null;
      try { data = new Uint8Array(readFileSync(`${dir}/${file}`)); } catch { /* missing: failed below */ }
      if (!data || data.length !== Number(bytes)) { packed.failed++; continue; }
      const dp = put(data);
      const rc = rt.call(mesh ? "app_load_mesh" : sound ? "app_load_audio" : "app_load_asset", app, np, BigInt(label.length), dp, BigInt(data.length));
      if (mesh ? rc < 0 : rc !== 0) packed.failed++;
      else packed[mesh ? "meshes" : sound ? "sounds" : "assets"]++;
    }
  }
}

const KEY = 1, DOWN = 1, UP = 0;
const key = (k, a) => rt.call("app_input", app, KEY, k, a, 0, 0, 0);
key(68, DOWN); // D
const buf = rt.alloc(4800 * 2 * 4);
let rmsAfterJump = 0;
for (let f = 0; f < 240; f++) {
  if (f === 10) key(32, DOWN); // Space
  rt.call("app_frame", app, 1 / 60);
  if (f === 10) {
    key(32, UP);
    if (rt.call("app_audio_render", app, buf, 4800) !== 0) throw new Error("app_audio_render failed");
    const pcm = rt.f32(buf, 4800 * 2);
    rmsAfterJump = Math.sqrt(pcm.reduce((s, v) => s + v * v, 0) / pcm.length);
  }
}
const g = (n) => rt.call(n, app);
const out = {
  meshHash: BigInt.asUintN(64, rt.call("app_mesh_hash")).toString(),
  hash: BigInt.asUintN(64, g("app_game_hash")).toString(), rmsAfterJump,
};
if (packed) Object.assign(out, { packed, meshSceneHash: BigInt.asUintN(64, g("app_mesh_scene_hash")).toString() });
if (statsFrames) {
  for (let f = 0; f < Number(statsFrames); f++) rt.call("app_frame", app, 1 / 60);
  out.hashAfterStats = BigInt.asUintN(64, g("app_game_hash")).toString(); // shell/native/w2c_host.c prints the same
  const SEGMENTS = 16, FIELDS = 6, COUNTERS = 7, CTR = 3, p = rt.alloc((SEGMENTS * FIELDS + COUNTERS * CTR) * 8);
  out.statsFrames = rt.call("app_frame_stats", app, p);
  const v = new BigUint64Array(rt.mem(), Number(p), SEGMENTS * FIELDS);
  out.stats = Array.from({ length: SEGMENTS }, (_, s) => Array.from(v.subarray(s * FIELDS, s * FIELDS + FIELDS), Number));
}
console.log(JSON.stringify(out));
