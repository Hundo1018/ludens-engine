// A step limit inside a mod's own code (docs/mods.md "Step limit", issue #148): `meterModule(bytes)` returns the same wasm
// module with a countdown in it, so that an endless loop that never calls the API stops too.
//
// A global, exported as STEPS_EXPORT, starts at the limit. At the start of every function and of every pass through a loop the
// code subtracts what the code up to that function's or loop's end costs, and traps when the count falls below zero.
// Code that runs is always inside a pass that paid for it. The instructions whose time depends on an operand (memory.fill,
// memory.copy, memory.init and the table.* ones) also pay by that operand, one step per 16 bytes
// or per table entry.
//
// The cost of code is its size in bytes, plus 16 for a division or square root, 4 for a load and 256 for
// memory.grow: what an adversary would repeat.
// The count depends on the module only, never on the machine, so a mod that is stopped is stopped at the same tick, in the same
// call, everywhere. That is why this is not a worker with a timeout: a replay would then end differently on a slower machine.
//
// The module must be valid (the caller compiled it) and is refused here when it uses an instruction outside the list below: threads,
// exceptions, garbage-collected types, 64-bit or several memories, and relaxed SIMD, whose results differ between machines.

export const STEPS_EXPORT = "ludens_steps";
export const MAX_MEMORY_PAGES = 1024; // 64 MiB
export const MAX_TABLE = 65536; // entries
const SLOW_COST = 16, LOAD_COST = 4, GROW_COST = 256;

const leb = (v) => { // unsigned
  const out = [];
  do { const b = v & 0x7f; v >>>= 7; out.push(v ? b | 0x80 : b); } while (v);
  return out;
};
const sleb = (v) => { // signed 32-bit
  const out = [];
  for (;;) {
    const b = v & 0x7f;
    v >>= 7;
    if ((v === 0 && !(b & 0x40)) || (v === -1 && b & 0x40)) { out.push(b); return out; }
    out.push(b | 0x80);
  }
};

class Reader {
  constructor(b, at = 0, end = b.length) { this.b = b; this.at = at; this.end = end; }
  byte() { return this.b[this.at++]; }
  u32() {
    let r = 0, shift = 0, x;
    do { x = this.b[this.at++]; r |= (x & 0x7f) << shift; shift += 7; } while (x & 0x80);
    return r >>> 0;
  }
  skipLeb() { while (this.b[this.at++] & 0x80); }
  skipName() { const n = this.u32(); this.at += n; }
}

const refuseGc = (type) => { if (type === 0x63 || type === 0x64) throw new Error("uses garbage-collected types"); };
const hex = (...x) => x.map((v) => "0x" + v.toString(16).padStart(2, "0")).join(" ");
const SLOW = new Set([0x6d, 0x6e, 0x6f, 0x70, 0x7f, 0x80, 0x81, 0x82, 0x91, 0x95, 0x9f, 0xa3]); // div, rem, sqrt
const SLOW_SIMD = new Set([227, 231, 239, 243]); // f32x4 / f64x2 sqrt and div

/** One function body (after its size) with the countdown put in. `params` = the number of its parameters, `g` = the countdown's global. */
function meterBody(b, start, end, params, g, pieces) {
  const r = new Reader(b, start, end);
  const groups = r.u32();
  const groupsAt = r.at;
  let locals = 0;
  for (let i = 0; i < groups; i++) {
    locals += r.u32();
    refuseGc(r.byte());
  }
  const codeAt = r.at;
  const scratch = params + locals; // an extra i32 local, added when an instruction pays by its operand
  let needScratch = false;
  const marks = []; // {at, cost} or {at, shift}: where code goes in, in order
  const open = [{ loop: null, extra: 0, from: codeAt }]; // the function itself, then the blocks around the current instruction
  const pay = (n) => { open[open.length - 1].extra += n; };
  const first = { at: codeAt, cost: 0 };
  marks.push(first);
  const memarg = () => {
    if (r.b[r.at] & 0x40) throw new Error("uses several memories");
    r.skipLeb();
    r.skipLeb();
  };
  const byOperand = (at, shift) => { marks.push({ at, shift }); needScratch = true; };
  const blockType = () => {
    refuseGc(r.b[r.at]);
    r.skipLeb();
  };
  while (open.length) {
    if (r.at >= end) throw new Error("code section: a function without its end");
    const at = r.at, op = r.byte();
    if (op === 0x02 || op === 0x04) { blockType(); open.push({ loop: null, extra: 0, from: at }); }
    else if (op === 0x03) {
      blockType();
      const mark = { at: r.at, cost: 0 };
      marks.push(mark);
      open.push({ loop: mark, extra: 0, from: at });
    } else if (op === 0x0b) {
      const block = open.pop();
      if (block.loop) block.loop.cost = r.at - block.from + block.extra;
      if (open.length) pay(block.extra);
      else first.cost = r.at - block.from + block.extra + (locals >> 2);
    } else if (op === 0x00 || op === 0x01 || op === 0x05 || op === 0x0f || op === 0x1a || op === 0x1b || op === 0xd1) { /* no operands */ }
    else if (op === 0x0c || op === 0x0d || op === 0x10 || op === 0x12 || (op >= 0x20 && op <= 0x26) || op === 0xd2) r.skipLeb();
    else if (op === 0x0e) { for (let n = r.u32() + 1; n > 0; n--) r.skipLeb(); }
    else if (op === 0x11 || op === 0x13) { r.skipLeb(); r.skipLeb(); }
    else if (op === 0x1c) { for (let n = r.u32(); n > 0; n--) blockType(); }
    else if (op >= 0x28 && op <= 0x3e) { memarg(); if (op <= 0x35) pay(LOAD_COST); }
    else if (op === 0x3f || op === 0x40 || op === 0x41 || op === 0x42) { r.skipLeb(); if (op === 0x40) pay(GROW_COST); }
    else if (op === 0x43) r.at += 4;
    else if (op === 0x44) r.at += 8;
    else if (op >= 0x45 && op <= 0xc4) { if (SLOW.has(op)) pay(SLOW_COST); }
    else if (op === 0xd0) blockType();
    else if (op === 0xfc) {
      const sub = r.u32();
      if (sub <= 7) { /* saturating conversions */ }
      else if (sub === 8) { r.skipLeb(); r.skipLeb(); byOperand(at, 4); } // memory.init
      else if (sub === 9 || sub === 13 || sub === 16) r.skipLeb();
      else if (sub === 10) { r.skipLeb(); r.skipLeb(); byOperand(at, 4); } // memory.copy
      else if (sub === 11) { r.skipLeb(); byOperand(at, 4); } // memory.fill
      else if (sub === 12 || sub === 14) { r.skipLeb(); r.skipLeb(); byOperand(at, 0); } // table.init, table.copy
      else if (sub === 15 || sub === 17) { r.skipLeb(); byOperand(at, 0); } // table.grow, table.fill
      else throw new Error(`uses instruction ${hex(op, sub)}`);
    } else if (op === 0xfd) {
      const sub = r.u32();
      if (sub <= 11) { memarg(); pay(LOAD_COST); }
      else if (sub <= 13) r.at += 16;
      else if (sub >= 21 && sub <= 34) r.at++;
      else if (sub >= 84 && sub <= 91) { memarg(); r.at++; pay(LOAD_COST); }
      else if (sub === 92 || sub === 93) { memarg(); pay(LOAD_COST); }
      else if (sub >= 256) throw new Error("uses relaxed SIMD, whose results differ between machines");
      else if (SLOW_SIMD.has(sub)) pay(SLOW_COST);
    } else throw new Error(`uses instruction ${hex(op)}`);
  }
  if (r.at !== end) throw new Error("code section: a function longer than its code");

  const check = [0x24, ...g, 0x23, ...g, 0x41, 0x00, 0x48, 0x04, 0x40, 0x00, 0x0b]; // steps = <top>; if (steps < 0) unreachable
  const parts = [];
  parts.push(leb(groups + (needScratch ? 1 : 0)), b.subarray(groupsAt, codeAt));
  if (needScratch) parts.push([0x01, 0x7f]);
  let from = codeAt;
  for (const m of marks) {
    parts.push(b.subarray(from, m.at));
    from = m.at;
    if (m.shift === undefined) parts.push([0x23, ...g, 0x41, ...sleb(m.cost), 0x6b, ...check]);
    else {
      const s = leb(scratch); // the length stays on the stack; an unsigned length / 16 (bytes) or a clamped count (entries)
      const amount = m.shift ? [0x20, ...s, 0x41, m.shift, 0x76] : [0x41, ...sleb(MAX_TABLE), 0x20, ...s, 0x20, ...s, 0x41, ...sleb(MAX_TABLE), 0x4b, 0x1b];
      parts.push([0x21, ...s, 0x23, ...g, ...amount, 0x6b, ...check, 0x20, ...s]);
    }
  }
  parts.push(b.subarray(from, end));
  let size = 0;
  for (const p of parts) size += p.length;
  pieces.push(leb(size), ...parts);
}

/** The module with the countdown from `steps` in it. Throws an Error that says what it refuses. */
export function meterModule(bytes, steps) {
  const b = new Uint8Array(bytes);
  const sections = [];
  for (const r = new Reader(b, 8); r.at < b.length;) {
    const id = r.byte(), size = r.u32();
    if (id !== 0) sections.push({ id, at: r.at, end: r.at + size }); // custom sections (names, debug info) are left out
    r.at += size;
  }
  const params = []; // per type
  const funcs = []; // per defined function: its type
  let globals = 0;
  for (const s of sections) {
    const r = new Reader(b, s.at, s.end);
    if (s.id === 1) {
      for (let n = r.u32(); n > 0; n--) {
        if (r.byte() !== 0x60) throw new Error("uses garbage-collected types");
        const p = r.u32();
        params.push(p);
        for (let k = 0; k < p; k++) refuseGc(r.byte());
        for (let k = r.u32(); k > 0; k--) refuseGc(r.byte());
      }
    } else if (s.id === 3) { for (let n = r.u32(); n > 0; n--) funcs.push(r.u32()); }
    else if (s.id === 6) globals = r.u32();
    else if (s.id === 13) throw new Error("uses exceptions");
  }
  const g = leb(globals);
  const countdown = [0x7f, 0x01, 0x41, ...sleb(steps), 0x0b]; // (global (mut i32) (i32.const steps))
  const out = [b.subarray(0, 8)];
  const emit = (id, parts) => {
    let size = 0;
    for (const p of parts) size += p.length;
    out.push([id], leb(size), ...parts);
  };
  let hasGlobals = false;
  const addGlobals = () => { if (!hasGlobals) emit(6, [leb(1), countdown]); hasGlobals = true; };
  for (const s of sections) {
    const r = new Reader(b, s.at, s.end);
    if (s.id > 6 && s.id < 13) addGlobals(); // the sections after the globals
    if (s.id === 4) {
      for (let n = r.u32(); n > 0; n--) {
        if (r.b[r.at] === 0x40 || r.b[r.at] === 0x63 || r.b[r.at] === 0x64) throw new Error("uses garbage-collected types");
        r.byte();
        const flag = r.byte();
        if (flag > 1) throw new Error("uses a shared or 64-bit table");
        if (r.u32() > MAX_TABLE) throw new Error(`asks for a table of more than ${MAX_TABLE} entries`);
        if (flag) r.u32();
      }
      emit(4, [b.subarray(s.at, s.end)]);
    } else if (s.id === 5) {
      const n = r.u32();
      if (n > 1) throw new Error("uses several memories");
      if (n === 0) { emit(5, [[0]]); continue; }
      const flag = r.byte();
      if (flag > 1) throw new Error("uses a shared or 64-bit memory");
      const min = r.u32(), max = flag ? r.u32() : MAX_MEMORY_PAGES;
      if (min > MAX_MEMORY_PAGES) throw new Error(`asks for ${min} pages of memory, at most ${MAX_MEMORY_PAGES} (64 MiB) are allowed`);
      emit(5, [[1, 1], leb(min), leb(Math.min(max, MAX_MEMORY_PAGES))]);
    } else if (s.id === 6) {
      r.u32();
      emit(6, [leb(globals + 1), b.subarray(r.at, s.end), countdown]);
      hasGlobals = true;
    } else if (s.id === 7) {
      const n = r.u32(), name = new TextEncoder().encode(STEPS_EXPORT);
      emit(7, [leb(n + 1), b.subarray(r.at, s.end), leb(name.length), name, [3], g]);
    } else if (s.id === 10) {
      const n = r.u32();
      const pieces = [leb(n)];
      for (let i = 0; i < n; i++) {
        const size = r.u32();
        meterBody(b, r.at, r.at + size, params[funcs[i]], g, pieces);
        r.at += size;
      }
      emit(10, pieces);
    } else emit(s.id, [b.subarray(s.at, s.end)]);
  }
  let size = 0;
  for (const p of out) size += p.length;
  const all = new Uint8Array(size);
  let at = 0;
  for (const p of out) { all.set(p, at); at += p.length; }
  return all;
}
