// Telemetry imports (ludens-engine #147, docs/telemetry.md; app/os_telemetry.mojo is the module's side).
//   os_tel_collector(buf, cap) -> n   the collector's name copied to buf: its length, 0 = none (nothing is sent and the consent
//                                     screen is not shown), -1 = longer than cap
//   os_tel_send(ptr, len) -> 0        one LTEL batch or LCRS report handed to the collector; -1 no collector, -3 larger than
//                                     MAX_MESSAGE, -4 MAX_IN_FLIGHT sends are still unanswered (the module keeps the events)
//   os_random(ptr, len) -> 0          crypto.getRandomValues; -1 when the page has no crypto
// `collector` is a URL (each message is POSTed as application/octet-stream, `keepalive` when it fits the browser's 64 KiB
// keepalive budget, so a batch sent while the page is being hidden still leaves) or an object { name, send(bytes) -> Promise }
// for tests. A send that fails (network, HTTP status other than 2xx) is counted in status.failed; it is not retried here,
// because the module removed the events when os_tel_send returned 0 (at-most-once, like a UDP datagram).
export const MAX_MESSAGE = 8 * 1024 * 1024;
export const MAX_IN_FLIGHT = 16;
const KEEPALIVE_BYTES = 60 * 1024;

export function createTelemetryImports(rt, { collector = null, random = globalThis.crypto } = {}) {
  const status = { sent: 0, ok: 0, failed: 0, refused: 0, inFlight: 0, bytes: 0, lastError: "" };
  let name = "";
  let post = null;
  if (typeof collector === "string" && collector) {
    name = collector;
    post = async (bytes) => {
      const res = await fetch(collector, {
        method: "POST", body: bytes, headers: { "content-type": "application/octet-stream" },
        keepalive: bytes.length <= KEEPALIVE_BYTES, mode: "cors", credentials: "omit",
      });
      if (!res.ok) throw new Error("HTTP " + res.status);
    };
  } else if (collector && typeof collector.send === "function") {
    name = String(collector.name ?? "collector");
    post = (bytes) => collector.send(bytes);
  }
  const enc = new TextEncoder();
  return {
    status,
    name,
    env: {
      os_tel_collector(buf, cap) {
        if (!post) return 0;
        const b = enc.encode(name);
        if (b.length > Number(cap)) return -1;
        rt.put(buf, b);
        return b.length;
      },
      os_tel_send(ptr, len) {
        if (!post) { status.refused++; return -1; }
        const n = Number(len);
        if (n <= 0 || n > MAX_MESSAGE) { status.refused++; return -3; }
        if (status.inFlight >= MAX_IN_FLIGHT) { status.refused++; return -4; }
        const bytes = rt.bytes(ptr, len).slice(); // copy: wasm memory may move
        status.sent++;
        status.bytes += n;
        status.inFlight++;
        Promise.resolve().then(() => post(bytes)).then(
          () => { status.ok++; },
          (e) => { status.failed++; status.lastError = String(e); },
        ).finally(() => { status.inFlight--; });
        return 0;
      },
      os_random(ptr, len) {
        if (!random?.getRandomValues) return -1;
        const n = Number(len);
        const out = new Uint8Array(n);
        for (let at = 0; at < n; at += 65536) random.getRandomValues(out.subarray(at, Math.min(n, at + 65536)));
        rt.put(ptr, out);
        return 0;
      },
    },
  };
}
