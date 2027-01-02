// Packed files read while the game runs (ludens-engine #154): the web side of os_asset_request (os_host.mjs); the native shells'
// is shell/native/asset_worker.h. request(name, done) fetches the file, at most `concurrency` at a time, in request order; the
// browser does the network and the body off the main thread, so no frame waits for it.
//
//   const pack = createPackReader({ base: "./assets/" });
//   pack.add("rock.ltexture", "3f0c.ltexture", 87464);   // a line of assets/index.txt
//   pack.request("rock.ltexture", (status, bytes) => ...) // false: the pack has no such file, done is not called
//
// status 0: the whole file; 1: the server has none (404, 410); 2: it did not come whole, or is larger than MAX_ASSET_BYTES. A failed fetch is tried `retries` times
// more, except one the server says is not there.
export const MAX_ASSET_BYTES = (4 << 20) - 16; // of one file: game/asset_files.mojo

export function createPackReader({ base = "./assets/", fetch: fetchFn = (...a) => globalThis.fetch(...a), concurrency = 6, retries = 2 } = {}) {
  const files = new Map(); // name -> { file, bytes }
  const queue = [];
  let running = 0;
  const status = { started: 0, finished: 0, failed: 0, retried: 0, bytes: 0, maxRunning: 0 };
  const none = new Uint8Array(0);

  async function read({ file, bytes }) {
    if (bytes > MAX_ASSET_BYTES) return [2, none];
    for (let attempt = 0; ; attempt++) {
      try {
        const res = await fetchFn(base + file);
        if (res.status === 404 || res.status === 410) return [1, none];
        if (!res.ok) throw new Error("HTTP " + res.status);
        const data = new Uint8Array(await res.arrayBuffer());
        if (data.length !== bytes) throw new Error(`${data.length} bytes, the index says ${bytes}`);
        return [0, data];
      } catch {
        if (attempt >= retries) return [2, none];
        status.retried++;
      }
    }
  }

  function pump() {
    while (running < concurrency && queue.length > 0) {
      const { entry, done } = queue.shift();
      running++;
      status.started++;
      status.maxRunning = Math.max(status.maxRunning, running);
      read(entry).then(([st, data]) => {
        running--;
        if (st === 0) { status.finished++; status.bytes += data.length; } else status.failed++;
        pump();
        done(st, data);
      });
    }
  }

  return {
    status,
    add(name, file, bytes) { files.set(name, { file, bytes }); },
    request(name, done) {
      const entry = files.get(name);
      if (!entry) return false;
      queue.push({ entry, done });
      pump();
      return true;
    },
    idle() { return running === 0 && queue.length === 0; },
  };
}
