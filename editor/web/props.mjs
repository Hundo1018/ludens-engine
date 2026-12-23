// The editor's 屬性 tab: what is selected, and one pair of - and + for the chosen value. The module says what the values are
// (EditorMode.page_panel's `props`); what is kept here is what a tap means on this page alone: the chosen value, the step, the
// values that may change while playing (`pinned`).
const FIELDS = 10, MASS = 4, FRICTION = 5, RED = 10, ROUGH = 13, LAYER = 15, VALUES = 16;
const AXES = ["x", "y", "z"]; // their names have the colours 3D editors give the axes
const NO_VALUE = "—"; // the selection's values differ, or it has none

/** `v` with two decimals, rounded as the module's `_fixed` rounds (away from zero at .5). */
function fixed(v) {
  if (v === null) return NO_VALUE; // the module writes infinity and NaN as null
  const n = Math.floor(Math.abs(v) * 100 + 0.5);
  return `${v < 0 && n > 0 ? "-" : ""}${Math.floor(n / 100)}.${String(n % 100).padStart(2, "0")}`;
}

const shown = (v) => Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055)); // linear colour -> sRGB byte

/** Returns what shows the module's state. */
export function mountProps(parent, ui) {
  const { make, button, line, setText } = ui;
  let s = null; // the tab's part of the module's last answer
  let chosen = 0; // what - and + change: a field, or RED.. for the material
  let coarse = 0.5, fine = 0.05;
  const pinned = new Set(); // fields that may change while playing

  const icon = (b, name, label) => { b.innerHTML = ui.svg(name); b.setAttribute("aria-label", label); return b; };
  const withIcon = (parent, cls, name, label, act) => { const b = button(parent, `both ${cls}`, "", act); b.innerHTML = ui.svg(name); make("span", "", b, label); return b; };
  const cell = (parent, act) => {
    const b = button(parent, "cell", "", act);
    return { b, name: make("small", "", b), value: make("b", "", b) };
  };
  /** A number or a name: one too long for its box gets smaller (panel.css). */
  const setNumber = (el, text) => { if (setText(el, text)) el.style.setProperty("--w", ui.width(text).toFixed(2)); };

  const root = make("section", "props", parent);
  root.setAttribute("role", "tabpanel");
  root.setAttribute("aria-label", "屬性");
  const list = ui.makeList(root);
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
  cells.slice(0, FIELDS).forEach((c, i) => { if (c && i !== MASS) c.b.insertAdjacentHTML("beforeend", ui.svg("pin", "pin")); }); // shown while playing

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

  return ({ props, playing }) => { // everything the tab shows, from the module's state and the choices above
    root.hidden = !props;
    if (!props) return;
    s = { ...props, playing };
    const m = s.material, has = m.at >= 0, can = !s.playing;
    if ((chosen >= RED && !has) || (chosen === MASS && s.static)) chosen = 0;
    ui.place(root, s.rect);
    root.style.paddingBottom = `${s.under * ui.px}px`; // the list scrolls under the edge; the bar stays clear of it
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
  };
}
