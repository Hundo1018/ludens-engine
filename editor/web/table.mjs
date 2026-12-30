// 資料表: the open tables, one of them as a grid, one of its cells, and 模擬掉落 for that cell (sim.mjs). editor/table_page.mojo says what the module gives for it and
// what a press does; a press names the entry and the field, so nothing here depends on where they are in the list.
import { controls, fitTitle } from "./controls.mjs";
import { mountRows, textRow } from "./rows.mjs";
import { mountDrops, mountSim } from "./sim.mjs";
import { mountSlides } from "./slide.mjs";

const PAD = 10, GAP = 6; // dp: beside the grid, between its columns (EditorMode._table_json counts how many fit)
const WORDS = ["前面的欄", "後面的欄", "", "匯出"], ICONS = ["chevleft", "chevright", "warn", "export"], DOES = ["less", "more", "bad", "export"];

/** The views, one at a time. */
export function mountTable(root, ui) {
  const { make, button, setText, hide } = ui;
  const { icon, withIcon, choice, searchField, textField, nameField } = controls(ui);
  const press = (what) => ui.line(`press table_${what}`);
  let table = {}; // what the module said last
  let seen = ""; // what the page was last filled for

  const head = make("div", "title", root);
  const name = make("h2", "", head), note = make("small", "", head);
  note.setAttribute("role", "status");
  const tools = DOES.map((what, i) => {
    const b = button(root, "more", "", () => press(what));
    icon(b, ICONS[i], WORDS[i]);
    if (i > 1) make("span", "", b, WORDS[i]);
    return b;
  });

  // The open tables.
  const text = textRow(ui);
  const names = mountRows(root, ui, { tab: "", label: "資料表", press: (key) => press(`pick ${key}`), fill: (r, row) => {
    text(r, row);
    r.b.disabled = !!row[5]; // it has no schema yet
    r.b.classList.toggle("lacks", !!row[5]);
    r.b.classList.toggle("on", !!row[4]);
  } });
  const nothing = make("div", "empty", null, "沒有資料表");
  names.list.prepend(nothing);
  const files = make("div", "bar", root);
  const open = withIcon(files, "act", "open", "", () => press("file"));
  const close = withIcon(files, "act", "close", "關閉", () => press(`close ${table.tables.find((t) => t[2])[0]}`));

  // The grid: the search over the ids, the heads over their columns.
  const heads = make("div", "heads", root);
  const search = make("div", "search", heads);
  search.innerHTML = ui.svg("search");
  const field = searchField(search, "搜尋", (words) => ui.ask(`search ${words}`));
  const sorts = [];
  const line = (r, [key, bad, fields, ...values]) => {
    r.id ??= make("span", "", r.b);
    setText(r.id, key);
    r.warn ??= (r.b.insertAdjacentHTML("afterbegin", ui.svg("warn")), r.b.firstChild);
    r.warn.style.display = bad ? "" : "none";
    if (bad) r.b.setAttribute("aria-label", `${key}，有問題`); else r.b.removeAttribute("aria-label");
    r.cells ??= [];
    values.forEach(([says, tone], j) => {
      const c = (r.cells[j] ??= { b: button(r.el, "", "", () => press(`cell ${key} ${c.of}`)) }), [of, right] = fields[j];
      if (c.of !== of) ui.release(c.b); // the columns stepped: a finger that rests here went down on another cell
      c.of = of;
      setText(c.b, says);
      c.b.className = `${right ? "right" : ""}${tone ? (tone === 1 ? " wrong" : " edited") : ""}`;
      c.b.setAttribute("aria-label", `${key} ${of} ${says}${["", "，有問題", "，已改"][tone]}`);
    });
    while (r.cells.length > values.length) r.cells.pop().b.remove();
  };
  const cells = mountRows(root, ui, { tab: "cells", label: "列", press: (key) => press(`row ${key}`), fill: line });
  const found = make("div", "empty", null, "沒有結果");
  cells.list.prepend(found);
  const another = withIcon(cells.list, "new", "add", "加一列", () => press("row "));

  // One cell.
  const one = ui.makeList(root);
  one.classList.add("one");
  const wrong = make("div", "error", one), why = (wrong.innerHTML = ui.svg("warn"), make("span", "", wrong));
  wrong.setAttribute("role", "status");
  const own = () => `${table.cell.entry} ${table.cell.field}`;
  const value = (label) => press(`value ${own()} ${label}`);
  const edit = make("div", "edit", one);
  const minus = icon(button(edit, "sq", "", () => value("-")), "minus", "減少");
  let of = ""; // the cell that is typed in: leaving the page ends that too
  const typed = textField(make("div", "", edit), "值", (words) => ui.ask(`press table_text ${of} ${words}`) && table.warn, () => ui.line("press table_quiet"));
  typed.el.addEventListener("focus", () => { of = own(); });
  const plus = icon(button(edit, "sq", "", () => value("+")), "add", "增加");
  const slides = mountSlides(one, ui, (what) => press(what), own), grid = make("div", "grid", one), acts = make("div", "acts", one), choices = new Map();
  const fix = button(acts, "act", "", () => value(table.cell.fix));
  const share = button(acts, "act", "顯示 %", () => press(`share ${own()}`));
  const sim = withIcon(acts, "act", "dice", "模擬掉落", () => press(`sim ${own()}`));
  const ends = make("div", "bar", root);
  const reset = withIcon(ends, "act", "undo", "重設", () => press(`reset ${own()}`));
  withIcon(ends, "act main", "check", "完成", () => press("done"));

  // One entry: a copy of it under the id in the field, or away with it. Without an entry: a new row.
  const row = ui.makeList(root);
  row.classList.add("one");
  const entry1 = make("div", "edit", row);
  const id = nameField(make("div", "", entry1), "新列編號", 64, (empty) => { more(empty); });
  id.el.before(make("small", "", null, "新列編號"));
  const add = (what) => { if (ui.ask(`press table_${what} ${id.el.value.trim()}`) && table.view === "row" && table.warn) id.wrong(); };
  const copy = withIcon(entry1, "act", "dup", "複製", () => add(`copy ${table.row.entry}`));
  const blank = withIcon(entry1, "act", "add", "加一列", () => add("add"));
  const under = make("div", "bar away", root);
  const remove = withIcon(under, "act", "delete", "刪除", () => press(`remove ${table.row.entry}`));
  let still = false; // playing: no row comes or goes
  function more(empty) { copy.disabled = blank.disabled = still || empty; }

  const showRow = (playing, back) => {
    const { entry, next } = table.row;
    still = playing;
    id.show(next, entry, back);
    id.el.disabled = remove.disabled = playing;
    more(!id.el.value.trim());
    hide(copy, !entry);
    hide(blank, !!entry);
    hide(under, !entry);
    if (back) row.scrollTop = 0;
  };

  const showList = (playing, back) => {
    const { tables, lacks, can, opens } = table, rows = tables.map(([key, says, on]) => [key, key, "table", says, on, 0]);
    if (lacks) rows.push([` ${lacks}`, lacks.replace(/\.schema$/, ""), "table", `缺 ${lacks}`, 0, 1]);
    hide(nothing, rows.length > 0);
    names.show({ count: rows.length, from: 0, rows, show: 0, start: opens }, back);
    setText(open.lastChild, lacks ? `開啟 ${lacks}` : "開啟資料表");
    open.disabled = !can;
    open.classList.toggle("main", !tables.length || !!lacks);
    hide(close, !tables.length);
    close.disabled = playing || !tables.some((t) => t[2]);
  };

  const showGrid = (page, playing, back) => {
    const { fields, query, list, less, more, bad, only, whole, opens } = table, n = Math.max(fields.length, 2);
    const wide = (page.rect[2] - page.ids) * ui.px - (2 * PAD + n * GAP) * ui.dp;
    root.style.setProperty("--ids", `${page.ids * ui.px}px`);
    root.style.setProperty("--column", `${wide / n}px`);
    root.style.setProperty("--n", n);
    field.show(query);
    fields.forEach(([label, right, sorted], j) => {
      const h = (sorts[j] ??= { b: button(heads, "", "", () => press(`sort ${h.of}`)) });
      if (h.of !== label) ui.release(h.b);
      h.of = label;
      h.says ??= make("span", "", h.b);
      setText(h.says, label.replaceAll("_", "_\u200b") + ["", " ▲", " ▼"][sorted]); // a line may end after a _
      h.b.setAttribute("aria-label", `${label}${["", "，由小到大", "，由大到小"][sorted]}`);
      h.b.classList.toggle("right", !!right);
      h.b.classList.toggle("sorted", sorted > 0);
    });
    while (sorts.length > fields.length) sorts.pop().b.remove();
    [less, more, true, whole].forEach((on, i) => { tools[i].disabled = !on; });
    const [, , problems] = tools;
    setText(problems.lastChild, `問題 ${bad}`);
    problems.setAttribute("aria-label", `問題 ${bad}`);
    problems.classList.toggle("red", bad > 0 && !only);
    choice(problems, only);
    hide(found, list.count > 0 || !(query || only));
    hide(another, !whole || query || only);
    another.disabled = playing;
    cells.show({ ...list, rows: list.rows.map(([key, wrong, ...values]) => [key, wrong, fields, ...values]), start: opens }, back);
  };

  const showCell = (back) => {
    const { text: is, error, typed: may, edited, steps, values, fix: near, share: shares, sim: rolls, still } = table.cell;
    hide(wrong, !error);
    setText(why, error);
    hide(minus, !steps);
    hide(plus, !steps);
    minus.disabled = plus.disabled = still; // a report plays
    typed.el.setAttribute("aria-label", table.cell.field);
    typed.el.disabled = still || !may;
    typed.show(is, is, `${table.title} ${own()}`);
    slides(table.cell);
    const labels = new Set(values.map(([label]) => label));
    for (const [label, b] of choices) if (!labels.has(label)) { b.remove(); choices.delete(label); }
    values.forEach(([label, on], i) => {
      if (!choices.has(label)) choices.set(label, button(grid, "", label, () => value(label)));
      const b = choices.get(label);
      if (grid.children[i] !== b) grid.insertBefore(b, grid.children[i] ?? null);
      choice(b, !!on);
      b.disabled = still;
    });
    grid.classList.toggle("two", values.length <= 2);
    hide(grid, !values.length);
    hide(fix, !near);
    setText(fix, near);
    fix.disabled = still;
    hide(share, shares === null);
    choice(share, !!shares);
    hide(sim, !rolls);
    reset.disabled = still || !edited;
    if (back) one.scrollTop = 0;
  };

  const rolls = mountSim(root, ui, press), drops = mountDrops(root, ui);

  const views = { list: [names.list, files], grid: [heads, cells.list, ...tools], cell: [one, ends], row: [row, under], sim: [rolls.el], seq: [drops.el] };
  return (page, playing, back) => {
    const was = table, cell = (t) => (t.cell ? `${t.cell.entry} ${t.cell.field}` : t.row?.entry ?? "");
    table = page.table;
    const other = table.view !== was.view || cell(table) !== cell(was);
    if (other) ui.release(root); // a finger presses only on the page it went down on
    const like = `${table.v} ${ui.dp} ${ui.t} ${page.rect}`;
    if (like === seen && !back) return;
    seen = like;
    const [x0, y0] = page.rect, place = (el, [x, y, w, h]) => ui.place(el, [x - x0, y - y0, w, h]);
    place(head, page.title);
    page.buttons.forEach((r, i) => place(tools[i], r));
    setText(name, table.title);
    setText(note, table.note);
    head.classList.toggle("noted", !!table.note);
    fitTitle(ui, name, table.title, page.title[2] * ui.px, !table.note);
    note.classList.toggle("calm", !table.warn);
    for (const [view, els] of Object.entries(views)) for (const el of els) hide(el, view !== table.view);
    if (table.view === "list") showList(playing, back || other);
    else if (table.view === "grid") showGrid(page, playing, back || other);
    else if (table.view === "cell") showCell(back || other);
    else if (table.view === "row") showRow(playing, back || other);
    else if (table.view === "sim") rolls.show(table.sim, back || other);
    else drops.show(table.drops, (page.rect[2] * ui.px) / ui.dp, back || other);
  };
}
