// The colour picker of a material: a square of saturation and value, a strip of hues, the colour's number. While a finger is on
// them the scene shows the colour (`tint`); when it lifts, one `material_set` changes the material, which is one undo step.
import { controls } from "./controls.mjs";

const linear = (n) => (n <= 10 ? n / 255 / 12.92 : ((n / 255 + 0.055) / 1.055) ** 2.4); // sRGB byte -> linear
export const shown = (v) => Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055)); // and back
export const hex = (rgb) => `#${rgb.map((n) => n.toString(16).padStart(2, "0")).join("").toUpperCase()}`;

/** `#fc0`, `FFCC00`, digits of either width: the bytes of a colour; null: it is none. */
export function bytes(words) {
  const t = /^#?([\da-f]{6}|[\da-f]{3})$/i.exec(words.normalize("NFKC").trim())?.[1];
  return t ? [0, 1, 2].map((i) => parseInt(t.length === 3 ? t[i] + t[i] : t.slice(2 * i, 2 * i + 2), 16)) : null;
}
/** Hue, saturation and value, each 0..1, of a colour's bytes, and back. */
export function hsv(rgb) {
  const [r, g, b] = rgb, v = Math.max(r, g, b), d = v - Math.min(r, g, b);
  const h = d === 0 ? 0 : v === r ? ((g - b) / d + 6) % 6 : v === g ? (b - r) / d + 2 : (r - g) / d + 4;
  return [h / 6, v === 0 ? 0 : d / v, v / 255];
}
export const rgbOf = ([h, s, v]) => [5, 3, 1].map((n) => { const k = (n + h * 6) % 6; return Math.round(255 * (v - v * s * Math.max(0, Math.min(k, 4 - k, 1)))); });

const keep = (v) => Math.min(Math.max(v, 0), 1);
const KEYS = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowDown: [0, -1], ArrowUp: [0, 1], Home: [-100, 0], End: [100, 0] };

/** `set(words)` changes the material's colour to `r g b`, linear; `close()` goes back to the page. */
export function mountColour(root, ui, set, close) {
  const { make, line, setText, width } = ui, { withIcon, textField } = controls(ui);
  const el = make("div", "colour", root);
  let at = [0, 0, 0]; // hue, saturation, value: black has no hue and grey neither, so what was chosen last stays
  let of = "", is = ""; // the material's name, the material's name and colour, as the module says
  let sent = ""; // what `is` becomes when the colour sent last arrives
  let undos = 0; // the module's count of them
  let drag = null; // { by: a pointer or a key, was: `at` before it }
  const start = (by) => { drag = { by, was: at }; };
  const send = (rgb) => { sent = `${of} ${hex(rgb)}`; set(say(rgb)); };

  const part = (cls, label, to) => {
    const a = make("div", cls, el);
    make("i", "", a);
    a.tabIndex = 0;
    Object.assign(a, { role: "slider", ariaLabel: label, ariaValueMin: 0, ariaValueMax: 100 });
    a.addEventListener("mousedown", (e) => e.preventDefault()); // a tap leaves the keys with the editor
    const move = (e) => {
      const r = a.getBoundingClientRect();
      to(keep((e.clientX - r.left) / r.width), keep(1 - (e.clientY - r.top) / r.height));
      preview();
    };
    a.addEventListener("pointerdown", (e) => {
      if (drag || e.button !== 0 || document.elementFromPoint(e.clientX, e.clientY)?.closest(`.${cls}`) !== a) return;
      a.setPointerCapture(e.pointerId);
      start(e.pointerId);
      move(e);
    });
    a.addEventListener("pointermove", (e) => { if (drag?.by === e.pointerId) move(e); });
    a.addEventListener("pointerup", (e) => { if (drag?.by === e.pointerId) end(true); });
    for (const type of ["pointercancel", "lostpointercapture"]) a.addEventListener(type, (e) => { if (drag?.by === e.pointerId) end(false); });
    a.addEventListener("keydown", (e) => {
      const way = KEYS[e.key], end_ = e.key === "Escape";
      if ((!way && !end_) || e.ctrlKey || e.metaKey || e.altKey) return;
      e.preventDefault();
      e.stopPropagation(); // the arrows are not the editor's here
      if (end_) { if (drag) end(false); else close(); return; }
      if (drag ? drag.by !== "key" : e.repeat) return; // held on after an undo let go of it
      if (!drag) start("key");
      const step = e.shiftKey ? 0.1 : 0.01;
      a.nudge(way[0] * step, way[1] * step);
      preview();
    });
    a.addEventListener("keyup", (e) => { if (KEYS[e.key] && drag?.by === "key") end(true); });
    a.addEventListener("blur", () => { if (drag?.by === "key") end(true); });
    return a;
  };
  const square = part("square", "飽和度與明度", (x, y) => { at = [at[0], x, y]; });
  square.nudge = (x, y) => { at = [at[0], keep(at[1] + x), keep(at[2] + y)]; };
  const strip = part("hue", "色相", (x) => { at = [x, at[1], at[2]]; });
  strip.nudge = (x, y) => { at = [keep(at[0] + x + y), at[1], at[2]]; };

  const bar = make("div", "bar", root);
  const patch = make("i", "patch", bar);
  const now = make("div", "now", bar);
  const whose = make("small", "", now);
  let typing = ""; // whose colour is typed
  const number = textField(now, "顏色", (words) => { // true: refused
    if (typing !== is || !words.trim()) return false;
    const to = bytes(words);
    if (!to) return true;
    if (hex(to) === hex(rgbOf(at))) return false;
    adopt(to);
    send(to);
    return false;
  });
  number.el.addEventListener("focus", () => { typing = is; number.el.select(); });
  const done = withIcon(bar, "act main", "check", "完成", close);

  const say = (rgb) => rgb.map((n) => String(Number(linear(n).toFixed(6)))).join(" ");
  const preview = () => { line(`tint ${say(rgbOf(at))}`); draw(); };
  const end = (keepIt) => {
    const d = drag, to = rgbOf(at);
    drag = null;
    if (!keepIt) at = d.was;
    else if (!(sent || is).endsWith(hex(to))) send(to); // before the end: no frame shows the old colour
    line("tint end");
    draw();
  };
  const adopt = (rgb) => { // unless `at` is that colour already
    if (hex(rgb) === hex(rgbOf(at))) return;
    const [h, s, v] = hsv(rgb);
    at = [s > 0 && v > 0 ? h : at[0], v > 0 ? s : at[1], v];
  };
  const widest = () => Math.max(...[..."ABCDEF0"].map((d) => width(`#${d.repeat(6)}`))); // one size for every number
  const draw = () => {
    const [h, s, v] = at, c = hex(rgbOf(at)), pure = hex(rgbOf([h, 1, 1])), pct = (n) => Math.round(100 * n);
    square.style.setProperty("--pure", pure);
    square.firstChild.style.cssText = `left:${100 * s}%;top:${100 - 100 * v}%;background:${c}`;
    strip.firstChild.style.cssText = `left:${100 * h}%;background:${pure}`;
    patch.style.background = c;
    square.ariaValueNow = pct(s);
    square.ariaValueText = `飽和度 ${pct(s)}、明度 ${pct(v)}`;
    strip.ariaValueNow = pct(h);
    strip.ariaValueText = `${Math.round(360 * h)} 度`;
    number.show(c, c, is);
    now.style.setProperty("--w", widest());
  };

  return {
    list: el,
    done,
    /** `name` and `rgb` (bytes) of the material; null: it is closed; `n`: the undos so far. */
    show(name, rgb, n) {
      const up = name !== null;
      if (!up && drag) end(false);
      if (up ? name !== of : of) line(up ? "tint open" : "tint close"); // while it is open the selected body shows its own colour
      ui.hide(el, !up);
      ui.hide(bar, !up);
      if (!up) { of = is = sent = ""; return; }
      const next = `${name} ${hex(rgb)}`, mine = next === sent && n === undos;
      if (drag && ((next !== is && !mine) || n !== undos)) end(false); // another finger undid, or chose another
      const changed = next !== is;
      if (changed) sent = "";
      of = name;
      is = next;
      undos = n;
      if (!drag && changed) adopt(rgb);
      setText(whose, name);
      draw();
    },
  };
}
