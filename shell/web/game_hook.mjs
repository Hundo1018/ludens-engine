// The automation hook of the game: `window.game` in the page, the same object under node (scripts/game_run.mjs).
// Documented in docs/automation.md. It only calls the module's generic app_* exports; it knows no game.
//
//   state()          the game's state as an object (the JSON of GameMode.state)
//   pagePanel()      what a panel drawn by the page needs, as JSON text ("" = not up);  pageLine(line)   a tap on it, one
//                    command line for the next step; docs/editor-web.md
//   press(key)       a tap: down and up inside one frame (the game sees the press edge, not a held key)
//   hold(key)        key down until release(key)
//   release(key)     key up;  releaseAll() lets go of everything
//   axis(device, axis, v)    set an analog axis (device 0..2 gamepad, 3 on-screen pad; axis 0 / 1 left stick x / y, y down): the AXIS event
//   padButton(device, b, down)   a gamepad or on-screen button (its key code is 400 + 20 * device + b)
//   rebind(line)     `jump key:KeyJ`, `move.up key:KeyI take`: {ok: true}, or {ok: false, conflicts: ["jump.main"]}; saved to the profile
//   resetBindings()  every action back to its default bindings
//   prompt(action, device)   the name to show for an action on a device ("keyboard", "mouse", "gamepad", "touch"): "Space", "A"
//   access(line)     one accessibility setting, `text_scale 150`, `volume.music 40`, `mono on` (docs/accessibility.md); throws for a bad key or value
//   accessText()     the settings that differ from the defaults as profile rows;  resetAccess() puts them all back
//   display(line)    one display setting, `window fullscreen`, `scale 75`, `vsync off`, `fps 60` (game/display.mojo): returns 0,
//                    -3 (invalid) or -5 (not on this platform);  displayState()  the settings as an object;  resetDisplay()
//   wallClock(ms), thumbnailEvery(frames), playMs(), autosaveMeta()   save slot metadata (docs/save-games.md)
//   memory()         wasm linear memory (pages, peak, frames it grew in) and the bytes of fonts, audio clips, GPU textures (docs/memory.md)
//   captionsLoad(text)   a caption track;  say(speaker, line, ms)   a dialogue line as a caption;  captions()   the strings up now
//   shake(trauma)    camera shake trauma 0..1;  shakeOffset()   [x, y] metres the camera is moved at the player's scale
//   step(n, draw)    n frames of 1/60 s; draw = false (default true) steps with no drawing and no presenting
//   hash()           the game state's hash, a decimal string (a u64 does not fit a JS number)
//   events()         the sound cues raised since the last call: [{frame, cue}]
//   configure(seed, scene)   start the game over with a seed (a decimal string or integer) and a scene name
//   console(line)    a console line, as if typed (docs/console.md): returns what it prints; throws for a refused line
//   consoleLog()     the console log, `frame line` per line;  consoleReplay(log)   play a log back, each line at its frame
//   cheated()        true once the game reports a cheat (achievements and stats are then refused)
//   photo(on)        enter / leave photo mode;  photoSet(name, v)  focus, fstop, exposure, bloom, scale, focal, user0..user3 (the game's post stages' numbers; NaN = the game's own; returns the value kept)
//   photoMove(forward, right, up, seconds)   fly the photo camera (returns metres from the start);  photoCapture()  PNG at the next drawn frame
//   bugRecord(window, every)   record for bug reports: the last `window` frames (0 = all), a snapshot every `every`; window -1 stops
//   bugReport(note, png)   the report file (Uint8Array) as of now (docs/playtest.md);  bugFreeze(error) / bugFinish(note, png)   the same in two steps; error = why the last frame failed
//   bugShot()        the frozen frame as PNG bytes, null until a frame was drawn after bugFreeze (bugHold(true) first); bugFinish uses it
//   bugLoad(bytes)   replay a report and hold the game there: {same, start, end, hash, reported, seed, scene, build, here, sameBuild, error, note, log, settings, screenshot}
//   bugHold(on)      hold the game still or let it run on; without an argument only asks
//
// A key is a DOM `KeyboardEvent.code` ("KeyW", "Space", "ArrowUp", "Escape", "Enter") or a single letter or digit ("w", "7").

export const DT = 1 / 60; // seconds per stepped frame: the demo game runs one fixed 60 Hz physics tick per frame at this dt
const KEY_EVENT = 1; // keys.ts EV.KEY
const DOWN = 1;
const UP = 0;
const AXIS_EVENT = 5; // keys.ts EV.AXIS: key = axis index, action = device, x = value
const PAD_BUTTON_BASE = 400, PAD_BUTTON_STRIDE = 20; // pad.ts
const DEVICES = { keyboard: 0, mouse: 1, gamepad: 2, touch: 3 };

// DOM code -> GLFW code, the table of keys.ts (that file is TypeScript, which node reads only with --experimental-strip-types
// and the page loads through build_web.py, so the hook takes `keyCode` from its caller instead of importing it).
export function createGameHook({ rt, app, keyCode }) {
  let memPages = 0, memGrows = 0;
  const code = (key) => {
    const dom = /^[a-zA-Z]$/.test(key) ? "Key" + key.toUpperCase() : /^[0-9]$/.test(key) ? "Digit" + key : key;
    const c = keyCode(dom);
    if (c < 0) throw new Error(`game: unknown key ${JSON.stringify(key)}`);
    return c;
  };
  const send = (k, action) => rt.call("app_input", app, KEY_EVENT, k, action, 0, 0, 0);
  const text = (n) => {
    if (n < 0) throw new Error("game: no game is running (app_set_mode / configure first)");
    return rt.str(rt.call("app_text_ptr", app), n);
  };
  const frames = (n, draw) => {
    if (!Number.isInteger(n) || n < 0) throw new Error(`game: step(n): n must be a non-negative integer, got ${n}`);
    for (let i = 0; i < n; i++) {
      const rc = rt.call(draw ? "app_frame" : "app_step", app, DT);
      if (rc < 0) throw new Error(`game: ${draw ? "app_frame" : "app_step"} failed (${rc}), see the console`);
      hook.afterFrame?.(); // the page's mods (shell/web/mods_page.mjs), as after a frame of the animation loop
    }
  };
  const hook = {
    state: () => JSON.parse(text(rt.call("app_state", app))),
    // the panel the page draws itself (GameMode.page_panel): its JSON text, "" = nothing to draw
    pagePanel() { const n = rt.call("app_page_panel", app); return n === 0 ? "" : text(n); },
    // a tap on that panel (GameMode.page_line): one command line for the next step; it does not go through the console
    pageLine(line) {
      const [ptr, len] = rt.str_in(line);
      try {
        if (rt.call("app_page_line", app, ptr, len) !== 0) throw new Error(`game: pageLine(${JSON.stringify(line)}): ${text(rt.call("app_text_len", app))}`);
      } finally {
        rt.free(ptr);
      }
    },
    press(key) { const k = code(key); send(k, DOWN); send(k, UP); },
    // a press at `ms` into the next frame's window of input (app_input_at; GameInput.press_ms, docs/input.md)
    pressAt(key, ms) { const k = code(key); rt.call("app_input_at", app, KEY_EVENT, k, DOWN, 0, 0, 0, Number(ms)); send(k, UP); },
    holdAt(key, ms) { rt.call("app_input_at", app, KEY_EVENT, code(key), DOWN, 0, 0, 0, Number(ms)); },
    // when the action went down in the last stepped frame, ms into its window; -1 = it did not, -2 = no such action
    actionMs(name) {
      const [ptr, len] = rt.str_in(name);
      try { return rt.call("app_action_ms", app, ptr, len); } finally { rt.free(ptr); }
    },
    hold(key) { send(code(key), DOWN); },
    release(key) { send(code(key), UP); },
    releaseAll() { rt.call("app_release_input", app); },
    // the page going to the background and coming back (#199): 1 = an autosave was queued
    suspend(reason = 1) { return rt.call("app_suspend", app, reason); },
    wallClock(unixMs) { rt.call("app_wall_clock", app, Number(unixMs)); },
    thumbnailEvery(frames) { rt.call("app_thumbnail_every", app, frames); }, // 0 = no thumbnails (the default)
    playMs: () => rt.call("app_play_ms", app),
    autosaveMeta: () => JSON.parse(text(rt.call("app_autosave_meta", app))),
    resume(hiddenMs) { rt.call("app_resume", app, Number(hiddenMs)); },
    loadAutosave() { return rt.call("app_load_autosave", app); },
    autosaveState() { return rt.call("app_load_autosave_state", app); }, // 0 idle, 1 waiting, 2 loaded, -1 failed
    systemPrefs(reduceMotion, textScalePct, highContrast) { rt.call("app_system_prefs", app, reduceMotion ? 1 : 0, textScalePct, highContrast ? 1 : 0); },
    axis(device, axis, value) {
      if (!Number.isInteger(device) || device < 0 || device > 3 || !Number.isInteger(axis) || axis < 0 || axis > 7) throw new Error(`game: axis(${device}, ${axis}): device 0..3, axis 0..7`);
      rt.call("app_input", app, AXIS_EVENT, axis, device, 0, Number(value), 0);
    },
    padButton(device, button, down = true) {
      if (!Number.isInteger(device) || device < 0 || device > 3 || !Number.isInteger(button) || button < 0 || button >= PAD_BUTTON_STRIDE) throw new Error(`game: padButton(${device}, ${button}): device 0..3, button 0..${PAD_BUTTON_STRIDE - 1}`);
      send(PAD_BUTTON_BASE + PAD_BUTTON_STRIDE * device + button, down ? DOWN : UP);
    },
    rebind(line) {
      const [ptr, len] = rt.str_in(line);
      try {
        const rc = rt.call("app_rebind", app, ptr, len);
        if (rc === 0) return { ok: true };
        if (rc > 0) return { ok: false, conflicts: text(rt.call("app_text_len", app)).split(" ") };
        throw new Error(`game: rebind(${JSON.stringify(line)}) failed, see the console`);
      } finally {
        rt.free(ptr);
      }
    },
    resetBindings() { rt.call("app_bindings_reset", app); },
    access(line) {
      const [ptr, len] = rt.str_in(line);
      try {
        if (rt.call("app_access_set", app, ptr, len) !== 0) throw new Error(`game: access(${JSON.stringify(line)}) refused, see the console`);
      } finally {
        rt.free(ptr);
      }
    },
    accessText() { const n = rt.call("app_access_text", app); return n === 0 ? "" : text(n); },
    display(line) {
      const [ptr, len] = rt.str_in(line);
      try { return rt.call("app_display_set", app, ptr, len); } finally { rt.free(ptr); }
    },
    displayState: () => JSON.parse(text(rt.call("app_display", app))),
    // #219: linear memory and the assets' bytes (app/memory_report.mojo); reads the memory size itself, so it works headless
    memory: () => {
      const pages = rt.memory.buffer.byteLength / 65536;
      if (pages > memPages) memGrows += 1;
      memPages = pages;
      rt.call("app_memory_pages", app, pages, memGrows);
      return JSON.parse(text(rt.call("app_memory_report", app)));
    },
    resetDisplay() { rt.call("app_display_reset", app); },
    displayCaps(caps) { rt.call("app_display_caps", app, caps); },
    frameDue: (nowMs, refreshMs = 0) => rt.call("app_frame_due", app, Number(nowMs), Number(refreshMs)) === 1,
    resetAccess() { rt.call("app_access_reset", app); },
    captionsLoad(track) {
      const [ptr, len] = rt.str_in(track);
      try {
        if (rt.call("app_captions_load", app, ptr, len) !== 0) throw new Error("game: captionsLoad: the track was refused, see the console");
      } finally {
        rt.free(ptr);
      }
    },
    say(speaker, line, ms = 3000) {
      const [ptr, len] = rt.str_in(speaker ? `${speaker}\t${line}` : line);
      try {
        rt.call("app_caption_say", app, ptr, len, ms);
      } finally {
        rt.free(ptr);
      }
    },
    captions: () => JSON.parse(text(rt.call("app_captions_state", app))),
    shake(trauma) { rt.call("app_shake", app, trauma); },
    // #146: the in-game console (game/console.mojo), its log and replay, and photo mode (game/photo_camera.mojo)
    console(line) {
      const [ptr, len] = rt.str_in(line);
      try {
        const rc = rt.call("app_console", app, ptr, len);
        const out = text(rt.call("app_text_len", app));
        if (rc !== 0) throw new Error(`game: console(${JSON.stringify(line)}): ${out}`);
        return out;
      } finally {
        rt.free(ptr);
      }
    },
    consoleLog: () => text(rt.call("app_console_log", app)),
    consoleReplay(log) {
      const [ptr, len] = rt.str_in(log);
      try {
        if (rt.call("app_console_replay", app, ptr, len) !== 0) throw new Error(`game: consoleReplay: ${text(rt.call("app_text_len", app))}`);
      } finally {
        rt.free(ptr);
      }
    },
    cheated: () => rt.call("app_cheated", app) === 1,
    // #156: bug reports a developer replays to the same frame and hash (game/bug_report.mojo)
    bugRecord(window = 1800, every = 300) {
      if (rt.call("app_bug_record", app, window, every) !== 0) throw new Error(`game: bugRecord: ${text(rt.call("app_text_len", app))}`);
    },
    bugFreeze(error = "") {
      const [ptr, len] = rt.str_in(error);
      try {
        if (rt.call("app_bug_freeze", app, ptr, len) !== 0) throw new Error(`game: bugFreeze: ${text(rt.call("app_text_len", app))}`);
      } finally {
        rt.free(ptr);
      }
    },
    bugShot() {
      const n = rt.call("app_bug_shot", app);
      return n > 0 ? rt.bytes(rt.call("app_bug_ptr", app), n).slice() : null;
    },
    bugFinish(note = "", png = new Uint8Array(0)) {
      const [notePtr, noteLen] = rt.str_in(note);
      const pngPtr = rt.alloc(Math.max(png.length, 1));
      try {
        rt.bytes(pngPtr, png.length).set(png);
        const n = rt.call("app_bug_finish", app, pngPtr, BigInt(png.length), notePtr, noteLen);
        if (n < 0) throw new Error(`game: bugFinish: ${text(rt.call("app_text_len", app))}`);
        return rt.bytes(rt.call("app_bug_ptr", app), n).slice();
      } finally {
        rt.free(pngPtr);
        rt.free(notePtr);
      }
    },
    bugReport(note = "", png = new Uint8Array(0)) { hook.bugFreeze(); return hook.bugFinish(note, png); },
    bugLoad(bytes) {
      const ptr = rt.alloc(Math.max(bytes.length, 1));
      try {
        rt.bytes(ptr, bytes.length).set(bytes);
        const rc = rt.call("app_bug_load", app, ptr, BigInt(bytes.length));
        const out = text(rt.call("app_text_len", app));
        if (rc < 0) throw new Error(`game: bugLoad: ${out}`);
        const r = JSON.parse(out);
        r.screenshot = r.shot ? rt.bytes(rt.call("app_bug_ptr", app), r.shot).slice() : new Uint8Array(0);
        return r;
      } finally {
        rt.free(ptr);
      }
    },
    bugHold: (on) => rt.call("app_bug_hold", app, on === undefined ? -1 : on ? 1 : 0) === 1,
    photo(on = true) { return rt.call("app_photo", app, on ? 1 : 0) === 1; },
    photoSet(name, value) {
      const i = ["focus", "fstop", "exposure", "bloom", "scale", "focal", "user0", "user1", "user2", "user3"].indexOf(name);
      if (i < 0) throw new Error(`game: photoSet: name must be focus, fstop, exposure, bloom, scale, focal or user0 .. user3`);
      return rt.call("app_photo_set", app, i, value);
    },
    photoMove: (forward, right, up, seconds) => rt.call("app_photo_move", app, forward, right, up, seconds),
    photoCapture() { if (rt.call("app_photo_capture", app) !== 0) throw new Error("game: photoCapture: not in photo mode"); },
    shakeOffset: () => [rt.call("app_shake_offset", app, 0), rt.call("app_shake_offset", app, 1)],
    prompt(action, device = "keyboard") {
      const d = DEVICES[device];
      if (d === undefined) throw new Error(`game: prompt: device must be one of ${Object.keys(DEVICES).join(", ")}`);
      const [ptr, len] = rt.str_in(action);
      try {
        const n = rt.call("app_prompt", app, ptr, len, d);
        if (n < 0) throw new Error(`game: prompt: no action or slot ${JSON.stringify(action)}`);
        return n === 0 ? "" : text(n);
      } finally {
        rt.free(ptr);
      }
    },
    step(n = 1, draw = true) { frames(n, draw); return hook.hash(); },
    hash: () => BigInt.asUintN(64, rt.call("app_game_hash", app)).toString(),
    events: () => JSON.parse(text(rt.call("app_events", app))),
    configure(seed = 0, scene = "") {
      if (!/^\d+$/.test(String(seed))) throw new Error(`game: seed must be a non-negative integer, got ${JSON.stringify(seed)}`);
      const [ptr, len] = rt.str_in(scene);
      try {
        const rc = rt.call("app_configure", app, BigInt(seed), ptr, len);
        if (rc === -1) throw new Error("game: this game has no seeds or scenes (GameMode.reset returned False)");
        if (rc !== 0) throw new Error(`game: configure(${seed}, ${JSON.stringify(scene)}) failed (${rc}), see the console`);
      } finally {
        rt.free(ptr);
      }
    },
  };
  return hook;
}
