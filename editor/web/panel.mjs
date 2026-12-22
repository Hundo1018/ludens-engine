// The editor's 屬性 tab drawn by the page: HTML over the canvas instead of ui/ widgets (`?panel=html`). The scene, the tools
// and every other page stay in the wasm module. This file holds no editor state: it reads GameMode.page_panel's JSON once a
// frame (editor/editor_mode.mojo) and acts by sending the console lines the module's own 屬性 tab sends, so the journal,
// undo and the command line see no difference (scripts/editor_panel_check.mjs compares the two).
const FIELDS = 10, MASS = 4, FRICTION = 5, RED = 10, ROUGH = 13, LAYER = 15;
const MATERIAL_LABELS = ["紅", "綠", "藍", "粗糙度", "金屬", "貼圖層"];
const ICONS = { minus: "M5 12h14", plus: "M12 5v14M5 12h14", prev: "M15 5l-7 7 7 7", next: "M9 5l7 7-7 7" };

/** `v` with two decimals, rounded as the module's `_fixed` rounds (away from zero at .5). */
export function fixed(v) {
  if (v === null) return "—"; // the module writes infinity and NaN as null
  const n = Math.floor(Math.abs(v) * 100 + 0.5);
  return `${v < 0 && n > 0 ? "-" : ""}${Math.floor(n / 100)}.${String(n % 100).padStart(2, "0")}`;
}

const shown = (v) => Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055)); // linear colour -> sRGB byte
const setText = (el, text) => { if (el.textContent !== text) el.textContent = text; };

export function mountPanel({ game, canvas }) {
  const css = document.createElement("link");
  css.rel = "stylesheet";
  css.href = "./panel.css";
  document.head.append(css);

  let s = null; // the module's last answer
  let last = "";
  let chosen = 0; // what - and + change: a field, or RED.. for the material
  let coarse = 0.5, fine = 0.05;
  const pinned = new Set(); // fields that may change while playing

  const make = (tag, cls = "", parent = null, text = "") => {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text) el.textContent = text;
    parent?.append(el);
    return el;
  };
  const button = (parent, cls, label, act) => {
    const b = make("button", cls, parent, label);
    b.type = "button";
    b.addEventListener("click", () => { act(); update(); });
    return b;
  };
  const icon = (b, name, label) => { b.innerHTML = `<svg viewBox="0 0 24 24"><path d="${ICONS[name]}"/></svg>`; b.setAttribute("aria-label", label); return b; };
  const cell = (parent, act) => {
    const b = button(parent, "cell", "", act);
    return { b, name: make("small", "", b), value: make("b", "", b) };
  };
  const line = (text) => { try { game.console(text); } catch (e) { console.error(String(e)); } };

  const root = make("section", "props");
  root.hidden = true;
  root.setAttribute("aria-label", "屬性");
  root.addEventListener("mousedown", (e) => e.preventDefault()); // the canvas keeps the keyboard: Ctrl+Z stays the editor's undo
  const list = make("div", "list", root);
  const title = make("h2", "", list);
  const what = make("div", "what", list);

  const cells = [];
  const choose = (i) => () => {
    const again = chosen === i;
    chosen = i;
    if (s.playing && i < FIELDS && i !== MASS) { if (again && pinned.has(i)) pinned.delete(i); else pinned.add(i); }
  };
  const place = make("div", "grid", list);
  for (const i of [0, 1, 2]) cells[i] = cell(place, choose(i));
  const body = make("div", "grid", list);
  const kind = make("div", "track kind", body);
  const isStatic = button(kind, "", "靜態", () => line("set_body static 1"));
  const isDynamic = button(kind, "", "動態", () => line("set_body static 0"));
  cells[MASS] = cell(body, choose(MASS));
  const noMass = make("span", "note", body, "靜態沒有質量");
  make("h3", "", list, "物理材質");
  const physics = make("div", "grid", list);
  for (const i of [5, 6, 7, 8, 9]) cells[i] = cell(physics, choose(i));

  make("h3", "", list, "材質");
  const use = make("div", "use", list);
  const assign = (step) => () => { // none and every material, round and round
    const m = s.material, n = m.names.length, cur = Math.max(m.at, -1);
    const to = step < 0 ? (cur > -1 ? cur - 1 : n - 1) : (cur + 1 < n ? cur + 1 : -1);
    line(`body_material ${to < 0 ? "none" : m.names[to]} selection`);
  };
  const prev = icon(button(use, "sq", "", assign(-1)), "prev", "上一個材質");
  const used = { b: make("div", "cell", use) };
  used.name = make("small", "", used.b);
  used.value = make("b", "", used.b);
  const dot = make("i", "", used.b);
  const next = icon(button(use, "sq", "", assign(1)), "next", "下一個材質");
  const edit = make("div", "grid", list);
  const free = () => { for (let j = 1; ; j++) if (!s.material.names.includes(`mat${j}`)) return `mat${j}`; };
  const add = button(edit, "", "", () => line(`material_new ${free()} pbr selection`));
  const own = () => s.material.names[s.material.at];
  const mkind = button(edit, "", "", () => line(`material_set ${own()} kind ${s.material.next_kind}`));
  const del = button(edit, "", "刪除", () => line(`material_delete ${own()}`));
  const values = make("div", "grid", list);
  MATERIAL_LABELS.forEach((label, i) => { cells[RED + i] = cell(values, choose(RED + i)); cells[RED + i].name.textContent = label; });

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
  const track = make("div", "track", bar);
  const steps = [0, 1, 2].map((j) => button(track, "", "", () => { if (chosen <= MASS) coarse = [1, 0.5, 0.1][j]; else if (chosen !== LAYER) fine = [0.1, 0.05, 0.01][j]; }));
  const plus = icon(button(bar, "sq", "", nudge(1)), "plus", "增加");
  document.body.append(root);

  const show = (c, value, i, mixed = false) => {
    setText(c.value, value);
    c.b.classList.toggle("on", chosen === i);
    c.b.classList.toggle("mixed", mixed);
    c.b.classList.toggle("pinned", pinned.has(i));
  };

  function update() { // everything the panel shows, from `s` and the choices above; the elements stay, so a tap is never lost
    if (!s) return;
    const m = s.material, has = m.at >= 0, many = s.count > 1, can = !s.playing;
    if ((chosen >= RED && !has) || (chosen === MASS && s.static)) chosen = 0;
    const px = canvas.clientWidth / canvas.width;
    const [x, y, w, h] = s.rect.map((v) => v * px);
    Object.assign(root.style, { left: `${x}px`, top: `${y}px`, width: `${w}px`, height: `${h}px` });
    root.style.setProperty("--dp", `${s.k * px}px`);
    root.style.setProperty("--t", `${s.k * px * s.text}px`);
    const label = chosen < FIELDS ? s.fields[chosen].label : MATERIAL_LABELS[chosen - RED];
    const f = s.fields[Math.min(chosen, FIELDS - 1)];
    setText(title, many ? `已選 ${s.count} 個` : s.title);
    setText(what, s.playing ? "試玩中：點一格把它釘住，才能改"
      : many && chosen < FIELDS && f.lo !== f.hi ? `${label} 從 ${fixed(f.lo)} 到 ${fixed(f.hi)}，每個都一起加減`
      : `${many ? "套用到全部" : s.static ? "靜態" : "動態"}　·　正在改 ${label}`);
    s.fields.forEach((v, i) => {
      if (!cells[i]) return; // 種類 is the two buttons below
      setText(cells[i].name, v.label + (i === FRICTION && s.unset_friction ? "（預設）" : ""));
      show(cells[i], v.lo === v.hi ? fixed(v.lo) : "不一", i, v.lo !== v.hi);
    });
    cells[MASS].b.hidden = s.static;
    noMass.hidden = !s.static;
    setText(noMass, s.fields[3].lo === s.fields[3].hi ? "靜態沒有質量" : "部分是靜態");
    const k = s.fields[3], same = k.lo === k.hi;
    isStatic.classList.toggle("on", same && k.lo === 1);
    isDynamic.classList.toggle("on", same && k.lo === 0);
    isStatic.disabled = isDynamic.disabled = !can;
    setText(used.name, "使用的材質" + (has && m.users > 1 ? `（${m.users} 個物體共用）` : ""));
    setText(used.value, m.at === -2 ? "不一" : has ? own() : "無");
    used.b.classList.toggle("mixed", m.at === -2);
    dot.hidden = !has;
    prev.disabled = next.disabled = !can || m.names.length === 0;
    setText(add, has ? "新增" : `新增材質 ${free()}`);
    add.style.gridColumn = has ? "" : "span 3";
    add.disabled = !can || m.names.length >= m.max;
    mkind.hidden = del.hidden = values.hidden = !has;
    mkind.disabled = del.disabled = !can;
    if (has) {
      setText(mkind, m.kind);
      dot.style.background = `rgb(${m.values.slice(0, 3).map(shown).join(",")})`;
      m.values.forEach((v, i) => show(cells[RED + i], i === 5 ? String(v) : fixed(v), RED + i));
    }
    const r = range(), step = stepOf(), ends = chosen >= FIELDS; // a material value stops at its end; a body's last step must fit whole
    const may = can || (chosen < FIELDS && chosen !== MASS && pinned.has(chosen));
    minus.disabled = !may || !(ends ? r.lo > r.least + 1e-9 : r.lo - step >= r.least - 1e-9);
    plus.disabled = !may || !(ends ? r.hi < r.most - 1e-9 : r.hi + step <= r.most + 1e-9);
    const offer = chosen === LAYER ? [1] : chosen <= MASS ? [1, 0.5, 0.1] : [0.1, 0.05, 0.01];
    steps.forEach((b, j) => { b.hidden = j >= offer.length; if (!b.hidden) { setText(b, `±${offer[j]}`); b.classList.toggle("on", offer[j] === step); } });
  }

  function poll() { // once a frame; the module's answer is compared as text, so an unchanged panel costs no layout
    const text = game.pagePanel(true);
    if (text !== last) {
      last = text;
      s = text ? JSON.parse(text) : null;
      root.hidden = !s;
      update();
    }
  }
  let on = true;
  const tick = () => { if (on) { poll(); requestAnimationFrame(tick); } };
  tick();
  return { poll, root, unmount() { on = false; game.pagePanel(false); root.remove(); css.remove(); } };
}
