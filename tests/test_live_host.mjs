// shell/web/live_host.mjs (issue #149) against files signed by scripts/live_ops.py: the Python signer and the
// browser's Ed25519 check (crypto.subtle, here Node's) must agree. A fake fetch serves a temporary directory and can
// fail on chosen URLs; a Map stands in for IndexedDB.
// usage: node tests/test_live_host.mjs   (needs python3 on PATH, run from the repo root)
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { configVersion, hexBytes, installPack, loadConfig, packFile, verifyEd25519 } from "../shell/web/live_host.mjs";

let passed = 0, failed = 0;
const check = (cond, label) => { cond ? passed++ : failed++; console.log(`  [${cond ? "PASS" : "FAIL"}] ${label}`); };
const py = (...args) => {
  const r = spawnSync("python3", ["scripts/live_ops.py", ...args], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`live_ops.py ${args.join(" ")}: ${r.stdout}${r.stderr}`);
};

const dir = mkdtempSync(join(tmpdir(), "live-"));
py("keygen", join(dir, "live"));
const publicKey = hexBytes(readFileSync(join(dir, "live.pub"), "utf8"));
const other = mkdtempSync(join(tmpdir(), "live-other-"));
py("keygen", join(other, "live"));
const otherKey = hexBytes(readFileSync(join(other, "live.pub"), "utf8"));

const serve = (root, broken = new Set(), swap = new Map()) => async (url) => {
  const path = url.replace("https://cdn.test/", "");
  if (broken.has(path)) return { ok: false, status: 503 };
  try {
    const data = swap.get(path) ?? readFileSync(join(root, path));
    return { ok: true, status: 200, arrayBuffer: async () => data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) };
  } catch {
    return { ok: false, status: 404 };
  }
};
const mapStore = () => {
  const m = new Map();
  return { m, get: async (k) => m.get(k), put: async (k, v) => { m.set(k, v); }, delete: async (k) => { m.delete(k); } };
};

// ---- Ed25519: Python's signature, the host's check ----
const cfgText = "ludens-config 1\nversion 3\nexperiment shop_layout 3\ndemo.main.speed = 7\n";
mkdirSync(join(dir, "cfg"));
writeFileSync(join(dir, "cfg/config.txt"), cfgText);
py("sign", join(dir, "cfg/config.txt"), "--key", join(dir, "live.key"));
const sig = Uint8Array.from(atob(readFileSync(join(dir, "cfg/config.txt.sig"), "utf8").trim()), (c) => c.charCodeAt(0));
check(await verifyEd25519(publicKey, new TextEncoder().encode(cfgText), sig), "a Python signature verifies in crypto.subtle");
check(!(await verifyEd25519(otherKey, new TextEncoder().encode(cfgText), sig)), "...not under another key");
check(!(await verifyEd25519(publicKey, new TextEncoder().encode(cfgText.replace("7", "20")), sig)), "...not for an edited text");
check(configVersion(cfgText) === 3 && configVersion("ludens-config 1\n") === 0, "configVersion reads the version line");

// ---- config ----
const url = "https://cdn.test/cfg/config.txt";
const store = mapStore();
let r = await loadConfig({ url, publicKey, fetchFn: serve(dir), store });
check(r.status === "fresh" && r.text === cfgText, "a signed config: fresh, its text handed over");
r = await loadConfig({ url, publicKey, fetchFn: serve(dir, new Set(["cfg/config.txt"])), store });
check(r.status === "cached" && r.text === cfgText, "offline: the cached config, re-verified");
const tampered = Buffer.from(cfgText.replace("speed = 7", "speed = 20"));
r = await loadConfig({ url, publicKey, fetchFn: serve(dir, new Set(), new Map([["cfg/config.txt", tampered]])), store });
check(r.status === "cached" && /signature does not hold/.test(r.reason), "a tampered download: refused, the cached config kept");
r = await loadConfig({ url, publicKey, fetchFn: serve(dir), store: mapStore() });
check(r.status === "fresh", "a new install fetches it");
r = await loadConfig({ url, publicKey: otherKey, fetchFn: serve(dir), store: mapStore() });
check(r.status === "defaults" && r.text === null, "signed with another key and nothing cached: built-in defaults");
store.m.set("config", { text: cfgText.replace("7", "9"), sig: store.m.get("config").sig });
r = await loadConfig({ url, publicKey, fetchFn: serve(dir, new Set(["cfg/config.txt"])), store });
check(r.status === "defaults", "a cache edited on disk fails its signature: built-in defaults");
// rollback: a newer config is cached, the server serves the older version 3 again
const v4 = cfgText.replace("version 3", "version 4");
writeFileSync(join(dir, "cfg/v4.txt"), v4);
py("sign", join(dir, "cfg/v4.txt"), "--key", join(dir, "live.key"));
const s2 = mapStore();
await loadConfig({ url: "https://cdn.test/cfg/v4.txt", publicKey, fetchFn: serve(dir), store: s2 });
r = await loadConfig({ url, publicKey, fetchFn: serve(dir), store: s2 });
check(r.status === "cached" && configVersion(r.text) === 4, "an older signed version served again: the newer cached one stays");

// ---- content packs ----
const pack = (version, files) => {
  const root = join(dir, `pack${version}`);
  for (const [p, data] of Object.entries(files)) {
    mkdirSync(join(root, p, ".."), { recursive: true });
    writeFileSync(join(root, p), data);
  }
  py("pack", root, "--name", "winter", "--version", String(version), "--out", join(dir, `winter${version}.json`), "--key", join(dir, "live.key"));
  // the files are served next to the manifest
  for (const [p, data] of Object.entries(files)) {
    mkdirSync(join(dir, p, ".."), { recursive: true });
    writeFileSync(join(dir, p), data);
  }
};
const big = Buffer.alloc(200000, 7);
pack(1, { "maps/snow.bin": big, "text/en.txt": "snow\n" });
const ps = mapStore();
r = await installPack({ manifestUrl: "https://cdn.test/winter1.json", publicKey, fetchFn: serve(dir), store: ps });
check(r.status === "installed" && r.version === 1 && r.files === 2, "pack v1: 2 files checked and installed");
check((await packFile(ps, "winter", "maps/snow.bin")).length === 200000, "a file of the installed pack reads back, 200000 bytes");
r = await installPack({ manifestUrl: "https://cdn.test/winter1.json", publicKey, fetchFn: serve(dir), store: ps });
check(r.status === "up-to-date", "the same version again: up to date");
pack(2, { "maps/snow.bin": Buffer.alloc(200000, 8), "text/en.txt": "more snow\n" });
const before = new Map(ps.m);
r = await installPack({ manifestUrl: "https://cdn.test/winter2.json", publicKey, fetchFn: serve(dir, new Set(["text/en.txt"])), store: ps });
check(r.status === "failed" && /503/.test(r.reason), "v2 with a download cut half way: failed");
check(ps.m.size === before.size && [...before].every(([k, v]) => ps.m.get(k) === v), "...and the store is exactly as before");
const corrupt = Buffer.alloc(200000, 8);
corrupt[123456] = 9;
r = await installPack({ manifestUrl: "https://cdn.test/winter2.json", publicKey, fetchFn: serve(dir, new Set(), new Map([["maps/snow.bin", corrupt]])), store: ps });
check(r.status === "failed" && /SHA-256/.test(r.reason) && (await ps.get("pack/winter/current")) === 1, "one flipped byte: failed by SHA-256, v1 still current");
r = await installPack({ manifestUrl: "https://cdn.test/winter2.json", publicKey: otherKey, fetchFn: serve(dir), store: ps });
check(r.status === "failed" && /signature/.test(r.reason), "a manifest under another key: failed");
r = await installPack({ manifestUrl: "https://cdn.test/winter2.json", publicKey, fetchFn: serve(dir), store: ps });
check(r.status === "installed" && r.version === 2, "v2 installs when every byte checks");
check(new TextDecoder().decode(await packFile(ps, "winter", "text/en.txt")) === "more snow\n" && !ps.m.has("pack/winter/1/maps/snow.bin"), "v2 is read, v1's files are removed");
r = await installPack({ manifestUrl: "https://cdn.test/winter1.json", publicKey, fetchFn: serve(dir), store: ps });
check(r.status === "up-to-date" && r.version === 2, "an older signed manifest does not downgrade");

console.log(`live host: ${passed} / ${passed + failed} checks`);
process.exit(failed ? 1 : 0);
