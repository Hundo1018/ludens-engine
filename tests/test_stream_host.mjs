// shell/web/stream_host.mjs under node with a fetch that answers after a delay (ludens-engine #154).
// Checks: at most `concurrency` fetches at once, every request finishes once, retries then a reported failure.
import { createStreamHost } from "../shell/web/stream_host.mjs";

let fails = 0;
const ok = (c, label) => { if (!c) { fails++; console.log("  [FAIL]", label); } };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let live = 0, maxLive = 0, calls = 0;
const flaky = new Map();
async function fakeFetch(url) {
  calls++;
  live++; maxLive = Math.max(maxLive, live);
  const [, id, level] = url.match(/a(\d+)_(\d)/).map(Number);
  await sleep(5 + ((id * 7) % 11));
  live--;
  if (id === 13) return { ok: false, status: 404 };
  if (id === 21 && !flaky.get(id)) { flaky.set(id, true); return { ok: false, status: 503 }; }
  return { ok: true, arrayBuffer: async () => new Uint8Array(level === 1 ? 16 : 256).fill(id & 0xff).buffer };
}

const host = createStreamHost({ fetch: fakeFetch, urlOf: (id, level) => `a${id}_${level}`, concurrency: 4, retries: 2 });
const reqs = [];
for (let i = 0; i < 40; i++) reqs.push({ seq: i, id: i, level: i % 2 ? 2 : 1, bytes: 0 });
const t0 = performance.now();
host.submit(reqs.slice(0, 20));
await sleep(1);
host.submit(reqs.slice(20));
const got = [];
while (!host.idle()) { got.push(...host.take()); await sleep(2); }
got.push(...host.take());
const ms = performance.now() - t0;

ok(maxLive <= 4, `at most 4 at once, got ${maxLive}`);
ok(got.length === 40, `40 results, got ${got.length}`);
ok(new Set(got.map((g) => g.seq)).size === 40, "each request once");
const bad = got.filter((g) => !g.ok);
ok(bad.length === 1 && bad[0].id === 13, "id 13 fails after retries");
ok(host.status.retried === 3, `3 retries (2 for id 13, 1 for id 21), got ${host.status.retried}`);
ok(got.find((g) => g.id === 21).ok, "id 21 succeeds on retry");
ok(got.find((g) => g.id === 4).data.length === 16 && got.find((g) => g.id === 5).data.length === 256, "placeholder and full sizes");
ok(calls === 43, `43 fetch calls, got ${calls}`);
console.log(`stream_host: 40 requests, concurrency 4, ${calls} fetches, ${host.status.bytes} bytes, ${ms.toFixed(0)} ms, max in flight ${maxLive}`);
if (fails) { console.log(`stream_host: ${fails} checks failed`); process.exit(1); }
console.log("stream_host: ok");
