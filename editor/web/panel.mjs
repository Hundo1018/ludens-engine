// The editor's 屬性 tab: HTML over the canvas (docs/editor-web.md). The scene, the tools and the other pages are drawn by the
// wasm module. This file holds no editor state, only what a tap means here (the chosen value, the step, the pins): it reads
// GameMode.page_panel's JSON after every frame (editor/editor_mode.mojo) and acts by sending command lines, so the journal,
// undo and the command line see every change. scripts/editor_panel_check.mjs plays taps on it.
const FIELDS = 10, MASS = 4, FRICTION = 5, RED = 10, ROUGH = 13, LAYER = 15, VALUES = 16;
const AXES = ["x", "y", "z"]; // their names have the colours 3D editors give the axes
const ICONS = { minus: "M4 11h14", add: "M11 4v14M4 11h14", swap: "M4 8h14l-4-4M18 14H4l4 4", delete: "M4 6h14M9 6V4h4v2M6 6l1 13h8l1-13", // assets/icon/editor_icons.json
  chevleft: "M13 5l-6 6 6 6", chevright: "M9 6l5 5-5 5", pin: "M8 3h6l-1 6 3 3H6l3-3zM11 12v7" };
const svg = (name, cls = "") => `<svg class="${cls}" viewBox="0 0 22 22"><path d="${ICONS[name]}"/></svg>`;
const NO_VALUE = "—"; // the selection's values differ, or it has none

/** `v` with two decimals, rounded as the module's `_fixed` rounds (away from zero at .5). */
export function fixed(v) {
  if (v === null) return NO_VALUE; // the module writes infinity and NaN as null
  const n = Math.floor(Math.abs(v) * 100 + 0.5);
  return `${v < 0 && n > 0 ? "-" : ""}${Math.floor(n / 100)}.${String(n % 100).padStart(2, "0")}`;
}

const shown = (v) => Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055)); // linear colour -> sRGB byte
const setText = (el, text) => { if (el.textContent === text) return false; el.textContent = text; return true; };
/** A clip path that leaves out what the module draws over the panel: the first `top` px, and a rectangle with corners of `r`. */
const without = (top, [x, y, w, h] = [], r = 0) => {
  const to = (dx, dy) => `a ${r} ${r} 0 0 1 ${dx} ${dy}`, y0 = Math.max(y, top), v = h + y - y0 - 2 * r;
  const hole = v > 0 ? `M ${x + r} ${y0} h ${w - 2 * r} ${to(r, r)} v ${v} ${to(-r, r)} h ${2 * r - w} ${to(-r, -r)} v ${-v} ${to(r, -r)} Z` : "";
  return `path(evenodd, "M -1 ${top || -1} H 9999 V 9999 H -1 Z ${hole}")`;
};

/** Puts the panel on the page. `poll()` shows the module's state; the shell calls it after every frame. */
export function mountPanel({ game, canvas }) {
  let s = null; // the module's last answer
  let above = 0; // how much of the window's top the shell's console covers, in canvas px
  let last = "";
  let chosen = 0; // what - and + change: a field, or RED.. for the material
  let coarse = 0.5, fine = 0.05;
  const dp = () => (s.k * canvas.clientWidth) / canvas.width; // one dp in CSS px
  const pinned = new Set(); // fields that may change while playing

  const make = (tag, cls = "", parent = null, text = "") => {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text) el.textContent = text;
    parent?.append(el);
    return el;
  };
  const acts = new Map(); // button -> what it does
  const button = (parent, cls, label, act) => {
    const b = make("button", cls, parent, label);
    b.type = "button";
    acts.set(b, () => { act(); update(); });
    return b;
  };
  const icon = (b, name, label) => { b.innerHTML = svg(name); b.setAttribute("aria-label", label); return b; };
  const withIcon = (parent, cls, name, label, act) => { const b = button(parent, `both ${cls}`, "", act); b.innerHTML = svg(name); make("span", "", b, label); return b; };
  const cell = (parent, act) => {
    const b = button(parent, "cell", "", act);
    return { b, name: make("small", "", b), value: make("b", "", b) };
  };
  const line = (text) => { try { game.pageLine(text); } catch (e) { console.error(String(e)); } };
  /** A number or a name: one too long for its box gets smaller (panel.css). Its width, in font sizes, depends on the phone's
   *  font: measured once for all numbers that differ in their digits only, which are equally wide (tabular-nums). */
  const setNumber = (el, text) => {
    if (!setText(el, text)) return;
    const like = text.replace(/\d/g, "0");
    if (!widths.has(like)) { ruler.textContent = like; widths.set(like, (ruler.getBoundingClientRect().width / 16 + 0.02).toFixed(2)); }
    el.style.setProperty("--w", widths.get(like));
  };

  const root = make("section", "props");
  root.hidden = true;
  root.setAttribute("aria-label", "屬性");
  root.lang = "zh-Hant"; // which shapes a phone's font gives the characters
  root.addEventListener("mousedown", (e) => e.preventDefault()); // the canvas keeps the keyboard: Ctrl+Z stays the editor's undo
  const list = make("div", "list", root);
  // A press counts when the finger lifts on the button it went down on, as in the module's pages (Ui.face). The browser's own
  // click is lost once a thumb rolls a few px, and while another finger is down.
  const held = new Map(); // pointer -> the button under it, the height it went down at
  const lift = (e) => {
    const h = held.get(e.pointerId);
    held.delete(e.pointerId);
    if (!h) return;
    h.b.classList.remove("held");
    const r = h.b.getBoundingClientRect(); // empty once the panel is gone
    if (e.type !== "pointerup" || h.b.disabled || e.clientX < r.left || e.clientX >= r.right || e.clientY < r.top || e.clientY >= r.bottom) return;
    if (list.contains(h.b) && Math.abs(e.clientY - h.y) > 8 * dp()) return; // a drag, though the list may not have moved yet (ScrollState's slop)
    acts.get(h.b)();
  };
  root.addEventListener("pointerdown", (e) => {
    const b = e.target.closest("button"), stopped = list.contains(e.target) && stops();
    if (!b || b.disabled || e.button !== 0 || stopped) return;
    b.setPointerCapture(e.pointerId); // a mouse that lifts elsewhere ends here too
    held.set(e.pointerId, { b, y: e.clientY });
    b.classList.add("held");
  });
  for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) root.addEventListener(type, lift);
  // The browser scrolls the list, and it goes on after a flick. A finger that then comes down only stops it.
  let panned = false; // the browser took the last finger on the list for scrolling
  let moved = -Infinity; // when the list last moved for that; -Infinity: it has come to rest
  const stops = () => { const glides = performance.now() - moved < 500; panned = false; moved = -Infinity; return glides; };
  list.addEventListener("pointercancel", () => { panned = true; });
  list.addEventListener("scroll", () => { if (panned) moved = performance.now(); });
  list.addEventListener("scrollend", () => { moved = -Infinity; });
  // While another finger is down where nothing scrolls (it turns the camera), the browser scrolls the list for none.
  const away = new Set(), pulls = new Map(); // fingers beside the list; finger on the list -> its last height, once it pulls
  addEventListener("pointerdown", (e) => {
    if (e.pointerType !== "touch") return;
    if (list.contains(e.target)) pulls.set(e.pointerId, { y: e.clientY, on: false }); else away.add(e.pointerId);
  }, true);
  for (const type of ["pointerup", "pointercancel"]) addEventListener(type, (e) => { away.delete(e.pointerId); pulls.delete(e.pointerId); }, true);
  list.addEventListener("pointermove", (e) => {
    const f = pulls.get(e.pointerId);
    if (!f || !away.size || !(f.on ||= Math.abs(e.clientY - f.y) > 8 * dp())) return;
    list.scrollTop += f.y - e.clientY;
    f.y = e.clientY;
    held.get(e.pointerId)?.b.classList.remove("held");
    held.delete(e.pointerId);
  });
  root.addEventListener("click", (e) => { if (e.detail === 0) acts.get(e.target.closest("button"))?.(); }); // no pointer made it: a screen reader, a script
  const ruler = make("b", "ruler", root), widths = new Map();
  const title = make("h2", "", list);

  const cells = [];
  const choose = (i) => () => {
    const again = chosen === i;
    chosen = i;
    if (s.playing && i < FIELDS && i !== MASS) { if (again && pinned.has(i)) pinned.delete(i); else pinned.add(i); }
  };
  const place = make("div", "grid", list);
  for (const i of [0, 1, 2]) { cells[i] = cell(place, choose(i)); cells[i].name.classList.add(AXES[i]); }
  const body = make("div", "grid", list);
  const kind = make("div", "track kind", body);
  const isStatic = button(kind, "", "靜態", () => line("set_body static 1"));
  const isDynamic = button(kind, "", "動態", () => line("set_body static 0"));
  cells[MASS] = cell(body, choose(MASS));
  const surface = make("h3", "", list);
  const physics = make("div", "grid", list);
  for (const i of [5, 6, 7, 8, 9]) cells[i] = cell(physics, choose(i));

  make("h3", "", list, "材質");
  const use = make("div", "use", list);
  const assign = (step) => () => { // none and every material, round and round
    const m = s.material, n = m.names.length, cur = Math.max(m.at, -1);
    const to = step < 0 ? (cur > -1 ? cur - 1 : n - 1) : (cur + 1 < n ? cur + 1 : -1);
    line(`body_material ${to < 0 ? "none" : m.names[to]} selection`);
  };
  const prev = icon(button(use, "sq", "", assign(-1)), "chevleft", "上一個材質");
  const used = { b: make("div", "cell", use) };
  make("small", "", used.b, "名稱");
  used.value = make("b", "", used.b);
  used.count = make("span", "", used.b); // how many bodies show it
  const dot = make("i", "", used.b);
  const next = icon(button(use, "sq", "", assign(1)), "chevright", "下一個材質");
  const edit = make("div", "acts", list);
  const free = () => { for (let j = 1; ; j++) if (!s.material.names.includes(`mat${j}`)) return `mat${j}`; };
  const add = withIcon(edit, "", "add", "新增", () => line(`material_new ${free()} pbr selection`));
  const own = () => s.material.names[s.material.at];
  const mkind = withIcon(edit, "", "swap", "", () => line(`material_set ${own()} kind ${s.material.next_kind}`));
  const del = withIcon(edit, "red", "delete", "刪除", () => line(`material_delete ${own()}`));
  const values = make("div", "grid", list);
  for (let i = RED; i < VALUES; i++) cells[i] = cell(values, choose(i));

  const bar = make("div", "bar", root);
  const range = () => {
    if (chosen < FIELDS) { const f = s.fields[chosen]; return { lo: f.lo, hi: f.hi, least: f.least + (chosen === MASS ? 1e-6 : 0), most: f.most }; }
    const v = s.material.values[chosen - RED];
    return { lo: v, hi: v, least: 0, most: chosen === LAYER ? s.material.max_layer : 1 };
  };
  const stepOf = () => (chosen === LAYER ? 1 : chosen <= MASS ? coarse : fine);
  const nudge = (way) => () => {
    const step = stepOf();
    if (chosen < FIELDS) return line(`nudge_body ${s.fields[chosen].key} ${fixed(step * way)}`);
    const r = range(), v = Math.min(Math.max(r.lo + step * way, r.least), r.most);
    if (chosen === LAYER) return line(`material_set ${own()} layer ${Math.trunc(v)}`);
    if (chosen >= ROUGH) return line(`material_set ${own()} ${chosen === ROUGH ? "roughness" : "metallic"} ${fixed(v)}`);
    const rgb = s.material.values.slice(0, 3);
    rgb[chosen - RED] = v;
    line(`material_set ${own()} color ${rgb.map(fixed).join(" ")}`);
  };
  const minus = icon(button(bar, "sq", "", nudge(-1)), "minus", "減少");
  const now = make("div", "now", bar); // the chosen value, between - and +
  const nowName = make("small", "", now), nowValue = make("b", "", now);
  const plus = icon(button(bar, "sq", "", nudge(1)), "add", "增加");
  const after = (sizes, size) => sizes[(sizes.indexOf(size) + 1) % sizes.length];
  const size = cell(bar, () => { if (chosen <= MASS) coarse = after([1, 0.5, 0.1], coarse); else fine = after([0.1, 0.05, 0.01], fine); });
  size.b.classList.add("step");
  size.name.textContent = "步距";
  cells.slice(0, FIELDS).forEach((c, i) => { if (c && i !== MASS) c.b.insertAdjacentHTML("beforeend", svg("pin", "pin")); }); // shown while playing
  document.body.append(root);
  if (getComputedStyle(root).position !== "fixed") throw new Error("panel.css did not load");

  const choice = (b, on) => { b.classList.toggle("on", on); b.setAttribute("aria-pressed", on); };
  const show = (i, name, value) => {
    const c = cells[i];
    setText(c.name, name);
    setNumber(c.value, value);
    choice(c.b, chosen === i);
    c.b.classList.toggle("pinned", pinned.has(i));
    if (chosen === i) {
      setText(nowName, name);
      setNumber(nowValue, value);
      nowName.className = AXES[i] ?? "";
    }
  };

  function update() { // everything the panel shows, from `s` and the choices above; the elements stay, so a tap is never lost
    if (!s) return;
    const m = s.material, has = m.at >= 0, can = !s.playing;
    if ((chosen >= RED && !has) || (chosen === MASS && s.static)) chosen = 0;
    const px = canvas.clientWidth / canvas.width;
    const [x, y, w, h] = s.rect.map((v) => v * px);
    Object.assign(root.style, { left: `${x}px`, top: `${y}px`, width: `${w}px`, height: `${h}px` });
    root.style.paddingBottom = `${s.under * px}px`; // the list scrolls under the edge; the bar stays clear of it
    root.style.setProperty("--dp", `${dp()}px`);
    root.style.setProperty("--t", `${dp() * s.text}px`);
    root.classList.toggle("covered", !!s.cover);
    const top = Math.max(above * px - y, 0);
    root.style.clipPath = s.cover ? without(top, [s.cover[0] * px - x, s.cover[1] * px - y, s.cover[2] * px, s.cover[3] * px], 4 * dp()) : top ? without(top) : "";
    root.classList.toggle("playing", s.playing);
    setText(title, s.count > 1 ? `已選 ${s.count} 個` : s.title);
    s.fields.forEach((v, i) => {
      if (!cells[i]) return; // 種類 is the two buttons below
      show(i, v.label, (i === MASS && s.static) || v.lo !== v.hi ? NO_VALUE : fixed(v.lo)); // a static body has no mass
    });
    setText(surface, s.fields[FRICTION].group);
    cells[MASS].b.disabled = s.static || s.playing; // cannot be pinned
    const k = s.fields[3], same = k.lo === k.hi;
    choice(isStatic, same && k.lo === 1);
    choice(isDynamic, same && k.lo === 0);
    isStatic.disabled = isDynamic.disabled = !can;
    setNumber(used.value, m.at === -2 ? NO_VALUE : has ? own() : "無");
    setText(used.count, has && m.users > 1 ? `×${m.users}` : "");
    used.b.classList.toggle("many", used.count.textContent !== "");
    dot.hidden = !has;
    prev.disabled = next.disabled = !can || m.names.length === 0;
    add.style.gridColumn = has ? "" : "span 3";
    add.disabled = !can || m.names.length >= m.max;
    mkind.hidden = del.hidden = values.hidden = !has;
    mkind.disabled = del.disabled = !can;
    if (has) {
      if (setText(mkind.lastChild, m.kind)) mkind.setAttribute("aria-label", `材質種類 ${m.kind}`);
      dot.style.background = `rgb(${m.values.slice(0, 3).map(shown).join(",")})`;
      m.values.forEach((v, i) => { show(RED + i, m.labels[i], RED + i === LAYER ? String(v) : fixed(v)); cells[RED + i].b.disabled = !can; });
    }
    const r = range(), step = stepOf(), ends = chosen >= FIELDS; // a material value stops at its end; a body's last step must fit whole
    const may = can || (chosen < FIELDS && chosen !== MASS && pinned.has(chosen));
    minus.disabled = !may || !(ends ? r.lo > r.least + 1e-9 : r.lo - step >= r.least - 1e-9);
    plus.disabled = !may || !(ends ? r.hi < r.most - 1e-9 : r.hi + step <= r.most + 1e-9);
    size.b.hidden = chosen === LAYER; // whole layers only
    setText(size.value, String(step));
  }

  function poll() { // the module's answer is compared as text, so an unchanged panel costs no layout
    const text = game.pagePanel();
    if (text !== last) {
      last = text;
      ({ above, panel: s } = text ? JSON.parse(text) : { above: 0, panel: null });
      root.hidden = !s;
      update();
    }
  }
  return { poll, root };
}
