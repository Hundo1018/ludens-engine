// os_* directory list, open / save dialogs and text input / IME (ludens-engine #8), driven through a real wasm module
// (build/os_input_probe.wasm) with injected backends, and a ui/ text field fed by the IME events (#17).
// usage: node test_os_input.mjs os_input_probe.wasm <ludens-wasm-rt host.mjs>
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { createOsImports, memoryStorage, validAccept, validName, KIND_DIR, KIND_OPEN, KIND_SAVE_AS, STATUS_CANCELLED } from "../shell/web/os_host.mjs";

const [wasm, hostMjs] = process.argv.slice(2);
const { instantiate } = await import(pathToFileURL(hostMjs));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));
const dec = new TextDecoder();

// fake backends: storage with a few files, dialogs that answer from a script, a text input that records its calls
const storage = memoryStorage();
await storage.write("saves/a.bin", Uint8Array.of(1));
await storage.write("saves/b.bin", Uint8Array.of(2));
await storage.write("saves/old/c.bin", Uint8Array.of(3));
await storage.write("settings.txt", Uint8Array.of(4));
const dialogAnswers = [];
const saved = [];
const dialogs = {
  async open(accept) { return dialogAnswers.shift()(accept); },
  async save(name, bytes) { const a = dialogAnswers.shift(); return a(name, bytes); },
};
const tiCalls = [];
let sink = null;
const textInput = {
  start(r, onEvent) { tiCalls.push(["start", r]); sink = onEvent; },
  rect(r) { tiCalls.push(["rect", r]); },
  end() { tiCalls.push(["end"]); sink = null; },
};
let os;
const rt = await instantiate(readFileSync(wasm), { libs: [(r) => (os = createOsImports(r, { storage, dialogs, textInput }))] });
const str = (s) => rt.str_in(s);
const buf = rt.alloc(1 << 16);
const poll = () => {
  // the probe has no router export for dialogs: read os_poll through the host directly, as the router would
  const n = Number(os.env.os_poll(buf, 1n << 16n));
  if (n <= 0) return n;
  const b = rt.bytes(buf, n).slice();
  return { kind: b[0], id: new DataView(b.buffer).getUint32(1, true), status: b[5], payload: b.slice(6) };
};

// ---- directory list
let [p, l] = str("saves");
check(rt.call("p_dir", 1, p, l) === 0, "dir list of saves/ is queued");
await tick();
let pk = poll();
check(pk.kind === KIND_DIR && pk.id === 1 && pk.status === 0 && dec.decode(pk.payload) === "a.bin\nb.bin\nold/", "saves/ lists a.bin, b.bin and the directory old/, sorted");
[p, l] = str("");
rt.call("p_dir", 2, p, l);
await tick();
pk = poll();
check(pk.status === 0 && dec.decode(pk.payload) === "saves/\nsettings.txt", "\"\" lists the storage's root");
[p, l] = str("nothing");
rt.call("p_dir", 3, p, l);
await tick();
check(poll().status === 1, "a directory that does not exist: status 1");
let refused = 0;
for (const bad of ["../", "/", "a/../b", "/etc", "saves/"]) { const [bp, bl] = str(bad); if (rt.call("p_dir", 4, bp, bl) === -1) refused++; }
check(refused === 5, "5 directory paths that leave the storage or are malformed are refused");

// ---- open dialog
dialogAnswers.push((accept) => ({ name: "level 1.txt", bytes: new TextEncoder().encode("hello 中文") }));
[p, l] = str(".txt,.json");
check(rt.call("p_open", 10, p, l) === 0, "open dialog with accept .txt,.json is queued");
await tick();
pk = poll();
const nameLen = new DataView(pk.payload.buffer, pk.payload.byteOffset).getUint16(0, true);
check(pk.kind === KIND_OPEN && pk.id === 10 && pk.status === 0 && dec.decode(pk.payload.slice(2, 2 + nameLen)) === "level 1.txt"
  && dec.decode(pk.payload.slice(2 + nameLen)) === "hello 中文", "the picked file comes back as [name length][name][bytes]");
dialogAnswers.push(() => null);
rt.call("p_open", 11, p, l);
await tick();
pk = poll();
check(pk.kind === KIND_OPEN && pk.id === 11 && pk.status === STATUS_CANCELLED, "a cancelled open dialog: status 3");
dialogAnswers.push(() => { throw new Error("denied"); });
rt.call("p_open", 12, p, l);
await tick();
check(poll().status === 2, "an open dialog that fails: status 2");
[p, l] = str("txt");
check(rt.call("p_open", 13, p, l) === -1, "an accept list without dots is refused");
check(validAccept("") && validAccept(".png") && !validAccept(".png;.exe") && !validAccept("*"), "validAccept: empty or .ext lists only");

// ---- save dialog
const data = Uint8Array.from({ length: 500 }, (_, i) => (i * 11) & 255);
const dp = rt.alloc(data.length); rt.put(dp, data);
dialogAnswers.push((name, bytes) => { saved.push([name, bytes]); return "chosen.bin"; });
[p, l] = str("export.bin");
check(rt.call("p_save", 20, p, l, dp, BigInt(data.length)) === 0, "save dialog for export.bin is queued");
await tick();
pk = poll();
check(pk.kind === KIND_SAVE_AS && pk.id === 20 && pk.status === 0 && dec.decode(pk.payload) === "chosen.bin", "the name the user saved under comes back");
check(saved[0][0] === "export.bin" && saved[0][1].length === 500 && saved[0][1].every((v, i) => v === data[i]), "the dialog got the suggested name and the 500 bytes intact");
dialogAnswers.push(() => null);
rt.call("p_save", 21, p, l, dp, 4n);
await tick();
check(poll().status === STATUS_CANCELLED, "a cancelled save dialog: status 3");
refused = 0;
for (const bad of ["dir/x.bin", "../x", "", "a\\b"]) { const [bp, bl] = str(bad); if (rt.call("p_save", 22, bp, bl, dp, 4n) === -1) refused++; }
check(refused === 4 && validName("a.bin") && !validName("a/b"), "a suggested name must be one file name: 4 refused");
check(poll() === 0, "nothing else is queued");

// no dialogs and no text input here (a host without them): -1
const rt2 = await instantiate(readFileSync(wasm), { libs: [(r) => createOsImports(r, { storage, dialogs: null, textInput: null })] });
const [q, ql] = rt2.str_in(".txt");
check(rt2.call("p_open", 1, q, ql) === -1 && rt2.call("p_ti_start", 0, 0, 1, 1) === -1, "without dialogs or text input the calls return -1");

// ---- text input and IME through a ui/ text field (app/os_text.mojo, ui/immediate.mojo)
const f = rt.call("p_tf_new");
const shown = () => { const n = rt.call("p_tf_shown", f, buf, 4096); return dec.decode(rt.bytes(buf, n)); };
const text = () => { const n = rt.call("p_tf_text", f, buf, 4096); return dec.decode(rt.bytes(buf, n)); };
const frame = (x = 300, y = 600, down = 0) => rt.call("p_tf_frame", f, x, y, down);
check(frame() === 0 && tiCalls.length === 0, "no field focused: no text input call");
frame(30, 50, 0); frame(30, 50, 1);
check(frame(30, 50, 0) === 0 && tiCalls.length === 1 && tiCalls[0][0] === "start", "a click on the field opens text input once (os_text_input_start)");
check(Math.abs(tiCalls[0][1].x - 24) < 1e-4 && tiCalls[0][1].y === 40 && tiCalls[0][1].h === 32, "...at the caret: x 24 (field x 20 + 4), y 40, 32 tall");
check(frame() === 0 && tiCalls.length === 1, "a steady caret makes no further call");
// zhuyin: ㄓ -> ㄓㄨㄥ -> 中, committed; then pinyin: w -> wen -> 文
sink({ type: "compose", text: "ㄓ", cursor: 1 });
frame();
check(shown() === "ㄓ" && text() === "", "composition ㄓ is shown, the value is still empty");
sink({ type: "compose", text: "ㄓㄨㄥ", cursor: 3 });
frame();
check(shown() === "ㄓㄨㄥ", "composition update ㄓㄨㄥ replaces it");
sink({ type: "commit", text: "中" });
frame();
check(text() === "中" && shown() === "中", "commit 中: the value is 中 and no composition is left");
const last = tiCalls[tiCalls.length - 1];
check(tiCalls.length >= 2 && tiCalls.slice(1).every((c) => c[0] === "rect") && last[1].x > 24, `the caret moved: the candidate window follows (${tiCalls.length - 1} os_text_input_rect calls, last x ${last[1].x.toFixed(1)})`);
sink({ type: "compose", text: "w", cursor: 1 });
sink({ type: "compose", text: "wen", cursor: 2 });
frame();
check(shown() === "中wen", "pinyin composition wen after 中 (two events in one frame: the last wins)");
const caretMid = rt.call("p_tf_caret_x", f);
sink({ type: "compose", text: "wen", cursor: 3 });
frame();
check(rt.call("p_tf_caret_x", f) > caretMid, "the caret moves inside the composition with its cursor");
sink({ type: "commit", text: "文" });
frame();
check(text() === "中文", "commit 文: the value is 中文");
sink({ type: "compose", text: "x", cursor: 1 });
sink({ type: "cancel" });
frame();
check(text() === "中文" && shown() === "中文", "a cancelled composition leaves the value");
sink({ type: "commit", text: "ab" });
frame();
check(text() === "中文ab", "plain typing arrives as a commit");
const before = tiCalls.length;
frame(500, 500, 1); // a press outside: the screen drops focus at the end of this frame
check(frame() === 1 && tiCalls[tiCalls.length - 1][0] === "end" && tiCalls.slice(before).filter((c) => c[0] === "end").length === 1 && rt.call("p_tf_active", f) === 0,
  "focus leaves the field: the next frame closes text input once (os_text_input_end)");
check(os.status.textEvents === 10, "the host counted 10 text events");

console.log(`os_input: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
