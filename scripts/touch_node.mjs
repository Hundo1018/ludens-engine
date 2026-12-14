// The editor module (build/editor.wasm) under node fed a touch script through app_touch, frame by frame at 1/60 s, as
// the shells do (step 2 of the A2 plan, #10). Prints the module's touch report (EditorMode.touch_report: gestures,
// camera, refusals) and its touch counts as one JSON line; scripts/touch_check.py compares it with the native test and
// the other shells.
//   node scripts/touch_node.mjs build/editor.wasm host.mjs wgpu-dir ma-dir tests/data/touch/editor_gestures.txt
import { readFileSync } from "node:fs";

const [wasm, hostMjs, wgpuDir, maDir, scriptPath] = process.argv.slice(2);
const { bootApp } = await import(new URL("./node_app.mjs", import.meta.url));
const { rt } = await bootApp({ wasm, hostMjs, wgpuDir, maDir });
const { parseTouchScript } = await import(new URL("./touch_script.mjs", import.meta.url));

const [ptr, len] = rt.str_in("#canvas");
const app = rt.call("app_init", ptr, len, 844, 390);
if (app === 0n) throw new Error("app_init returned 0");
if (rt.call("app_set_mode", app, 1) !== 0) throw new Error("app_set_mode failed");
const script = parseTouchScript(readFileSync(scriptPath, "utf8"));
const frames = Math.max(240, script.length ? script[script.length - 1].frame + 30 : 0);
const wants = rt.call("app_touch_input", app);
let k = 0;
for (let f = 0; f < frames; f++) {
  while (k < script.length && script[k].frame === f) {
    const t = script[k++];
    rt.call("app_touch", app, t.id, t.phase, t.x, t.y, t.t);
  }
  rt.call("app_frame", app, 1 / 60);
}
const n = rt.call("app_state", app);
const state = JSON.parse(new TextDecoder().decode(new Uint8Array(rt.mem(), Number(rt.call("app_text_ptr", app)), n)));
const counts = BigInt.asUintN(64, rt.call("app_touch_counts", app));
console.log(JSON.stringify({ shell: "node", wants, accepted: Number(counts & 0xfffffn), touch: state.touch, hash: state.hash }));
