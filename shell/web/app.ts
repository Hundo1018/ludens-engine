// Web shell: instantiate the one wasm64 module, drive it from requestAnimationFrame, feed DOM input in,
// and keep an AudioWorklet ring filled from app_audio_render.
import { instantiate } from "./host.mjs";
import { createImports as wgpuImports } from "./webgpu_host.mjs";
import { Runtime } from "./webgpu_runtime.mjs";
import * as miniaudio from "./miniaudio_host.mjs";
import * as net from "./net_host.mjs";
import { createGameHook } from "./game_hook.mjs";
import { createPageMods } from "./mods_page.mjs";
import { attach, createSession } from "./attach.mjs";
import { browserTextInput, createOsImports, opfsStorage } from "./os_host.mjs";
import { createFakeServices, domAdOverlay } from "./services_fake.mjs";
import { withViewRefs } from "./view_refs.mjs";
import { record } from "./record.js";
import { ACTION, BUTTONS, EV, keyCode } from "./keys.js";
import { explain, type Explained } from "./unsupported.js";
import { LookDrag, PadInput, VPAD_DEVICE, padButtonKey, type Sink } from "./pad.js";
import type { PadLayout } from "./vpad.js";
import { mountVirtualPad } from "./vpad_view.js";
import { mountBugView, type BugHook } from "./bug_view.js";
import type { AppExports } from "./exports";

const SAMPLE_RATE = 48000;
const CAPACITY = 8192; // ring size in frames
const TARGET_FRAMES = 6144; // how far ahead of playback to render
const BLOCK = 128;

interface Stats {
  started: boolean;
  frames: number;
  contacts: number;
  bodies: number;
  boundary?: { exports: number; imports: number; webgpu: number; names: Record<string, number> };
  played: number;
  underruns: number;
  rendered: number;
  audioStarts: number;
  exported?: number; // files the game asked to save and the page offered as downloads
  bug?: unknown; // the report view with ?report (bug_view.ts)
  photos?: number; // photo-mode captures offered as downloads (#146)
  lastPhoto?: Uint8Array; // the latest of them, a PNG file, for scripts/game_screenshot.mjs
  padLog: string[]; // what the virtual pad last sent (the newest 64 events), for the touch check
  error: string;
}
declare global {
  interface Window {
    shell: Stats & { app?: bigint; x?: AppExports; rt?: unknown };
  }
}
const stats: Window["shell"] = (window.shell = {
  started: false, frames: 0, contacts: 0, bodies: 0, played: 0, underruns: 0, rendered: 0, audioStarts: 0, padLog: [], error: "",
});

// ?selftest only: count what crosses the JS boundary. `imports` are wasm -> JS calls (wgpu* entries into the
// translator), `webgpu` are the browser WebGPU API calls the translator makes in turn.
const SELFTEST = location.search.includes("selftest");
const calls = { imports: 0, webgpu: 0, names: {} as Record<string, number> };
function countImports(env: Record<string, (...a: unknown[]) => unknown>) {
  if (!SELFTEST) return env;
  for (const [k, fn] of Object.entries(env)) {
    env[k] = (...a: unknown[]) => { calls.imports++; calls.names[k] = (calls.names[k] ?? 0) + 1; return fn(...a); };
  }
  return env;
}
function countWebGPU() {
  if (!SELFTEST) return;
  for (const name of ["GPU", "GPUAdapter", "GPUDevice", "GPUQueue", "GPUCommandEncoder", "GPURenderPassEncoder", "GPUComputePassEncoder", "GPUCanvasContext", "GPUTexture", "GPUBuffer"]) {
    const proto = (globalThis as any)[name]?.prototype;
    if (!proto) continue;
    for (const k of Object.getOwnPropertyNames(proto)) {
      const d = Object.getOwnPropertyDescriptor(proto, k);
      if (k === "constructor" || typeof d?.value !== "function") continue;
      proto[k] = function (this: unknown, ...a: unknown[]) { calls.webgpu++; return d.value.apply(this, a); };
    }
  }
}

const json = async (u: string) => (await fetch(u)).json();

// ?ws=<url> opens the net_* WebSocket; ?selftest=net:<port> opens ws://127.0.0.1:<port>.
const params = new URLSearchParams(location.search);
const wsUrl = params.get("ws") ?? (/^net.*:(\d+)$/.exec(params.get("selftest") ?? "") ? "ws://127.0.0.1:" + /:(\d+)$/.exec(params.get("selftest")!)![1] : "");

// ?services=fake answers the store, ad, Play Games and review requests with shell/web/services_fake.mjs (docs/store-ads.md);
// its controls (answerNext, completePending, cancel, expire, failNextLoad, state) are window.ludensServices.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
// #147: ?collector=<url> is where telemetry batches and crash reports are POSTed (docs/telemetry.md). A page without one sends
// nothing and never shows the consent screen; a game's own page sets its collector here.
const collectorUrl = params.get("collector") ?? "";
const fakeServices = params.get("services") === "fake" ? (push: any) => ((window as any).ludensServices = createFakeServices(push, { overlay: domAdOverlay() })) : null;

async function boot(canvas: HTMLCanvasElement) {
  countWebGPU();
  if (wsUrl) net.connect(wsUrl);
  const [layout, enums, bytes] = await Promise.all([
    json("./webgpu_layout.json"), json("./webgpu_enum_strings.json"),
    fetch("./app.wasm").then((r) => r.arrayBuffer()),
  ]);
  const wrt = new Runtime(layout, enums);
  // #147: a throw out of app_frame is written as a crash report (shell/web/crash_host.mjs) when the module has armed one.
  let osHost = undefined as { crash: { capture(e: unknown): Promise<Uint8Array | null> }; telemetry: object } | undefined;
  // wgpu's createImports returns the flat env table; the shared host wants {namespace: table}.
  const rt = await instantiate(bytes, { libs: [() => ({ env: countImports(withViewRefs(wgpuImports(wrt))) }), miniaudio, net, (r) => (osHost = createOsImports(r, { storage: opfsStorage(), textInput: browserTextInput({ canvas }), services: fakeServices, collector: collectorUrl || null }))] });
  wrt.attach(rt);
  const x = rt.exports as unknown as AppExports;
  const [sel, len] = rt.str_in("#" + canvas.id);
  const app = x.app_init(sel, len, canvas.width, canvas.height);
  if (app === 0n) throw new Error("app_init failed");
  // #147: the build id telemetry and crash reports carry: the first 16 hex digits of app.wasm's SHA-256, the key its source map
  // is kept under (scripts/wasm_sourcemap.py). No crypto.subtle (a plain-http page that is not localhost): "unknown".
  try {
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    const id = new TextEncoder().encode(Array.from(digest.slice(0, 8), (b) => b.toString(16).padStart(2, "0")).join(""));
    const ip = rt.alloc(id.length);
    rt.put(ip, id);
    x.app_set_build_id(app, ip, BigInt(id.length));
    rt.free(ip);
  } catch (e) {
    console.warn("build id not set: " + String(e));
  }
  // #116: the HUD's SDF font (assets/fonts, copied to ./font.lfont by build_web.py), loaded only for the game: ?selftest and
  // ?demo pages draw no text and do not fetch it (except ?selftest=uicount-N, which counts the text pass too). A failed load is
  // logged and the game runs without text.
  if ((!location.search.includes("selftest") && !location.search.includes("demo")) || location.search.includes("selftest=uicount-")) {
    try {
      const res = await fetch("./font.lfont");
      if (!res.ok) throw new Error("font.lfont: HTTP " + res.status);
      const fontBytes = new Uint8Array(await res.arrayBuffer());
      const fontPtr = rt.alloc(fontBytes.length);
      rt.put(fontPtr, fontBytes);
      const fontOk = x.app_load_font(app, fontPtr, BigInt(fontBytes.length));
      rt.free(fontPtr);
      if (fontOk !== 0) throw new Error("app_load_font returned " + fontOk);
    } catch (e) {
      console.warn("HUD font not loaded, text is not drawn: " + String(e));
    }
  }
  // #120: the music loops and the track list (assets/audio, copied to ./audio/ with audio-LICENSE.txt by build_web.py), loaded for the
  // game only. audio/index.txt lists the files, the clips first and music.music last; the module decodes them. A failed load is logged
  // and the game runs without music.
  const toWasm = (b: Uint8Array) => { const p = rt.alloc(Math.max(1, b.length)); rt.put(p, b); return p; };
  const sendAudio = (name: string, data: Uint8Array) => {
    const n = new TextEncoder().encode(name), np = toWasm(n), dp = toWasm(data);
    const rc = x.app_load_audio(app, np, BigInt(n.length), dp, BigInt(data.length));
    rt.free(np); rt.free(dp);
    if (rc !== 0) throw new Error("app_load_audio(" + name + ") returned " + rc);
  };
  const playMusic = (name: string) => {
    const n = new TextEncoder().encode(name), np = toWasm(n);
    const rc = x.app_music(app, np, BigInt(n.length));
    rt.free(np);
    return rc;
  };
  if (!location.search.includes("selftest") && !location.search.includes("demo")) {
    try {
      const list = (await (await fetch("./audio/index.txt")).text()).split("\n").filter(Boolean);
      for (const name of list) {
        const res = await fetch("./audio/" + name);
        if (!res.ok) throw new Error(name + ": HTTP " + res.status);
        sendAudio(name, new Uint8Array(await res.arrayBuffer()));
      }
      if (!params.has("nomusic")) playMusic("calm");
    } catch (e) {
      console.warn("music not loaded: " + String(e));
    }
  }
  // #12: the scene's packed assets (`ludens pack`, or `ludens build --target web` in a project): assets/index.txt has one
  // `<name> <file> <bytes>` line per asset. A .lmesh goes through app_load_mesh (its mesh_id is 2 + its place among the
  // meshes; GameMode.on_mesh hears it), a .lsound / .mp3 / .flac through app_load_audio as `<name>.<kind>`; other kinds wait
  // for the game to say whether it reads them itself (GameMode.wants_asset, below) and are else skipped. No index (a build outside a project) is not an error; ?nopack skips it (to compare a frame without the pack).
  // shell/native/w2c_host.c load_pack does the same.
  const packed = { meshes: 0, sounds: 0, assets: 0, skipped: 0, failed: 0 };
  const others: { name: string, file: string, bytes: number }[] = [];
  const fetchPacked = async (file: string, bytes: number) => {
    const r = await fetch("./assets/" + file);
    if (!r.ok) throw new Error("HTTP " + r.status);
    const data = new Uint8Array(await r.arrayBuffer());
    if (data.length !== bytes) throw new Error(data.length + " bytes, the index says " + bytes);
    return data;
  };
  if (!location.search.includes("selftest") && !location.search.includes("demo") && !params.has("nopack")) {
    const res = await fetch("./assets/index.txt").catch(() => null);
    if (res && res.ok) {
      for (const line of (await res.text()).split("\n").filter(Boolean)) {
        const [name, file, bytes] = line.split(" ");
        const kind = file.slice(file.lastIndexOf(".") + 1);
        const mesh = kind === "lmesh", sound = kind === "lsound" || kind === "mp3" || kind === "flac";
        if (!mesh && !sound) { others.push({ name: name + "." + kind, file, bytes: Number(bytes) }); continue; }
        try {
          const data = await fetchPacked(file, Number(bytes));
          if (mesh) {
            const n = new TextEncoder().encode(name), np = toWasm(n), dp = toWasm(data);
            const id = x.app_load_mesh(app, np, BigInt(n.length), dp, BigInt(data.length));
            rt.free(np); rt.free(dp);
            if (id < 0) throw new Error("app_load_mesh returned " + id);
            packed.meshes++;
          } else {
            sendAudio(name + "." + kind, data);
            packed.sounds++;
          }
        } catch (e) {
          packed.failed++;
          console.warn("packed asset " + name + " (" + file + ") not loaded: " + String(e));
        }
      }
    }
  }
  Object.defineProperty(stats, "packed", { value: packed, enumerable: false, configurable: true });
  Object.defineProperty(stats, "meshSceneHash", { value: () => BigInt.asUintN(64, x.app_mesh_scene_hash(app)).toString(), enumerable: false, configurable: true });
  // #370: the licenses screen (ui/licenses.mojo) shows what build_web.py writes beside the page: THIRD_PARTY_NOTICES.txt, then the
  // font's and the music's own license files. The demo opens it with L, Select or the pad's (c) button (game/data/demo.actions
  // `licenses`); a game opens it with GameMode.licenses_request. A file that is missing is skipped and logged.
  if (!location.search.includes("selftest") && !location.search.includes("demo")) {
    for (const name of ["THIRD_PARTY_NOTICES.txt", "font-LICENSE.txt", "audio-LICENSE.txt"]) {
      try {
        const res = await fetch("./" + name);
        if (!res.ok) throw new Error("HTTP " + res.status);
        const data = new Uint8Array(await res.arrayBuffer()), n = new TextEncoder().encode(name), np = toWasm(n), dp = toWasm(data);
        x.app_load_notices(app, np, BigInt(n.length), dp, BigInt(data.length));
        rt.free(np); rt.free(dp);
      } catch (e) {
        console.warn(name + " not loaded for the licenses screen: " + String(e));
      }
    }
  }
  // Volume per bus (0 master, 1 music, 2 sfx, 3 ambience, 4 ui, 5 voice; dB, mute: the accessibility menu's settings), the music
  // track (changes at the next bar line) and the master bus loudness in LUFS (0 momentary, 1 integrated).
  Object.defineProperty(stats, "setBus", { value: (bus: number, db: number, mute = false) => x.app_set_bus(app, bus, db, mute ? 1 : 0), enumerable: false, configurable: true });
  Object.defineProperty(stats, "music", { value: playMusic, enumerable: false, configurable: true });
  Object.defineProperty(stats, "loudness", { value: (which = 0) => x.app_loudness(app, which), enumerable: false, configurable: true });
  // Safe-area insets from the browser (CSS px -> canvas px), text scale and language from ?textscale=, ?lang=, ?pseudo and
  // ?safe=l,t,r,b (CSS px, for testing). setUi() changes them at run time.
  const ui = { textScale: Number(params.get("textscale") ?? 1), lang: params.get("lang") ?? navigator.language, pseudo: params.has("pseudo") };
  // Two hidden boxes, as large as the insets of one corner each. A phone reports its camera cut-out on its own, after the resize
  // to fullscreen, and moves it to the other side with no resize when it is turned over, so the boxes are watched.
  const insetBox = (across: string, down: string) => {
    const e = document.createElement("div");
    e.style.cssText = `position:fixed;left:0;top:0;visibility:hidden;width:env(safe-area-inset-${across},0px);height:env(safe-area-inset-${down},0px)`;
    document.body.append(e);
    return e;
  };
  const insets = [insetBox("left", "top"), insetBox("right", "bottom")];
  const applyUi = () => {
    let [l, t, r, b] = insets.flatMap((e) => { const cs = getComputedStyle(e); return [parseFloat(cs.width), parseFloat(cs.height)]; });
    const forced = params.get("safe");
    if (forced) [l, t, r, b] = forced.split(",").map(Number);
    const k = canvas.clientWidth > 0 ? canvas.width / canvas.clientWidth : 1;
    x.app_set_ui(app, ui.textScale, l * k, t * k, r * k, b * k, /^zh/i.test(ui.lang) ? 1 : 0, ui.pseudo ? 1 : 0);
  };
  applyUi();
  addEventListener("resize", applyUi);
  const insetWatch = new ResizeObserver(applyUi);
  for (const e of insets) insetWatch.observe(e);
  // A game that fills the window (GameMode.fills_window, the editor): the canvas is the window, drawn at the screen's
  // pixel density, and follows rotation and resizing; the game hears the density (app_set_density) to size its controls
  // in dp. The page's help text is hidden (html.fill).
  const fitWindow = () => {
    const vw = Math.max(1, window.innerWidth), vh = Math.max(1, window.innerHeight);
    const dpr = window.devicePixelRatio || 1;
    const w = Math.min(8192, Math.max(1, Math.round(vw * dpr))), h = Math.min(8192, Math.max(1, Math.round(vh * dpr)));
    Object.assign(canvas.style, { width: vw + "px", height: vh + "px", aspectRatio: "auto" });
    if (w !== canvas.width || h !== canvas.height) {
      canvas.width = w; canvas.height = h;
      x.app_resize(app, w, h);
    }
    x.app_set_density(app, w / vw);
    applyUi();
  };
  // a change of devicePixelRatio alone (browser zoom, a window moved to another screen) fires no resize: watch it
  const watchDensity = () => matchMedia(`(resolution: ${window.devicePixelRatio || 1}dppx)`)
    .addEventListener("change", () => { fitWindow(); watchDensity(); }, { once: true });
  // The on-screen keyboard (#17): the part of the canvas below the visual viewport, in canvas px. A game's Ui moves its
  // focused text field above it (Ui.set_keyboard); 0 when the keyboard is closed or the browser has no visualViewport.
  const applyKeyboard = () => {
    const vv = window.visualViewport;
    if (!vv) return;
    const k = canvas.clientWidth > 0 ? canvas.width / canvas.clientWidth : 1;
    const covered = Math.max(0, canvas.getBoundingClientRect().bottom - (vv.offsetTop + vv.height));
    x.app_set_keyboard(app, covered * k);
  };
  window.visualViewport?.addEventListener("resize", applyKeyboard);
  window.visualViewport?.addEventListener("scroll", applyKeyboard);
  Object.defineProperty(stats, "setUi", {
    value: (o: Partial<typeof ui>) => { Object.assign(ui, o); applyUi(); }, enumerable: false, configurable: true,
  });
  // The demo game is the app; ?selftest keeps the physics demo that the parity gates and selftests measure.
  // ?selftest=uicount-N runs the game too: N ui/ buttons over its HUD every frame, and the wgpu* imports a frame are counted (#17)
  const uiCount = (params.get("selftest") ?? "").startsWith("uicount-");
  const gameMode = uiCount || (!location.search.includes("selftest") && !location.search.includes("demo"));
  if (gameMode) x.app_set_mode(app, 1);
  // the packed files the game reads itself (a .ltexture, its own data): only those it wants are downloaded
  for (const o of others) {
    const n = new TextEncoder().encode(o.name), np = toWasm(n);
    if (x.app_wants_asset(app, np, BigInt(n.length)) !== 1) packed.skipped++;
    else {
      try {
        const data = await fetchPacked(o.file, o.bytes), dp = toWasm(data);
        const rc = x.app_load_asset(app, np, BigInt(n.length), dp, BigInt(data.length));
        rt.free(dp);
        if (rc !== 0) throw new Error("app_load_asset returned " + rc);
        packed.assets++;
      } catch (e) {
        packed.failed++;
        console.warn("packed asset " + o.name + " (" + o.file + ") not loaded: " + String(e));
      }
    }
    rt.free(np);
  }
  // #148: player-made mods (docs/mods.md): mods/index.txt names their folders; ?nomods starts without them. Their assets go in
  // as `<mod>/<path>`, so they cannot take the place of the game's own.
  const sendModAsset = (path: string, data: Uint8Array) => {
    const dot = path.lastIndexOf("."), kind = path.slice(dot + 1);
    if (kind === "lsound" || kind === "mp3" || kind === "flac") { sendAudio(path, data); return; }
    const n = new TextEncoder().encode(kind === "lmesh" ? path.slice(0, dot) : path), np = toWasm(n);
    try {
      if (kind !== "lmesh" && x.app_wants_asset(app, np, BigInt(n.length)) !== 1) throw new Error("the game reads no such file");
      const dp = toWasm(data);
      const rc = kind === "lmesh" ? x.app_load_mesh(app, np, BigInt(n.length), dp, BigInt(data.length)) : x.app_load_asset(app, np, BigInt(n.length), dp, BigInt(data.length));
      rt.free(dp);
      if (rc < 0) throw new Error("the game could not read it");
    } finally { rt.free(np); }
  };
  const mods = createPageMods({ rt, app, sendAsset: sendModAsset });
  if (gameMode && !params.has("nomods")) await mods.fetchAll("./mods/");
  Object.defineProperty(stats, "mods", { value: mods, enumerable: false, configurable: true });
  // after the game exists: it says whether it fills the window
  if (x.app_fills_window(app) === 1) {
    document.documentElement.classList.add("fill");
    fitWindow();
    addEventListener("resize", fitWindow);
    screen.orientation?.addEventListener("change", fitWindow);
    watchDensity();
  }
  if (uiCount) x.app_ui_stress(app, Number(params.get("selftest")!.slice(8)));
  // window.game (docs/automation.md): read the state, press keys, step with or without drawing. ?seed=N and ?scene=NAME start
  // the game over with that seed and scene; ?manual stops the animation loop, so frames come only from window.game.step.
  const game = createGameHook({ rt, app, keyCode });
  game.afterFrame = mods.afterFrame;
  if (gameMode && (params.has("seed") || params.has("scene"))) game.configure(params.get("seed") ?? "0", params.get("scene") ?? "");
  // ?scenefile=NAME: open a scene file served beside the page (the editor's `reset`); a kept autosave still comes back over it
  const sceneFile = params.get("scenefile");
  if (gameMode && sceneFile && /^[\w-]+\.scene$/.test(sceneFile)) {
    const r = await fetch("./" + sceneFile);
    if (r.ok) game.configure("0", await r.text());
    else console.error(`scenefile ${sceneFile}: HTTP ${r.status}`);
  }
  (window as any).game = game;
  // a game with a panel the page draws (GameMode.page_panel; the editor's editor/web/panel.mjs) names its script in index.html
  const panelScript = (document.getElementById("page-panel") as HTMLLinkElement | null)?.href;
  const panel = panelScript ? (await import(panelScript)).mountPanel({ game, canvas }) as { poll(): void } : null;
  if (panel) {
    const step = game.step;
    game.step = (n?: number, draw?: boolean) => { const h = step(n, draw); panel.poll(); return h; }; // ?manual, an attached peer
    Object.defineProperty(stats, "panel", { value: panel, enumerable: false });
  }
  // ?attach=URL, the relay WebSocket URL (#13): answer session lines from `ludens relay` (scripts/attach_relay.py, docs/debug-tools.md). A peer
  // that steps the game itself sends `pause` first; the animation loop then leaves the game alone until `resume` or `quit`.
  const attachUrl = params.get("attach");
  if (attachUrl) {
    const session = createSession({
      game, isPaused: () => attachPaused, setPaused: (p: boolean) => { attachPaused = p; },
      step: (n: number) => { if (n > 0) { game.step(n - 1, false); game.step(1, true); } }, // the last stepped frame is drawn
    });
    Object.defineProperty(stats, "attach", { value: attach(attachUrl, session, { log: (m: string) => console.log(m) }).stats, enumerable: false });
  }
  // #147: what the collector import has sent (shell/web/telemetry_host.mjs status), for the checks (scripts/telemetry_web.py)
  if (osHost) Object.defineProperty(stats, "telemetry", { value: osHost.telemetry, enumerable: false });
  if (location.search.includes("offscreen") && !location.search.includes("selftest")) x.app_offscreen(app, 1); // headless Chrome: never draw to the canvas
  // Non-enumerable: bigint is not JSON-serialisable and the automated checks stringify window.shell.
  // Read one frame back through wgpu's FrameCapture (rendered into an app-owned target; see app/main.mojo).
  const capturePixels = async () => {
    x.app_request_capture(app);
    for (let i = 0; i < 600 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
    const ptr = x.app_capture_ptr(app);
    if (ptr === 0n) throw new Error("frame capture never completed");
    const pitch = x.app_capture_pitch(app), h = canvas.height, w = canvas.width;
    const d = rt.bytes(ptr, pitch * h).slice();
    x.app_capture_release(app);
    const ref = [d[0], d[1], d[2]]; // top-left pixel: the clear colour
    let other = 0;
    for (let y = 0; y < h; y++) for (let xx = 0; xx < w; xx++) {
      const o = y * pitch + xx * 4;
      if (Math.abs(d[o] - ref[0]) + Math.abs(d[o + 1] - ref[1]) + Math.abs(d[o + 2] - ref[2]) > 40) other++;
    }
    return { width: w, height: h, pitch, format: x.app_format(app), clear: ref, other };
  };
  for (const [k, v] of Object.entries({ app, x, rt, capturePixels })) Object.defineProperty(stats, k, { value: v, enumerable: false });
  return { rt, x, app, panel, mods, crash: osHost?.crash };
}

const MANUAL = params.has("manual");
let attachPaused = false; // set by an attached session's `pause` (shell/web/attach.mjs): the loop below then steps nothing

// The demo game's touch controls, as data for the virtual pad kit (vpad.ts): a move stick under the left thumb, Jump under the
// right, Pause, Restart and Licenses out of the way at the top. A drag anywhere else on the canvas turns the camera. What each control
// does is not here: the stick is axes 0 / 1 of the on-screen pad (`vpad:a0`, `vpad:a1`) and the buttons are `vpad:b0`, `vpad:b9`,
// `vpad:b3`, `vpad:b8`, which game/data/demo.actions binds to move, jump, pause, restart and licenses. The stick sends its raw vector (`dead: 0`);
// the map's dead zone shapes it.
const vpadButton = (n: number) => padButtonKey(VPAD_DEVICE, n);
const DEFAULT_PAD: PadLayout = {
  sticks: [{ id: "move", radius: 56, dead: 0, at: { left: 36, bottom: 36 }, axes: { x: 0, y: 1 } }],
  buttons: [
    { id: "jump", key: vpadButton(0), label: "Jump", size: 84, at: { right: 32, bottom: 40 } },
    { id: "pause", key: vpadButton(9), label: "II", size: 44, at: { right: 12, top: 12 } },
    { id: "restart", key: vpadButton(3), label: "R", size: 44, at: { right: 68, top: 12 } },
    { id: "licenses", key: vpadButton(8), label: "\u00a9", size: 44, at: { right: 124, top: 12 } },
    { id: "privacy", key: vpadButton(10), label: "i", size: 44, at: { right: 180, top: 12 } },
  ],
  look: {},
};

// The start of the window of input the next app_frame consumes: the time of the frame before (same clock as event.timeStamp).
let inputWindowStart = performance.now();
// ms from that start to `t` (an event's timeStamp, or now for a source with no event: a gamepad polled once per frame).
const inputMs = (t: number = performance.now()) => Math.max(0, t - inputWindowStart);

// Keyboard, mouse, touch and gamepads, all as the GLFW-coded events app_input takes, each with its time in the frame's window
// (app_input_at, GameInput.press_ms). Returns the per-frame gamepad poll.
// With `touch` (the game wants raw touches: app_touch_input, GameMode.touch_input) every finger goes there as
// (pointerId, 0 up / 1 down / 2 move / 3 cancel, canvas x, y, ms) and no on-screen pad is shown.
let captureBrowserKeys = false; // set once the program says it fills the window (app_fills_window)
function attachInput(canvas: HTMLCanvasElement, send: (kind: number, key: number, action: number, mods: number, x: number, y: number, ms: number) => void,
                     releaseHeld: () => void,
                     touchSend: ((id: number, action: number, x: number, y: number, ms: number) => void) | null = null): (dtMs: number) => void {
  const mods = (e: KeyboardEvent | MouseEvent) => (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0);
  // Space, the arrows and Tab scroll or move focus in a page; the game owns them while the page has focus.
  const GAME_CODES = new Set(["Space", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Tab", "PageUp", "PageDown", "Home", "End"]);
  addEventListener("keydown", (e) => {
    const k = keyCode(e.code);
    if (k < 0) return;
    if (GAME_CODES.has(e.code)) {
      // The program that fills the window (the editor) has buttons of the page's: Tab goes through them, Space presses one.
      if (!captureBrowserKeys) e.preventDefault();
    }
    // A program that fills the window (the editor) owns its shortcuts: F5, Delete and Ctrl/Cmd+D, Z, Y, F, C, V are not the browser's.
    else if (captureBrowserKeys && (e.code === "F5" || e.code === "Delete" || e.code === "Backspace" || ((e.ctrlKey || e.metaKey) && /^Key[DZYFCV]$/.test(e.code)))) e.preventDefault();
    send(EV.KEY, k, e.repeat ? ACTION.REPEAT : ACTION.DOWN, mods(e), 0, 0, inputMs(e.timeStamp));
  });
  addEventListener("keyup", (e) => { const k = keyCode(e.code); if (k >= 0) send(EV.KEY, k, ACTION.UP, mods(e), 0, 0, inputMs(e.timeStamp)); });

  const drag = new LookDrag(
    (x, y) => send(EV.CURSOR_POS, 0, 0, 0, x, y, inputMs()),
    (down, x, y) => send(EV.MOUSE_BUTTON, 0, down ? ACTION.DOWN : ACTION.UP, 0, x, y, inputMs()));
  const sink: Sink = {
    key: (code, down) => send(EV.KEY, code, down ? ACTION.DOWN : ACTION.UP, 0, 0, 0, inputMs()),
    axis: (device, axis, value) => send(EV.AXIS, axis, device, 0, value, 0, inputMs()), // key = axis index, action = device
    look: (dx, dy) => drag.look(dx, dy),
    lookEnd: () => drag.end(),
  };
  const logged = (what: string) => { stats.padLog.push(what); if (stats.padLog.length > 64) stats.padLog.shift(); };
  const touch = touchSend ? { release: () => {} } : mountVirtualPad(canvas, DEFAULT_PAD, {
    key: (code, down) => { logged(`${down ? "+" : "-"}${code}`); sink.key(code, down); },
    axis: (axis, value) => { logged(`a${axis}=${value}`); sink.axis!(VPAD_DEVICE, axis, value); },
    look: (dx, dy) => { logged("look"); sink.look(dx, dy); },
    lookEnd: () => { logged("end"); sink.lookEnd(); },
    // #147: a tap on open screen is a left click at the finger (pressed now, let go 50 ms later so a frame sees it held)
    tap: (clientX, clientY) => {
      logged("tap");
      const r = canvas.getBoundingClientRect();
      const x = ((clientX - r.left) * canvas.width) / (r.width || canvas.width), y = ((clientY - r.top) * canvas.height) / (r.height || canvas.height);
      drag.place(x, y);
      send(EV.MOUSE_BUTTON, 0, ACTION.DOWN, 0, x, y, inputMs());
      setTimeout(() => send(EV.MOUSE_BUTTON, 0, ACTION.UP, 0, drag.x, drag.y, inputMs()), 50);
    },
  }, location.search.includes("touch"));
  const pads = new Map<number, PadInput>();
  canvas.style.touchAction = "none"; // a drag on the canvas is input, not a page scroll
  const isTouch = (e: PointerEvent) => e.pointerType === "touch";
  // The pointer in canvas pixels: the page may show the canvas smaller than its 960 x 540 backing store.
  const cx = (e: PointerEvent) => (e.offsetX * canvas.width) / (canvas.clientWidth || canvas.width);
  const cy = (e: PointerEvent) => (e.offsetY * canvas.height) / (canvas.clientHeight || canvas.height);
  if (touchSend) { // raw fingers to the game: the same canvas pixels as the mouse
    const finger = (action: number) => (e: PointerEvent) => {
      if (!isTouch(e)) return;
      e.preventDefault();
      touchSend(e.pointerId, action, cx(e), cy(e), inputMs(e.timeStamp));
    };
    canvas.addEventListener("pointerdown", finger(1));
    canvas.addEventListener("pointermove", finger(2));
    canvas.addEventListener("pointerup", finger(0));
    canvas.addEventListener("pointercancel", finger(3));
  }
  const moved = (e: PointerEvent) => {
    if (isTouch(e)) return; // the virtual pad (or the raw-touch listeners above) has it
    drag.x = cx(e); drag.y = cy(e);
    send(EV.CURSOR_POS, 0, 0, mods(e), drag.x, drag.y, inputMs(e.timeStamp));
  };
  canvas.addEventListener("pointermove", moved);
  canvas.addEventListener("pointerleave", moved); // where it went (a panel the page draws, another window), or what it left stays lit
  canvas.addEventListener("pointerdown", (e) => {
    if (isTouch(e)) return;
    canvas.setPointerCapture(e.pointerId); // a drag that leaves the canvas still ends here, not through blur's releaseAll
    send(EV.MOUSE_BUTTON, BUTTONS[e.button] ?? 0, ACTION.DOWN, mods(e), cx(e), cy(e), inputMs(e.timeStamp));
  });
  const up = (e: PointerEvent) => {
    if (isTouch(e)) return;
    send(EV.MOUSE_BUTTON, BUTTONS[e.button] ?? 0, ACTION.UP, mods(e), cx(e), cy(e), inputMs(e.timeStamp));
  };
  canvas.addEventListener("pointerup", up);
  canvas.addEventListener("pointercancel", (e) => { // not a release the user made: the app lets go without a click (#203)
    if (isTouch(e)) return;
    send(EV.MOUSE_BUTTON, BUTTONS[e.button] ?? 0, ACTION.CANCEL, mods(e), cx(e), cy(e), inputMs(e.timeStamp));
  });
  canvas.addEventListener("wheel", (e) => send(EV.SCROLL, 0, 0, mods(e), 0, -e.deltaY / 100, inputMs(e.timeStamp)), { passive: true });

  // Focus lost: releases happen in another window and never arrive, so let go of everything, here and in the app.
  const releaseAll = () => { touch.release(); for (const p of pads.values()) p.release(sink); pads.clear(); releaseHeld(); };
  addEventListener("blur", releaseAll);
  document.addEventListener("visibilitychange", () => { if (document.hidden) releaseAll(); });

  return (dtMs) => {
    const list = navigator.getGamepads ? navigator.getGamepads() : [];
    for (const [i, p] of pads) if (!list[i]) { p.release(sink); pads.delete(i); }
    for (const g of list) {
      if (!g || g.mapping !== "standard") continue;
      if (!pads.has(g.index)) pads.set(g.index, new PadInput(g.index));
      pads.get(g.index)!.poll(g.axes, g.buttons.map((b) => b.pressed), dtMs, sink);
    }
  };
}

// Audio out. With cross-origin isolation (COOP/COEP headers, as shell/web/serve.py sends) the rendered frames go to the
// worklet through a SharedArrayBuffer ring. A static host that cannot set headers (GitHub Pages) has no
// SharedArrayBuffer: there the same frames are posted to the worklet block by block, which keeps its own ring.
async function startAudio(rt: any, x: AppExports, app: bigint) {
  const shared = crossOriginIsolated;
  stats.audioStarts += 1;
  const ctx = new AudioContext({ sampleRate: SAMPLE_RATE });
  await ctx.audioWorklet.addModule("./worklet.js");
  const scratch = rt.alloc(BLOCK * 2 * 4);
  const render = () => {
    if (x.app_audio_render(app, scratch, BLOCK) !== 0) throw new Error("app_audio_render failed");
    stats.rendered += BLOCK;
    return rt.f32(scratch, BLOCK * 2); // memory may have grown
  };
  let node: AudioWorkletNode;
  let fill: () => void;
  if (shared) {
    const sab = new SharedArrayBuffer(16 + CAPACITY * 2 * 4);
    const ctl = new Int32Array(sab, 0, 4);
    const ring = new Float32Array(sab, 16, CAPACITY * 2);
    node = new AudioWorkletNode(ctx, "ring-player", {
      outputChannelCount: [2], processorOptions: { sab, capacity: CAPACITY },
    });
    fill = () => {
      let w = Atomics.load(ctl, 0);
      const r = Atomics.load(ctl, 1);
      let buffered = (w - r + CAPACITY) % CAPACITY;
      while (buffered + BLOCK <= TARGET_FRAMES) {
        const block = render();
        for (let i = 0; i < BLOCK; i++) {
          ring[2 * w] = block[2 * i]; ring[2 * w + 1] = block[2 * i + 1];
          w = (w + 1) % CAPACITY;
        }
        buffered += BLOCK;
      }
      Atomics.store(ctl, 0, w);
      stats.played = Atomics.load(ctl, 3); stats.underruns = Atomics.load(ctl, 2);
    };
    node.port.onmessage = () => { try { fill(); } catch (e) { stats.error = String(e); } };
  } else {
    node = new AudioWorkletNode(ctx, "ring-player", { outputChannelCount: [2], processorOptions: { capacity: CAPACITY } });
    // The worklet reports how many frames it has played. What it holds, plus what is still on its way to it, is
    // everything sent minus that; topping up from the worklet's own count of what it holds would send the blocks in
    // flight a second time, and the worklet drops what does not fit.
    let sent = 0;
    const topUp = (played: number) => {
      const blocks = Math.floor((TARGET_FRAMES - (sent - played)) / BLOCK);
      if (blocks <= 0) return;
      const out = new Float32Array(blocks * BLOCK * 2);
      for (let b = 0; b < blocks; b++) out.set(render(), b * BLOCK * 2);
      sent += blocks * BLOCK;
      node.port.postMessage(out, [out.buffer]);
    };
    node.port.onmessage = (e) => {
      try { stats.played = e.data.played; stats.underruns = e.data.underruns; topUp(e.data.played); } catch (err) { stats.error = String(err); }
    };
    fill = () => {};
    topUp(0);
  }
  node.connect(ctx.destination);
  // Published before the wait: a context made on a gesture the browser does not count (a touch going down) stays
  // suspended, and a later gesture has to find it to resume it.
  Object.defineProperty(stats, "audio", { value: { ctx, node, shared }, enumerable: false, configurable: true });
  await ctx.resume();
  return fill;
}

// What the page needs from the browser, checked before anything is loaded so a visitor gets a sentence, not a blank canvas.
// A module with one 64-bit memory: (module (memory i64 1)). Browsers without memory64 reject it.
const MEMORY64_PROBE = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 5, 3, 1, 4, 1]);
function whyUnsupported(): Explained {
  return explain({ userAgent: navigator.userAgent, platform: navigator.platform, maxTouchPoints: navigator.maxTouchPoints ?? 0,
                   hasGpu: "gpu" in navigator, hasMemory64: WebAssembly.validate(MEMORY64_PROBE) });
}

// The page for a device that cannot run it (editor/unsupported.ts has the text): the reason, the devices that work, and
// two ways to take the link to a computer.
function showUnsupported(w: Explained) {
  const box = document.createElement("div");
  box.id = "unsupported";
  document.documentElement.classList.add("sorry"); // the canvas and the key help would push this box below the fold
  const english = document.createElement("p");
  english.textContent = w.english + " Chrome 133 or later, or Firefox 134 or later, on a desktop.";
  box.append(english);
  w.lines.forEach((t, i) => { const p = document.createElement("p"); p.textContent = t; if (i === 0) p.className = "head"; box.append(p); });
  const row = document.createElement("div");
  const copy = document.createElement("button");
  copy.textContent = "複製連結";
  copy.onclick = async () => { try { await navigator.clipboard.writeText(location.href); copy.textContent = "已複製"; } catch { copy.textContent = "這個瀏覽器不能複製"; } };
  row.append(copy);
  if (typeof navigator.share === "function") {
    const share = document.createElement("button");
    share.textContent = "把連結傳到電腦";
    share.onclick = () => { navigator.share({ title: document.title, url: location.href }).catch(() => {}); };
    row.append(share);
  }
  box.append(row);
  document.body.append(box);
}

// The start screen goes at the first drawn frame (#215). For a program that fills the window it waits for one tap on a
// touch screen (docs/editor-web.md, "On a phone"): fullscreen and the landscape lock both need a tap, and without them the
// browser's bars take about 80 of a phone's 360 px of height. Out of fullscreen again (the back gesture) it returns in
// portrait only: in landscape the program fits between the bars. A browser that refuses fullscreen is asked once.
function endSplash(fill: boolean) {
  const splash = document.getElementById("splash");
  if (!splash) return;
  if (!fill || !document.fullscreenEnabled || !matchMedia("(pointer: coarse)").matches) { splash.classList.add("gone"); return; }
  const root = document.documentElement, go = document.createElement("button");
  const [startText, resumeText] = /^zh/i.test(params.get("lang") ?? navigator.language) ? ["開始", "繼續"] : ["Start", "Resume"];
  let first = !matchMedia("(display-mode: fullscreen), (display-mode: standalone)").matches; // an installed page has no bars
  let refused = false;
  const update = () => {
    const portrait = innerHeight > innerWidth;
    go.textContent = first ? startText : resumeText;
    splash.classList.toggle("gone", refused || !!document.fullscreenElement || !(first || portrait));
  };
  splash.addEventListener("click", async () => {
    first = false;
    // the whole page, not the canvas: a panel the page draws is beside it
    try { await root.requestFullscreen({ navigationUI: "hide" }); } catch { refused = true; }
    update();
    try { await (screen.orientation as any).lock("landscape"); } catch { /* not in this browser: the program asks for the turn */ }
  });
  document.addEventListener("fullscreenchange", update);
  addEventListener("resize", update);
  document.getElementById("splash-text")?.replaceWith(go);
  update();
}

async function main() {
  const canvas = document.getElementById("canvas") as HTMLCanvasElement;
  const why = whyUnsupported();
  if (why.english) {
    stats.error = why.english;
    const note = document.getElementById("log");
    if (note) note.textContent = why.english + " Chrome 133 or later, or Firefox 134 or later, on a desktop.";
    document.getElementById("splash")?.classList.add("gone");
    showUnsupported(why);
    return;
  }
  const { rt, x, app, panel, mods, crash } = await boot(canvas);
  // #215 display settings: a browser can go fullscreen, draw the canvas at a lower resolution and skip refreshes; it has no
  // borderless window and requestAnimationFrame is always synchronised to the display (game/display.mojo DISPLAY_CAP_*)
  x.app_display_caps(app, (document.fullscreenEnabled ? 1 : 0) | 4 | 16);
  const baseW = canvas.width, baseH = canvas.height;
  const fill = x.app_fills_window(app) === 1; // GameMode.fills_window: the editor
  captureBrowserKeys = fill;
  let displayGen = -1, wantFullscreen = false;
  const applyDisplay = () => {
    const g = x.app_display_gen(app);
    if (g === displayGen) return;
    displayGen = g;
    const n = x.app_display(app); // first: it writes the text the pointer then names
    const d = JSON.parse(rt.str(x.app_text_ptr(app), n));
    const w = Math.max(1, Math.round((baseW * d.scale) / 100)), h = Math.max(1, Math.round((baseH * d.scale) / 100));
    if (!fill && (w !== canvas.width || h !== canvas.height)) { // a game that fills the window sizes it in fitWindow
      // the canvas keeps its size on the page; its backing store (what the frame is drawn into) shrinks, the browser scales it up
      canvas.style.width = baseW + "px"; canvas.style.aspectRatio = `${baseW} / ${baseH}`;
      canvas.width = w; canvas.height = h;
      x.app_resize(app, w, h);
    }
    const was = wantFullscreen;
    wantFullscreen = d.window === "fullscreen";
    // only the fullscreen this setting asked for: the start screen's tap (endSplash) has its own
    if (was && !wantFullscreen && document.fullscreenElement) document.exitFullscreen().catch(() => {});
  };
  // the Fullscreen API needs a user gesture: a fullscreen setting is applied on the next key or tap
  const toFullscreen = () => { if (wantFullscreen && !document.fullscreenElement) canvas.requestFullscreen().catch(() => {}); };
  addEventListener("pointerdown", toFullscreen);
  addEventListener("keydown", toFullscreen);
  // The system's preferences are the first run's defaults (#199): reduced motion, the root font size, more contrast.
  const rootPx = parseFloat(getComputedStyle(document.documentElement).fontSize) || 16;
  x.app_system_prefs(app, matchMedia("(prefers-reduced-motion: reduce)").matches ? 1 : 0, Math.round((rootPx / 16) * 100),
    matchMedia("(prefers-contrast: more)").matches ? 1 : 0);
  // Background (#199): the game pauses and autosaves when the tab is hidden or the page is unloaded, and hears how long it was away.
  let hiddenAt = -1;
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) { hiddenAt = performance.now(); x.app_wall_clock(app, Date.now()); x.app_suspend(app, 1); }
    // #126: the module stops its loop while hidden; the frame clock restarts here so the first frame back is one frame long
    else if (hiddenAt >= 0) { x.app_resume(app, performance.now() - hiddenAt); hiddenAt = -1; last = performance.now(); }
  });
  addEventListener("pagehide", () => { x.app_wall_clock(app, Date.now()); x.app_suspend(app, 2); });
  const rawTouch = x.app_touch_input(app) === 1;
  const pollPads = attachInput(canvas, (k, key, a, m, px, py, ms) => x.app_input_at(app, k, key, a, m, px, py, ms), () => x.app_release_input(app),
    rawTouch ? (id, a, px, py, ms) => x.app_touch(app, id, a, px, py, ms) : null);
  let fillAudio: (() => void) | null = null;
  // Two keys pressed before the first start resolves must not start two contexts: both would render the same mixer.
  let starting = false;
  const start = async () => {
    if (starting) {
      const a = (stats as any).audio;
      if (a && a.ctx.state !== "running") a.ctx.resume().catch(() => {});
      return;
    }
    starting = true;
    try { fillAudio = await startAudio(rt, x, app); } catch (e) { stats.error = String(e); }
  };
  // A touch counts as a user gesture when it is lifted, not when it lands, so the lift is listened for as well.
  for (const ev of ["pointerdown", "pointerup", "touchend", "keydown"]) addEventListener(ev, start);
  // A file the game asked to save (the tuning panel's Export): `<name>\n<text>`, offered as a download.
  const exportBuf = rt.alloc(1 << 20);
  const takeExport = () => {
    const n = x.app_take_export(app, exportBuf, BigInt(1 << 20));
    if (n === 0) return;
    if (n < 0) { stats.error = `export of ${-n} bytes does not fit its 1 MiB buffer`; return; }
    const text = new TextDecoder().decode(rt.bytes(exportBuf, n).slice());
    const nl = text.indexOf("\n");
    const a = document.createElement("a");
    const url = URL.createObjectURL(new Blob([text.slice(nl + 1)], { type: "text/plain" }));
    a.href = url;
    a.download = text.slice(0, nl);
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 10000); // not at once: some browsers read the blob after the click returns
    stats.exported = (stats.exported ?? 0) + 1;
  };
  // A photo-mode capture (F8, game/photo_camera.mojo): a PNG of unknown size, so it is asked for with no room first.
  const takePhoto = () => {
    const n = x.app_take_photo(app, 0n, 0n);
    if (n >= 0) return;
    const buf = rt.alloc(-n);
    try {
      const got = x.app_take_photo(app, buf, BigInt(-n));
      if (got <= 0) return;
      const a = document.createElement("a");
      const png = rt.bytes(buf, got).slice();
      const url = URL.createObjectURL(new Blob([png], { type: "image/png" }));
      stats.photos = (stats.photos ?? 0) + 1;
      stats.lastPhoto = png;
      a.href = url;
      a.download = `photo-${stats.photos}.png`;
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 10000);
    } finally {
      rt.free(buf);
    }
  };
  // ?report[=frames]: bug reports (#156, docs/playtest.md), the last `frames` frames kept (3600; 0 = the whole session)
  const bug = params.has("report") && (window as any).game
    ? mountBugView((window as any).game as BugHook, { lang: params.get("lang") ?? navigator.language,
      window: params.get("report") ? Math.max(0, Math.floor(Number(params.get("report"))) || 0) : 3600, error: () => stats.error ?? "" })
    : null;
  stats.bug = bug;
  let last = performance.now(), prevRaf = 0, refreshMs = 0;
  let memPages = 0, memGrows = 0;
  const frame = (now: number) => {
    try {
      applyDisplay();
      // the display's refresh interval, smoothed, for the fps cap's slack; a refresh the cap skips runs nothing
      if (prevRaf > 0) { const d = now - prevRaf; if (d > 0 && d < 100) refreshMs = refreshMs > 0 ? refreshMs * 0.9 + d * 0.1 : d; }
      prevRaf = now;
      if (attachPaused) { last = now; requestAnimationFrame(frame); return; } // an attached peer steps the game (#13)
      if (!x.app_frame_due(app, now, refreshMs)) { requestAnimationFrame(frame); return; }
      const dt = Math.min(Math.max((now - last) / 1000, 0), 0.1); last = now;
      calls.imports = 0; calls.webgpu = 0; calls.names = {};
      pollPads(dt * 1000);
      // #219: the module's memory size, and the frames it grew in, for the F3 overlay and app_memory_report
      const pages = rt.memory.buffer.byteLength / 65536;
      if (pages > memPages) memGrows += 1;
      memPages = pages;
      x.app_memory_pages(app, pages, memGrows);
      // #217: what the worklet has played and the browser's output latency, for the game's audio clock (game/rhythm.mojo)
      const au = (stats as any).audio;
      if (au) x.app_audio_clock(app, BigInt(stats.played), SAMPLE_RATE, Math.round(((au.ctx.baseLatency || 0) + (au.ctx.outputLatency || 0)) * 1e6));
      const r = x.app_frame(app, dt);
      inputWindowStart = now; // events from here on are the next frame's
      if (r < 0) throw new Error("app_frame returned " + r);
      mods.afterFrame();
      panel?.poll();
      takeExport();
      takePhoto();
      bug?.afterFrame();
      if (r === 1) {
        if (stats.frames === 0) endSplash(fill);
        stats.frames++;
        if (SELFTEST) stats.boundary = { exports: 1, imports: calls.imports, webgpu: calls.webgpu, names: { ...calls.names } };
      }
      if (SELFTEST) { stats.contacts = x.app_contacts(app); stats.bodies = x.app_body_count(app); }
      fillAudio?.();
      stats.started = true;
      requestAnimationFrame(frame);
    } catch (e) { stats.error = String(e); document.getElementById("splash")?.classList.add("gone"); crash?.capture(e).catch(() => {}); }
  };
  if (MANUAL) stats.started = true; // frames come only from window.game.step
  else requestAnimationFrame(frame);
  if (location.search.includes("selftest")) selftest(x, rt, app);
}

// Native/web pixel parity: the reference frame (app/reference.mojo) rendered here against the one wgpu-native
// rendered headless (build/pixels_native.rgba). Tolerances are per browser, see shell/web/pixel_tolerance.json.
async function pixelParity(x: AppExports, rt: any, app: bigint) {
  const W = 960, H = 540;
  x.app_reference_request(app, 240);
  for (let i = 0; i < 1200 && x.app_reference_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const ptr = x.app_reference_ptr(app);
  if (ptr === 0n) throw new Error("reference frame never completed");
  const pitch = x.app_reference_pitch(app);
  const web = rt.bytes(ptr, pitch * H).slice() as Uint8Array;
  const native = new Uint8Array(await (await fetch("./pixels_native.rgba")).arrayBuffer());
  if (native.length !== W * H * 4) throw new Error("pixels_native.rgba has the wrong size " + native.length);
  let maxDelta = 0, over8 = 0, over32 = 0;
  for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
    const a = y * pitch + xx * 4, b = (y * W + xx) * 4;
    let d = 0;
    for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(web[a + c] - native[b + c]));
    if (d > maxDelta) maxDelta = d;
    if (d > 8) over8++;
    if (d > 32) over32++;
  }
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const stats = { maxDelta, fracOver8: over8 / (W * H), fracOver32: over32 / (W * H) };
  const ok = maxDelta <= limits.maxDelta && stats.fracOver8 <= limits.fracOver8 && stats.fracOver32 <= limits.fracOver32;
  return { browser, stats, limits, ok };
}

// #121: the particle frame (app/particle_frame.mojo, 480 x 270) against build/particles_native.rgba, same tolerance row.
// The native frame must hold more than 60 spark pixels and at least 6 of the 16 flipbook cell colours of the `flip`
// emitter (texture layer 2, FLIP_COLORS in app/particle_frame.mojo; 12 natively on lavapipe), 20 pixels or more each, so a frame
// without the additive burst, or with the flipbook layer unsampled or a fixed cell, cannot pass.
const FLIP_COLORS = [[255, 40, 40], [255, 140, 40], [255, 255, 40], [255, 40, 255], [40, 255, 40], [40, 140, 255], [40, 40, 255],
  [40, 255, 140], [140, 40, 255], [140, 255, 40], [140, 140, 255], [140, 40, 140], [255, 200, 140], [40, 200, 100], [140, 200, 40],
  [200, 100, 200]];
async function particlePixelParity(x: AppExports, rt: any, app: bigint) {
  const W = 480, H = 270;
  x.app_particles_request(app);
  for (let i = 0; i < 1200 && x.app_particles_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const ptr = x.app_particles_ptr(app);
  if (ptr === 0n) throw new Error("particle frame never completed");
  const pitch = x.app_particles_pitch(app);
  const web = rt.bytes(ptr, pitch * H).slice() as Uint8Array;
  const native = new Uint8Array(await (await fetch("./particles_native.rgba")).arrayBuffer());
  if (native.length !== W * H * 4) throw new Error("particles_native.rgba has the wrong size " + native.length);
  let maxDelta = 0, over8 = 0, over32 = 0, lit = 0;
  const cell = new Array(FLIP_COLORS.length).fill(0);
  for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
    const a = y * pitch + xx * 4, b = (y * W + xx) * 4;
    let d = 0;
    for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(web[a + c] - native[b + c]));
    if (d > maxDelta) maxDelta = d;
    if (d > 8) over8++;
    if (d > 32) over32++;
    if (native[b] > 200 && native[b + 1] > 120 && native[b + 2] < 120) lit++; // spark colours: the burst is in the picture
    for (let k = 0; k < FLIP_COLORS.length; k++) {
      const c = FLIP_COLORS[k];
      if (Math.abs(native[b] - c[0]) <= 6 && Math.abs(native[b + 1] - c[1]) <= 6 && Math.abs(native[b + 2] - c[2]) <= 6) cell[k]++;
    }
  }
  const flipCells = cell.filter((n) => n >= 20).length;
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const stats = { maxDelta, fracOver8: over8 / (W * H), fracOver32: over32 / (W * H), sparkPixels: lit, flipCells, cellPixels: cell };
  const ok = lit > 60 && flipCells >= 6 && maxDelta <= limits.maxDelta && stats.fracOver8 <= limits.fracOver8 && stats.fracOver32 <= limits.fracOver32;
  return { browser, stats, limits, ok };
}

// #140: the tier 2 frame (app/tier2_frame.mojo: terrain, decals, trails; 480 x 270) against build/tier2_native.rgba, same
// tolerance row. More than 20 pixels of the cube's red decal (37 natively) and 40 of the blue tyre mark (354) must be in the native frame, so an
// empty or terrain-only frame cannot pass.
async function tier2PixelParity(x: AppExports, rt: any, app: bigint) {
  const W = 480, H = 270;
  x.app_tier2_request(app);
  for (let i = 0; i < 1200 && x.app_tier2_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const ptr = x.app_tier2_ptr(app);
  if (ptr === 0n) throw new Error("tier 2 frame never completed");
  const pitch = x.app_tier2_pitch(app);
  const web = rt.bytes(ptr, pitch * H).slice() as Uint8Array;
  const native = new Uint8Array(await (await fetch("./tier2_native.rgba")).arrayBuffer());
  if (native.length !== W * H * 4) throw new Error("tier2_native.rgba has the wrong size " + native.length);
  let maxDelta = 0, over8 = 0, over32 = 0, red = 0, blue = 0;
  for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
    const a = y * pitch + xx * 4, b = (y * W + xx) * 4;
    let d = 0;
    for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(web[a + c] - native[b + c]));
    if (d > maxDelta) maxDelta = d;
    if (d > 8) over8++;
    if (d > 32) over32++;
    if (native[b] > 180 && native[b + 1] < 60 && native[b + 2] < 60) red++;
    if (native[b + 2] > 200 && native[b] < 150) blue++;
  }
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const stats = { maxDelta, fracOver8: over8 / (W * H), fracOver32: over32 / (W * H), decalPixels: red, tyrePixels: blue };
  const ok = red > 20 && blue > 40 && maxDelta <= limits.maxDelta && stats.fracOver8 <= limits.fracOver8 && stats.fracOver32 <= limits.fracOver32;
  return { browser, stats, limits, ok };
}

// #141: the tier 3 scenes (app/tier3_frame.mojo; mesh LOD, volumetric fog, irradiance probes). One request draws scene
// `scene` `frames` times at w x h and reads the last frame back; the time runs from the request to the read-back.
const TIER3 = ["lod_full", "lod_picked", "vol_off", "vol_shafts", "vol_lights", "gi_env", "gi_probes", "gi_bake", "gi_dynamic", "sky", "clouds"];
async function tier3Frame(x: AppExports, rt: any, app: bigint, scene: number, w: number, h: number, frames: number) {
  const t0 = performance.now();
  x.app_tier3_request(app, scene, w, h, frames);
  for (let i = 0; i < 6000 && x.app_tier3_ptr(app) === 0n; i++) {
    if (x.app_tier3_failed(app)) throw new Error("tier 3 scene " + TIER3[scene] + " raised (see the console)");
    await new Promise((r) => requestAnimationFrame(r));
  }
  const ptr = x.app_tier3_ptr(app);
  if (ptr === 0n) throw new Error("tier 3 scene " + TIER3[scene] + " never completed");
  const ms = performance.now() - t0;
  const pitch = x.app_tier3_pitch(app);
  const px = new Uint8Array(w * h * 4);
  const src = rt.bytes(ptr, pitch * h) as Uint8Array;
  for (let y = 0; y < h; y++) px.set(src.subarray(y * pitch, y * pitch + w * 4), y * w * 4);
  return { px, ms };
}
// Pixels of a and b whose largest channel difference is over `d`.
function countOver(a: Uint8Array, b: Uint8Array, d: number) {
  let n = 0;
  for (let i = 0; i < a.length; i += 4) {
    let m = 0;
    for (let c = 0; c < 3; c++) m = Math.max(m, Math.abs(a[i + c] - b[i + c]));
    if (m > d) n++;
  }
  return n;
}
// Every scene at 320 x 180 against build/tier3_native/tier3_<name>.rgba (edges: the rasterEdge row). So that a
// frame without the feature cannot pass, the browser's own frames must also differ where the feature is: fog with shafts
// against no fog, probes against the flat ambient, LOD picks against full detail; and the GPU bake made in the browser
// must match the one-time bake (`gi_bake` rebakes every frame). Each browser frame is uploaded (PUT /upload/) for
// scripts/tier3_web.py when the server takes it.
async function tier3PixelParity(x: AppExports, rt: any, app: bigint) {
  const W = 320, H = 180;
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const rows: any[] = [], web: Uint8Array[] = [];
  let ok = true;
  for (let s = 0; s < TIER3.length; s++) {
    const { px } = await tier3Frame(x, rt, app, s, W, H, 1);
    web.push(px);
    await fetch("./upload/tier3_" + TIER3[s] + "_" + browser + ".rgba", { method: "PUT", body: px }).catch(() => {});
    const native = new Uint8Array(await (await fetch("./tier3_" + TIER3[s] + "_native.rgba")).arrayBuffer());
    if (native.length !== W * H * 4) throw new Error("tier3_" + TIER3[s] + "_native.rgba has the wrong size " + native.length);
    // Edge pixels of the native frame (a luma step over 8 in the 3 x 3 around them) meet the "rasterEdge" row as a
    // fraction of the edge pixels; the rest meet the browser's row as a fraction of the frame (pixel_tolerance.json).
    const luma = (o: number) => (native[o] + native[o + 1] + native[o + 2]) / 3;
    const edge = { pixels: 0, over8: 0, over32: 0, maxDelta: 0 }, flat = { over8: 0, over32: 0, maxDelta: 0 };
    for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
      const i = (y * W + xx) * 4;
      let d = 0;
      for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(px[i + c] - native[i + c]));
      let lo = 255, hi = 0;
      for (let j = -1; j <= 1; j++) for (let k = -1; k <= 1; k++) {
        const l = luma((Math.min(Math.max(y + j, 0), H - 1) * W + Math.min(Math.max(xx + k, 0), W - 1)) * 4);
        lo = Math.min(lo, l); hi = Math.max(hi, l);
      }
      const part = hi - lo > 8 ? edge : flat;
      if (part === edge) edge.pixels++;
      part.maxDelta = Math.max(part.maxDelta, d);
      if (d > 8) part.over8++;
      if (d > 32) part.over32++;
    }
    rows.push({ scene: TIER3[s], edge, flat });
    const el = table.rasterEdge;
    const flatOk = flat.maxDelta <= limits.maxDelta && flat.over8 / (W * H) <= limits.fracOver8 && flat.over32 / (W * H) <= limits.fracOver32;
    const edgeOk = edge.pixels === 0 || (edge.maxDelta <= el.maxDelta && edge.over8 / edge.pixels <= el.fracOver8 && edge.over32 / edge.pixels <= el.fracOver32);
    if (!(flatOk && edgeOk)) ok = false;
  }
  const effect = {
    lodPicked: countOver(web[0], web[1], 8), fogShafts: countOver(web[2], web[3], 8), fogLights: countOver(web[2], web[4], 8),
    probes: countOver(web[5], web[6], 8), rebake: countOver(web[6], web[7], 2), dynamic: countOver(web[6], web[8], 8),
    clouds: countOver(web[9], web[10], 8),
  };
  // Natively (lavapipe, of 57 600 pixels): lodPicked 299, fogShafts 29 932, fogLights 50 630, probes 32 902, rebake 0, dynamic 0,
  // clouds 23 195.
  const enough = effect.lodPicked > 100 && effect.fogShafts > 10000 && effect.fogLights > 20000 && effect.probes > 10000 && effect.rebake === 0 && effect.clouds > 10000;
  return { browser, rows, effect, limits: { flat: limits, edge: table.rasterEdge }, ok: ok && enough };
}

// ?selftest=tier3-bench[&size=1920x1080][&frames=20][&scenes=0,3]: frame time of every tier 3 scene in this browser on this GPU. One
// warm-up request of 2 frames, then requests of 2 and of 2 + `frames` frames, each timed to the read-back.
async function selftestTier3Bench(x: AppExports, rt: any, app: bigint) {
  const report = (ok: boolean, text: string) => { document.getElementById("log")!.textContent = text; document.title = ok ? "PASS" : "FAIL"; };
  try {
    x.app_offscreen(app, 1);
    for (let i = 0; i < 300 && stats.frames < 10 && !stats.error; i++) await new Promise((r) => setTimeout(r, 50));
    if (stats.error) return report(false, "FAIL: " + stats.error);
    const [w, h] = (params.get("size") ?? "1920x1080").split("x").map(Number);
    const frames = Number(params.get("frames") ?? "20");
    const adapter = await (navigator as any).gpu?.requestAdapter();
    const info = adapter?.info ?? {};
    const lines = [`tier3 bench ${w}x${h}, ${frames} frames per scene`, `browser ${navigator.userAgent}`,
      `adapter ${info.vendor ?? "?"} | ${info.architecture ?? "?"} | ${info.device ?? "?"} | ${info.description ?? "?"}`];
    const only = (params.get("scenes") ?? "").split(",").filter((v) => v !== "").map(Number);
    for (let s = 0; s < TIER3.length; s++) {
      if (only.length && !only.includes(s)) continue;
      await tier3Frame(x, rt, app, s, w, h, 2); // warm-up: pipelines, the bake of gi_probes, the dynamic probes' start
      // A request waits for the page's next frame before it draws, and the read-back is seen a frame later: a time that
      // does not depend on the drawing. So the time of a request of 2 frames is taken off one of 2 + `frames`, and the
      // rest divided by `frames`.
      const base = (await tier3Frame(x, rt, app, s, w, h, 2)).ms;
      const { ms } = await tier3Frame(x, rt, app, s, w, h, 2 + frames);
      lines.push(`bench ${TIER3[s]} ${((ms - base) / frames).toFixed(2)} (request of 2 frames ${base.toFixed(0)} ms, of ${2 + frames} frames ${ms.toFixed(0)} ms)`);
      console.log(lines[lines.length - 1]); // a runner that times out still has the scenes done so far
      document.getElementById("log")!.textContent = lines.join("\n");
    }
    report(true, lines.join("\n") + "\nselftest: PASS");
  } catch (e) { report(false, "FAIL: " + e); }
}

// #191, #218: the 2D frame (app/sprite_frame.mojo: sprites, tilemap, a mesh, lights, a normal map, shadows; 480 x 270)
// against build/sprites_native.rgba, same tolerance row. More than 120 glow pixels (251 natively) and 5000 dark ones
// (10 367: the shadow and the unlit ground) must be in the native frame, so an empty frame cannot pass.
async function spritePixelParity(x: AppExports, rt: any, app: bigint) {
  const W = 480, H = 270;
  x.app_sprites_request(app);
  for (let i = 0; i < 1200 && x.app_sprites_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const ptr = x.app_sprites_ptr(app);
  if (ptr === 0n) throw new Error("2D frame never completed");
  const pitch = x.app_sprites_pitch(app);
  const web = rt.bytes(ptr, pitch * H).slice() as Uint8Array;
  const native = new Uint8Array(await (await fetch("./sprites_native.rgba")).arrayBuffer());
  if (native.length !== W * H * 4) throw new Error("sprites_native.rgba has the wrong size " + native.length);
  let maxDelta = 0, over8 = 0, over32 = 0, glow = 0, dark = 0;
  for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
    const a = y * pitch + xx * 4, b = (y * W + xx) * 4;
    let d = 0;
    for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(web[a + c] - native[b + c]));
    if (d > maxDelta) maxDelta = d;
    if (d > 8) over8++;
    if (d > 32) over32++;
    if (native[b] > 200 && native[b + 1] > 180 && native[b + 2] < 160) glow++;
    if (Math.max(native[b], native[b + 1], native[b + 2]) < 40) dark++;
  }
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const stats = { maxDelta, fracOver8: over8 / (W * H), fracOver32: over32 / (W * H), glowPixels: glow, darkPixels: dark };
  const ok = glow > 120 && dark > 5000 && maxDelta <= limits.maxDelta && stats.fracOver8 <= limits.fracOver8 && stats.fracOver32 <= limits.fracOver32;
  return { browser, stats, limits, ok };
}

// #210: the HUD image frame (app/hud_frame.mojo: images, nine-slice panels, progress bars, image buttons over a 3D
// scene; 480 x 270) against build/hud_native.rgba, same tolerance row. More than 600 gold icon pixels (826 natively),
// 7000 green bar pixels (10 035) and 2500 blue gem pixels (3 544) must be in the native frame, so a frame without
// images cannot pass.
async function hudPixelParity(x: AppExports, rt: any, app: bigint) {
  const W = 480, H = 270;
  x.app_hud_request(app);
  for (let i = 0; i < 1200 && x.app_hud_ptr(app) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const ptr = x.app_hud_ptr(app);
  if (ptr === 0n) throw new Error("HUD image frame never completed");
  const pitch = x.app_hud_pitch(app);
  const web = rt.bytes(ptr, pitch * H).slice() as Uint8Array;
  const native = new Uint8Array(await (await fetch("./hud_native.rgba")).arrayBuffer());
  if (native.length !== W * H * 4) throw new Error("hud_native.rgba has the wrong size " + native.length);
  let maxDelta = 0, over8 = 0, over32 = 0, gold = 0, green = 0, blue = 0;
  for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
    const a = y * pitch + xx * 4, b = (y * W + xx) * 4;
    let d = 0;
    for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(web[a + c] - native[b + c]));
    if (d > maxDelta) maxDelta = d;
    if (d > 8) over8++;
    if (d > 32) over32++;
    const r = native[b], g = native[b + 1], bl = native[b + 2];
    if (r > 240 && g > 190 && g < 210 && bl < 20) gold++;
    if (r < 60 && g > 170 && bl < 80) green++;
    if (bl > 220 && r < 120 && g < 200) blue++;
  }
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const stats = { maxDelta, fracOver8: over8 / (W * H), fracOver32: over32 / (W * H), goldPixels: gold, greenPixels: green, bluePixels: blue };
  const ok = gold > 600 && green > 7000 && blue > 2500 && maxDelta <= limits.maxDelta && stats.fracOver8 <= limits.fracOver8 && stats.fracOver32 <= limits.fracOver32;
  return { browser, stats, limits, ok };
}

// #139: the picture-effects frames (app/post_fx_frame.mojo, 480 x 270; 0 FXAA + bloom + grade, 1 MSAA 4x + bloom + grade)
// against build/post_fx_native.rgba and build/post_fx_msaa_native.rgba, same tolerance row.
async function postFxPixelParity(x: AppExports, rt: any, app: bigint, which: number) {
  const W = 480, H = 270;
  x.app_post_fx_request(app);
  for (let i = 0; i < 1200 && x.app_post_fx_ptr(app, which) === 0n; i++) await new Promise((r) => requestAnimationFrame(r));
  const ptr = x.app_post_fx_ptr(app, which);
  if (ptr === 0n) throw new Error("post fx frame " + which + " never completed");
  const pitch = x.app_post_fx_pitch(app);
  const web = rt.bytes(ptr, pitch * H).slice() as Uint8Array;
  const file = which === 0 ? "./post_fx_native.rgba" : "./post_fx_msaa_native.rgba";
  const native = new Uint8Array(await (await fetch(file)).arrayBuffer());
  if (native.length !== W * H * 4) throw new Error(file + " has the wrong size " + native.length);
  let maxDelta = 0, over8 = 0, over32 = 0, graded = 0;
  // pixels on an edge of the native frame (a luma step of more than 8 levels in the 3 x 3 around them), counted apart
  const luma = (o: number) => (native[o] + native[o + 1] + native[o + 2]) / 3;
  const edge = { pixels: 0, over8: 0, over32: 0, maxDelta: 0 }, flat = { over8: 0, over32: 0, maxDelta: 0 };
  for (let y = 0; y < H; y++) for (let xx = 0; xx < W; xx++) {
    const a = y * pitch + xx * 4, b = (y * W + xx) * 4;
    let d = 0;
    for (let c = 0; c < 4; c++) d = Math.max(d, Math.abs(web[a + c] - native[b + c]));
    if (d > maxDelta) maxDelta = d;
    if (d > 8) over8++;
    if (d > 32) over32++;
    if (native[b] > native[b + 2] + 40) graded++; // the warm grade: red well above blue; most of the picture
    let lo = 255, hi = 0;
    for (let j = -1; j <= 1; j++) for (let i = -1; i <= 1; i++) {
      const l = luma((Math.min(Math.max(y + j, 0), H - 1) * W + Math.min(Math.max(xx + i, 0), W - 1)) * 4);
      lo = Math.min(lo, l); hi = Math.max(hi, l);
    }
    const part = hi - lo > 8 ? edge : flat;
    if (part === edge) edge.pixels++;
    part.maxDelta = Math.max(part.maxDelta, d);
    if (d > 8) part.over8++;
    if (d > 32) part.over32++;
  }
  const browser = navigator.userAgent.includes("Firefox") ? "firefox" : "chrome";
  const table = await (await fetch("./pixel_tolerance.json")).json();
  const limits = table[browser];
  const stats = { maxDelta, fracOver8: over8 / (W * H), fracOver32: over32 / (W * H), gradedPixels: graded, edge, flat };
  // The MSAA frame (1): where the 4 samples of a pixel lie is up to the rasteriser, so a pixel on an edge can get a
  // different coverage (one step of the 4-sample pattern) than natively. Its pixels away from edges meet the row as for
  // any frame; its edge pixels meet the "msaaEdge" row of pixel_tolerance.json, measured and recorded there.
  const flatOk = flat.maxDelta <= limits.maxDelta && flat.over8 / (W * H) <= limits.fracOver8 && flat.over32 / (W * H) <= limits.fracOver32;
  const el = table.msaaEdge;
  const edgeOk = edge.maxDelta <= el.maxDelta && edge.over8 / edge.pixels <= el.fracOver8 && edge.over32 / edge.pixels <= el.fracOver32;
  const rowOk = maxDelta <= limits.maxDelta && stats.fracOver8 <= limits.fracOver8 && stats.fracOver32 <= limits.fracOver32;
  const ok = graded > 2000 && (which === 1 ? flatOk && edgeOk : rowOk);
  return { browser, stats, limits, ok };
}

// ?selftest[&canvas-lost]: report PASS/FAIL in document.title and #log (the protocol of scripts/web_*.mjs).
// Headless Chrome destroys the GPUDevice after a canvas draw, so ?canvas-lost skips the pixel check there.
function selftest(x: AppExports, rt: any, app: bigint) {
  const mode = new URLSearchParams(location.search).get("selftest") ?? "";
  if (mode.startsWith("net")) return selftestNet(x, rt, app);
  if (mode.startsWith("record")) return selftestRecord(x, rt, app);
  if (mode.startsWith("uicount-")) return selftestUiCount(Number(mode.slice(8)));
  if (mode === "tier3-bench") return selftestTier3Bench(x, rt, app);
  if (mode === "parity-offscreen") x.app_offscreen(app, 1); // Chrome: never draw to the canvas
  const log: string[] = [];
  const fail = (m: string) => { log.push("FAIL: " + m); finish(false); };
  const finish = (ok: boolean) => {
    document.getElementById("log")!.textContent = log.join("\n");
    document.title = ok ? "PASS" : "FAIL";
  };
  const timer = setInterval(async () => {
    try {
      if (stats.error) { clearInterval(timer); return fail("page error: " + stats.error); }
      if (stats.frames < 120 || stats.contacts === 0) return;
      clearInterval(timer);
      log.push(`frames ${stats.frames}, contacts ${stats.contacts}, bodies ${stats.bodies}`);
      const bd = stats.boundary!;
      log.push(`boundary per frame: ${bd.exports} export call (app_frame), ${bd.imports} wgpu* imports, ${bd.webgpu} browser WebGPU calls`);
      log.push(`imports: ${JSON.stringify(bd.names)}`);
      if (stats.bodies < 2) return fail("expected the floor and falling boxes");
      const p = rt.alloc(256 * 8);
      let rms = 0;
      for (let i = 0; i < 40; i++) { // the contact tone decays, so look at several blocks
        x.app_audio_render(app, p, 256);
        const b = rt.f32(p, 512) as Float32Array;
        rms = Math.max(rms, Math.sqrt(b.reduce((a, v) => a + v * v, 0) / b.length));
      }
      log.push(`audio rms ${rms.toFixed(4)}`);
      if (!(rms > 0.001)) return fail("no contact tone in the audio output");
      if (mode === "canvas-lost" || mode === "parity-offscreen") log.push("canvas pixel check skipped (" + mode + ")");
      else {
        const cap = await (window.shell as any).capturePixels();
        log.push(`capture ${JSON.stringify(cap)}`);
        if (cap.other < 2000) return fail("the frame holds only the clear colour");
      }
      if (mode.startsWith("parity")) {
        const pp = await pixelParity(x, rt, app);
        log.push(`pixel parity vs native (${pp.browser}): ${JSON.stringify(pp.stats)} limits ${JSON.stringify(pp.limits)}`);
        if (!pp.ok) return fail("pixels differ from the native render beyond the tolerance row");
        const pa = await particlePixelParity(x, rt, app);
        log.push(`particle pixel parity vs native (${pa.browser}): ${JSON.stringify(pa.stats)} limits ${JSON.stringify(pa.limits)}`);
        if (!pa.ok) return fail("particle pixels differ from the native render beyond the tolerance row");
        const t2 = await tier2PixelParity(x, rt, app);
        log.push(`tier 2 pixel parity vs native (${t2.browser}): ${JSON.stringify(t2.stats)} limits ${JSON.stringify(t2.limits)}`);
        if (!t2.ok) return fail("tier 2 pixels (terrain, decals, trails) differ from the native render beyond the tolerance row");
        const sp = await spritePixelParity(x, rt, app);
        log.push(`2D pixel parity vs native (${sp.browser}): ${JSON.stringify(sp.stats)} limits ${JSON.stringify(sp.limits)}`);
        if (!sp.ok) return fail("2D pixels (sprites, tilemap, mesh, lights, normal map, shadows) differ from the native render beyond the tolerance row");
        const hp = await hudPixelParity(x, rt, app);
        log.push(`HUD image pixel parity vs native (${hp.browser}): ${JSON.stringify(hp.stats)} limits ${JSON.stringify(hp.limits)}`);
        if (!hp.ok) return fail("HUD pixels (images, nine-slice panels, progress bars) differ from the native render beyond the tolerance row");
        for (const which of [0, 1]) {
          const pf = await postFxPixelParity(x, rt, app, which);
          log.push(`post fx frame ${which} pixel parity vs native (${pf.browser}): ${JSON.stringify(pf.stats)} limits ${JSON.stringify(pf.limits)}`);
          if (!pf.ok) return fail("post fx frame " + which + " differs from the native render beyond the tolerance row");
        }
        const t3 = await tier3PixelParity(x, rt, app);
        for (const r of t3.rows) log.push(`tier 3 ${r.scene} pixel parity vs native (${t3.browser}): ${JSON.stringify(r)}`);
        log.push(`tier 3 effect pixels (browser frames): ${JSON.stringify(t3.effect)}`);
        if (!t3.ok) return fail("tier 3 frames differ from the native render beyond the tolerance row, or a feature left no pixels");
      }
      finish(true);
    } catch (e) { clearInterval(timer); fail(String(e)); }
  }, 250);
}
// ?selftest=net:<port>: one packet out through net_send, back through net_poll into Mojo, compared byte for byte.
function selftestNet(x: AppExports, rt: any, app: bigint) {
  x.app_offscreen(app, 1); // no canvas draw: the point here is the socket, and headless Chrome loses the device
  const report = (ok: boolean, text: string) => { document.getElementById("log")!.textContent = text; document.title = ok ? "PASS" : "FAIL"; };
  const payload = new TextEncoder().encode("ludens-b5 echo " + Math.random().toString(36).slice(2) + " \u00e9\u0000\u00ff");
  let sent = false;
  const timer = setInterval(() => {
    try {
      if (stats.error) { clearInterval(timer); return report(false, "FAIL: " + stats.error); }
      if (!sent && stats.frames > 5 && net.status.opened) {
        const p = rt.alloc(payload.length);
        rt.put(p, payload);
        const r = x.app_net_send(app, p, BigInt(payload.length));
        rt.free(p);
        if (r !== 0) { clearInterval(timer); return report(false, "FAIL: net_send returned " + r); }
        sent = true;
      }
      if (sent && x.app_net_packets(app) > 0) {
        clearInterval(timer);
        const len = x.app_net_last_len(app);
        const got = (rt.bytes(x.app_net_last_ptr(app), len) as Uint8Array).slice();
        const same = len === payload.length && got.every((b, i) => b === payload[i]);
        report(same, `sent ${payload.length} bytes, Mojo received ${len} bytes via net_poll, ${same ? "identical" : "DIFFERENT"}\n` +
          `socket opened ${net.status.opened}, sent ${net.status.sent}, received ${net.status.received}\nselftest: ${same ? "PASS" : "FAIL"}`);
      }
    } catch (e) { clearInterval(timer); report(false, "FAIL: " + e); }
  }, 100);
}

// ?selftest=record: 5 s of canvas + audio into a WebM, uploaded to the dev server (PUT /upload/recorded.webm) for ffmpeg.
// ?selftest=uicount-N: after 60 drawn frames, the last frame's boundary counts as one JSON line (scripts/widget_wgpu_count.py).
function selftestUiCount(n: number) {
  const timer = setInterval(() => {
    const report = (ok: boolean, text: string) => { document.getElementById("log")!.textContent = text; document.title = ok ? "PASS" : "FAIL"; };
    if (stats.error) { clearInterval(timer); return report(false, "FAIL: " + stats.error); }
    if (stats.frames < 60 || !stats.boundary) return;
    clearInterval(timer);
    const b = stats.boundary;
    report(true, JSON.stringify({ widgets: n, frames: stats.frames, exports: b.exports, imports: b.imports, webgpu: b.webgpu, names: b.names }));
  }, 250);
}

function selftestRecord(x: AppExports, rt: any, app: bigint) {
  const report = (ok: boolean, text: string) => { document.getElementById("log")!.textContent = text; document.title = ok ? "PASS" : "FAIL"; };
  const timer = setInterval(async () => {
    try {
      if (stats.error) { clearInterval(timer); return report(false, "FAIL: " + stats.error); }
      if (stats.frames < 30) return;
      clearInterval(timer);
      const canvas = document.getElementById("canvas") as HTMLCanvasElement;
      let audio: any;
      // A runner without a sound device can leave AudioContext.resume() pending forever: give it 5 s, then record video only.
      try {
        await Promise.race([startAudio(rt, x, app), new Promise((_, rej) => setTimeout(() => rej(new Error("audio start timed out")), 5000))]);
        audio = (stats as any).audio;
      } catch (e) { stats.error = ""; audio = undefined; }
      document.getElementById("log")!.textContent = `recording (audio ${!!audio}, frames ${stats.frames})`;
      const rec = await record(canvas, 5, audio);
      document.getElementById("log")!.textContent = "recorded, checking";
      const buf = new Uint8Array(await rec.blob.arrayBuffer());
      const ebml = buf[0] === 0x1a && buf[1] === 0x45 && buf[2] === 0xdf && buf[3] === 0xa3;
      const put = await fetch("./upload/recorded.webm", { method: "PUT", body: buf });
      const v = document.createElement("video");
      v.muted = true; v.src = URL.createObjectURL(rec.blob);
      await new Promise((res, rej) => { v.onloadedmetadata = () => res(null); v.onerror = () => rej(new Error("<video> cannot load the recording")); });
      const ok = ebml && buf.length > 10000 && put.ok && v.videoWidth === canvas.width && v.videoHeight === canvas.height;
      report(ok, `recorded ${rec.seconds.toFixed(2)} s, ${buf.length} bytes, ${rec.mime}, video ${rec.video}, audio ${rec.audio}\n` +
        `EBML header ${ebml}, uploaded ${put.status}, <video> ${v.videoWidth}x${v.videoHeight}\nselftest: ${ok ? "PASS" : "FAIL"}`);
    } catch (e) { clearInterval(timer); report(false, "FAIL: " + e); }
  }, 250);
}
main().catch((e) => { // the start screen stays and says why
  stats.error = String(e);
  const text = document.getElementById("splash-text");
  if (text) text.textContent = stats.error;
});
