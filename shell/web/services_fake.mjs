// Fake platform services for the web page (app/game_services.mojo, docs/store-ads.md "Fake services on the web"):
// os_svc_available / os_svc_request answered without a store, an ad network or Play Games, so a game's shop, ads and
// achievements can be played and tested in a browser or under node. Opt in with `?services=fake` (shell/web/app.ts);
// a page without it has no services, like any web build.
//
// Same request texts and answers as the Android shell (Billing.java, AdsHost.java, Games.java, ReviewHost.java) and the
// same rules as the in-memory seams (platform/store.mojo MemoryStore, platform/ads.mojo MemoryAds): a consumable can be
// bought again once consumed, a subscription needs its offer token and is acknowledged, a change of plan replaces the old
// one, an ad's show answers `shown`, `reward \t amount \t type` (rewarded), `closed`. Answers are queued at once and
// taken by the next os_poll. Tokens are "fake-<n>": no server would accept them.
export const SVC_STORE = 1, SVC_ADS = 2, SVC_GAMES = 3, SVC_REVIEW = 4;
export const KIND = { SIGN_IN: 16, UNLOCK: 17, STAT: 18, SAVE_WRITE: 19, SAVE_READ: 20, PRODUCTS: 25, PURCHASE: 26, FINISH: 27, OWNED: 28, CONSENT: 29, LOAD: 30, SHOW: 31, REVIEW: 40 };
export const STATUS = { OK: 0, NOT_FOUND: 1, ERROR: 2, CANCELLED: 3, PENDING: 4, OWNED: 5 };
const AD_INTERSTITIAL = 1, AD_REWARDED = 2;

/** The catalog a fake store starts with: a consumable, a one-time unlock and a subscription with two base plans (the
 * monthly one with a 7 day free trial offer). */
export function defaultCatalog() {
  return [
    { product: "coins_100", type: "inapp", price: "NT$30", micros: 30000000, currency: "TWD", title: "100 coins", consumable: true },
    { product: "no_ads", type: "inapp", price: "NT$90", micros: 90000000, currency: "TWD", title: "Remove ads", consumable: false },
    { product: "vip", type: "subs", price: "NT$150", micros: 150000000, currency: "TWD", title: "VIP", basePlan: "monthly", offer: "", period: "P1M" },
    { product: "vip", type: "subs", price: "NT$150", micros: 150000000, currency: "TWD", title: "VIP", basePlan: "monthly", offer: "trial7", period: "P1M", trial: "P7D" },
    { product: "vip", type: "subs", price: "NT$1,490", micros: 1490000000, currency: "TWD", title: "VIP", basePlan: "yearly", offer: "", period: "P1Y" },
  ].map(withOffer);
}

function withOffer(c) {
  if (c.type !== "subs") return c;
  const phases = (c.trial ? `0:${c.trial}:1:2,` : "") + `${c.micros}:${c.period}:0:1`;
  return { ...c, offerToken: `fake-offer-${c.product}-${c.basePlan}${c.offer ? "-" + c.offer : ""}`, phases };
}

/**
 * push(kind, id, status, Uint8Array) queues a packet for os_poll. `overlay(format)` (optional, the page's) shows a
 * stand-in ad and resolves when the player closes it; without one an ad closes at once.
 */
export function createFakeServices(push, { catalog = defaultCatalog(), overlay = null, rewardAmount = 10 } = {}) {
  const enc = new TextEncoder(), dec = new TextDecoder();
  const say = (kind, id, status, text = "") => push(kind, id, status, typeof text === "string" ? enc.encode(text) : text);
  const owned = []; // { product, token, order, state, acknowledged, autoRenewing, subs }
  const loaded = new Set();
  const slots = new Map();
  const state = { catalog, owned, managed: [], requests: 0, next: STATUS.OK, failNextLoad: false, bannerShown: false, adsShown: 0, reviews: 0, signedIn: false, unlocked: [], scores: new Map(), tokens: 0 };
  const line = (p) => [p.product, p.token, p.order, p.state, p.acknowledged ? 1 : 0, p.autoRenewing ? 1 : 0].join("\t");
  const productLine = (c) => {
    const f = [c.product, c.type, c.price, c.micros, c.currency, c.title];
    if (c.type === "subs") f.push(c.basePlan, c.offer ?? "", c.offerToken, c.period, c.phases);
    return f.join("\t");
  };
  const buy = (id, product, subs) => {
    const have = owned.find((o) => o.product === product);
    if (have) return say(KIND.PURCHASE, id, STATUS.OWNED, line(have));
    const status = state.next;
    state.next = STATUS.OK;
    if (status === STATUS.CANCELLED) return say(KIND.PURCHASE, id, status, "USER_CANCELED");
    if (status === STATUS.ERROR) return say(KIND.PURCHASE, id, status, "ERROR");
    state.tokens++;
    const p = { product, token: `fake-${state.tokens}`, order: `FAKE.${state.tokens}`, state: status === STATUS.PENDING ? 2 : 1, acknowledged: false, autoRenewing: subs, subs };
    owned.push(p);
    say(KIND.PURCHASE, id, status, line(p));
  };

  const store = (op, id, text) => {
    switch (op) {
      case 1: // query
        say(KIND.PRODUCTS, id, STATUS.OK, text.split("\n").flatMap((p) => catalog.filter((c) => c.product === p)).map(productLine).join("\n"));
        return 0;
      case 2: { // purchase
        const c = catalog.find((c) => c.product === text);
        if (!c) say(KIND.PURCHASE, id, STATUS.ERROR, "ITEM_UNAVAILABLE");
        else if (c.type === "subs") say(KIND.PURCHASE, id, STATUS.ERROR, "DEVELOPER_ERROR: a subscription needs subscribe");
        else buy(id, text, false);
        return 0;
      }
      case 3: { // finish
        const [how, token] = text.split("\t");
        const i = owned.findIndex((o) => o.token === token && o.state === 1);
        if (i < 0) return say(KIND.FINISH, id, STATUS.ERROR, "no such purchase"), 0;
        const c = catalog.find((c) => c.product === owned[i].product);
        if (how === "consume" && !(c && c.consumable)) return say(KIND.FINISH, id, STATUS.ERROR, "not a consumable"), 0;
        if (how === "consume") owned.splice(i, 1);
        else owned[i].acknowledged = true;
        say(KIND.FINISH, id, STATUS.OK, token);
        return 0;
      }
      case 4: // owned
        say(KIND.OWNED, id, STATUS.OK, owned.map(line).join("\n"));
        return 0;
      case 5: { // subscribe: product \t offer_token \t old_product \t old_token \t mode
        const [product, offerToken, oldProduct = "", oldToken = ""] = text.split("\t");
        if (!catalog.some((c) => c.product === product && c.type === "subs" && c.offerToken === offerToken)) return say(KIND.PURCHASE, id, STATUS.ERROR, "ITEM_UNAVAILABLE"), 0;
        if (oldToken) {
          const i = owned.findIndex((o) => o.product === oldProduct && o.token === oldToken);
          if (i < 0) return say(KIND.PURCHASE, id, STATUS.ERROR, "ITEM_NOT_OWNED"), 0;
          if (state.next === STATUS.OK) owned.splice(i, 1);
        }
        buy(id, product, true);
        return 0;
      }
      case 6: // manage
        state.managed.push(text);
        return 0;
      default:
        return -3;
    }
  };

  const ads = (op, id, text) => {
    switch (op) {
      case 1: say(KIND.CONSENT, id, STATUS.OK, "1\t1"); return 0; // can request, CONSENT_NOT_REQUIRED
      case 2: {
        const format = Number(text.split("\t")[0]);
        if (state.failNextLoad) { state.failNextLoad = false; say(KIND.LOAD, id, STATUS.ERROR, "no fill"); return 0; }
        loaded.add(format);
        say(KIND.LOAD, id, STATUS.OK);
        return 0;
      }
      case 3: {
        const format = Number(text);
        if (!loaded.has(format)) { say(KIND.SHOW, id, STATUS.ERROR, "not loaded"); return 0; }
        loaded.delete(format);
        state.adsShown++;
        say(KIND.SHOW, id, STATUS.OK, "shown");
        const end = () => {
          if (format === AD_REWARDED) say(KIND.SHOW, id, STATUS.OK, `reward\t${rewardAmount}\tcoins`);
          say(KIND.SHOW, id, STATUS.OK, "closed");
        };
        if (overlay) overlay(format).then(end, end);
        else end();
        return 0;
      }
      case 4: state.bannerShown = true; say(KIND.LOAD, id, STATUS.OK); return 0;
      case 5: state.bannerShown = false; return 0;
      default: return -3;
    }
  };

  const games = (op, id, bytes) => {
    const text = dec.decode(bytes);
    switch (op) {
      case 1: state.signedIn = true; say(KIND.SIGN_IN, id, STATUS.OK, text ? "fake-player\tfake-auth-code" : "fake-player"); return 0;
      case 2: if (!state.unlocked.includes(text)) state.unlocked.push(text); say(KIND.UNLOCK, id, STATUS.OK, text); return 0;
      case 3: { const [board, score] = text.split("\t"); state.scores.set(board, Number(score)); say(KIND.STAT, id, STATUS.OK, board); return 0; }
      case 4: {
        const nl = bytes.indexOf(10);
        if (nl < 0) return -3;
        const slot = dec.decode(bytes.subarray(0, nl));
        slots.set(slot, bytes.slice(nl + 1));
        say(KIND.SAVE_WRITE, id, STATUS.OK, slot);
        return 0;
      }
      case 5: say(KIND.SAVE_READ, id, slots.has(text) ? STATUS.OK : STATUS.NOT_FOUND, slots.get(text) ?? new Uint8Array(0)); return 0;
      case 6: return 0;
      default: return -3;
    }
  };

  return {
    state,
    /** The next purchase or subscribe answers with this status (STATUS.CANCELLED, PENDING or ERROR). */
    answerNext(status) { state.next = status; },
    /** Pay every pending purchase: each arrives as an id 0 KIND.PURCHASE packet. */
    completePending() {
      let n = 0;
      for (const p of owned) if (p.state === 2) { p.state = 1; say(KIND.PURCHASE, 0, STATUS.OK, line(p)); n++; }
      return n;
    },
    /** The player cancelled the subscription in the store: still owned, no longer renewing. */
    cancel(product) { const p = owned.find((o) => o.product === product && o.subs); if (p) p.autoRenewing = false; return !!p; },
    /** The paid period ended: the subscription leaves `owned`. */
    expire(product) { const i = owned.findIndex((o) => o.product === product); if (i >= 0) owned.splice(i, 1); return i >= 0; },
    failNextLoad() { state.failNextLoad = true; },
    available(svc) { return svc >= SVC_STORE && svc <= SVC_REVIEW ? 2 : 0; },
    request(svc, op, id, bytes) {
      state.requests++;
      if (svc === SVC_STORE) return store(op, id, dec.decode(bytes));
      if (svc === SVC_ADS) return ads(op, id, dec.decode(bytes));
      if (svc === SVC_GAMES) return games(op, id, bytes);
      if (svc === SVC_REVIEW) { state.reviews++; say(KIND.REVIEW, id, STATUS.OK, "done"); return 0; }
      return -5;
    },
  };
}

/** A stand-in ad for the browser: a full-page panel with a close button; resolves when it is closed. */
export function domAdOverlay(doc = globalThis.document) {
  return (format) => new Promise((resolve) => {
    const d = doc.createElement("div");
    d.id = "fake-ad";
    d.style.cssText = "position:fixed;inset:0;z-index:1000;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:16px;background:#111c;color:#fff;font:20px system-ui";
    d.textContent = format === AD_REWARDED ? "Fake rewarded ad (?services=fake)" : "Fake interstitial ad (?services=fake)";
    const b = doc.createElement("button");
    b.id = "fake-ad-close";
    b.textContent = "Close";
    b.style.cssText = "font:18px system-ui;padding:8px 20px";
    b.onclick = () => { d.remove(); resolve(); };
    d.appendChild(b);
    doc.body.appendChild(d);
  });
}
