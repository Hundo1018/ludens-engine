// The page's side of player-made mods (docs/mods.md, issue #148): it loads them, runs them after every frame for the fixed
// ticks that frame ran (app_mods_poll), hands their command lines to the game (app_mods_command, in release builds too) and
// their variables to the module, which keeps them in the save (app_mods_put).
//
//   const mods = createPageMods({ rt, app, sendAsset });
//   await mods.fetchAll("./mods/");        // mods/index.txt: one folder name per line, each with a mod.json
//   await mods.add(manifest, wasm, read);  // one mod; read(path) gives an asset's bytes. {mod} or {error}
//   mods.afterFrame();                     // after every app_frame / app_step; costs one comparison without mods
//
// A mod that cannot be loaded, or that fails later, is listed in `reports` and on the developer console; the game and the
// other mods go on.
import { ModRuntime, loadMod } from "./mod_host.mjs";

const MAX_ASSET_BYTES = 32 << 20; // of all of one mod's assets
const MAX_REFUSALS = 64; // command lines the game refused, kept in `refusals`

export function createPageMods({ rt, app, sendAsset, warn = console.warn, now = () => performance.now() }) {
  const reports = [], refusals = [];
  const runtime = new ModRuntime({ onReport: (r) => report(r.mod, `${r.call} at tick ${r.tick}: ${r.error}; the mod is off`) });
  let epoch = null, lastMs = 0;
  const report = (mod, error) => { reports.push({ mod, error }); warn(`[mod ${mod}] ${error}`); };
  const text = (n) => rt.str(rt.call("app_text_ptr", app), n);
  const poll = () => JSON.parse(text(rt.call("app_mods_poll", app)));
  const put = () => {
    const bytes = runtime.snapshot(), ptr = rt.alloc(Math.max(bytes.length, 1));
    try {
      rt.bytes(ptr, bytes.length).set(bytes);
      if (rt.call("app_mods_put", app, ptr, BigInt(bytes.length)) !== 0) report("*", text(rt.call("app_text_len", app)));
    } finally { rt.free(ptr); }
    runtime.changed = false;
  };
  const command = ({ mod, line }) => {
    const [ptr, len] = rt.str_in(line);
    try {
      if (rt.call("app_mods_command", app, ptr, len) === 0) return;
      const reason = text(rt.call("app_text_len", app));
      if (refusals.length >= MAX_REFUSALS) return;
      if (!refusals.some((r) => r.mod === mod && r.reason === reason)) warn(`[mod ${mod}] ${JSON.stringify(line)} refused: ${reason}`);
      refusals.push({ mod, line, reason });
    } finally { rt.free(ptr); }
  };
  // a save was loaded, or the game started over
  const follow = (e) => {
    epoch = e;
    const n = rt.call("app_mods_state", app);
    try {
      if (n > 0) runtime.restore(new TextEncoder().encode(text(n)));
      else runtime.reset();
    } catch (err) {
      runtime.reset();
      report("*", `the save's mod variables do not read: ${err.message ?? err}`);
    }
  };

  const self = {
    runtime, reports, refusals,
    /** Milliseconds the mods took after the last frame. */
    lastMs: () => lastMs,

    async add(manifest, wasm, read = null) {
      const name = manifest?.name ?? "?";
      if (runtime.mods.some((m) => m.manifest.name === name)) { const error = "a mod of this name is loaded already"; report(name, error); return { error }; }
      const loaded = loadMod(manifest, wasm);
      if (loaded.error) { report(name, loaded.error); return loaded; }
      // all of its assets before any of its code runs; a mod that misses one is not half loaded
      const files = [];
      try {
        let total = 0;
        for (const path of manifest.assets ?? []) {
          if (!read) throw new Error(`asset ${path}: no files were given`);
          const data = await read(path);
          total += data.length;
          if (total > MAX_ASSET_BYTES) throw new Error(`more than ${MAX_ASSET_BYTES} bytes of assets`);
          files.push([path, data]);
        }
      } catch (e) {
        const error = String(e.message ?? e);
        report(name, error);
        return { error };
      }
      for (const [path, data] of files) {
        try { sendAsset(`${name}/${path}`, data); } catch (e) { report(name, `asset ${path}: ${e.message ?? e}`); }
      }
      if (runtime.mods.length === 0) { rt.call("app_mods_on", app); epoch = poll().epoch; }
      const mod = runtime.add(loaded.mod);
      put();
      return { mod };
    },

    async fetchAll(base) {
      const get = async (url) => {
        const r = await fetch(url);
        if (!r.ok) throw new Error(`${url}: HTTP ${r.status}`);
        return new Uint8Array(await r.arrayBuffer());
      };
      const index = await fetch(base + "index.txt").catch(() => null);
      if (!index?.ok) return self; // no mods
      for (const dir of (await index.text()).split("\n").map((l) => l.trim()).filter(Boolean)) {
        try {
          if (!/^[a-z0-9_-]+$/i.test(dir)) throw new Error("not a folder name");
          const manifest = JSON.parse(new TextDecoder().decode(await get(`${base}${dir}/mod.json`)));
          if (!/^[a-z0-9_.-]+$/i.test(manifest.wasm ?? "")) throw new Error("mod.json: wasm is not a file name");
          await self.add(manifest, await get(`${base}${dir}/${manifest.wasm}`), (path) => get(`${base}${dir}/${path}`));
        } catch (e) { report(dir, String(e.message ?? e)); }
      }
      return self;
    },

    afterFrame() {
      if (runtime.mods.length === 0) return;
      const t = now();
      const p = poll();
      if (p.epoch !== epoch) follow(p.epoch);
      const events = p.events.map(([kind, ...values]) => ({ kind, values: values.map(BigInt) }));
      // the events of a frame that ran several ticks belong to its last one
      for (let i = 0; i < p.due; i++) for (const c of runtime.tick(p.tick + i, i === p.due - 1 ? events : [])) command(c);
      if (runtime.changed) put();
      lastMs = now() - t;
    },
  };
  return self;
}
