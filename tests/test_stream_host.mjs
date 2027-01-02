// shell/web/stream_host.mjs under node with a fetch that answers after a delay (ludens-engine #154), alone and behind
// os_asset_request / os_poll (shell/web/os_host.mjs). Checks: at most `concurrency` fetches at once, every request answered once,
// retries then a reported failure, a short file is not handed over, a name outside the pack's index reaches nothing.
import { createPackReader, MAX_ASSET_BYTES } from "../shell/web/stream_host.mjs";
import { createOsImports, KIND_ASSET } from "../shell/web/os_host.mjs";

let fails = 0, checks = 0;
const ok = (c, label) => { checks++; if (!c) { fails++; console.log("  [FAIL]", label); } };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let live = 0, maxLive = 0, calls = 0;
const urls = [], tries = new Map();
async function fakeFetch(url) {
  calls++;
  urls.push(url);
  live++; maxLive = Math.max(maxLive, live);
  const id = Number(url.match(/h(\d+)\.bin$/)[1]), n = (tries.get(id) ?? 0) + 1;
  tries.set(id, n);
  await sleep(5 + ((id * 7) % 11));
  live--;
  if (id === 13) return { ok: false, status: 404 };
  if (id === 14) return { ok: false, status: 500 };
  if (id === 15) throw new TypeError("network");
  if (id === 21 && n === 1) return { ok: false, status: 503 };
  const size = id === 16 ? 99 : id === 0 ? 0 : 100; // 16: shorter than the index says
  return { ok: true, status: 200, arrayBuffer: async () => new Uint8Array(size).fill(id).buffer };
}
const pack = createPackReader({ base: "p/", fetch: fakeFetch, concurrency: 4, retries: 2 });
for (let i = 0; i < 40; i++) pack.add(`a${i}.bin`, `h${i}.bin`, i === 0 ? 0 : 100);

const got = new Map();
const t0 = performance.now();
for (let i = 0; i < 40; i++) ok(pack.request(`a${i}.bin`, (st, data) => got.set(i, [...(got.get(i) ?? []), [st, data]])), `a${i} queued`);
while (!pack.idle()) await sleep(2);
const ms = performance.now() - t0;
ok(maxLive === 4, `4 at once, got ${maxLive}`);
ok(got.size === 40 && [...got.values()].every((g) => g.length === 1), "each request answered once");
ok(got.get(13)[0][0] === 1 && tries.get(13) === 1, "404: not found, not tried again");
for (const i of [14, 15, 16]) ok(got.get(i)[0][0] === 2 && got.get(i)[0][1].length === 0 && tries.get(i) === 3, `${i} fails after 3 tries`);
ok(got.get(21)[0][0] === 0 && tries.get(21) === 2, "21 succeeds the second time");
ok(got.get(0)[0][0] === 0, "an empty file");
ok(got.get(5)[0][1].length === 100 && got.get(5)[0][1].every((b) => b === 5), "its own bytes");
ok(calls === 47, `47 fetches, got ${calls}`);
for (const bad of ["", "h1.bin", "../a1.bin", "a40.bin", "http://x/a1.bin", "__proto__", "constructor"]) ok(!pack.request(bad, () => ok(false, "answered")), `refused: ${bad}`);

pack.add("over.bin", "h5.bin", MAX_ASSET_BYTES + 1);
let over = -1;
ok(pack.request("over.bin", (st, data) => { over = data.length === 0 ? st : -2; }), "over.bin queued");
while (!pack.idle()) await sleep(2);
ok(over === 2 && calls === 47, `a file over the limit fails without a fetch, got ${over}`);

// through the imports: a stand-in memory of 1 KiB
const mem = new Uint8Array(1024);
const rt = { str: (p, n) => new TextDecoder().decode(mem.subarray(Number(p), Number(p) + Number(n))), bytes: (p, n) => mem.subarray(Number(p), Number(p) + Number(n)), put: (p, b) => mem.set(b, Number(p)) };
const ask = (env, id, name) => { const b = new TextEncoder().encode(name); mem.set(b, 0); return env.os_asset_request(id, 0n, BigInt(b.length)); };
const os = createOsImports(rt, { clipboard: null, pack });
ok(ask(os.env, 70000, "a7.bin") === 0 && ask(os.env, 2, "a13.bin") === 0, "queued");
ok(ask(os.env, 3, "../index.html") === -1 && os.status.refused === 1, "outside the pack: refused");
ok(os.env.os_poll(512n, 512n) === 0n, "nothing before it is read");
while (!pack.idle()) await sleep(2);
await sleep(1);
const packets = [];
for (let n; (n = os.env.os_poll(512n, 512n)) > 0n;) packets.push(mem.slice(512, 512 + Number(n)));
const idOf = (p) => p[1] | (p[2] << 8) | (p[3] << 16) | (p[4] << 24);
const a = packets.find((p) => idOf(p) === 70000), b = packets.find((p) => idOf(p) === 2);
ok(packets.length === 2 && a[0] === KIND_ASSET && a[5] === 0 && a.length === 106 && a[6] === 7, "the file's packet");
ok(b[0] === KIND_ASSET && b[5] === 1 && b.length === 6, "the missing file's packet");
ok(ask(createOsImports(rt, { clipboard: null }).env, 1, "a7.bin") === -1, "a page without a pack refuses");
console.log(`stream_host: 40 requests, concurrency 4, ${ms.toFixed(0)} ms, max in flight ${maxLive}; ${checks - fails} / ${checks} checks`);
process.exitCode = fails ? 1 : 0;
