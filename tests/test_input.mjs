// The input action map end to end through the wasm64 app under node (ludens-engine #117), no WebGPU:
// analog axes, gamepad and on-screen pad events, rebinding with conflicts, the profile saved through os_file_write, and a second
// instance of the module started on the same storage that restores it through os_file_read_request / os_poll.
// usage: node --experimental-strip-types tests/test_input.mjs build/app.wasm <ludens-wasm-rt host.mjs> <wgpu-mojo dir> <miniaudio-mojo dir>

const [wasm, hostMjs, wgpuDir, maDir] = process.argv.slice(2);
const { bootApp } = await import(new URL("../scripts/node_app.mjs", import.meta.url));
const { memoryStorage } = await import(new URL("../shell/web/os_host.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { ACTION, EV, keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));
const { LookDrag } = await import(new URL("../shell/web/pad.ts", import.meta.url));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));
const storage = memoryStorage(); // survives the "restart": the page's origin-private file system in a browser

/** A fresh module instance (a restart) over the shared storage, the game running, its hook. */
async function boot() {
  const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir, storage });
  const [ptr, len] = rt.str_in("#canvas");
  const app = rt.call("app_init", ptr, len, 640, 480);
  if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
  const game = createGameHook({ rt, app, keyCode });
  game.configure(0, "bare");
  game.rt = rt; game.app = app; // for the frame-stats checks below
  return game;
}
const run = async (game, n) => { for (let i = 0; i < n; i++) { game.step(1, false); await tick(); } }; // a tick lets os results queue between frames
const pos = (game) => game.state().ball.pos;
const moved = async (game, hold, n = 30) => { // the ball's displacement after n frames of `hold`, from a fresh start
  game.configure(0, "bare");
  const p0 = pos(game);
  hold();
  await run(game, n);
  game.releaseAll();
  game.axis(0, 0, 0); game.axis(0, 1, 0);
  const p1 = pos(game);
  return [p1[0] - p0[0], p1[2] - p0[2]]; // x right, z toward the camera (forward is -z at yaw 0)
};

let game = await boot();
await run(game, 3);
check(game.prompt("jump", "keyboard") === "Space" && game.prompt("jump", "gamepad") === "A" && game.prompt("move.up", "keyboard") === "W", "prompt(): Space, A and W by default");

// #379: the first look drag of an app that has seen no cursor (a phone), as shell/web/app.ts sends it: 150 px in five frames
{
  const input = (kind, action, x, y) => game.rt.call("app_input", game.app, kind, 0, action, 0, x, y);
  const drag = new LookDrag((x, y) => input(EV.CURSOR_POS, 0, x, y), (down, x, y) => input(EV.MOUSE_BUTTON, down ? ACTION.DOWN : ACTION.UP, x, y));
  const turn = async () => { // the yaw (a float32 in the game) after each of the five frames, from where it was
    const y0 = game.state().yaw, out = [];
    for (let k = 0; k < 5; k++) { drag.look(30, 0); await run(game, 1); out.push(game.state().yaw - y0); }
    drag.end(); await run(game, 1);
    return out;
  };
  const first = await turn(), second = await turn();
  const show = (v) => v.map((n) => n.toFixed(4)).join(" ");
  check(first[0] !== 0 && first.every((v, k) => Math.abs(v - second[k]) < 1e-6 && Math.abs(v - first[0] * (k + 1)) < 1e-6), `the first look drag turns as much as the second, from its first frame: ${show(first)} / ${show(second)} rad`);
  const y1 = game.state().yaw;
  drag.place(620, 400); input(EV.MOUSE_BUTTON, ACTION.DOWN, 620, 400); await run(game, 1);
  input(EV.MOUSE_BUTTON, ACTION.UP, 620, 400); await run(game, 1);
  check(game.state().yaw === y1, `a tap 470 px from where the drag ended does not turn the camera (${(game.state().yaw - y1).toFixed(4)} rad)`);
  game.configure(0, "bare");
}
check(game.prompt("jump", "mouse") === "", "prompt(): no mouse binding gives an empty string");

// analog axes: the stick pushed 60 % right moves at (0.6 - 0.2) / 0.8 = 50 % of full speed; 15 % (inside the dead zone) does not move
const full = await moved(game, () => game.hold("KeyD"));
const half = await moved(game, () => game.axis(0, 0, 0.6));
check(full[0] > 0.5 && Math.abs(half[0] / full[0] - 0.5) < 0.03, `stick x = 0.6 moves at ${(half[0] / full[0]).toFixed(3)} of the key's distance (0.5 expected): ${half[0].toFixed(3)} vs ${full[0].toFixed(3)} m`);
const drift = await moved(game, () => { game.axis(0, 0, 0.1); game.axis(0, 1, 0.1); });
check(Math.hypot(...drift) < 1e-6, `a stick resting at (0.1, 0.1) moves nothing: ${drift.map((v) => v.toFixed(6)).join(", ")}`);
const up = await moved(game, () => game.axis(0, 1, -1));
check(up[1] < -0.5 && Math.abs(up[0]) < 1e-6, `stick up (y = -1) moves forward (-z): ${up.map((v) => v.toFixed(3)).join(", ")}`);
const vpad = await moved(game, () => game.axis(3, 0, 1));
check(Math.abs(vpad[0] - full[0]) < 0.02, "the on-screen pad's stick (device 3) moves like the key");
const dpad = await moved(game, () => game.padButton(0, 15, true));
check(Math.abs(dpad[0] - full[0]) < 0.02, "gamepad d-pad right (button 15) moves like the key");
game.padButton(0, 15, false);

// a gamepad button jumps; the jump count is in the state
game.configure(0, "bare");
await run(game, 60);
const j0 = game.state().jumps;
game.padButton(0, 0, true); await run(game, 1); game.padButton(0, 0, false);
await run(game, 5);
check(game.state().jumps === j0 + 1, "gamepad button 0 (A) jumps once");

// physical keys: the DOM code names the position, never the character, so the same code moves the same on any layout
const k1 = await moved(game, () => game.hold("KeyW"));
check(k1[1] < -0.5, "KeyW (the key at W's position, whatever it is labelled) moves forward");

// rebinding: conflicts, then a taken key, then the profile in storage
let r = game.rebind("jump key:KeyW");
check(r.ok === false && r.conflicts.join() === "move.up", `jump to W is refused, W is move.up: ${JSON.stringify(r)}`);
r = game.rebind("jump key:KeyJ");
check(r.ok === true, "jump to J is applied");
await tick();
check(storage.files.has("profile/actions.txt"), "the profile is in storage after a rebind");
check(new TextDecoder().decode(storage.files.get("profile/actions.txt")) === "ludens-profile 1\nset jump.main key:KeyJ pad:b0 vpad:b0\n", `profile text: ${JSON.stringify(new TextDecoder().decode(storage.files.get("profile/actions.txt") ?? new Uint8Array()))}`);
r = game.rebind("move.up key:KeyI");
check(r.ok === true, "move.up to I is applied");
check(game.prompt("jump", "keyboard") === "J" && game.prompt("move.up", "keyboard") === "I", "the prompts follow the rebinding: J and I");
game.configure(0, "bare");
await run(game, 60);
const jb = game.state().jumps;
game.press("Space"); await run(game, 3);
check(game.state().jumps === jb, "Space no longer jumps");
game.press("KeyJ"); await run(game, 3);
check(game.state().jumps === jb + 1, "J jumps");
const ki = await moved(game, () => game.hold("KeyI"));
const kw = await moved(game, () => game.hold("KeyW"));
check(ki[1] < -0.5 && Math.hypot(...kw) < 1e-6, "I moves forward and W no longer does");

// restart: a new module instance over the same storage restores the bindings, with no rebind call
game = await boot();
await run(game, 5);
check(game.prompt("jump", "keyboard") === "J" && game.prompt("move.up", "keyboard") === "I", "after a restart the prompts are J and I (restored from storage)");
const ki2 = await moved(game, () => game.hold("KeyI"));
const kw2 = await moved(game, () => game.hold("KeyW"));
check(ki2[1] < -0.5 && Math.hypot(...kw2) < 1e-6, "after a restart I moves forward and W does not");
game.configure(0, "bare");
await run(game, 60);
const jr = game.state().jumps;
game.press("KeyJ"); await run(game, 3);
check(game.state().jumps === jr + 1, "after a restart J jumps");

// take, then restart: jump takes P from pause (P is pause's default), the saved profile restores both
game.resetBindings();
await tick();
r = game.rebind("jump key:KeyP take");
check(r.ok === true, "jump takes KeyP from pause");
await tick();
game = await boot();
await run(game, 5);
check(game.prompt("jump", "keyboard") === "P" && game.prompt("pause", "keyboard") === "Esc", "after a restart jump is on P and pause keeps Esc only");
game.configure(0, "bare");
await run(game, 60);
const jp = game.state().jumps;
game.press("KeyP"); await run(game, 3);
check(game.state().jumps === jp + 1 && game.state().paused === false, "after a restart P jumps and does not pause");

// a profile row that is wrong does not stop the others from loading
const enc = new TextEncoder();
await storage.write("profile/actions.txt", enc.encode("ludens-profile 1\nset jump.main key:KeyQ\nset nothing.main key:KeyX\nset move.up key:Nope\n"));
game = await boot();
await run(game, 5);
check(game.prompt("jump", "keyboard") === "Q" && game.prompt("move.up", "keyboard") === "W", "a hand-edited profile: the good row applies, the unknown action and key are skipped");

game.resetBindings();
await tick();
check(new TextDecoder().decode(storage.files.get("profile/actions.txt")) === "ludens-profile 1\n" && game.prompt("jump", "keyboard") === "Space", "resetBindings puts the defaults back and rewrites the profile");

// player settings (#197): written to the profile after the bindings, read back by a second instance (which rewrites them unchanged)
check(game.rebind("look.invert_y on").ok && game.rebind("look.sensitivity 1.5").ok, "rebind() takes settings: look.invert_y on, look.sensitivity 1.5");
await tick(); // the second write waits for the first: os_host runs storage calls in order (#427)
const withSettings = new TextDecoder().decode(storage.files.get("profile/actions.txt"));
check(withSettings === "ludens-profile 1\nset look.invert_y on\nset look.sensitivity 1.5\n", `the profile has the two setting rows: ${JSON.stringify(withSettings)}`);
game = await boot();
await run(game, 5);
check(game.rebind("jump key:KeyJ").ok, "a second instance rebinds jump");
await tick();
const reread = new TextDecoder().decode(storage.files.get("profile/actions.txt"));
check(reread === "ludens-profile 1\nset jump.main key:KeyJ pad:b0 vpad:b0\nset look.invert_y on\nset look.sensitivity 1.5\n", `the second instance read the settings back and keeps them: ${JSON.stringify(reread)}`);
let refused = false;
try { game.rebind("look.invert_y maybe"); } catch { refused = true; }
check(refused, "a bad setting value is refused");
game.resetBindings();
await tick();
check(new TextDecoder().decode(storage.files.get("profile/actions.txt")) === "ludens-profile 1\n", "resetBindings also puts the settings back");

// event times (#209): a press sent with its time reaches the game as press_ms, the same number the native test gets for it
// (tests/game_input.mojo: 7.5 ms); a press with no time reads 0; the next frame has none
game.configure(0, "bare");
await run(game, 2);
game.pressAt("Space", 7.5);
game.step(1, false);
const t1 = game.actionMs("jump");
game.step(1, false);
const t2 = game.actionMs("jump");
game.press("Space");
game.step(1, false);
const t3 = game.actionMs("jump");
check(t1 === 7.5 && t2 === -1 && t3 === 0, `press_ms through app_input_at: ${t1} (7.5), next frame ${t2} (-1), a press with no time ${t3} (0)`);
check(game.actionMs("nothing") === -2, "actionMs of an unknown action is -2");

// input to frame (#200): a press 5 ms into a 1/60 s window is 11.67 ms old when the frame starts, plus the frame's own time
{
  const { rt, app } = game;
  const stats = () => {
    const p = rt.alloc((16 * 6 + 7 * 3) * 8);
    rt.call("app_frame_stats", app, p);
    const v = Array.from(new BigUint64Array(rt.mem(), Number(p), 16 * 6 + 7 * 3), Number);
    rt.free(p);
    return { input: v.slice(15 * 6, 16 * 6), long: v.slice(16 * 6 + 6 * 3, 16 * 6 + 7 * 3) }; // avg p50 p95 p99 max count; last avg max
  };
  const before = stats().input[5];
  for (let k = 0; k < 10; k++) {
    if (k % 2 === 0) game.pressAt("Space", 5);
    rt.call("app_frame", app, 1 / 60);
  }
  const s = stats();
  const p50 = s.input[1] / 1e6, mx = s.input[4] / 1e6;
  check(s.input[5] - before === 5, `5 presses in 10 frames give 5 input samples (${s.input[5] - before})`);
  check(p50 >= 11.66 && mx < 16.67, `input to frame p50 ${p50.toFixed(3)} ms, max ${mx.toFixed(3)} ms: in [11.67, 16.67) (the frame after the press)`);
  rt.call("app_frame", app, 0.03);
  rt.call("app_frame", app, 1 / 60);
  check(stats().long[0] === 1, `one 30 ms interval (over 1.5 x 16.67 ms) is one long frame (${stats().long[0]})`);
}

console.log(`test_input: ${passed} / ${passed + failed} checks`);
process.exitCode = failed ? 1 : 0;  // not process.exit: node 24 can deadlock in it (scripts/node_app.mjs)
