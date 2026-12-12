// Remote attach to a running game (ludens-engine #13): the page (or node, scripts/attach_node.mjs) opens a WebSocket to
// `ludens relay` (scripts/attach_relay.py), which a `ludens attach --port P` peer or the editor reaches over TCP. Each
// WebSocket message is one session line; the game answers it with one message. The lines are those of an editor-core
// session (docs/debug-tools.md), answered through the `window.game` hook (game_hook.mjs), so this file knows no game:
//
//   pause | resume        the page stops / restarts stepping the game from its animation loop (a peer that steps
//                         the game itself pauses first, so its hashes can be compared with a local run)
//   tick <n>              n steps of 1/60 s (paused only)
//   hash                  hash <16 hex> tick <t>        (the game's hash and GameMode.state()'s tick)
//   reset <seed> [scene]  start the game over (window.game.configure)
//   cmd <line...>         one console line (game/console.mojo), run before the next step: `cmd teleport 0 3 -4`
//   cvar <name> <value>   a console cvar, checked now, applied before the next step;   cvars   the console's help
//   press | hold | release <key>    input, a DOM KeyboardEvent.code or one letter or digit
//   state                 GameMode.state() as JSON;   log   the console log (`frame line` per line)
//   quit                  detach: the page runs its own frames again; answers `bye`
//
// A refused line answers `error: <message>` and changes nothing. Editor lines (undo, redo, reload, save) are refused:
// a game has no undo stack and no scene file.

const EDITOR_ONLY = new Set(["undo", "redo", "reload", "save"]);
const hex16 = (dec) => BigInt(dec).toString(16).padStart(16, "0");

// The answering half, with no socket: `answer(line)` -> reply text. `paused` is read and set through the two callbacks so
// the page's animation loop and this agree. `stepLast(n)` steps n frames; the page draws the last one, node draws none.
export function createSession({ game, setPaused, isPaused, step }) {
  const words = (line) => line.trim().split(/\s+/).filter(Boolean);
  const hash = () => `hash ${hex16(game.hash())} tick ${game.state().tick}`;
  const handlers = {
    pause: () => { setPaused(true); return "ok paused"; },
    resume: () => { setPaused(false); return "ok running"; },
    tick: ([n]) => {
      if (!isPaused()) throw new Error("tick needs pause first (the page is stepping the game itself)");
      const k = Number(n);
      if (!Number.isInteger(k) || k < 0 || k > 1e6) throw new Error(`tick: ${n} is not a whole number 0..1000000`);
      step(k);
      return hash();
    },
    hash: () => hash(),
    reset: ([seed = "0", scene = ""]) => {
      if (!/^[0-9]+$/.test(seed)) throw new Error(`reset: seed ${seed} is not a whole number`);
      game.configure(seed, scene);
      return hash();
    },
    cmd: (args) => {
      if (!args.length) throw new Error("cmd needs a console line");
      const out = game.console(args.join(" "));
      return out ? `ok ${out}` : "ok";
    },
    cvar: (args) => {
      if (args.length !== 2) throw new Error("cvar <name> <value>");
      const out = game.console(args.join(" "));
      return out ? `ok ${out}` : "ok";
    },
    cvars: () => game.console("help"),
    press: ([k]) => { game.press(k); return "ok"; },
    hold: ([k]) => { game.hold(k); return "ok"; },
    release: ([k]) => { game.release(k); return "ok"; },
    state: () => JSON.stringify(game.state()),
    log: () => game.consoleLog(),
    quit: () => { setPaused(false); return "bye"; },
  };
  return {
    answer(line) {
      const [name, ...args] = words(line);
      if (!name) return "error: empty line";
      if (EDITOR_ONLY.has(name)) return `error: ${name} is an editor-core line; a game answers ${Object.keys(handlers).join(", ")}`;
      const h = handlers[name];
      if (!h) return `error: unknown line ${JSON.stringify(name)}; a game answers ${Object.keys(handlers).join(", ")}`;
      try {
        return h(args);
      } catch (e) {
        return `error: ${String(e && e.message || e).replace(/^game: /, "")}`;
      }
    },
  };
}

// The socket half: connect to `url` (the relay WebSocket URL), answer each message, reconnect every `retryMs` while closed so a relay
// started after the page still finds it. Returns { close() , stats }: stats.lines answered, stats.connected.
export function attach(url, session, { retryMs = 1000, log = () => {} } = {}) {
  const stats = { lines: 0, connected: false, closed: false };
  let ws = null;
  const open = () => {
    if (stats.closed) return;
    ws = new WebSocket(url);
    ws.addEventListener("open", () => { stats.connected = true; log(`attach: connected to ${url}`); });
    ws.addEventListener("message", (e) => {
      const reply = session.answer(String(e.data));
      stats.lines++;
      ws.send(reply);
    });
    ws.addEventListener("close", () => {
      if (stats.connected) log("attach: relay closed");
      stats.connected = false;
      if (!stats.closed) setTimeout(open, retryMs);
    });
    ws.addEventListener("error", () => {}); // close follows
  };
  open();
  return { stats, close() { stats.closed = true; ws?.close(); } };
}
