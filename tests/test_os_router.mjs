// The shared os_poll reader (app/os_router.mojo, ludens-engine #117): the input profile, the save seam and the clipboard each have a
// request in flight at once, and each gets exactly its own result, whichever of them polls first.
// usage: node tests/test_os_router.mjs build/os_router_probe.wasm <ludens-wasm-rt host.mjs>
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { createOsImports, memoryStorage } from "../shell/web/os_host.mjs";

const [wasm, hostMjs] = process.argv.slice(2);
const { instantiate } = await import(pathToFileURL(hostMjs));
let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));
const enc = new TextEncoder();

async function scenario(order) {
  const storage = memoryStorage();
  await storage.write("profile/actions.txt", enc.encode("ludens-profile 1\nset jump.main key:KeyJ pad:b0 vpad:b0\n"));
  const save = Uint8Array.from({ length: 200 }, (_, i) => (i * 7 + 2) & 255);
  await storage.write("saves/run/a.0", save);
  const clipboard = { writeText: async () => {}, readText: async () => "clip text" };
  const rt = await instantiate(readFileSync(wasm), { libs: [(r) => createOsImports(r, { clipboard, storage })] });
  const h = rt.call("p_new");
  const [sp, sl] = rt.str_in("run/a.0");
  // all three requests in flight before anything is polled
  const rc = [rt.call("p_request_profile", h), rt.call("p_request_save", h, 41, sp, sl), rt.call("p_request_clipboard")];
  check(rc.every((v) => v === 0), `[${order}] the profile read, the save read and the clipboard read are all queued`);
  await tick(); await tick();
  const buf = rt.alloc(4096);
  const got = { profile: false, save: null, clip: null };
  const pollers = {
    save: () => { const n = rt.call("p_poll_save", h, buf, 4096); if (n > 0) got.save = rt.bytes(buf, n).slice(); },
    profile: () => { got.profile = rt.call("p_poll_profile", h) === 1; },
    clip: () => { const n = rt.call("p_poll_clipboard", h, buf, 4096); if (n > 0) got.clip = rt.bytes(buf, n).slice(); },
  };
  for (const who of order.split(",")) for (let i = 0; i < 3; i++) pollers[who]();
  check(got.profile && rt.call("p_jump_key_is_j", h) === 1, `[${order}] the profile was applied: jump is on J`);
  const b = got.save;
  check(b && b[0] === 20 && new DataView(b.buffer).getUint32(1, true) === 41 && b[5] === 0 && b.length === 206 && b.slice(6).every((v, i) => v === save[i]),
        `[${order}] the save read arrived as KIND_SAVE_READ with id 41 and its 200 bytes`);
  const c = got.clip;
  check(c && c[0] === 1 && new TextDecoder().decode(c.slice(6)) === "clip text", `[${order}] the clipboard text arrived`);
  check(rt.call("p_foreign", h) === 0, `[${order}] nothing was dropped as foreign`);
}

// every order of the three consumers: the one that polls first used to take, and drop, the others' packets
for (const order of ["save,profile,clip", "profile,save,clip", "clip,save,profile", "save,clip,profile"]) await scenario(order);

// the packed files a game asks for while it runs (app/game_assets.mojo, #154), with a pack that answers when it is told to
{
  const MOST = (4 << 20) - 16; // MAX_ASSET_BYTES, game/asset_files.mojo
  const held = []; // { id, done }: asked of the pack, not answered
  const pack = { request(name, done, offset, length) { const id = Number(name.slice(1, -4)); if (id >= 9000) return false; held.push({ id, done, offset, length }); return true; } };
  const storage = memoryStorage();
  await storage.write("saves/s", Uint8Array.of(9, 8, 7));
  const rt = await instantiate(readFileSync(wasm), { libs: [(r) => createOsImports(r, { clipboard: null, storage, pack })] });
  const h = rt.call("p_new"), buf = rt.alloc(1 << 16);
  const collect = () => { const n = rt.call("p_asset_collect", h, buf), v = new DataView(rt.bytes(buf, 16 * Math.max(n, 0)).slice().buffer);
    return Array.from({ length: n }, (_, i) => [0, 4, 8, 12].map((o) => v.getInt32(16 * i + o, true))); };
  const answer = (q, st = 0, n = q.id % 50, byte = q.id & 255) => q.done(st, new Uint8Array(st === 0 ? n : 0).fill(byte));

  check(collect().length === 0 && held.length === 0, "assets: nothing asked, nothing collected");
  rt.call("p_asset_ask", h, 0, 600);
  check(collect().length === 0 && held.length === 256, `assets: 256 of 600 are with the host at a time, got ${held.length}`);
  for (let i = 0; i < 20; i++) collect(); // frames go by
  check(held.length === 256, "assets: and no more while none is answered");
  const got = new Map();
  let most = 0;
  const [sp, sl] = rt.str_in("s");
  rt.call("p_request_save", h, 5, sp, sl); // a save read in between
  for (let guard = 0; got.size < 600 && guard < 100; guard++) {
    for (const q of held.splice(0).reverse()) answer(q, q.id % 41 === 7 ? 1 : q.id % 41 === 8 ? 2 : 0); // the last asked comes first
    await tick();
    for (const [id, ...r] of collect()) got.set(id, [...(got.get(id) ?? []), r]);
    most = Math.max(most, held.length);
  }
  check(got.size === 600 && [...got.values()].every((g) => g.length === 1) && most <= 256, `assets: all 600 answered once, ${got.size}, at most ${most} out`);
  check([...got].every(([id, [[st, n, sum]]]) => { const bad = id % 41 === 7 ? 1 : id % 41 === 8 ? 2 : 0, len = bad ? 0 : id % 50; return st === bad && n === len && sum === len * (id & 255); }),
        "assets: each its own bytes, or that it is gone or broken");
  const sb = rt.alloc(64), sn = rt.call("p_poll_save", h, sb, 64);
  check(sn === 9 && rt.bytes(sb, 9)[8] === 7, "assets: the save read among them reached the save");

  rt.call("p_asset_ask", h, 8999, 3); // 9000 and 9001 are not in the pack
  const none = collect();
  check(none.length === 2 && none.every((r) => r[1] === 1 && r[2] === 0) && held.length === 1, "assets: a name the pack does not have is answered at once");
  answer(held.pop(), 0, MOST, 1);
  const big = collect();
  check(big.length === 1 && big[0][2] === MOST && big[0][3] === MOST, `assets: the largest file comes whole, ${big[0]?.[2]} bytes`);

  // another game takes over with files still on the way: the same ids, and the old answers must not reach it
  rt.call("p_asset_ask", h, 0, 300);
  collect();
  const old = held.splice(0);
  rt.call("p_asset_forget", h);
  rt.call("p_asset_ask", h, 0, 10);
  collect();
  check(old.length === 256 && held.length === 0, "assets: a new game waits while 256 of the last one's are out");
  for (const q of old) answer(q, 0, 1, 200);
  const late = collect();
  check(late.length === 0 && held.length === 10, `assets: the old answers go nowhere, and its own are asked for, ${late.length} and ${held.length}`);
  for (const q of held.splice(0)) answer(q, 0, 1, 3);
  const own = collect();
  check(own.length === 10 && own.every((r, i) => r[0] === i && r[3] === 3), "assets: and answered");

  // parts of files for the music (#142), beside the game's files
  const parts = (first, n) => { const c = rt.call("p_asset_parts", h, first, n, buf), v = new DataView(rt.bytes(buf, 16 * Math.max(c, 0)).slice().buffer);
    return Array.from({ length: c }, (_, i) => [0, 4, 8, 12].map((o) => v.getInt32(16 * i + o, true))); };
  rt.call("p_asset_ask", h, 20, 3);
  check(parts(40, 4).length === 0 && held.length === 7, `parts: four asked at once beside three files, ${held.length}`);
  check(held.filter((q) => q.length).every((q) => q.offset === 10 * q.id && q.length === 10) && held.filter((q) => !q.length).length === 3, "parts: each with its place and length, the files without");
  for (const q of held.splice(0).reverse()) answer(q, q.id === 42 ? 2 : 0, 10, q.id);
  const came = parts(0, 0), files = collect();
  check(came.length === 4 && came.every(([k, ok, n, sum]) => (k === 42 ? ok === 0 && n === 0 : ok === 1 && n === 10 && sum === 10 * k)), `parts: each its own bytes, one unreadable, ${came}`);
  check(files.length === 3 && files.every((r) => r[0] >= 20 && r[0] < 23), "parts: the files reach the game, not the music");
  const gone = parts(9000, 1);
  check(gone.length === 1 && gone[0][0] === 9000 && gone[0][1] === 0, "parts: a file the pack does not have is answered in the same frame");
  rt.call("p_asset_ask", h, 100, 256);
  collect();
  parts(50, 1);
  check(held.length === 257 && held[256].id === 50, "parts: 256 files on the way do not hold one up");
  rt.call("p_asset_forget", h);
  for (const q of held.splice(0)) answer(q, 0, 1, 3);
  check(parts(0, 0).length === 1 && collect().length === 0, "parts: a game that goes does not take the music's pieces along");
}

console.log(`os_router: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
