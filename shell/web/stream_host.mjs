// Packed files read while the game runs (ludens-engine #154): the web side of os_asset_request (os_host.mjs); the native shells'
// is shell/native/asset_worker.h. request(name, done, offset, length) fetches the file, at most `concurrency` at a time, in request order; the
// browser does the network and the body off the main thread, so no frame waits for it.
//
//   const pack = createPackReader({ base: "./assets/" });
//   pack.add("rock.ltexture", "3f0c.ltexture", 87464);   // a line of assets/index.txt
//   pack.request("rock.ltexture", (status, bytes) => ...) // false: the pack has no such file, done is not called
//   pack.request("calm.mp3", done, 65536, 65536)          // 65536 bytes from byte 65536 on (music, #142)
//
// A part is asked for with a Range header. A server that ignores it sends the whole file: that is kept, once, and cut here, so the
// music plays but the page holds the file (status.noRange counts such files).
//
// status 0: the whole file; 1: the server has none (404, 410); 2: it did not come whole, or is larger than MAX_ASSET_BYTES. A failed fetch is tried `retries` times
// more, except one the server says is not there.
export const MAX_ASSET_BYTES = (4 << 20) - 16; // of one file: game/asset_files.mojo

export function createPackReader({ base = "./assets/", fetch: fetchFn = (...a) => globalThis.fetch(...a), concurrency = 6, retries = 2 } = {}) {
  const files = new Map(); // name -> { file, bytes }
  const queue = [];
  let running = 0;
  const status = { started: 0, finished: 0, failed: 0, retried: 0, bytes: 0, maxRunning: 0, noRange: 0 };
  const none = new Uint8Array(0);

  async function readPart(entry, offset, length) {
    if (entry.whole) return (await entry.whole).slice(offset, offset + length);
    const res = await fetchFn(base + entry.file, { headers: { Range: `bytes=${offset}-${offset + length - 1}` } });
    if (res.status === 206 && (res.headers.get("Content-Range") ?? "").startsWith(`bytes ${offset}-`)) return new Uint8Array(await res.arrayBuffer());
    if (!res.ok || res.status === 206) return res;
    if (!entry.whole) {
      status.noRange++;
      entry.whole = res.arrayBuffer().then((b) => {
        if (b.byteLength !== entry.bytes) throw new Error(`${b.byteLength} bytes, the index says ${entry.bytes}`);
        return new Uint8Array(b);
      });
      entry.whole.catch(() => { entry.whole = null; });
    } else res.body?.cancel();
    return (await entry.whole).slice(offset, offset + length);
  }

  async function read(entry, offset, length) {
    const { file, bytes } = entry, want = length || bytes;
    if (want > MAX_ASSET_BYTES) return [2, none];
    for (let attempt = 0; ; attempt++) {
      try {
        const res = length ? await readPart(entry, offset, length) : await fetchFn(base + file);
        if (res.status === 404 || res.status === 410) return [1, none];
        if (!(res instanceof Uint8Array) && (!res.ok || length)) throw new Error("HTTP " + res.status);
        const data = res instanceof Uint8Array ? res : new Uint8Array(await res.arrayBuffer());
        if (data.length !== want) throw new Error(`${data.length} bytes, not ${want}`);
        return [0, data];
      } catch {
        if (attempt >= retries) return [2, none];
        status.retried++;
      }
    }
  }

  function pump() {
    while (running < concurrency && queue.length > 0) {
      const { entry, done, offset, length } = queue.shift();
      running++;
      status.started++;
      status.maxRunning = Math.max(status.maxRunning, running);
      read(entry, offset, length).then(([st, data]) => {
        running--;
        if (st === 0) { status.finished++; status.bytes += data.length; } else status.failed++;
        pump();
        done(st, data);
      });
    }
  }

  return {
    status,
    add(name, file, bytes) { files.set(name, { file, bytes, whole: null }); },
    request(name, done, offset = 0, length = 0) {
      const entry = files.get(name);
      if (!entry || offset < 0 || length < 0 || (offset && !length) || offset + length > entry.bytes) return false;
      // a part is music that plays now: it goes before the whole files that wait, behind the parts that do
      if (length) queue.splice(queue.findLastIndex((q) => q.length) + 1, 0, { entry, done, offset, length });
      else queue.push({ entry, done, offset, length });
      pump();
      return true;
    },
    idle() { return running === 0 && queue.length === 0; },
  };
}
