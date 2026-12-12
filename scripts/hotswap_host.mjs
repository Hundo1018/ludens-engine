// Code hot swap host (ludens-engine #14): runs one hot-swappable wasm64 module under node and swaps it for a new build
// at a tick boundary, keeping the old module when the new one does not instantiate or does not take the world.
//
//   node scripts/hotswap_host.mjs <host.mjs> <first.wasm>
//
// It reads one command per line on stdin and answers each with one line `@ {json}` on stdout (anything else on stdout
// is the module's own printing, e.g. an `hs_load:` reason):
//   tick <n>              run n ticks with the loaded build's rule              -> {ok, ticks, hash}
//   tick_with <n> <kick>  run n ticks with an explicit kick (the in-module reference for "switch at tick t")
//   hash                  -> {ok, ticks, hash, version}
//   swap <path.wasm>      instantiate the file, save the world from the old module, load it into the new one; on any
//                         failure the old module stays and keeps running -> {ok, version, ms: {instantiate, handover}, error?}
//   quit
// The world crosses as the `embed.transfer` blob (ludens-core 17.91), the same bytes `pixi run -e wasm xfer-same` checks.
import { readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';

const [hostMjs, first] = process.argv.slice(2);
const { instantiate } = await import(hostMjs);
const now = () => Number(process.hrtime.bigint()) / 1e6;

async function open(path) {
  const rt = await instantiate(readFileSync(path));
  // every export the host calls after a swap: a module without `hs_ticks` was taken and then broke every later reply
  for (const name of ['hs_new', 'hs_empty', 'hs_tick', 'hs_tick_with', 'hs_hash', 'hs_ticks', 'hs_save', 'hs_load', 'hs_version']) {
    if (typeof rt.exports[name] !== 'function') throw new Error(`${path}: no export ${name}`);
  }
  return rt;
}

let cur = await open(first);
let handle = cur.call('hs_new');
if (handle === 0n) throw new Error('hs_new failed');
const reply = (o) => process.stdout.write('@ ' + JSON.stringify(o, (k, v) => (typeof v === 'bigint' ? v.toString() : v)) + '\n');
const state = () => ({ ticks: cur.call('hs_ticks', handle), hash: BigInt.asUintN(64, cur.call('hs_hash', handle)), version: cur.call('hs_version') });

function save(rt, h) {
  let cap = 1 << 20;
  for (;;) {
    const buf = rt.alloc(cap);
    const n = Number(rt.call('hs_save', h, buf, BigInt(cap)));
    if (n >= 0) { const blob = rt.bytes(buf, n).slice(); rt.free(buf); return blob; }
    rt.free(buf);
    if (n === -1) throw new Error('hs_save failed in the old module');
    cap = -n;
  }
}

async function swap(path) {
  const t0 = now();
  let next;
  try { next = await open(path); } catch (e) { return { ok: false, stage: 'instantiate', error: String(e.message || e), version: cur.call('hs_version') }; }
  const t1 = now();
  const blob = save(cur, handle);
  const h = next.call('hs_empty');
  const buf = next.alloc(blob.length);
  next.put(buf, blob);
  const rc = next.call('hs_load', h, buf, BigInt(blob.length));
  next.free(buf);
  const t2 = now();
  if (rc !== 0) return { ok: false, stage: 'load', error: 'the new module refused the world (hs_load ' + rc + ')', version: cur.call('hs_version') };
  cur = next; handle = h;  // the old instance is dropped here; its memory goes with it
  return { ok: true, version: cur.call('hs_version'), blob: blob.length, ms: { instantiate: +(t1 - t0).toFixed(2), handover: +(t2 - t1).toFixed(2) } };
}

const rl = createInterface({ input: process.stdin });
for await (const line of rl) {
  const [cmd, ...a] = line.trim().split(/\s+/);
  if (!cmd) continue;
  try {
    if (cmd === 'tick') { const rc = cur.call('hs_tick', handle, Number(a[0])); reply({ ok: rc === 0, ...state() }); }
    else if (cmd === 'tick_with') { const rc = cur.call('hs_tick_with', handle, Number(a[0]), Number(a[1])); reply({ ok: rc === 0, ...state() }); }
    else if (cmd === 'hash') reply({ ok: true, ...state() });
    else if (cmd === 'swap') reply({ ...(await swap(a.join(' '))), ...state() });
    else if (cmd === 'quit') { reply({ ok: true }); break; }
    else reply({ ok: false, error: `unknown command ${cmd}` });
  } catch (e) { reply({ ok: false, error: String(e.message || e) }); }
}
process.exit(0);
