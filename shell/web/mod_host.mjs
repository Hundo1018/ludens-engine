// Mods on the web host (docs/mods.md, issue #148): each mod is a wasm32 module in its own WebAssembly instance, with
// its own memory and the browser's bounds checks, never sharing memory with the engine module (core ROADMAP 17.89,
// 17.104: the shipped engine is trusted and unchecked; mods are not).
//
// A mod is two files: `mod.json` and the module it names.
//
//   {"name": "double_jump", "version": "1.2.0", "api": 1, "wasm": "double_jump.wasm", "assets": ["sfx/boing.lsound"]}
//
// The mod API is the import list in MOD_API below, module "ludens", and nothing else: `loadMod` refuses a module that
// imports any other name, or one of these with another signature, or that imports a memory or table instead of
// defining its own. A mod exports `on_tick(tick: i64)`; it may export `on_load()`.
//
// Determinism. The runtime calls every enabled mod once per fixed step, in load order, after the game's step. A mod
// keeps state only in its variables (`get_var` / `set_var`, i64 per key), which the runtime owns: `snapshot()` and
// `restore()` carry them into saves and replays. Each call runs in a fresh instance (linear memory and globals reset
// from the module), so a mod cannot keep state the snapshot misses. What a mod asks of the game goes out as command
// lines (`command`), which the page hands to the game's console seam (`GameMode.run_command`) at the next tick.
//
// Failure. A trap (an out-of-bounds access, unreachable, a stack overflow), a call that runs past `fuel` imports, or one
// that runs past `steps` of its own code (shell/web/mod_meter.mjs puts the count into the module when it is loaded)
// disables that mod, drops everything it did during that call (variables and commands are committed only when the call
// returns), and is reported through `onReport`. The engine and the other mods carry on.

import { STEPS_EXPORT, meterModule } from "./mod_meter.mjs";

export const MOD_API_VERSION = 1;

// name -> [params, results]; the signature each import must have
export const MOD_API = {
  log: [["i32", "i32"], []], // (ptr, len): UTF-8 text to the developer console
  get_var: [["i32"], ["i64"]], // (key) -> value, 0 when unset
  set_var: [["i32", "i64"], []], // (key, value)
  command: [["i32", "i32"], ["i32"]], // (ptr, len) -> 0 queued, -1 refused (too long, or too many this tick)
  event_count: [[], ["i32"]], // events the game raised this tick
  event_kind: [["i32"], ["i32"]], // (i) -> kind
  event_value: [["i32", "i32"], ["i64"]], // (i, j) -> the j-th value, 0 past the end
};

const MAX_COMMAND_BYTES = 256;
const MAX_COMMANDS_PER_TICK = 16;
const MAX_VARS = 4096;
export const DEFAULT_STEPS = 4000000;
const MAX_LOG_BYTES = 1024;
const MAX_LOGS_PER_TICK = 16;
const MAX_WASM_BYTES = 8 << 20;

function checkManifest(m) {
  if (!m || typeof m !== "object") return "mod.json: not an object";
  if (typeof m.name !== "string" || !/^[a-z0-9_]{1,40}$/.test(m.name)) return "mod.json: name must be 1 to 40 of a-z 0-9 _";
  if (typeof m.version !== "string" || !/^\d+\.\d+\.\d+$/.test(m.version)) return "mod.json: version must be MAJOR.MINOR.PATCH";
  if (m.api !== MOD_API_VERSION) return `mod.json: api ${m.api}, this game offers api ${MOD_API_VERSION}`;
  if (typeof m.wasm !== "string" || !m.wasm.endsWith(".wasm")) return "mod.json: wasm must name a .wasm file";
  if (m.assets !== undefined && (!Array.isArray(m.assets) || m.assets.some((a) => typeof a !== "string" || a.includes("..")))) {
    return "mod.json: assets must be a list of relative paths";
  }
  return null;
}

const VALTYPE = { 0x7f: "i32", 0x7e: "i64", 0x7d: "f32", 0x7c: "f64", 0x7b: "v128", 0x70: "funcref", 0x6f: "externref" };
const KIND = ["function", "table", "memory", "global", "tag"];

/** The import section with each function import's signature, read from the binary (the JS API does not give types). */
export function importSignatures(bytes) {
  const b = new Uint8Array(bytes);
  let at = 8;
  const u32 = () => {
    let r = 0, shift = 0, x;
    do { x = b[at++]; r |= (x & 0x7f) << shift; shift += 7; } while (x & 0x80);
    return r >>> 0;
  };
  const name = () => { const n = u32(); const s = new TextDecoder().decode(b.subarray(at, at + n)); at += n; return s; };
  const types = [];
  const out = [];
  while (at < b.length) {
    const id = b[at++];
    const size = u32();
    const end = at + size;
    if (id === 1) {
      for (let n = u32(); n > 0; n--) {
        if (b[at++] !== 0x60) throw new Error("type section: not a function type");
        const params = []; for (let k = u32(); k > 0; k--) params.push(VALTYPE[b[at++]] ?? "?");
        const results = []; for (let k = u32(); k > 0; k--) results.push(VALTYPE[b[at++]] ?? "?");
        types.push([params, results]);
      }
    } else if (id === 2) {
      for (let n = u32(); n > 0; n--) {
        const module = name(), field = name(), kind = KIND[b[at++]] ?? "?";
        const imp = { module, name: field, kind };
        if (kind === "function") [imp.params, imp.results] = types[u32()];
        out.push(imp);
        at = kind === "function" ? at : end; // only function imports are allowed; stop reading at the first other kind
        if (kind !== "function") break;
      }
      return out;
    }
    at = end;
  }
  return out;
}

/** Check a manifest and a module's bytes; returns { mod } or { error }. The import list is checked before anything runs.
 *  `steps`: how much of its own code one call may run, in about bytes of code (shell/web/mod_meter.mjs). */
export function loadMod(manifest, wasmBytes, { steps = DEFAULT_STEPS } = {}) {
  const bad = checkManifest(manifest);
  if (bad) return { error: bad };
  if (wasmBytes.length > MAX_WASM_BYTES) return { error: `${manifest.name}: the module has ${wasmBytes.length} bytes, at most ${MAX_WASM_BYTES} are allowed` };
  let module;
  try {
    module = new WebAssembly.Module(wasmBytes);
  } catch (e) {
    return { error: `${manifest.name}: not a valid wasm module (${e.message})` };
  }
  for (const imp of importSignatures(wasmBytes)) {
    if (imp.module !== "ludens" || imp.kind !== "function" || !(imp.name in MOD_API)) {
      return { error: `${manifest.name}: imports ${imp.module}.${imp.name} (${imp.kind}), which the mod API does not offer` };
    }
    const [p, r] = MOD_API[imp.name];
    if (imp.params.join(",") !== p.join(",") || imp.results.join(",") !== r.join(",")) {
      return { error: `${manifest.name}: imports ludens.${imp.name} as (${imp.params}) -> (${imp.results}), the API has (${p}) -> (${r})` };
    }
  }
  const exports = Object.fromEntries(WebAssembly.Module.exports(module).map((e) => [e.name, e.kind]));
  if (exports.on_tick !== "function") return { error: `${manifest.name}: exports no on_tick function` };
  if (WebAssembly.Module.imports(module).length !== importSignatures(wasmBytes).length) return { error: `${manifest.name}: import section not read whole` };
  if (STEPS_EXPORT in exports) return { error: `${manifest.name}: exports ${STEPS_EXPORT}, a name the host uses` };
  let metered;
  try {
    metered = new WebAssembly.Module(meterModule(wasmBytes, steps));
  } catch (e) {
    return { error: `${manifest.name}: ${e.message}` };
  }
  return { mod: { manifest, module: metered, steps, hasLoad: exports.on_load === "function" } };
}

export class ModRuntime {
  constructor({ onReport = () => {}, fuel = 100000 } = {}) {
    this.mods = []; // { manifest, module, hasLoad, enabled, vars: Map<number, bigint> }
    this.onReport = onReport;
    this.fuel = fuel;
    this.reports = [];
    this.changed = false; // a variable or a mod's state differs since the caller last set this to false
    this.absent = []; // what a save held of mods that are not installed now: kept for the next save
  }

  add(loaded) {
    const m = { ...loaded, enabled: true, vars: new Map() };
    this.mods.push(m);
    this.changed = true;
    if (m.hasLoad) this._call(m, "on_load", [], 0n, []);
    return m;
  }

  /** Every mod as it was when it was added: no variables, enabled, `on_load` run again. */
  reset() {
    this.absent = [];
    this.changed = true;
    for (const m of this.mods) {
      m.enabled = true;
      m.vars = new Map();
      if (m.hasLoad) this._call(m, "on_load", [], 0n, []);
    }
  }

  /** Run every enabled mod for this tick with the game's events ({kind, values: bigint[]}). Returns the command lines. */
  tick(tick, events = []) {
    const out = [];
    for (const m of this.mods) if (m.enabled) this._call(m, "on_tick", [BigInt(tick)], BigInt(tick), events, out);
    return out;
  }

  _call(m, fn, args, tick, events, out = []) {
    const staged = new Map(m.vars);
    const cmds = [];
    let fuel = this.fuel;
    let memory = null;
    let logs = 0;
    let inst = null;
    const spend = () => {
      if (--fuel < 0) throw new Error("ran out of fuel (too many API calls in one tick)");
    };
    const bytes = (ptr, len) => {
      if (len < 0 || ptr < 0 || ptr + len > memory.buffer.byteLength) throw new Error(`pointer ${ptr}+${len} outside the mod's memory`);
      return new Uint8Array(memory.buffer, ptr, len);
    };
    const imports = {
      ludens: {
        log: (ptr, len) => {
          spend();
          if (++logs > MAX_LOGS_PER_TICK) return;
          len = Math.min(len, MAX_LOG_BYTES);
          console.log(`[mod ${m.manifest.name}] ${new TextDecoder().decode(bytes(ptr, len))}`);
        },
        get_var: (key) => { spend(); return staged.get(key) ?? 0n; },
        set_var: (key, value) => {
          spend();
          if (!staged.has(key) && staged.size >= MAX_VARS) throw new Error(`more than ${MAX_VARS} variables`);
          staged.set(key, BigInt.asIntN(64, BigInt(value)));
        },
        command: (ptr, len) => {
          spend();
          if (len > MAX_COMMAND_BYTES || cmds.length >= MAX_COMMANDS_PER_TICK) return -1;
          cmds.push(new TextDecoder().decode(bytes(ptr, len)));
          return 0;
        },
        event_count: () => { spend(); return events.length; },
        event_kind: (i) => { spend(); return events[i]?.kind ?? 0; },
        event_value: (i, j) => { spend(); return BigInt(events[i]?.values?.[j] ?? 0n); },
      },
    };
    try {
      inst = new WebAssembly.Instance(m.module, imports); // a fresh instance: memory and globals from the module
      memory = inst.exports.memory ?? new WebAssembly.Memory({ initial: 0 });
      inst.exports[fn](...args);
    } catch (e) {
      m.enabled = false;
      this.changed = true;
      const report = { mod: m.manifest.name, version: m.manifest.version, tick: Number(tick), call: fn, error: inst && inst.exports[STEPS_EXPORT].value < 0
        ? `ran past its step limit (${m.steps}): an endless loop, or too much work for one tick` : String(e.message ?? e) };
      this.reports.push(report);
      this.onReport(report);
      return;
    }
    if (!this.changed) for (const [k, v] of staged) if (m.vars.get(k) !== v) { this.changed = true; break; }
    m.vars = staged;
    for (const c of cmds) out.push({ mod: m.manifest.name, line: c });
  }

  /** The mods' variables as bytes, for a save or a replay checkpoint. */
  snapshot() {
    const parts = [];
    for (const m of this.mods) {
      const keys = [...m.vars.keys()].sort((a, b) => a - b);
      parts.push({ name: m.manifest.name, version: m.manifest.version, enabled: m.enabled, vars: keys.map((k) => [k, m.vars.get(k).toString()]) });
    }
    return new TextEncoder().encode(JSON.stringify([...parts, ...this.absent]));
  }

  /** Put the mods where a snapshot had them. A mod it does not name starts over; one it had disabled stays so until the
   *  mod's version changes; what it holds of a mod that is not installed goes into the next snapshot as it is. */
  restore(bytes) {
    const parts = JSON.parse(new TextDecoder().decode(bytes));
    this.reset();
    for (const p of parts) {
      const m = this.mods.find((x) => x.manifest.name === p.name);
      if (!m) { this.absent.push(p); continue; }
      m.enabled = p.enabled || p.version !== m.manifest.version;
      m.vars = new Map(p.vars.map(([k, v]) => [k, BigInt(v)]));
    }
  }

  /** FNV-1a 64 over the snapshot: equal hashes mean equal mod state. */
  hash() {
    let h = 0xcbf29ce484222325n;
    for (const b of this.snapshot()) h = BigInt.asUintN(64, (h ^ BigInt(b)) * 0x100000001b3n);
    return h;
  }
}
