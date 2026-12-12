// The wasm app under node, attached to a relay like the page with ?attach= (shell/web/attach.mjs, ludens-engine #13). No WebGPU
// and no animation loop: the game moves only on `tick` lines. Exits after answering `quit`.
// usage: node --experimental-strip-types attach_node.mjs app.wasm host.mjs wgpu-dir ma-dir ws://127.0.0.1:<port>
const [wasm, hostMjs, wgpuDir, maDir, url] = process.argv.slice(2);
const { bootApp } = await import(new URL("./node_app.mjs", import.meta.url));
const { createGameHook } = await import(new URL("../shell/web/game_hook.mjs", import.meta.url));
const { createSession, attach } = await import(new URL("../shell/web/attach.mjs", import.meta.url));
const { keyCode } = await import(new URL("../shell/web/keys.ts", import.meta.url));
const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir });

const [ptr, len] = rt.str_in("#canvas");
const app = rt.call("app_init", ptr, len, 640, 480);
if (app === 0n) throw new Error("app_init returned 0");
if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
const game = createGameHook({ rt, app, keyCode });
let paused = false;
const session = createSession({ game, isPaused: () => paused, setPaused: (p) => { paused = p; }, step: (n) => game.step(n, false) });
let link;
const quitting = {
  answer(line) {
    const reply = session.answer(line);
    if (line.trim() === "quit") setTimeout(() => { link.close(); process.exit(0); }, 50);
    return reply;
  },
};
link = attach(url, quitting, { retryMs: 200, log: (m) => console.error(m) });
