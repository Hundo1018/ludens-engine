// Compare the glTF decompression of editor/importer_gltf.mojo with the official decoders, bit for bit (#312).
//
//   npm install --prefix <dir> draco3dgltf@1.5.7 meshoptimizer@1.3.0 gltfpack@1.3.0
//   node scripts/gltf_codec_check.mjs <dir>/node_modules build/ludens-core [--only <word>] [--keep <dir>] [file.glb ...]
//
// It makes meshes (one triangle, a grid split at seams, a torus, a sphere with holes, loose and repeated triangles,
// 130 000 triangles), compresses them with the official encoders at every setting that selects another code path, runs
// `ludens-core gltf-expand`, and compares every index and attribute with what the official decoder gives. Files named on
// the command line are compared too. --keep writes the compressed files and expected.json, the SHA-256 of what the
// official decoders give for each accessor. A developer tool: CI (tests/test_gltf_codecs.py) checks the small files of
// tests/data/gltf, which were written by --keep.
import { createRequire } from "node:module";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const args = process.argv.slice(2);
const opt = (name) => { const i = args.indexOf(name); return i < 0 ? null : args.splice(i, 2)[1]; };
const only = opt("--only"), keep = opt("--keep");
const [modules, core, ...files] = args;
if (!core) { console.error("usage: gltf_codec_check.mjs <node_modules> <ludens-core> [--only word] [--keep dir] [file.glb ...]"); process.exit(2); }
const need = createRequire(join(resolve(modules), "x.js"));
const draco3d = need("draco3dgltf");
const { MeshoptDecoder } = await import(pathToFileURL(join(resolve(modules), "meshoptimizer/meshopt_decoder.mjs")));
const { MeshoptEncoder } = await import(pathToFileURL(join(resolve(modules), "meshoptimizer/meshopt_encoder.js")));
await MeshoptDecoder.ready; await MeshoptEncoder.ready;
const dec = await draco3d.createDecoderModule({});
let enc = await draco3d.createEncoderModule({});
const tmp = mkdtempSync(join(tmpdir(), "gltf-codec-"));
if (keep) mkdirSync(keep, { recursive: true });

// ---- files

const COMPS = { SCALAR: 1, VEC2: 2, VEC3: 3, VEC4: 4, MAT4: 16 };
const ARRAYS = { 5120: Int8Array, 5121: Uint8Array, 5122: Int16Array, 5123: Uint16Array, 5125: Uint32Array, 5126: Float32Array };
const pad = (b, fill) => Buffer.concat([b, Buffer.alloc((4 - (b.length % 4)) % 4, fill)]);

function writeGlb(doc, bin) {
  bin = pad(Buffer.from(bin), 0);
  const json = pad(Buffer.from(JSON.stringify(doc)), 32), head = Buffer.alloc(20), mid = Buffer.alloc(8);
  head.writeUInt32LE(0x46546c67, 0); head.writeUInt32LE(2, 4); head.writeUInt32LE(28 + json.length + bin.length, 8);
  head.writeUInt32LE(json.length, 12); head.writeUInt32LE(0x4e4f534a, 16);
  mid.writeUInt32LE(bin.length, 0); mid.writeUInt32LE(0x004e4942, 4);
  return Buffer.concat([head, json, mid, bin]);
}

function readGlb(b) {
  const n = b.readUInt32LE(12), doc = JSON.parse(b.subarray(20, 20 + n).toString());
  return { doc, bin: b.subarray(28 + n, 28 + n + b.readUInt32LE(20 + n)) };
}

const copy = (b) => new Uint8Array(b).slice();

// The bytes of each element of an accessor, without the gaps of its stride; `view(i)` gives a bufferView's bytes.
function elements(doc, acc, view) {
  const a = doc.accessors[acc], T = ARRAYS[a.componentType], size = COMPS[a.type] * T.BYTES_PER_ELEMENT;
  const v = doc.bufferViews[a.bufferView], bytes = view(a.bufferView), stride = v.byteStride || size, out = new Uint8Array(a.count * size);
  for (let i = 0; i < a.count; i++) out.set(bytes.subarray((a.byteOffset || 0) + i * stride, (a.byteOffset || 0) + i * stride + size), i * size);
  return out;
}

// ---- the official decoders

function officialViews({ doc, bin }) {
  return (i) => {
    const v = doc.bufferViews[i], e = v.extensions?.EXT_meshopt_compression || v.extensions?.KHR_meshopt_compression;
    if (!e) return bin.subarray(v.byteOffset || 0, (v.byteOffset || 0) + v.byteLength);
    const out = new Uint8Array(v.byteLength);
    MeshoptDecoder.decodeGltfBuffer(out, e.count, e.byteStride, bin.subarray(e.byteOffset || 0, (e.byteOffset || 0) + e.byteLength), e.mode, e.filter || "NONE");
    return out;
  };
}

function officialDraco(doc, bytes, prim, ext) {
  const d = new dec.Decoder(), mesh = new dec.Mesh(), out = {};
  const st = d.DecodeArrayToMesh(new Int8Array(copy(bytes).buffer), bytes.length, mesh);
  if (!st.ok()) throw new Error("official decoder: " + st.error_msg());
  const n = mesh.num_faces() * 12, p = dec._malloc(n);
  d.GetTrianglesUInt32Array(mesh, n, p);
  out.indices = copy(new Uint8Array(dec.HEAPU32.buffer, p, n)); dec._free(p);
  const types = { 5120: dec.DT_INT8, 5121: dec.DT_UINT8, 5122: dec.DT_INT16, 5123: dec.DT_UINT16, 5125: dec.DT_UINT32, 5126: dec.DT_FLOAT32 };
  for (const [name, id] of Object.entries(ext.attributes)) {
    const a = d.GetAttributeByUniqueId(mesh, id), acc = doc.accessors[prim.attributes[name]], T = ARRAYS[acc.componentType];
    const size = mesh.num_points() * a.num_components() * T.BYTES_PER_ELEMENT, q = dec._malloc(size);
    d.GetAttributeDataArrayForAllPoints(mesh, a, types[acc.componentType], size, q);
    out[name] = copy(new Uint8Array(dec.HEAPU32.buffer, q, size)); dec._free(q);
  }
  dec.destroy(mesh); dec.destroy(d);
  return out;
}

// ---- comparing

let checks = 0, failed = 0;
const fail = (name, what) => { failed++; console.log(`  FAIL ${name}: ${what}`); };

function compare(name, glb) {
  if (only && !name.includes(only)) return;
  const src = join(tmp, "in.glb"), dst = join(tmp, "out.glb");
  writeFileSync(src, glb);
  const r = spawnSync(core, ["gltf-expand", src, dst], { encoding: "utf8" });
  checks++;
  if (r.status !== 0) return fail(name, (r.stderr || r.stdout).trim().slice(0, 200));
  const a = readGlb(glb), b = readGlb(readFileSync(dst)), view = officialViews(a);
  const plain = (i) => { const v = b.doc.bufferViews[i]; return b.bin.subarray(v.byteOffset || 0, (v.byteOffset || 0) + v.byteLength); };
  const hashes = {}, done = new Set(), same = (what, want, acc) => {
    hashes[acc] = createHash("sha256").update(want).digest("hex");
    const got = Buffer.from(elements(b.doc, acc, plain));
    if (Buffer.compare(Buffer.from(want), got) === 0) return;
    let k = 0; while (k < want.length && want[k] === got[k]) k++;
    fail(name, `${what} differs at byte ${k} of ${want.length} (${got.length} here)`);
  };
  for (const [m, mesh] of a.doc.meshes.entries()) for (const [p, prim] of mesh.primitives.entries()) {
    const ext = prim.extensions?.KHR_draco_mesh_compression;
    if (!ext) continue;
    const off = officialDraco(a.doc, view(ext.bufferView), prim, ext), to = b.doc.meshes[m].primitives[p];
    for (const [k, want] of Object.entries(off)) { const acc = k === "indices" ? to.indices : to.attributes[k]; done.add(acc); same(`mesh ${m}.${p} ${k}`, want, acc); }
  }
  for (const [i, acc] of a.doc.accessors.entries()) if (!done.has(i) && acc.bufferView !== undefined) same(`accessor ${i}`, elements(a.doc, i, view), i);
  if (keep) {
    const file = name.replace(/[^\w.-]+/g, "_").replace(/(\.glb)?$/, ".glb"), list = join(keep, "expected.json");
    writeFileSync(join(keep, file), glb);
    writeFileSync(list, JSON.stringify({ ...(existsSync(list) ? JSON.parse(readFileSync(list)) : {}), [file]: hashes }, null, 1) + "\n");
  }
  if (/draco|meshopt/.test(JSON.stringify(b.doc))) fail(name, "the plain file still names a compression extension");
}

// ---- meshes: {index, attributes: {NAME: [type, componentType, values, normalized]}}

let seed = 1;
const rnd = () => (seed = (Math.imul(seed, 1103515245) + 12345) >>> 0) / 4294967296;

function surface(w, h, at, { split = 0, hole = () => false } = {}) {
  const pos = [], nrm = [], uv = [], index = [], ids = new Map();
  const vertex = (i, j, chart) => {
    const key = `${i},${j},${chart}`;
    if (!ids.has(key)) {
      const [p, n] = at(i / w, j / h);
      ids.set(key, pos.length / 3); pos.push(...p); nrm.push(...n); uv.push(i / w + chart * 0.37, j / h);
    }
    return ids.get(key);
  };
  for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) {
    if (hole(i, j)) continue;
    const c = split ? Math.floor(i / split) + 7 * Math.floor(j / split) : 0;
    const q = [vertex(i, j, c), vertex(i + 1, j, c), vertex(i + 1, j + 1, c), vertex(i, j + 1, c)];
    index.push(q[0], q[1], q[2], q[0], q[2], q[3]);
  }
  return mesh(index, pos, nrm, uv);
}

function mesh(index, pos, nrm, uv) {
  const attributes = { POSITION: ["VEC3", 5126, Float32Array.from(pos)] };
  if (nrm) attributes.NORMAL = ["VEC3", 5126, Float32Array.from(nrm)];
  if (uv) attributes.TEXCOORD_0 = ["VEC2", 5126, Float32Array.from(uv)];
  return { index: Uint32Array.from(index), attributes };
}

const { sin, cos, PI, hypot } = Math;
const wave = (u, v) => [[10 * u, sin(9 * u) * cos(7 * v), 10 * v], [0, 1, 0]];
const torus = (wu, wv) => (u, v) => {
  const a = 2 * PI * (wu ? u % 1 : u), b = 2 * PI * (wv ? v % 1 : v), n = [cos(a) * cos(b), sin(b), sin(a) * cos(b)];
  return [[cos(a) * (3 + cos(b)), sin(b), sin(a) * (3 + cos(b))], n];
};
const ball = (u, v) => { const a = 2 * PI * u, b = PI * (v - 0.5), n = [cos(a) * cos(b), sin(b), sin(a) * cos(b)]; return [n.map((x) => 2 * x), n]; };

// A closed torus: the last row and column are the first ones, so the surface has no border and two handles' worth of loops.
function closedTorus(w, h) {
  const pos = [], nrm = [], index = [];
  for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) { const [p, n] = torus(1, 1)(i / w, j / h); pos.push(...p); nrm.push(...n); }
  const id = (i, j) => (i % w) + w * (j % h);
  for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) index.push(id(i, j), id(i + 1, j), id(i + 1, j + 1), id(i, j), id(i + 1, j + 1), id(i, j + 1));
  return mesh(index, pos, nrm, null);
}

function soup(tris, points) {  // triangles between random points: edges with many faces, repeated and flat triangles
  const pos = [], nrm = [], index = [];
  for (let i = 0; i < points; i++) {
    const n = [rnd() - 0.5, rnd() - 0.5, rnd() - 0.5], l = hypot(...n) || 1;
    pos.push(100 * rnd() - 50, rnd() * 1e-3, 1e4 * rnd()); nrm.push(...n.map((x) => x / l));
  }
  for (let i = 0; i < 3 * tris; i++) index.push(Math.floor(rnd() * points));
  return mesh(index, pos, nrm, null);
}

function several(...ms) {  // parts that share no vertex
  const index = [], pos = [], nrm = [];
  for (const m of ms) { const base = pos.length / 3; for (const i of m.index) index.push(i + base); pos.push(...m.attributes.POSITION[2]); nrm.push(...m.attributes.NORMAL[2]); }
  return mesh(index, pos, nrm, null);
}

function skinned(m) {
  const n = m.attributes.POSITION[2].length / 3, j = new Uint8Array(4 * n), w = new Float32Array(4 * n), c = new Uint8Array(4 * n), j16 = new Uint16Array(4 * n);
  for (let i = 0; i < n; i++) { const t = (i % 97) / 96; j[4 * i] = i % 23; j[4 * i + 1] = (i % 23) + 1; w[4 * i] = 1 - t; w[4 * i + 1] = t; c.set([i & 255, (3 * i) & 255, 77, 255], 4 * i); j16[4 * i] = (i * 31) & 65535; }
  Object.assign(m.attributes, { JOINTS_0: ["VEC4", 5121, j], WEIGHTS_0: ["VEC4", 5126, w], COLOR_0: ["VEC4", 5121, c, true], _ID: ["VEC4", 5123, j16] });
  return m;
}

const without = (m, ...names) => ({ index: m.index, attributes: Object.fromEntries(Object.entries(m.attributes).filter(([k]) => !names.includes(k))) });

const MESHES = {
  one: () => mesh([0, 1, 2], [0, 0, 0, 1, 0, 0, 0, 1, 0], [0, 0, 1, 0, 0, 1, 0, 0, 1], [0, 0, 1, 0, 0, 1]),
  small: () => surface(6, 4, ball),
  grid: () => surface(23, 17, wave),
  seams: () => surface(40, 30, wave, { split: 5 }),
  split_all: () => surface(12, 9, wave, { split: 1 }),
  torus: () => closedTorus(40, 24),
  holes: () => surface(48, 32, ball, { split: 16, hole: (i, j) => (i % 7 === 3 && j % 5 === 2) || (i > 20 && i < 27 && j > 9 && j < 20) }),
  parts: () => several(closedTorus(9, 7), surface(5, 5, wave), closedTorus(12, 5), surface(1, 1, wave)),
  soup: () => soup(700, 160),
  skinned: () => skinned(surface(30, 20, ball, { split: 10 })),
  bare: () => without(surface(20, 20, wave), "NORMAL", "TEXCOORD_0"),
  big: () => surface(260, 250, wave, { split: 65 }),
};

// ---- Draco

const plainAccessor = (T, type, count, extra) => ({ componentType: T, type, count, ...extra });
const range = (v) => { const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity]; v.forEach((x, i) => { lo[i % 3] = Math.min(lo[i % 3], x); hi[i % 3] = Math.max(hi[i % 3], x); }); return { min: lo, max: hi }; };

function dracoGlb(m, { method, speed, bits }) {
  const b = new enc.MeshBuilder(), e = new enc.Encoder(), dm = new enc.Mesh(), ids = {}, n = m.attributes.POSITION[2].length / 3;
  b.AddFacesToMesh(dm, m.index.length / 3, m.index);
  const add = { 5126: "AddFloatAttributeToMesh", 5121: "AddUInt8Attribute", 5123: "AddUInt16Attribute" };
  for (const [name, [type, T, values]] of Object.entries(m.attributes)) {
    const kind = { POSITION: enc.POSITION, NORMAL: enc.NORMAL, TEXCOORD_0: enc.TEX_COORD, COLOR_0: enc.COLOR }[name] ?? enc.GENERIC;
    ids[name] = b[add[T]](dm, kind, n, COMPS[type], values);
  }
  e.SetSpeedOptions(speed, speed);
  e.SetEncodingMethod(method === "sequential" ? enc.MESH_SEQUENTIAL_ENCODING : enc.MESH_EDGEBREAKER_ENCODING);
  if (bits) { e.SetAttributeQuantization(enc.POSITION, bits[0]); e.SetAttributeQuantization(enc.NORMAL, bits[1]); e.SetAttributeQuantization(enc.TEX_COORD, bits[2]); e.SetAttributeQuantization(enc.GENERIC, bits[3]); }
  const arr = new enc.DracoInt8Array(), len = e.EncodeMeshToDracoBuffer(dm, arr);
  if (len <= 0) return null;
  const bytes = new Uint8Array(len); for (let i = 0; i < len; i++) bytes[i] = arr.GetValue(i);
  for (const x of [arr, dm, e, b]) enc.destroy(x);
  // the counts of the decoded mesh, as an exporter writes them
  const d = new dec.Decoder(), got = new dec.Mesh(); d.DecodeArrayToMesh(new Int8Array(bytes.buffer), len, got);
  const points = got.num_points(), faces = got.num_faces(); dec.destroy(got); dec.destroy(d);
  const accessors = [plainAccessor(5125, "SCALAR", 3 * faces)], attributes = {};
  for (const [name, [type, T, values, normalized]] of Object.entries(m.attributes)) {
    attributes[name] = accessors.length;
    accessors.push(plainAccessor(T, type, points, { ...(normalized ? { normalized } : {}), ...(name === "POSITION" ? range(values) : {}) }));
  }
  const used = ["KHR_draco_mesh_compression"];
  return writeGlb({ asset: { version: "2.0" }, extensionsUsed: used, extensionsRequired: used, buffers: [{ byteLength: len }], bufferViews: [{ buffer: 0, byteLength: len }], accessors,
    meshes: [{ primitives: [{ attributes, indices: 0, extensions: { KHR_draco_mesh_compression: { bufferView: 0, attributes: ids } } }] }], nodes: [{ mesh: 0 }], scenes: [{ nodes: [0] }], scene: 0 }, bytes);
}

for (const [name, make] of Object.entries(MESHES)) {
  const m = make();
  for (const method of ["edgebreaker", "sequential"]) for (const speed of name === "big" ? [0, 5, 10] : [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    for (const [q, bits] of Object.entries({ q: [14, 10, 12, 8], raw: null, ...(speed % 5 ? {} : { min: [1, 2, 1, 1], max: [22, 15, 22, 22], most: [30, 10, 30, 30] }) })) {
      const label = `draco ${name} ${method} speed${speed} ${q}`;
      if (only && !label.includes(only)) continue;
      let glb = null;
      try { glb = dracoGlb(m, { method, speed, bits }); } catch (err) { console.log(`  (the encoder aborts on ${label})`); enc = await draco3d.createEncoderModule({}); continue; }  // it cannot be used after that
      if (glb) compare(label, glb); else console.log(`  (the encoder refuses ${label})`);
    }
}

// ---- meshopt: every mode, filter and format version, as bufferViews of one file

function meshoptGlb(views, name = "EXT_meshopt_compression") {
  const chunks = [], bufferViews = [], accessors = []; let at = 0, plain = 0;
  for (const { bytes, count, stride, mode, filter } of views) {
    const want = count * stride;
    bufferViews.push({ buffer: 1, byteOffset: plain, byteLength: want, ...(mode === "ATTRIBUTES" ? { byteStride: stride } : {}), extensions: { [name]: { buffer: 0, byteOffset: at, byteLength: bytes.length, byteStride: stride, count, mode, ...(filter ? { filter } : {}) } } });
    accessors.push(mode === "ATTRIBUTES" ? plainAccessor(5121, "SCALAR", want) : plainAccessor(stride === 2 ? 5123 : 5125, "SCALAR", count));
    if (mode === "ATTRIBUTES") delete bufferViews.at(-1).byteStride;  // compared as plain bytes
    chunks.push(pad(Buffer.from(bytes), 0)); at += chunks.at(-1).length; plain += want + (-want & 3);
  }
  return writeGlb({ asset: { version: "2.0" }, extensionsUsed: [name], extensionsRequired: [name], buffers: [{ byteLength: at }, { byteLength: plain, extensions: { [name]: { fallback: true } } }], bufferViews, accessors, meshes: [{ primitives: [{ attributes: { POSITION: 0 } }] }] }, Buffer.concat(chunks));
}

const bytesOf = (a) => new Uint8Array(a.buffer, a.byteOffset, a.byteLength);
for (const [name, make] of Object.entries(MESHES)) {
  const m = make(), views = [], n = m.attributes.POSITION[2].length / 3, tri = (...a) => MeshoptEncoder.encodeGltfBuffer(...a);
  const small = n <= 65535;
  for (const stride of small ? [2, 4] : [4]) {
    const ix = bytesOf(stride === 2 ? Uint16Array.from(m.index) : m.index);
    views.push({ bytes: tri(ix, m.index.length, stride, "TRIANGLES"), count: m.index.length, stride, mode: "TRIANGLES" });
    views.push({ bytes: tri(ix, m.index.length, stride, "INDICES"), count: m.index.length, stride, mode: "INDICES" });
  }
  const vertex = (data, count, stride, filter) => { for (const v of [0, 1]) for (const level of v ? [0, 2, 3] : [2]) views.push({ bytes: MeshoptEncoder.encodeVertexBufferLevel(data, count, stride, level, v), count, stride, mode: "ATTRIBUTES", filter }); };
  for (const [, , values] of Object.values(m.attributes)) vertex(bytesOf(values), n, values.byteLength / n);
  const unit = new Float32Array(4 * n), quat = new Float32Array(4 * n), pos = m.attributes.POSITION[2];
  for (let i = 0; i < n; i++) { const v = [rnd() - 0.5, rnd() - 0.5, rnd() - 0.5, rnd() - 0.5], a = hypot(v[0], v[1], v[2]) || 1, b = hypot(...v) || 1; unit.set([v[0] / a, v[1] / a, v[2] / a, 1], 4 * i); quat.set(v.map((x) => x / b), 4 * i); }
  for (const bits of [4, 8]) vertex(MeshoptEncoder.encodeFilterOct(unit, n, 4, bits), n, 4, "OCTAHEDRAL");
  for (const bits of [10, 16]) vertex(MeshoptEncoder.encodeFilterOct(unit, n, 8, bits), n, 8, "OCTAHEDRAL");
  for (const bits of [4, 12, 16]) vertex(MeshoptEncoder.encodeFilterQuat(quat, n, 8, bits), n, 8, "QUATERNION");
  for (const bits of [1, 15, 24]) for (const mode of ["Separate", "SharedVector", "SharedComponent", "Clamped"]) vertex(MeshoptEncoder.encodeFilterExp(pos, n, 12, bits, mode), n, 12, "EXPONENTIAL");
  const rgba = quat.map(Math.abs);
  for (const [stride, bits] of [[4, 8], [4, 5], [8, 12], [8, 16]]) vertex(MeshoptEncoder.encodeFilterColor(rgba, n, stride, bits), n, stride, "COLOR");
  const noise = new Uint8Array(256 * Math.min(n, 300)).map(() => rnd() * 256);
  vertex(noise, noise.length / 256, 256); vertex(noise.subarray(0, 4), 1, 4);
  compare(`meshopt ${name}`, meshoptGlb(views));
  if (name === "grid") compare("meshopt KHR name", meshoptGlb(views, "KHR_meshopt_compression"));
}

// ---- gltfpack, and the files given

const pack = join(resolve(modules), "gltfpack/cli.js");
for (const f of files) {
  compare(`file ${basename(f)}`, readFileSync(f));
  const plain = readGlb(readFileSync(f)).doc.extensionsUsed === undefined;
  for (const flags of plain ? [["-c"], ["-cc"], ["-cc", "-ce", "khr"], ["-c", "-cf"], ["-c", "-vpf", "-vtf", "-vnf"], ["-cc", "-vpn", "-vp", "16", "-vn", "16"]] : []) {
    const out = join(tmp, "packed.glb"), r = spawnSync("node", [pack, "-i", f, "-o", out, ...flags], { encoding: "utf8" });
    if (r.status !== 0) { fail(`gltfpack ${flags.join(" ")} ${basename(f)}`, r.stderr.trim()); continue; }
    compare(`gltfpack ${flags.join(" ")} ${basename(f)}`, readFileSync(out));
  }
}
rmSync(tmp, { recursive: true });
console.log(`gltf codec check: ${checks} files, ${failed} differences`);
process.exit(failed || !checks ? 1 : 0);
