import { createCrashImports } from "./crash_host.mjs";
import { createTelemetryImports } from "./telemetry_host.mjs";
import { browserDevice, createDeviceImports } from "./device_host.mjs";
import { browserServices, createWebServices, SVC_SHARE, SVC_LOCATION } from "./web_services.mjs";

// os_* imports (ludens-engine #8): the platform services a game or an editor needs, as generic imports.
//   os_clipboard_write(ptr, len)            -> 0 queued, -1 refused
//   os_clipboard_read_request()             -> 0 queued
//   os_file_write(path_ptr, path_len, data_ptr, data_len) -> 0 queued, -1 invalid path / too large
//   os_file_read_request(id, path_ptr, path_len)          -> 0 queued, -1 invalid path
//   os_poll(buf, cap)                       -> bytes of the next result copied to buf, 0 if none, -1 if the next one was larger
//                                              than cap (it is dropped and counted in status.dropped; poll again for the next)
//   os_dir_list_request(id, path_ptr, path_len)          -> 0 queued, -1 invalid path ("" is the storage's root)
//   os_asset_request(id, name_ptr, name_len, offset, length) -> 0 queued, -1 the pack has no such file (`pack`: stream_host.mjs);
//                                              length 0: the whole file, else that many bytes from offset
//   os_file_open_dialog(id, accept_ptr, accept_len)      -> 0 queued, -1 no dialog here / bad accept list (".png,.txt", or "")
//   os_file_save_dialog(id, name_ptr, name_len, data_ptr, data_len) -> 0 queued, -1 no dialog here / bad name / too large
//   os_text_input_start(x, y, w, h) / os_text_input_rect(x, y, w, h) / os_text_input_end()  -> 0, -1 no text input here
//                                              (f32 canvas pixels: the caret's rectangle, where the IME puts its candidate window)
// A result packet is [kind u8][id u32 LE][status u8][payload]: kind 1 = clipboard text (id 0), kind 2 = file read
// (id of the request; status 0 ok, 1 not found, 2 error), kind 3 = directory list (status 0 ok, payload the names
// joined by "\n" in code-unit order, a directory with a trailing "/"; 1 not found; 2 error), kind 4 = open dialog (status
// 0: payload [name length u16 LE][name UTF-8][file bytes]; 3 cancelled; 2 error or larger than MAX_FILE_BYTES), kind 5 =
// save dialog (status 0: payload the name it was saved as; 3 cancelled; 2 error), kind 6 = text input (id 0; status
// 0 commit: payload the committed UTF-8; 1 composition: payload [cursor u32 LE, in code points][the composition UTF-8];
// 2 composition cancelled, no payload), kind 7 = a packed file (status 0: the payload is the file; 1 gone; 2 not read whole).
// The dialogs only ever touch the one file the user picked: a game gets its bytes
// or hands over bytes to save, never a path. Asynchronous work never calls back into wasm: its result
// is queued and the game takes it with os_poll inside a frame (ludens-wasm-rt's re-entry rule).
// os_crash_arm(ptr, len) and `crash.capture(error)` (#147) are in crash_host.mjs; the report goes to the same storage.
// os_tel_collector, os_tel_send and os_random (#147) are in telemetry_host.mjs: `collector` is the URL batches and reports are
// POSTed to (none by default: then nothing is sent and the consent screen is not shown).
//   os_svc_available(svc) -> 0, os_svc_request(...) -> -5: no store or ads on the web (app/os_service.mojo), unless
//   `services` is given: createFakeServices (services_fake.mjs) answers them, for `?services=fake` and the tests.
//   The share sheet, notifications and location (svc 5 to 7) are the browser's own, in web_services.mjs (`webServices`
//   injects fakes of the browser objects for tests).
// The device imports (os_dev_*: haptics, motion, screen, pointer lock, camera, microphone; #135) are in device_host.mjs, and use the same os_poll queue.
// What it cannot do, on purpose (Play policy, ludens-engine #23): load code, run commands, install anything, or touch a
// path outside the app's own storage. File paths are relative, `/`-separated, with no `.` / `..` / empty segment.
export const MAX_FILE_BYTES = 64 * 1024 * 1024;
export const MAX_CLIPBOARD_BYTES = 1024 * 1024;
export const KIND_CLIPBOARD = 1;
export const KIND_FILE = 2;
export const KIND_DIR = 3;
export const KIND_OPEN = 4;
export const KIND_SAVE_AS = 5;
export const KIND_TEXT = 6;
export const KIND_ASSET = 7;
export const TEXT_COMMIT = 0, TEXT_COMPOSE = 1, TEXT_CANCEL = 2;
export const STATUS_CANCELLED = 3;

export function validPath(p) {
  if (typeof p !== "string" || p.length === 0 || p.length > 256) return false;
  if (!/^[A-Za-z0-9._\- /]+$/.test(p)) return false;
  if (p.startsWith("/") || p.endsWith("/")) return false;
  return p.split("/").every((s) => s.length > 0 && s !== "." && s !== "..");
}

/** A file name for a save dialog: one path segment. */
export function validName(n) {
  return validPath(n) && !n.includes("/");
}

/** An accept list for an open dialog: "" (any file) or extensions like ".png,.txt". */
export function validAccept(a) {
  return typeof a === "string" && a.length <= 128 && /^(\.[A-Za-z0-9]{1,16}(,\.[A-Za-z0-9]{1,16})*)?$/.test(a);
}

const sortNames = (names) => names.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

export function memoryStorage() {
  const files = new Map();
  return {
    files,
    async write(path, bytes) { files.set(path, bytes.slice()); },
    async read(path) { return files.has(path) ? files.get(path).slice() : null; },
    /** The names directly in `dir` ("" = root), a directory with a trailing "/"; null if nothing is there. */
    async list(dir) {
      const prefix = dir === "" ? "" : dir + "/";
      const names = new Set();
      for (const k of files.keys()) {
        if (!k.startsWith(prefix)) continue;
        const rest = k.slice(prefix.length);
        const slash = rest.indexOf("/");
        names.add(slash < 0 ? rest : rest.slice(0, slash + 1));
      }
      if (names.size === 0 && dir !== "") return null;
      return sortNames([...names]);
    },
  };
}

/** The browser's origin-private file system. Not exercised under node (no OPFS there); the node test uses memoryStorage. */
export function opfsStorage() {
  const dirOf = async (path, create) => {
    let dir = await navigator.storage.getDirectory();
    const parts = path.split("/");
    for (const part of parts.slice(0, -1)) dir = await dir.getDirectoryHandle(part, { create });
    return [dir, parts[parts.length - 1]];
  };
  return {
    async write(path, bytes) {
      const [dir, name] = await dirOf(path, true);
      const w = await (await dir.getFileHandle(name, { create: true })).createWritable();
      await w.write(bytes);
      await w.close();
    },
    async read(path) {
      try {
        const [dir, name] = await dirOf(path, false);
        return new Uint8Array(await (await (await dir.getFileHandle(name)).getFile()).arrayBuffer());
      } catch { return null; }
    },
    async list(dir) {
      let d = await navigator.storage.getDirectory();
      try {
        for (const part of dir === "" ? [] : dir.split("/")) d = await d.getDirectoryHandle(part);
      } catch { return null; }
      const names = [];
      for await (const [name, h] of d.entries()) names.push(h.kind === "directory" ? name + "/" : name);
      return sortNames(names);
    },
  };
}

/** Open and save dialogs in a browser. With the File System Access API (Chrome, Edge) the system pickers; without it, or with
 * `{ picker: false }`, an <input type=file> to open and a download to save (Firefox, Safari). Either way the game only sees
 * the bytes of the one file the user picked. Browsers allow a picker only shortly after a user gesture (a click or a key). */
export function browserDialogs({ picker = true, doc = globalThis.document } = {}) {
  const usePicker = picker && typeof globalThis.showOpenFilePicker === "function";
  const types = (accept) => (accept ? [{ description: accept, accept: { "application/octet-stream": accept.split(",") } }] : undefined);
  return {
    async open(accept) {
      if (usePicker) {
        let handle;
        try { [handle] = await globalThis.showOpenFilePicker({ types: types(accept), multiple: false }); }
        catch (e) { if (e?.name === "AbortError") return null; throw e; }
        const f = await handle.getFile();
        return { name: f.name, bytes: new Uint8Array(await f.arrayBuffer()) };
      }
      const input = doc.createElement("input");
      input.type = "file";
      if (accept) input.accept = accept;
      input.style.display = "none";
      doc.body.appendChild(input);
      try {
        const file = await new Promise((resolve) => {
          input.addEventListener("change", () => resolve(input.files[0] ?? null), { once: true });
          input.addEventListener("cancel", () => resolve(null), { once: true });
          input.click();
        });
        return file ? { name: file.name, bytes: new Uint8Array(await file.arrayBuffer()) } : null;
      } finally { input.remove(); }
    },
    async save(name, bytes) {
      if (picker && typeof globalThis.showSaveFilePicker === "function") {
        let handle;
        try { handle = await globalThis.showSaveFilePicker({ suggestedName: name }); }
        catch (e) { if (e?.name === "AbortError") return null; throw e; }
        const w = await handle.createWritable();
        await w.write(bytes);
        await w.close();
        return handle.name;
      }
      const url = URL.createObjectURL(new Blob([bytes]));
      const a = doc.createElement("a");
      a.href = url;
      a.download = name;
      doc.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(url), 60000);
      return name; // a download cannot report a cancel: the browser's own prompt, if any, decides
    },
  };
}

const cpLen = (s) => [...s].length;

/** Text input and IME in a browser: a hidden <textarea> placed over the caret rectangle, so the IME's candidate window opens
 * there. Composition events become `compose` / `commit` / `cancel` events; plain typing (no IME) becomes `commit`.
 * `canvas` maps canvas pixels to CSS pixels (its client rectangle over its width and height). */
export function browserTextInput({ doc = globalThis.document, canvas = null } = {}) {
  let ta = null, sink = null;
  const place = (r) => {
    if (!ta) return;
    let { x, y, w, h } = r, ox = 0, oy = 0, s = 1;
    if (canvas) {
      const b = canvas.getBoundingClientRect();
      ox = b.left; oy = b.top; s = canvas.width ? b.width / canvas.width : 1;
    }
    Object.assign(ta.style, { left: `${ox + x * s}px`, top: `${oy + y * s}px`, width: `${Math.max(1, w * s)}px`, height: `${Math.max(1, h * s)}px` });
  };
  return {
    get element() { return ta; },
    start(rect, onEvent) {
      sink = onEvent;
      if (!ta) {
        ta = doc.createElement("textarea");
        ta.setAttribute("autocapitalize", "off");
        ta.setAttribute("autocomplete", "off");
        ta.setAttribute("spellcheck", "false");
        Object.assign(ta.style, { position: "fixed", opacity: "0", padding: "0", border: "0", resize: "none", overflow: "hidden", zIndex: "-1" });
        let start = 0;
        ta.addEventListener("compositionstart", () => { start = ta.selectionStart; });
        ta.addEventListener("compositionupdate", (e) => {
          const text = e.data ?? "";
          const caret = Math.max(0, Math.min(text.length, ta.selectionEnd - start));
          sink?.({ type: "compose", text, cursor: cpLen(text.slice(0, caret)) });
        });
        ta.addEventListener("compositionend", (e) => {
          const text = e.data ?? "";
          sink?.(text ? { type: "commit", text } : { type: "cancel" });
          ta.value = "";
        });
        ta.addEventListener("input", (e) => {
          if (e.isComposing || e.inputType !== "insertText" || !e.data) return;
          sink?.({ type: "commit", text: e.data });
          ta.value = "";
        });
        doc.body.appendChild(ta);
      }
      place(rect);
      ta.focus();
    },
    rect(r) { place(r); },
    end() {
      sink = null;
      if (ta) { ta.blur(); ta.remove(); ta = null; }
    },
  };
}

export function createOsImports(rt, {
  clipboard = globalThis.navigator?.clipboard, storage = memoryStorage(), device = browserDevice(), sourceMap = null,
  dialogs = globalThis.document ? browserDialogs() : null, textInput = globalThis.document ? browserTextInput() : null,
  services = null, webServices = undefined, collector = null, pack = null,
} = {}) {
  const inbox = [];
  // Storage calls run one after another in the order the game made them: a read or list queued after a write sees that
  // write. OPFS writes take as long as the disk does (#427: with Chrome's file renames slowed, a read 200 ms after a
  // write found nothing).
  // A call with none pending starts at once (memoryStorage's write lands before os_file_write returns, as before).
  let storageTail = null, storagePending = 0;
  const inOrder = (f) => {
    const p = storagePending === 0 ? (async () => f())() : storageTail.then(f);
    storagePending++;
    storageTail = p.catch(() => {}).finally(() => { storagePending--; });
    return p;
  };
  const status = { clipboardWrites: 0, fileWrites: 0, fileReads: 0, dirLists: 0, dialogs: 0, textEvents: 0, textActive: false, refused: 0, dropped: 0 };
  const packet = (kind, id, st, payload) => {
    const out = new Uint8Array(6 + payload.length);
    out[0] = kind;
    new DataView(out.buffer).setUint32(1, id >>> 0, true);
    out[5] = st;
    out.set(payload, 6);
    return out;
  };
  const enc = new TextEncoder();
  const textEvent = (ev) => {
    status.textEvents++;
    if (ev.type === "commit") inbox.push(packet(KIND_TEXT, 0, TEXT_COMMIT, enc.encode(ev.text)));
    else if (ev.type === "compose") {
      const t = enc.encode(ev.text);
      const p = new Uint8Array(4 + t.length);
      new DataView(p.buffer).setUint32(0, ev.cursor >>> 0, true);
      p.set(t, 4);
      inbox.push(packet(KIND_TEXT, 0, TEXT_COMPOSE, p));
    } else inbox.push(packet(KIND_TEXT, 0, TEXT_CANCEL, new Uint8Array(0)));
  };
  const rect = (x, y, w, h) => ({ x: Number(x), y: Number(y), w: Number(w), h: Number(h) });
  const dev = createDeviceImports(rt, (p) => inbox.push(p), device); // os_dev_*: shell/web/device_host.mjs
  const crash = createCrashImports(rt, storage, { sourceMap }); // os_crash_arm: shell/web/crash_host.mjs
  const tel = createTelemetryImports(rt, { collector }); // os_tel_*, os_random: shell/web/telemetry_host.mjs
  // services: a function (push) -> { available(svc), request(svc, op, id, bytes) }, e.g. createFakeServices
  const pushSvc = (kind, id, st, payload) => inbox.push(packet(kind, id, st, payload));
  const svc = services ? services(pushSvc) : null;
  const web = createWebServices(pushSvc, webServices ?? (globalThis.navigator ? browserServices() : {}));
  const isWeb = (s) => s >= SVC_SHARE && s <= SVC_LOCATION;
  return {
    status,
    device: dev.status,
    crash,
    telemetry: tel.status,
    env: {
      ...dev.env,
      ...crash.env,
      ...tel.env,
      // In-app purchases and ads (app/os_service.mojo, docs/store-ads.md): a web page has no store and no ad network.
      os_svc_available(s) {
        s = Number(s);
        return isWeb(s) ? web.available(s) : svc ? svc.available(s) : 0;
      },
      os_svc_request(s, op, id, ptr, len) {
        s = Number(s);
        const bytes = rt.bytes(ptr, len).slice();
        if (isWeb(s)) return web.request(s, Number(op), Number(id) >>> 0, bytes);
        if (!svc) { status.refused++; return -5; }
        return svc.request(s, Number(op), Number(id) >>> 0, bytes);
      },
      os_clipboard_write(ptr, len) {
        if (!clipboard || Number(len) > MAX_CLIPBOARD_BYTES) { status.refused++; return -1; }
        const text = rt.str(ptr, len);
        status.clipboardWrites++;
        clipboard.writeText(text).catch(() => {});
        return 0;
      },
      os_clipboard_read_request() {
        if (!clipboard) return -1;
        clipboard.readText().then(
          (t) => inbox.push(packet(KIND_CLIPBOARD, 0, 0, new TextEncoder().encode(t))),
          () => inbox.push(packet(KIND_CLIPBOARD, 0, 2, new Uint8Array(0))),
        );
        return 0;
      },
      os_file_write(pp, pl, dp, dl) {
        const path = rt.str(pp, pl);
        if (!validPath(path) || Number(dl) > MAX_FILE_BYTES) { status.refused++; return -1; }
        const data = rt.bytes(dp, dl).slice(); // copy: wasm memory may move
        status.fileWrites++;
        inOrder(() => storage.write(path, data)).catch(() => {});
        return 0;
      },
      os_file_read_request(id, pp, pl) {
        const path = rt.str(pp, pl);
        if (!validPath(path)) { status.refused++; return -1; }
        const rid = Number(id);
        status.fileReads++;
        inOrder(() => storage.read(path)).then(
          (b) => inbox.push(b ? packet(KIND_FILE, rid, 0, b) : packet(KIND_FILE, rid, 1, new Uint8Array(0))),
          () => inbox.push(packet(KIND_FILE, rid, 2, new Uint8Array(0))),
        );
        return 0;
      },
      os_asset_request(id, np, nl, offset, length) {
        const rid = Number(id);
        if (pack?.request(rt.str(np, nl), (st, data) => inbox.push(packet(KIND_ASSET, rid, st, data)), Number(offset), Number(length))) return 0;
        status.refused++;
        return -1;
      },
      os_dir_list_request(id, pp, pl) {
        const path = rt.str(pp, pl);
        if (!(path === "" || validPath(path)) || !storage.list) { status.refused++; return -1; }
        const rid = Number(id);
        status.dirLists++;
        inOrder(() => storage.list(path)).then(
          (names) => inbox.push(names ? packet(KIND_DIR, rid, 0, enc.encode(names.join("\n"))) : packet(KIND_DIR, rid, 1, new Uint8Array(0))),
          () => inbox.push(packet(KIND_DIR, rid, 2, new Uint8Array(0))),
        );
        return 0;
      },
      os_file_open_dialog(id, ap, al) {
        const accept = rt.str(ap, al);
        if (!dialogs || !validAccept(accept)) { status.refused++; return -1; }
        const rid = Number(id);
        status.dialogs++;
        dialogs.open(accept).then(
          (f) => {
            if (!f) { inbox.push(packet(KIND_OPEN, rid, STATUS_CANCELLED, new Uint8Array(0))); return; }
            if (f.bytes.length > MAX_FILE_BYTES) { inbox.push(packet(KIND_OPEN, rid, 2, new Uint8Array(0))); return; }
            const name = enc.encode(f.name).slice(0, 65535);
            const p = new Uint8Array(2 + name.length + f.bytes.length);
            new DataView(p.buffer).setUint16(0, name.length, true);
            p.set(name, 2);
            p.set(f.bytes, 2 + name.length);
            inbox.push(packet(KIND_OPEN, rid, 0, p));
          },
          () => inbox.push(packet(KIND_OPEN, rid, 2, new Uint8Array(0))),
        );
        return 0;
      },
      os_file_save_dialog(id, np, nl, dp, dl) {
        const name = rt.str(np, nl);
        if (!dialogs || !validName(name) || Number(dl) > MAX_FILE_BYTES) { status.refused++; return -1; }
        const data = rt.bytes(dp, dl).slice();
        const rid = Number(id);
        status.dialogs++;
        dialogs.save(name, data).then(
          (saved) => inbox.push(saved ? packet(KIND_SAVE_AS, rid, 0, enc.encode(saved)) : packet(KIND_SAVE_AS, rid, STATUS_CANCELLED, new Uint8Array(0))),
          () => inbox.push(packet(KIND_SAVE_AS, rid, 2, new Uint8Array(0))),
        );
        return 0;
      },
      os_text_input_start(x, y, w, h) {
        if (!textInput) return -1;
        status.textActive = true;
        textInput.start(rect(x, y, w, h), textEvent);
        return 0;
      },
      os_text_input_rect(x, y, w, h) {
        if (!textInput) return -1;
        textInput.rect(rect(x, y, w, h));
        return 0;
      },
      os_text_input_end() {
        if (!textInput) return -1;
        status.textActive = false;
        textInput.end();
        return 0;
      },
      os_poll(buf, cap) {
        const next = inbox[0];
        if (!next) return 0n;
        if (next.length > Number(cap)) {
          // Same rule as net_poll: a result larger than cap is dropped and counted, not left to block the queue.
          inbox.shift();
          status.dropped++;
          return -1n;
        }
        inbox.shift();
        rt.put(buf, next);
        return BigInt(next.length);
      },
    },
  };
}
