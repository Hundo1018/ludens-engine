// A PNG from RGBA bytes, and the RGBA of a frame the shell captured (scripts/panel_spike.mjs and
// scripts/panel_spike_firefox.mjs --shot): { w, h, pitch, format, b64 } with rows of `pitch` bytes, BGRA when the format
// is BGRA8Unorm(Srgb) (27, 28).
import { deflateSync } from 'node:zlib';
export function png(w, h, rgba) {
  const crcT = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcT[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (t, d) => { const b = Buffer.alloc(12 + d.length); b.writeUInt32BE(d.length, 0); b.write(t, 4); d.copy(b, 8); b.writeUInt32BE(crc(b.subarray(4, 8 + d.length)), 8 + d.length); return b; };
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) { raw[y * (w * 4 + 1)] = 0; Buffer.from(rgba.buffer, rgba.byteOffset + y * w * 4, w * 4).copy(raw, y * (w * 4 + 1) + 1); }
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

export function rgbaOf(r) {
  const bytes = Buffer.from(r.b64, 'base64'), rgba = new Uint8Array(r.w * r.h * 4), bgr = r.format === 27 || r.format === 28;
  for (let y = 0; y < r.h; y++) for (let x = 0; x < r.w; x++) {
    const o = y * r.pitch + x * 4, q = (y * r.w + x) * 4;
    rgba[q] = bytes[o + (bgr ? 2 : 0)]; rgba[q + 1] = bytes[o + 1]; rgba[q + 2] = bytes[o + (bgr ? 0 : 2)]; rgba[q + 3] = 255;
  }
  return rgba;
}

// The browser-side capture, as a function body: request a capture, wait for it, return the bytes as base64.
export const GRAB_BODY = `const s = window.shell, x = s.x, app = s.app, c = document.querySelector('canvas');
  x.app_request_capture(app);
  for (let i = 0; i < 400 && x.app_capture_ptr(app) === 0n; i++) await new Promise((r) => setTimeout(r, 30));
  const p = x.app_capture_ptr(app); if (p === 0n) return null;
  const pitch = x.app_capture_pitch(app), w = c.width, h = c.height;
  const d = s.rt.bytes(p, pitch * h).slice(); x.app_capture_release(app);
  let bin = ''; for (let i = 0; i < d.length; i += 8192) bin += String.fromCharCode(...d.subarray(i, i + 8192));
  return { w, h, pitch, format: Number(x.app_format(app)), b64: btoa(bin) };`;
