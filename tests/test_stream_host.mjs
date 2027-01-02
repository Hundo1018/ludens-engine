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
const ask = (env, id, name) => { const b = new TextEncoder().encode(name); mem.set(b, 0); return env.os_asset_request(id, 0n, BigInt(b.length), 0n, 0n); };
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

// ---- parts of a file (music, #142) ------------------------------------------------------------------------------------------
const long = new Uint8Array(1000000).map((_, i) => i / 11);
const wait = async (p) => { while (!p.idle()) await sleep(1); };
const ask1 = async (p, name, from, n) => { let r; const queued = p.request(name, (st, d) => { r = [st, d]; }, from, n); await wait(p); return queued ? r : null; };
const same = (r, from, n) => r && r[0] === 0 && r[1].length === n && r[1].every((b, i) => b === long[from + i]);
const server = (how) => { const seen = []; return { seen, fetch: async (url, opt = {}) => {
  const range = /^bytes=(\d+)-(\d+)$/.exec(opt.headers?.Range ?? "");
  seen.push([url, range && Number(range[1]), range && Number(range[2])]);
  await sleep(2);
  const say = (status, data, headers = {}) => ({ ok: status < 300, status, headers: new Headers(headers), arrayBuffer: async () => data.slice().buffer, body: { cancel() {} } });
  return how(say, range ? [Number(range[1]), Number(range[2])] : null, seen.length);
} }; };
const good = (say, r) => (r ? say(206, long.subarray(r[0], r[1] + 1), { "Content-Range": `bytes ${r[0]}-${r[1]}/${long.length}` }) : say(200, long));
{
  const s = server(good), p = createPackReader({ base: "", fetch: s.fetch });
  p.add("l.mp3", "h9.mp3", long.length);
  for (const [from, n] of [[0, 65536], [65536, 65536], [999999, 1], [983040, 16960], [0, 1000000]]) ok(same(await ask1(p, "l.mp3", from, n), from, n), `part ${from} + ${n}`);
  ok(s.seen.every(([u, a, b]) => u === "h9.mp3" && b >= a && b < long.length) && p.status.noRange === 0, "asked for by range, inside the file");
  for (const [from, n] of [[999999, 2], [1000000, 1], [-1, 5], [5, -1], [5, 0], [1, 1000000]]) ok((await ask1(p, "l.mp3", from, n)) === null, `refused: ${from} + ${n}`);
  ok(s.seen.length === 5, "without a fetch");
}
{ // a server that knows no ranges: one download for all parts
  const s = server((say) => say(200, long)), p = createPackReader({ base: "", fetch: s.fetch, concurrency: 4 });
  p.add("l.mp3", "h9.mp3", long.length);
  const got = [];
  for (let k = 0; k < 10; k++) p.request("l.mp3", (st, d) => { got[k] = [st, d]; }, k * 1000, 1000);
  await wait(p);
  ok(got.length === 10 && got.every((r, k) => same(r, k * 1000, 1000)), "a server without ranges: each part its own bytes");
  ok(p.status.noRange === 1 && s.seen.length <= 4, `it is kept once, ${s.seen.length} requests`);
  ok(same(await ask1(p, "l.mp3", 500000, 99), 500000, 99) && s.seen.length <= 4, "and later parts ask for nothing");
}
for (const [label, how, status, tries] of [
  ["206 of another place", (say, r) => say(206, long.subarray(0, 100), { "Content-Range": `bytes 0-99/${long.length}` }), 2, 3],
  ["206 too short", (say, r) => say(206, long.subarray(r[0], r[1]), { "Content-Range": `bytes ${r[0]}-${r[1] - 1}/${long.length}` }), 2, 3],
  ["206 without Content-Range", (say, r) => say(206, long.subarray(r[0], r[1] + 1)), 2, 3],
  ["404", (say) => say(404, long.subarray(0, 0)), 1, 1],
  ["416", (say) => say(416, long.subarray(0, 0)), 2, 3],
  ["a whole file of another length", (say) => say(200, long.subarray(1)), 2, 3],
]) {
  const s = server(how), p = createPackReader({ base: "", fetch: s.fetch, retries: 2 });
  p.add("l.mp3", "h9.mp3", long.length);
  const r = await ask1(p, "l.mp3", 1000, 100);
  ok(r[0] === status && r[1].length === 0 && s.seen.length === tries, `${label}: status ${r[0]} after ${s.seen.length} requests`);
}
{ // the second try of a part succeeds
  const s = server((say, r, n) => (n === 1 ? say(503, long.subarray(0, 0)) : good(say, r))), p = createPackReader({ base: "", fetch: s.fetch });
  p.add("l.mp3", "h9.mp3", long.length);
  ok(same(await ask1(p, "l.mp3", 7, 70), 7, 70), "a part after a 503");
}
{ // parts go before the whole files that wait, in their own order
  const s = server(good), p = createPackReader({ base: "", fetch: s.fetch, concurrency: 1 }), order = [];
  p.add("l.mp3", "h9.mp3", long.length);
  for (let k = 0; k < 5; k++) p.request("l.mp3", () => order.push("file" + k));
  for (let k = 0; k < 3; k++) p.request("l.mp3", () => order.push("part" + k), k, 1);
  await wait(p);
  ok(order.join(" ") === "file0 part0 part1 part2 file1 file2 file3 file4", `the music first: ${order.join(" ")}`);
}
console.log(`stream_host: 40 requests, concurrency 4, ${ms.toFixed(0)} ms, max in flight ${maxLive}; ${checks - fails} / ${checks} checks`);
process.exitCode = fails ? 1 : 0;
