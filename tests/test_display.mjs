// Display settings through the wasm64 app under node (ludens-engine #215, game/display.mojo): what the web shell reports it
// can do, DEV_UNSUPPORTED for the rest, the rows in the profile file, a second instance reading them back, a profile from a
// platform that can do more, and the fps cap's frame pattern on a 144 Hz display.
// usage: node --experimental-strip-types tests/test_display.mjs build/app.wasm <ludens-wasm-rt host.mjs> <wgpu-mojo dir> <miniaudio-mojo dir>

const [wasm, hostMjs, wgpuDir, maDir] = process.argv.slice(2);
const { bootApp } = await import(new URL("../scripts/node_app.mjs", import.meta.url));
const { memoryStorage } = await import(new URL("../shell/web/os_host.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));
const WEB_CAPS = 1 | 4 | 16; // fullscreen, scale, fps: what shell/web/app.ts reports
const PROFILE = "profile/actions.txt";

async function boot(storage, caps) {
  const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage });
  const [ptr, len] = rt.str_in("#canvas");
  const app = rt.call("app_init", ptr, len, 640, 480);
  const game = createGameHook({ rt, app, keyCode });
  game.displayCaps(caps);
  if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
  game.configure(7, "arena");
  for (let i = 0; i < 5; i++) { game.step(1, false); await tick(); }
  return game;
}
const profileText = (s) => (s.files.has(PROFILE) ? new TextDecoder().decode(s.files.get(PROFILE)) : "");

const storage = memoryStorage();
const g = await boot(storage, WEB_CAPS);
const d0 = g.displayState();
check(d0.window === "windowed" && d0.scale === 100 && d0.vsync === true && d0.fps === 0 && d0.caps === WEB_CAPS, `defaults: ${JSON.stringify(d0)}`);
check(!profileText(storage).includes("display "), "no display rows while every setting is at its default");
const rc = {
  scale: g.display("scale 75"), fps: g.display("fps 60"), full: g.display("window fullscreen"),
  border: g.display("window borderless"), vsync: g.display("vsync off"), bad: g.display("fps 45"), low: g.display("scale 40"),
  vsyncOn: g.display("vsync on"),
};
check(rc.scale === 0 && rc.fps === 0 && rc.full === 0 && rc.vsyncOn === 0, `scale 75, fps 60, fullscreen, vsync on: applied ${JSON.stringify(rc)}`);
check(rc.border === -5 && rc.vsync === -5, "borderless and vsync off: DEV_UNSUPPORTED (-5) on the web");
check(rc.bad === -3 && rc.low === -3, "fps 45 and scale 40: DEV_INVALID (-3)");
const d1 = g.displayState();
check(d1.window === "fullscreen" && d1.scale === 75 && d1.fps === 60 && d1.vsync === true, `state after: ${JSON.stringify(d1)}`);
for (let i = 0; i < 3; i++) { g.step(1, false); await tick(); }
const text = profileText(storage);
check(text.includes("display window fullscreen\ndisplay scale 75\ndisplay fps 60\n"), `profile rows: ${JSON.stringify(text)}`);

const second = await boot(storage, WEB_CAPS);
const d2 = second.displayState();
check(d2.window === "fullscreen" && d2.scale === 75 && d2.fps === 60, `a second instance reads them from the profile: ${JSON.stringify(d2)}`);
second.access("shake 40");
for (let i = 0; i < 3; i++) { second.step(1, false); await tick(); }
check(profileText(storage).includes("access shake 40\ndisplay window fullscreen\n"), "changing an access setting keeps the display rows");

// a profile written by a platform that can do borderless and vsync off, read on the web
const other = memoryStorage();
await other.write(PROFILE, new TextEncoder().encode("ludens-profile 1\ndisplay window borderless\ndisplay vsync off\ndisplay fps 30\n"));
const web = await boot(other, WEB_CAPS);
const d3 = web.displayState();
check(d3.window === "windowed" && d3.vsync === true && d3.fps === 30, `rows this platform cannot do keep their defaults, the rest apply: ${JSON.stringify(d3)}`);

g.resetDisplay();
for (let i = 0; i < 3; i++) { g.step(1, false); await tick(); }
check(JSON.stringify(g.displayState()) === JSON.stringify(d0) && !profileText(storage).includes("display "), "resetDisplay: defaults, display rows gone");

// fps cap on a 144 Hz display: 10 s of refreshes with +-0.5 ms jitter
const fresh = await boot(memoryStorage(), WEB_CAPS);
let start = 100000;
for (const [cap, hz, want] of [[60, 144, 600], [30, 144, 300], [120, 144, 1200], [60, 60, 600], [120, 60, 600]]) {
  fresh.display(`fps ${cap}`);
  const period = 1000 / hz;
  let drawn = 0, maxGap = 0, lastDrawn = -1, t = start;
  for (let i = 0; i < hz * 10; i++) {
    const now = t + i * period + ((i * 7919) % 11 - 5) * 0.1;
    if (fresh.frameDue(now, period)) { drawn++; if (lastDrawn >= 0) maxGap = Math.max(maxGap, i - lastDrawn); lastDrawn = i; }
  }
  start += 20000;
  check(Math.abs(drawn - want) <= 2, `fps ${cap} on ${hz} Hz: ${drawn} frames in 10 s (want ${want}), longest gap ${maxGap} refreshes`);
}

console.log(`test_display: ${passed} / ${passed + failed} checks`);
process.exitCode = failed ? 1 : 0;  // not process.exit: node 24 can deadlock in it (scripts/node_app.mjs)
