// Asset streaming on the web (ludens-engine #154): the loader side of game/streaming.mojo's StreamSet.
// The game's plan() gives requests {seq, id, level, bytes}; submit() fetches them, at most `concurrency` at a time,
// in request order. fetch runs off the main thread in the browser (network and body reads do not block the page).
// take() returns the finished ones, in the order they finished; the page hands each to StreamSet.deliver between
// ticks, and StreamSet.apply puts them in request order at the next tick boundary, so the order they finish in does
// not matter. A failed fetch is retried `retries` times, then reported in status.failed and in take() with ok: false.
export function createStreamHost({ fetch: fetchFn = globalThis.fetch, urlOf, concurrency = 6, retries = 2 }) {
  const queue = [];   // requests not started
  const done = [];    // {seq, id, level, ok, data}
  let running = 0;
  const status = { started: 0, finished: 0, failed: 0, retried: 0, bytes: 0, maxRunning: 0 };

  async function run(req, attempt) {
    try {
      const res = await fetchFn(urlOf(req.id, req.level));
      if (!res.ok) throw new Error("HTTP " + res.status);
      const data = new Uint8Array(await res.arrayBuffer());
      status.finished++;
      status.bytes += data.length;
      done.push({ seq: req.seq, id: req.id, level: req.level, ok: true, data });
    } catch (e) {
      if (attempt < retries) {
        status.retried++;
        return run(req, attempt + 1);
      }
      status.failed++;
      done.push({ seq: req.seq, id: req.id, level: req.level, ok: false, data: null, error: String(e) });
    }
  }

  function pump() {
    while (running < concurrency && queue.length > 0) {
      const req = queue.shift();
      running++;
      status.started++;
      status.maxRunning = Math.max(status.maxRunning, running);
      run(req, 0).finally(() => { running--; pump(); });
    }
  }

  return {
    status,
    submit(reqs) { for (const r of reqs) queue.push(r); pump(); },
    take() { return done.splice(0); },
    idle() { return running === 0 && queue.length === 0; },
  };
}
