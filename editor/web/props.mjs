// The editor's 屬性 tab: what is selected, and one pair of - and + for the chosen value. The module says what the values are
// (EditorMode.page_panel's `props`). The value between them can be typed. What is kept here is what a tap means on this page alone: the chosen value, the step, the
// values that may change while playing (`pinned`).
import { hex, mountColour, shown } from "./colour.mjs";
import { controls } from "./controls.mjs";

const FIELDS = 10, MASS = 4, FRICTION = 5, RED = 10, ROUGH = 13, LAYER = 15, VALUES = 16;
const AXES = ["x", "y", "z"]; // their names have the colours 3D editors give the axes
const NO_VALUE = "—"; // the selection's values differ, or it has none

/** `v` with two decimals, rounded as the module's `fixed` (editor/json_out.mojo) rounds (away from zero at .5). */
function fixed(v) {
  if (v === null) return NO_VALUE; // the module writes infinity and NaN as null
  const n = Math.floor(Math.abs(v) * 100 + 0.5);
  return `${v < 0 && n > 0 ? "-" : ""}${Math.floor(n / 100)}.${String(n % 100).padStart(2, "0")}`;
}

/** What a person typed as a number, in digits of either width; null: it is none. */
function number(words) {
  const t = words.normalize("NFKC").replace("−", "-").replace("。", ".").trim();
  return /^[+-]?(\d+\.?\d*|\.\d+)$/.test(t) ? Number(t) : null;
}
const plain = (v) => String(Number(v.toFixed(6))); // no exponent: values have six decimals at most

/** Returns what shows the module's state. */
export function mountProps(root, ui) {
  const { make, button, line, setText } = ui, { icon, withIcon, cell, setNumber, choice, plusMinus, textField } = controls(ui);
  let s = null; // the tab's part of the module's last answer
  let chosen = 0; // what - and + change: a field, or RED.. for the material
  let coarse = 0.5, fine = 0.05;
  const pinned = new Set(); // fields that may change while playing

  const nothing = make("div", "empty", root, "沒有選取");
  const list = ui.makeList(root);
  const names = make("div", "grid names", list);
  const MOST = 64; // characters of a name (editor/names.mojo)
  let named = ""; // whose name is typed: what was selected when the field was entered
  const typed = (label, command) => {
    const at = make("div", "cell", names);
    make("small", "", at, label);
    const field = textField(at, label, (words) => { // true: refused
      if (named !== s.of) return false; // another finger selected something else
      const number = command === "name_selection" && s.count > 1 ? ` ${s.count}`.length : 0; // several get one each
      if (words.trim() && [...words.trim()].length + number > MOST) return true;
      ui.ask(`${command} ${words.trim()}`.trim());
      return false;
    });
    field.el.addEventListener("focus", () => { named = s.of; field.el.select(); });
    return field;
  };
  const title = typed("名稱", "name_selection"), group = typed("群組", "group_selection");

  const cells = [];
  const choose = (i) => () => {
    const again = chosen === i;
    chosen = i;
    if (again && !s.playing) bar.value.focus();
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
  const add = withIcon(edit, "act", "add", "新增", () => line(`material_new ${free()} pbr selection`));
  const own = () => s.material.names[s.material.at];
  const mkind = withIcon(edit, "act", "swap", "", () => line(`material_set ${own()} kind ${s.material.next_kind}`));
  const del = withIcon(edit, "act red", "delete", "刪除", () => line(`material_delete ${own()}`));
  const values = make("div", "grid", list);
  let picking = false; // the colour picker is up, in the list's place
  const pick = (on) => () => {
    const focus = document.activeElement;
    picking = on;
    if (on) ui.release(list);
    ui.refresh();
    if (on && focus === colour.b) picker.list.firstChild.focus({ preventScroll: true });
    if (!on && focus === picker.done) colour.b.focus({ preventScroll: true });
  };
  const colour = cell(values, pick(true));
  colour.b.classList.add("wide");
  colour.name.textContent = "顏色";
  const patch = make("i", "patch", colour.b);
  for (let i = RED; i < VALUES; i++) cells[i] = cell(values, choose(i));

  const range = () => {
    if (chosen < FIELDS) { const f = s.fields[chosen]; return { lo: f.lo, hi: f.hi, least: f.least + (chosen === MASS ? 1e-6 : 0), most: f.most }; }
    const v = s.material.values[chosen - RED];
    return { lo: v, hi: v, least: 0, most: chosen === LAYER ? s.material.max_layer : 1 };
  };
  const stepOf = () => (chosen === LAYER ? 1 : chosen <= MASS ? coarse : fine);
  const setMaterial = (v, say) => { // what gives the chosen material value `v`; `say` writes a number
    if (chosen === LAYER) return `material_set ${own()} layer ${Math.trunc(v)}`;
    if (chosen >= ROUGH) return `material_set ${own()} ${chosen === ROUGH ? "roughness" : "metallic"} ${say(v)}`;
    const rgb = s.material.values.slice(0, 3);
    rgb[chosen - RED] = v;
    return `material_set ${own()} color ${rgb.map(say).join(" ")}`;
  };
  let typing = ""; // whose value is typed: what was chosen when the field was entered
  const bar = plusMinus(root, (way) => {
    const step = stepOf();
    if (chosen < FIELDS) return line(`nudge_body ${s.fields[chosen].key} ${fixed(step * way)}`);
    const r = range();
    line(setMaterial(Math.min(Math.max(r.lo + step * way, r.least), r.most), fixed));
  }, (words) => { // true: refused
    const v = number(words), r = range();
    if (typing !== whose() || !words.trim()) return false; // another finger chose something else, or nothing was typed
    if (v === null || v < r.least || v > r.most || (chosen === LAYER && !Number.isInteger(v))) return true;
    ui.ask(chosen < FIELDS ? `set_body ${s.fields[chosen].key} ${plain(v)}` : setMaterial(v, plain));
    return false;
  });
  const whose = () => `${chosen} ${s.of} ${chosen < FIELDS ? "" : own()}`;
  bar.value.addEventListener("focus", () => { typing = whose(); bar.value.select(); });
  const after = (sizes, size) => sizes[(sizes.indexOf(size) + 1) % sizes.length];
  const size = cell(bar.el, () => { if (chosen <= MASS) coarse = after([1, 0.5, 0.1], coarse); else fine = after([0.1, 0.05, 0.01], fine); });
  size.b.classList.add("step");
  size.name.textContent = "步距";
  cells.slice(0, FIELDS).forEach((c, i) => { if (c && i !== MASS) c.b.insertAdjacentHTML("beforeend", ui.svg("pin", "pin")); }); // shown while playing

  const picker = mountColour(root, ui, (words) => line(`material_set ${own()} color ${words}`), pick(false));

  let now = ""; // the chosen value as it is shown
  const show = (i, name, value) => {
    const c = cells[i];
    setText(c.name, name);
    setNumber(c.value, value);
    choice(c.b, chosen === i);
    c.b.classList.toggle("pinned", pinned.has(i));
    if (chosen === i) {
      setText(bar.name, name);
      now = value;
      bar.name.className = AXES[i] ?? "";
    }
  };

  const fill = ({ props }, playing) => { // everything the tab shows, from the module's state and the choices above
    nothing.hidden = !!props;
    const m = props?.material, has = m?.at >= 0, can = !playing;
    picking &&= has && can;
    list.hidden = bar.el.hidden = !props || picking;
    const rgb = has ? m.values.slice(0, 3).map(shown) : null;
    if (props) s = { ...props, playing };
    picker.show(picking ? own() : null, rgb, props?.undos);
    if (!props) return;
    if ((chosen >= RED && !has) || (chosen === MASS && s.static)) chosen = 0;
    root.classList.toggle("playing", s.playing);
    title.show(s.own, s.count > 1 ? `已選 ${s.count} 個` : s.title, s.of);
    group.show(s.group ?? "", s.group === null ? NO_VALUE : s.group || "無", s.of);
    title.el.disabled = group.el.disabled = !can;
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
      dot.style.background = patch.style.background = hex(rgb);
      setNumber(colour.value, hex(rgb));
      colour.b.disabled = !can;
      m.values.forEach((v, i) => { show(RED + i, m.labels[i], RED + i === LAYER ? String(v) : fixed(v)); cells[RED + i].b.disabled = !can; });
    }
    const r = range(), step = stepOf(), ends = chosen >= FIELDS; // a material value stops at its end; a body's last step must fit whole
    const may = can || (chosen < FIELDS && chosen !== MASS && pinned.has(chosen));
    bar.minus.disabled = !may || !(ends ? r.lo > r.least + 1e-9 : r.lo - step >= r.least - 1e-9);
    bar.plus.disabled = !may || !(ends ? r.hi < r.most - 1e-9 : r.hi + step <= r.most + 1e-9);
    bar.value.disabled = !may;
    bar.value.setAttribute("aria-label", bar.name.textContent);
    bar.value.inputMode = r.least < 0 ? "text" : chosen === LAYER ? "numeric" : "decimal"; // the number pad of an iPhone has no minus
    bar.value.style.setProperty("--w", ui.width(now).toFixed(2));
    bar.field.show(now === NO_VALUE ? "" : now, now, whose());
    size.b.hidden = chosen === LAYER; // whole layers only
    setText(size.value, String(step));
  };
  fill.away = () => { picking = false; picker.show(null); };
  return fill;
}
