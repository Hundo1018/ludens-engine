// Live operations on the web host (docs/live-ops.md, issue #149): signed remote config at startup, and content packs
// that are checked byte by byte before they replace what is installed.
//
// Both trust one Ed25519 public key built into the game (32 bytes, `scripts/live_ops.py keygen`). The publisher signs
// with `scripts/live_ops.py sign` / `pack --key`; each file is served next to `<file>.sig` (base64 signature).
//
//   const cfg = await loadConfig({ url, publicKey, fetchFn: fetch, store });
//   // cfg.status: "fresh" (downloaded, signed, newer), "cached" (the last good one), "defaults" (none usable)
//   // cfg.text goes to the module, which parses it (platform/live_ops.mojo) and applies it (game/remote_config.mojo)
//   const r = await installPack({ manifestUrl, publicKey, fetchFn: fetch, store });
//   // r.status: "installed", "up-to-date" or "failed" (r.reason); on "failed" the installed pack is untouched
//
// `store` is any async key-value store with get(key), put(key, value) and delete(key) (IndexedDB on the page, a Map in
// tests). Keys: `config` holds {text, sig}; `pack/<name>/current` the installed version; `pack/<name>/<version>/<path>`
// the files.

const te = new TextEncoder();
const td = new TextDecoder();

function b64(s) {
  return Uint8Array.from(atob(s.trim()), (c) => c.charCodeAt(0));
}

export function hexBytes(hex) {
  const h = hex.trim();
  const out = new Uint8Array(h.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(h.slice(2 * i, 2 * i + 2), 16);
  return out;
}

function hex(bytes) {
  return Array.from(new Uint8Array(bytes), (b) => b.toString(16).padStart(2, "0")).join("");
}

export async function verifyEd25519(publicKey, message, signature) {
  try {
    const key = await crypto.subtle.importKey("raw", publicKey, { name: "Ed25519" }, false, ["verify"]);
    return await crypto.subtle.verify({ name: "Ed25519" }, key, signature, message);
  } catch {
    return false;
  }
}

async function fetchBytes(fetchFn, url) {
  const r = await fetchFn(url);
  if (!r.ok) throw new Error(`${url}: HTTP ${r.status}`);
  return new Uint8Array(await r.arrayBuffer());
}

async function fetchSigned(fetchFn, url, publicKey) {
  const body = await fetchBytes(fetchFn, url);
  const sig = b64(td.decode(await fetchBytes(fetchFn, url + ".sig")));
  if (!(await verifyEd25519(publicKey, body, sig))) throw new Error(`${url}: the signature does not hold`);
  return { body, sig };
}

/** The `version N` line of a config text, or 0. */
export function configVersion(text) {
  const m = /^\s*version\s+(\d+)\s*(#.*)?$/m.exec(text);
  return m ? Number(m[1]) : 0;
}

export async function loadConfig({ url, publicKey, fetchFn, store }) {
  let cached = null;
  const saved = await store.get("config");
  if (saved && (await verifyEd25519(publicKey, te.encode(saved.text), b64(saved.sig)))) cached = saved;
  try {
    const { body, sig } = await fetchSigned(fetchFn, url, publicKey);
    const text = td.decode(body);
    const v = configVersion(text);
    if (cached && v <= configVersion(cached.text)) {
      // an older or equal version served again (a replayed file): keep the newer one we have
      return { status: "cached", text: cached.text, reason: `served version ${v} is not newer than ${configVersion(cached.text)}` };
    }
    await store.put("config", { text, sig: btoa(String.fromCharCode(...sig)) });
    return { status: "fresh", text };
  } catch (e) {
    if (cached) return { status: "cached", text: cached.text, reason: String(e.message ?? e) };
    return { status: "defaults", text: null, reason: String(e.message ?? e) };
  }
}

export async function installPack({ manifestUrl, publicKey, fetchFn, store }) {
  let manifest;
  try {
    manifest = JSON.parse(td.decode((await fetchSigned(fetchFn, manifestUrl, publicKey)).body));
  } catch (e) {
    return { status: "failed", reason: String(e.message ?? e) };
  }
  const { name, version, files } = manifest;
  if (typeof name !== "string" || !/^[A-Za-z0-9_.-]+$/.test(name) || !Number.isInteger(version) || !Array.isArray(files)) {
    return { status: "failed", reason: "manifest: want name, integer version and files" };
  }
  const current = (await store.get(`pack/${name}/current`)) ?? 0;
  if (version <= current) return { status: "up-to-date", version: current };
  const base = manifestUrl.slice(0, manifestUrl.lastIndexOf("/") + 1);
  const staged = [];
  for (const f of files) {
    if (typeof f.path !== "string" || f.path === ".files" || f.path.split("/").some((p) => p === ".." || p === "")) {
      return { status: "failed", reason: `manifest: bad path ${JSON.stringify(f.path)}` };
    }
    let data;
    try {
      data = await fetchBytes(fetchFn, base + f.path);
    } catch (e) {
      return { status: "failed", reason: String(e.message ?? e) };
    }
    if (data.length !== f.bytes) return { status: "failed", reason: `${f.path}: ${data.length} bytes, manifest says ${f.bytes}` };
    const digest = hex(await crypto.subtle.digest("SHA-256", data));
    if (digest !== f.sha256) return { status: "failed", reason: `${f.path}: SHA-256 ${digest} differs from the manifest` };
    staged.push([f.path, data]);
  }
  // every byte checked: write the new version beside the old one, then switch `current` last
  for (const [path, data] of staged) await store.put(`pack/${name}/${version}/${path}`, data);
  await store.put(`pack/${name}/current`, version);
  if (current > 0) {
    const old = (await store.get(`pack/${name}/${current}/.files`)) ?? [];
    for (const p of old) await store.delete(`pack/${name}/${current}/${p}`);
    await store.delete(`pack/${name}/${current}/.files`);
  }
  await store.put(`pack/${name}/${version}/.files`, staged.map(([p]) => p));
  return { status: "installed", version, files: staged.length };
}

/** A file of the installed version of a pack, or undefined. */
export async function packFile(store, name, path) {
  const v = await store.get(`pack/${name}/current`);
  return v ? store.get(`pack/${name}/${v}/${path}`) : undefined;
}
