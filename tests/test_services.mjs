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
const ACT = { NONE: 0, QUERY: 1, BUY_COINS: 2, SUBSCRIBE: 3, OWNED: 4, REWARDED_AD: 5, PLAY_GAMES: 6, CLOUD: 7, REVIEW: 8, UPGRADE: 9, MANAGE: 10, MISSING: 11 };

async function start(withFake) {
  let os, fake = null;
  const services = withFake ? (push) => (fake = createFakeServices(push)) : null;
  const rt = await instantiate(readFileSync(wasm), { libs: [(r) => (os = createOsImports(r, { storage: memoryStorage(), services }))] });
  const h = rt.call("p_new");
  const frame = (a = ACT.NONE) => rt.call("p_frame", h, a);
  const state = () => {
    const n = rt.call("p_state", h);
    const text = rt.str(rt.call("p_text_ptr", h), n);
    return Object.fromEntries(text.split(" ").map((kv) => { const i = kv.indexOf("="); return [kv.slice(0, i), kv.slice(i + 1)]; }));
  };
  return { os, fake, frame, state };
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

console.log(`services: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
