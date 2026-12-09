// A shop game's store, subscription, ad, Play Games and review requests (app/services_probe.mojo) played frame by frame
// against the web page's fake services (shell/web/services_fake.mjs) and against a page without them.
// usage: node test_services.mjs services_probe.wasm <ludens-wasm-rt host.mjs>
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { createOsImports, memoryStorage } from "../shell/web/os_host.mjs";
import { createFakeServices, STATUS } from "../shell/web/services_fake.mjs";

const [wasm, hostMjs] = process.argv.slice(2);
const { instantiate } = await import(pathToFileURL(hostMjs));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const ACT = { NONE: 0, QUERY: 1, BUY_COINS: 2, SUBSCRIBE: 3, OWNED: 4, REWARDED_AD: 5, PLAY_GAMES: 6, CLOUD: 7, REVIEW: 8, UPGRADE: 9, MANAGE: 10, MISSING: 11,
  SHARE: 12, NOTIFY: 13, LOCATION: 14, LOCATION_STOP: 15, NOTIFY_CANCEL: 16 };
const settle = () => new Promise((r) => setTimeout(r, 0));

/** Fakes of the browser's Web Share, Notification and Geolocation (shell/web/web_services.mjs browserServices). */
function fakeBrowser({ share = "ok", notify = "default", answer = "granted" } = {}) {
  const b = { shares: [], shown: [], timers: [], watches: new Map(), nextWatch: 1, cleared: [] };
  b.share = share === "none" ? null : async (data) => {
    b.shares.push(data);
    if (share === "abort") { const e = new Error("closed"); e.name = "AbortError"; throw e; }
  };
  class N {
    static permission = notify;
    static async requestPermission() { N.permission = answer; return answer; }
    constructor(title, opts) { b.shown.push({ title, ...opts }); this.closed = false; }
    close() { this.closed = true; }
  }
  b.Notification = N;
  b.setTimeout = (fn, ms) => { b.timers.push({ fn, ms, live: true }); return b.timers.length; };
  b.clearTimeout = (t) => { if (b.timers[t - 1]) b.timers[t - 1].live = false; };
  b.fire = () => { for (const t of b.timers) if (t.live) { t.live = false; t.fn(); } };
  b.geolocation = {
    watchPosition(ok, err, opts) { const id = b.nextWatch++; b.watches.set(id, { ok, err, opts }); return id; },
    clearWatch(id) { b.watches.delete(id); b.cleared.push(id); },
  };
  b.fix = (lat, lon) => { for (const w of b.watches.values()) w.ok({ coords: { latitude: lat, longitude: lon, accuracy: 25, altitude: null }, timestamp: 1796700000000 }); };
  b.deny = () => { for (const w of [...b.watches.values()]) w.err({ code: 1 }); };
  return b;
}

async function start(withFake, browser = fakeBrowser()) {
  let os, fake = null;
  const services = withFake ? (push) => (fake = createFakeServices(push)) : null;
  const rt = await instantiate(readFileSync(wasm), { libs: [(r) => (os = createOsImports(r, { storage: memoryStorage(), services, webServices: browser }))] });
  const h = rt.call("p_new");
  const frame = (a = ACT.NONE) => rt.call("p_frame", h, a);
  const state = () => {
    const n = rt.call("p_state", h);
    const text = rt.str(rt.call("p_text_ptr", h), n);
    return Object.fromEntries(text.split(" ").map((kv) => { const i = kv.indexOf("="); return [kv.slice(0, i), kv.slice(i + 1)]; }));
  };
  return { os, fake, frame, state, browser };
}

console.log("fake services (?services=fake)");
{
  const { fake, frame, state } = await start(true);
  check(frame(ACT.NONE) === 0 && fake.state.requests === 0, "a frame with no request asks nothing of the platform");
  check(state().store === "0", "store status 0 before the game's first store request (Play Billing is not started)");
  check(frame(ACT.QUERY) === 1, "query: one request sent");
  frame();
  let s = state();
  check(s.products === "5" && s.store === "2", `five product lines (two one-time, three subscription offers) and store status 2: ${s.products}, ${s.store}`);
  frame(ACT.BUY_COINS);
  frame(); // purchase answer -> consume
  frame(); // consume answer
  s = state();
  check(s.coins === "100" && fake.state.owned.length === 0, "coins bought, granted and consumed (nothing left owned)");
  frame(ACT.BUY_COINS);
  frame(); frame();
  check(state().coins === "200", "a consumed product can be bought again");
  frame(ACT.SUBSCRIBE);
  frame(); frame();
  s = state();
  check(s.vip === "on" && fake.state.owned.length === 1 && fake.state.owned[0].acknowledged && fake.state.owned[0].autoRenewing, "subscribed to the monthly plan and acknowledged");
  frame(ACT.SUBSCRIBE);
  frame();
  check(state().errors.includes("26:5:"), "subscribing again while it runs answers STATUS_OWNED (5)");
  frame(ACT.UPGRADE);
  frame(); frame();
  check(fake.state.owned.length === 1 && fake.state.owned[0].token === "fake-4" && fake.state.owned[0].acknowledged, "change to the yearly plan: one subscription, new token, acknowledged");
  frame(ACT.MANAGE);
  check(fake.state.managed.join() === "vip", "manage opens the store's page for vip (no answer)");
  fake.cancel("vip");
  frame(ACT.OWNED);
  frame();
  check(state().vip === "cancelled", "cancelled in the store: owned, not renewing");
  fake.expire("vip");
  fake.answerNext(STATUS.PENDING);
  frame(ACT.BUY_COINS);
  frame();
  check(state().coins === "200", "a pending purchase grants nothing");
  check(fake.completePending() === 1, "the pending payment completes");
  frame(); frame();
  check(state().coins === "300", "it arrives with id 0 and is granted then");
  frame(ACT.REWARDED_AD);
  frame(); // consent + load answers -> show
  frame(); // shown, reward, closed
  s = state();
  check(s.ads === "shown,reward,closed," && s.coins === "310", `rewarded ad: ${s.ads} and 10 coins`);
  frame(ACT.PLAY_GAMES);
  frame();
  s = state();
  check(s.player === "fake-player" && s.unlocked === "1" && s.scores === "1" && s.games === "2", "signed in, one achievement, one score, games status 2");
  frame(ACT.CLOUD);
  frame();
  check(state().cloud === "level=3", "a saved game written then read back");
  frame(ACT.MISSING);
  frame();
  check(state().cloud === "missing", "a slot nobody wrote: STATUS_NOT_FOUND");
  frame(ACT.REVIEW);
  frame();
  s = state();
  check(s.reviews === "1" && s.refused === "0", "review done; no request refused");
  const errs = s.errors.split(";").filter(Boolean).map((e) => e.split(":").slice(0, 2).join(":"));
  check(errs.join() === "26:5,26:4", `the only answers that were not OK: owned again (26:5) and pending (26:4): ${errs.join()}`);
}

console.log("no services (a plain web page)");
{
  const { os, frame, state } = await start(false);
  frame(ACT.QUERY);
  frame(ACT.PLAY_GAMES);
  frame();
  const s = state();
  check(s.refused === "4" && s.sent === "0", `every request refused by the host: refused=${s.refused} sent=${s.sent}`);
  check(s.errors.split(";").filter(Boolean).every((e) => e.endsWith(":refused_-5")) && s.errors.split(";").filter(Boolean).length === 4, `each answered with "refused -5": ${s.errors}`);
  check(s.store === "0" && s.games === "0" && os.status.refused === 4, "status 0 for every service");
}

console.log("share, notifications, location (the browser's APIs, faked)");
{
  const { frame, state, browser } = await start(false);
  frame(ACT.SHARE);
  await settle();
  frame();
  let s = state();
  check(s.shares === "0:shared," && browser.shares.length === 1 && browser.shares[0].url === "https://example.com/ludens" && browser.shares[0].title === "Ludens", `share: navigator.share got title, text and url; answered OK: ${s.shares}`);
  frame(ACT.NOTIFY);
  await settle(); await settle();
  frame();
  s = state();
  check(s.notified === "energy," && s.notify === "2" && browser.timers.length === 1 && browser.timers[0].ms === 2000, `notify: permission asked and granted, scheduled in 2000 ms: ${s.notified} status ${s.notify}`);
  browser.fire();
  check(browser.shown.length === 1 && browser.shown[0].title === "Energy is full" && browser.shown[0].tag === "energy", "the notification is shown when the delay ends, tagged with its key");
  frame(ACT.NOTIFY);
  await settle(); await settle();
  frame(ACT.NOTIFY_CANCEL);
  frame();
  browser.fire();
  check(browser.shown.length === 1 && state().notified === "energy,energy,energy,", "a cancelled notification is never shown");
  frame(ACT.LOCATION);
  check(browser.watches.size === 1 && [...browser.watches.values()][0].opts.enableHighAccuracy === false, "location: one watch, coarse");
  browser.fix(25.033, 121.5654);
  browser.fix(25.034, 121.5655);
  frame();
  s = state();
  check(s.fixes === "2" && s.lat === "25.034" && s.lon === "121.5655", `two fixes arrive, the last one read: ${s.lat}, ${s.lon}`);
  frame(ACT.LOCATION_STOP);
  check(browser.watches.size === 0, "location_stop clears the watch");
  frame(ACT.LOCATION);
  browser.deny();
  frame();
  check(state().errors.endsWith("43:2:denied;") && browser.watches.size === 0, `a denied location: ERROR denied and the watch ends: ${state().errors}`);
}
{
  const { frame, state } = await start(false, fakeBrowser({ share: "abort", answer: "denied" }));
  frame(ACT.SHARE);
  frame(ACT.NOTIFY);
  await settle(); await settle();
  frame();
  const s = state();
  check(s.shares === "3:cancelled,", `share closed by the player: STATUS_CANCELLED: ${s.shares}`);
  check(s.errors.includes("42:2:denied;") && s.notify === "3", `notification permission denied: ERROR denied, status 3: ${s.errors}`);
}
{
  const { frame, state } = await start(false, fakeBrowser({ share: "none" }));
  frame(ACT.SHARE);
  frame();
  check(state().shares === "2:unsupported,", "no Web Share: ERROR unsupported");
}

console.log(`services: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
