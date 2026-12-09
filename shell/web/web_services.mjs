// The share sheet, local notifications and location for the web page (platform/services.mojo SVC_SHARE, SVC_NOTIFY,
// SVC_LOCATION; docs/platform.md "Share, notifications, location"), on the browser's own APIs: Web Share,
// Notifications, Geolocation. os_host.mjs routes os_svc_request for these three services here on every page; the
// store, ads and Play Games stay unsupported unless `?services=fake`.
//
// The browser objects are injected (`browser`) so tests/test_services.mjs runs this under node with fakes.
//   share     `title \t text \t url`             -> KIND_SHARE  OK "shared" | CANCELLED (AbortError) | ERROR "unsupported" or the reason
//   notify 1  `key \t delay s \t title \t body` -> KIND_NOTIFY OK key | ERROR "denied" / "unsupported"
//          2  key                                -> KIND_NOTIFY OK key (a pending one is dropped, a shown one closed)
//          3  empty                              -> KIND_NOTIFY OK "granted" | ERROR "denied" / "unsupported"
//   location 1 `coarse` | `precise`              -> KIND_LOCATION per fix, OK `lat \t lon \t accuracy \t altitude \t time ms`,
//                                                   or ERROR "denied" / "unavailable" / "timeout" (the watch ends)
//            2 empty                             -> stops; no answer
// A web page shows a notification only while it is open: the delay runs in the page (no push server, no service worker).
export const SVC_SHARE = 5, SVC_NOTIFY = 6, SVC_LOCATION = 7;
export const KIND_SHARE = 41, KIND_NOTIFY = 42, KIND_LOCATION = 43;
const OK = 0, ERROR = 2, CANCELLED = 3;
const AVAIL_UNSUPPORTED = 0, AVAIL_PROMPT = 1, AVAIL_GRANTED = 2, AVAIL_DENIED = 3;

export function browserServices(g = globalThis) {
  return {
    share: g.navigator?.share ? (data) => g.navigator.share(data) : null,
    Notification: g.Notification ?? null,
    geolocation: g.navigator?.geolocation ?? null,
    setTimeout: g.setTimeout.bind(g),
    clearTimeout: g.clearTimeout.bind(g),
  };
}

export function createWebServices(push, browser = browserServices()) {
  const enc = new TextEncoder(), dec = new TextDecoder();
  const say = (kind, id, status, text = "") => push(kind, id, status, enc.encode(text));
  const pending = new Map(); // key -> { timer, shown }
  let watch = null; // the geolocation watch id
  const status = { shared: 0, scheduled: 0, shown: 0, fixes: 0 };

  const permission = () => {
    const N = browser.Notification;
    if (!N) return Promise.resolve("unsupported");
    if (N.permission === "granted" || N.permission === "denied") return Promise.resolve(N.permission);
    return Promise.resolve(N.requestPermission()).catch(() => "denied");
  };

  const notify = (op, id, text) => {
    if (op === 3) {
      permission().then((p) => say(KIND_NOTIFY, id, p === "granted" ? OK : ERROR, p));
      return 0;
    }
    if (op === 2) {
      const p = pending.get(text);
      if (p) { browser.clearTimeout(p.timer); p.shown?.close?.(); pending.delete(text); }
      say(KIND_NOTIFY, id, OK, text);
      return 0;
    }
    if (op !== 1) return -3;
    const [key, delay, title, body = ""] = text.split("\t");
    const s = Number(delay);
    if (!key || !title || !(s >= 1)) return -3;
    permission().then((p) => {
      if (p !== "granted") { say(KIND_NOTIFY, id, ERROR, p); return; }
      const old = pending.get(key);
      if (old) browser.clearTimeout(old.timer);
      const entry = { timer: 0, shown: null };
      entry.timer = browser.setTimeout(() => {
        entry.shown = new browser.Notification(title, { body, tag: key });
        status.shown++;
      }, s * 1000);
      pending.set(key, entry);
      status.scheduled++;
      say(KIND_NOTIFY, id, OK, key);
    });
    return 0;
  };

  const location = (op, id, text) => {
    const geo = browser.geolocation;
    if (op === 2) {
      if (watch !== null && geo) geo.clearWatch(watch);
      watch = null;
      return 0;
    }
    if (op !== 1) return -3;
    if (!geo) { say(KIND_LOCATION, id, ERROR, "unavailable"); return 0; }
    if (watch !== null) geo.clearWatch(watch);
    const reason = (e) => (e?.code === 1 ? "denied" : e?.code === 3 ? "timeout" : "unavailable");
    watch = geo.watchPosition(
      (p) => {
        status.fixes++;
        const c = p.coords;
        say(KIND_LOCATION, id, OK, [c.latitude, c.longitude, c.accuracy, c.altitude ?? 0, Math.round(p.timestamp)].join("\t"));
      },
      (e) => {
        say(KIND_LOCATION, id, ERROR, reason(e));
        if (e?.code === 1 && watch !== null) { geo.clearWatch(watch); watch = null; }
      },
      { enableHighAccuracy: text === "precise", maximumAge: 10000 },
    );
    return 0;
  };

  return {
    status,
    available(svc) {
      if (svc === SVC_SHARE) return browser.share ? AVAIL_GRANTED : AVAIL_UNSUPPORTED;
      if (svc === SVC_NOTIFY) {
        const p = browser.Notification?.permission;
        return !browser.Notification ? AVAIL_UNSUPPORTED : p === "granted" ? AVAIL_GRANTED : p === "denied" ? AVAIL_DENIED : AVAIL_PROMPT;
      }
      if (svc === SVC_LOCATION) return browser.geolocation ? AVAIL_PROMPT : AVAIL_UNSUPPORTED;
      return AVAIL_UNSUPPORTED;
    },
    request(svc, op, id, bytes) {
      const text = dec.decode(bytes);
      if (svc === SVC_SHARE) {
        if (op !== 1) return -3;
        if (!browser.share) { say(KIND_SHARE, id, ERROR, "unsupported"); return 0; }
        const [title, body, url] = text.split("\t");
        const data = {};
        if (title) data.title = title;
        if (body) data.text = body;
        if (url) data.url = url;
        Promise.resolve()
          .then(() => browser.share(data))
          .then(() => { status.shared++; say(KIND_SHARE, id, OK, "shared"); },
            (e) => say(KIND_SHARE, id, e?.name === "AbortError" ? CANCELLED : ERROR, e?.name === "AbortError" ? "cancelled" : String(e?.message ?? e)));
        return 0;
      }
      if (svc === SVC_NOTIFY) return notify(op, id, text);
      if (svc === SVC_LOCATION) return location(op, id, text);
      return -5;
    },
  };
}
