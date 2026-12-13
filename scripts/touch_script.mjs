// A touch script (tests/data/touch/*.txt, game/touch.mojo `parse_touch_script`): `frame id phase x y t_ms [raw]` per line,
// `#` comments. `raw` marks an event no touch screen sends; `{ screen: true }` leaves those out (a driver that goes
// through the browser's own touch events).
export function parseTouchScript(text, { screen = false } = {}) {
  const out = [];
  text.split("\n").forEach((raw, i) => {
    const line = raw.trim();
    if (!line || line.startsWith("#")) return;
    const w = line.split(/\s+/);
    const isRaw = w.length === 7 && w[6] === "raw";
    if (w.length !== 6 && !isRaw) throw new Error(`touch script line ${i + 1}: want 6 fields (and raw), got ${w.length}`);
    if (screen && isRaw) return;
    const [frame, id, phase] = w.slice(0, 3).map((v) => parseInt(v, 10));
    const [x, y, t] = w.slice(3, 6).map(Number);
    out.push({ frame, id, phase, x, y, t });
  });
  return out;
}
