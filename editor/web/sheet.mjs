// 事件表, 狀態機 and 對話: a text of lines, said in words. editor/sheet_page.mojo says what the module gives for it and what a
// press does; a line goes by its number, so nothing here depends on where it is.
import { mountBoard } from "./board.mjs";
import { controls, fitTitle } from "./controls.mjs";
import { mountRows, textRow } from "./rows.mjs";

/** The list, an event, a machine or a section, the states to pick from and the lines to add, one at a time. */
export function mountSheet(root, ui) {
  const { make, button, setText, hide } = ui;
  const { cell, textField, withIcon } = controls(ui);
  const press = (what) => ui.line(`press sheet_${what}`);
  const text = textRow(ui);
  let sheet = {}; // what the module said last
  let seen = ""; // what the page was last filled for
  let turn = 0; // how often another view came up

  // The panel's top row: the title, which is an event's, a machine's or a section's first line when it is typed in; a word under
  // it; a button.
  const head = make("div", "title", root);
  const name = make("h2", "", head);
  const quiet = () => ui.line("press sheet_quiet");
  const title = textField(head, "標題", (line) => ui.ask(`press sheet_title ${sheet.id} ${line}`) && !!sheet.note, quiet);
  const note = make("small", "", head);
  note.setAttribute("role", "status");
  const more = button(root, "more", "", () => press(sheet.head === "step" ? "step" : `break ${sheet.id}`));

  /** The mark of a breakpoint. */
  const dot = (parent) => {
    const el = make("i", "dot", parent);
    el.setAttribute("role", "img");
    el.setAttribute("aria-label", "中斷點");
    return el;
  };
  const mark = (r, on) => { r.dot ??= dot(r.b); hide(r.dot, !on); r.b.classList.toggle("dotted", !!on); };

  // A row of the list: an event, what has to hold on the left and what it does on the right, a line each; a machine or a section;
  // a variable, while playing.
  const fillBlock = (r, [key, a, b, on, playing]) => {
    const event = Array.isArray(a), variable = typeof key === "string";
    if (event || r.event) { r.b.replaceChildren(); r.icon = r.words = r.note = r.dot = undefined; }
    r.event = event;
    r.b.classList.toggle("event", event);
    r.b.classList.toggle("two", !event && !variable);
    r.b.classList.toggle("now", !event && !variable && playing && sheet.doc === "sheet");
    if (event) {
      const column = (texts) => { const el = make("span", "", r.b); for (const t of texts) { const line = make(typeof t === "number" ? "small" : "span", "", el, typeof t === "number" ? `+${t}` : t); if (ui.t > ui.dp) line.style.setProperty("--w", ui.width(t + "", 400).toFixed(2)); } return texts.join("、"); };
      r.b.setAttribute("aria-label", `${column(a)}：${column(b.length ? b : ["—"])}${on ? "，中斷點" : ""}`);
    } else if (!variable) text(r, [key, a, "", b]);
    else text(r, [key, a, "sliders", ""]);
    mark(r, on);
  };
  const blocks = mountRows(root, ui, { tab: "blocks", label: "事件", near: true, fill: fillBlock,
    press: (key) => press(typeof key === "string" ? `watch ${key}` : `head ${key}`),
    height: (lines) => Math.max(58, (lines > 0 ? 20 * lines : 40) * ui.t / ui.dp + (lines > 0 ? 20 : 0)) });
  const nothing = make("div", "empty");
  blocks.list.prepend(nothing);

  // A row of an event, a machine or a section: a line of it.
  const fillLine = (r, [key, words, icon, says, on, open, still]) => {
    text(r, [key, words, icon, says]);
    r.b.disabled = !!still;
    r.b.classList.toggle("two", !icon || icon === "list");
    r.b.classList.toggle("inset", icon === "list");
    r.el.classList.toggle("open", !!open);
    r.b.setAttribute("aria-expanded", !!open);
    mark(r, on);
  };
  const lines = mountRows(root, ui, { tab: "lines", label: "內容", near: true, fill: fillLine, press: (key) => press(`line ${key}`),
    height: () => Math.max(56, 40 * ui.t / ui.dp) });
  const board = mountBoard(ui, (id) => press(`line ${id}`));
  const missing = make("div", "empty");
  lines.list.prepend(board.el, missing);
  const remove = withIcon(lines.list, "remove red", "delete", "", () => press(`remove ${sheet.id}`));

  /** The parts of the line with the number `id` and its buttons: under it, or for a state under the board. */
  const mountParts = (id) => {
    const el = make("div", "parts"), cells = make("div", "cells", el), acts = make("div", "acts", el), made = [];
    const stop = button(acts, "act stop", "", () => press(`break ${id}`));
    dot(stop).setAttribute("aria-hidden", true);
    make("span", "", stop, "中斷點");
    const away = withIcon(acts, "act red", "delete", "", () => press(`delete ${id}`));
    const create = (j, typed) => {
      if (!typed) {
        const c = cell(cells, () => press(`part ${id} ${j}`));
        return { typed, el: c.b, show: (label, is, says) => { setText(c.name, label); setText(c.value, says); } };
      }
      const box = make("div", "cell", cells), label = make("small", "", box);
      const field = textField(box, "", (typed) => ui.ask(`press sheet_text ${id} ${j} ${typed}`) && !!sheet.note, quiet);
      return { typed, el: box, show: (name, is, says) => { setText(label, name); field.el.setAttribute("aria-label", name); field.show(is, says); } };
    };
    const show = ({ parts, break: on, remove }) => {
      parts.forEach(([label, typed, is, says], j) => {
        if (made[j]?.typed !== typed) { const c = create(j, typed); made[j]?.el.replaceWith(c.el); made[j] = c; }
        made[j].show(label, is, says);
      });
      while (made.length > parts.length) made.pop().el.remove();
      cells.classList.toggle("said", sheet.doc === "dialogue" && parts.length === 2); // who, and a sentence
      cells.hidden = !parts.length;
      stop.hidden = on === null;
      stop.classList.toggle("on", !!on);
      stop.setAttribute("aria-pressed", !!on);
      away.hidden = !remove;
      setText(away.lastChild, remove);
    };
    return { id, el, show };
  };
  let opened = null, chosen = null; // the open line's parts, the chosen state's
  /** Those for the module's line `one`; the ones of another line go, and what a finger holds of them. */
  const partsFor = (was, one) => {
    if (one?.id === was?.id) { was?.show(one); return was; }
    was?.el.remove();
    const now = one ? mountParts(one.id) : null;
    now?.show(one);
    return now;
  };

  // A phone's keyboard covers the lower half of the window, and in full screen the browser need not say so: the field that is
  // typed in goes to the upper edge of the list. The room that takes under the last row goes as one scrolls back, so nothing jumps.
  let touch = false, room = 0;
  const below = () => lines.list.scrollHeight - lines.list.clientHeight; // how far it can be scrolled
  const setRoom = (px) => { room = Math.max(px, 0); lines.list.style.setProperty("--room", `${room}px`); };
  addEventListener("pointerdown", (e) => { touch = e.pointerType === "touch"; }, true);
  lines.list.addEventListener("focusin", (e) => {
    if (!touch || e.target.tagName !== "INPUT") return;
    const y = e.target.getBoundingClientRect().top - lines.list.getBoundingClientRect().top + lines.list.scrollTop;
    setRoom(room + y - below());
    lines.list.scrollTop = y;
  });
  lines.list.addEventListener("scroll", () => { if (room && !lines.list.contains(document.activeElement)) setRoom(room - below() + lines.list.scrollTop); });

  const pick = ui.makeList(root), states = new Map(); // name -> its button
  pick.classList.add("pick");
  const adds = mountRows(root, ui, { tab: "", label: "新增", fill: text, press: (line) => press(`add ${line}`) });
  const views = { list: blocks.list, block: lines.list, pick, add: adds.list };

  const fillPage = (page, playing, back) => {
    root.setAttribute("aria-label", sheet.doc === "dialogue" ? "對話" : "事件表");
    const [x0, y0] = page.rect, place = (el, [x, y, w, h]) => ui.place(el, [x - x0, y - y0, w, h]);
    place(head, page.title);
    place(more, page.button);
    head.classList.toggle("typed", sheet.name !== null);
    title.el.hidden = sheet.name === null;
    title.el.disabled = playing;
    setText(name, sheet.title);
    title.show(sheet.name ?? "", sheet.title, `${sheet.doc} ${sheet.id}`);
    const says = playing ? "試玩中" : sheet.note;
    setText(note, says);
    head.classList.toggle("noted", !!says);
    fitTitle(ui, name, sheet.title, page.title[2] * ui.px, !says);
    more.hidden = !sheet.head;
    if (more.dataset.is !== sheet.head) {
      more.dataset.is = sheet.head;
      more.innerHTML = sheet.head === "step" ? ui.svg("add") : "";
      if (sheet.head === "break") dot(more).setAttribute("aria-hidden", true);
      make("span", "", more, sheet.head === "step" ? "動作" : "中斷點");
    }
    more.disabled = playing && sheet.head === "step";
    more.classList.toggle("on", sheet.on);
    if (sheet.head === "break") more.setAttribute("aria-pressed", sheet.on); else more.removeAttribute("aria-pressed");

    const up = views[sheet.view], returns = back || up.hidden;
    if (returns) turn++;
    for (const el of Object.values(views)) el.hidden = el !== up;
    if (sheet.view === "list") {
      setText(nothing, sheet.none);
      nothing.hidden = !sheet.none;
      blocks.show({ ...sheet.list, rows: sheet.list.rows.map((row) => (typeof row[0] === "string" ? row : [...row, playing])), start: sheet.opens }, returns);
    } else if (sheet.view === "block") {
      board.el.hidden = !sheet.board?.states.length;
      if (!board.el.hidden) board.show(sheet.board, playing);
      const was = chosen?.id;
      chosen = partsFor(chosen, sheet.state);
      if (chosen && chosen.el.previousSibling !== board.el) board.el.after(chosen.el);
      setText(missing, sheet.none);
      missing.hidden = !sheet.none;
      setText(remove.lastChild, sheet.remove);
      remove.disabled = playing;
      const { open } = sheet, still = playing && !sheet.board; // while playing only a transition opens: to its breakpoint
      const own = (row) => [row[0], open.says, row[2], "", row[4], 1, still];
      opened = partsFor(opened, open);
      lines.show({ ...sheet.list, rows: sheet.list.rows.map((row) => (row[0] === open?.id ? own(row) : [...row, 0, still])), start: sheet.enters }, returns,
        open && { key: open.id, row: open.row, el: opened.el, values: own([open.id, "", "", "", 0]) });
      if (chosen && chosen.id !== was) { // its fields into view, but not the state itself out of it
        const { top, bottom } = lines.list.getBoundingClientRect(), under = chosen.el.getBoundingClientRect().bottom - bottom;
        lines.list.scrollTop += Math.max(Math.min(under, board.top() - top - 8 * ui.dp), 0);
      }
    } else if (sheet.view === "pick") {
      const names = new Set(sheet.names);
      for (const [state, b] of states) if (!names.has(state)) { b.remove(); states.delete(state); }
      sheet.names.forEach((state, i) => {
        if (!states.has(state)) states.set(state, button(pick, "", state, () => press(`pick ${state}`)));
        if (pick.children[i] !== states.get(state)) pick.insertBefore(states.get(state), pick.children[i] ?? null);
      });
      if (returns) pick.scrollTop = 0;
    } else adds.show({ count: sheet.adds.length, from: 0, rows: sheet.adds, show: 0, start: turn }, returns);
  };

  /** The variables' values. They may all change in every frame, and laying out a text costs 10 µs: the rows out of view get
   *  theirs five times a second, and when they come into view. */
  let late = 0; // the timer for that
  const values = (all) => {
    const [first, last] = all ? [0, Infinity] : blocks.inView();
    let i = 0;
    sheet.list.rows.forEach(([key, words], j) => {
      if (typeof key !== "string") return;
      const [value, watched] = sheet.now.vars[i++], r = blocks.rows.get(key), at = sheet.list.from + j;
      if (at < first - 2 || at > last + 2) return;
      text(r, [key, words, watched ? "eye" : "sliders", value]);
      if (r.watched === watched) return;
      r.watched = watched;
      r.b.classList.toggle("on", !!watched);
      r.b.setAttribute("aria-pressed", !!watched);
    });
  };
  blocks.list.addEventListener("scroll", () => { if (sheet?.view === "list" && sheet.now) values(false); });

  /** What changes while playing without an edit. */
  let lit = null; // the row of the transition the machine just took
  const live = ({ view, now, list }) => {
    if (view === "list" && now) {
      values(false);
      late ||= setTimeout(() => { late = 0; if (sheet.view === "list" && sheet.now) values(true); }, 200);
      for (const [id, says] of now.states) setText(blocks.rows.get(id).note, says);
    }
    if (view !== "block" || !sheet.board) return;
    board.mark(now?.state ?? -1, now?.went ?? -1);
    const row = now?.went >= 0 ? lines.rows.get(list.rows[now.went - list.from]?.[0]) : null;
    if (row === lit) return;
    lit?.el.classList.remove("lit");
    row?.el.classList.add("lit");
    lit = row;
  };

  return (page, playing, back) => {
    if (page.sheet.view !== sheet.view || page.sheet.id !== sheet.id || page.sheet.doc !== sheet.doc) ui.release(root); // a finger presses only on the page it went down on
    sheet = page.sheet;
    const like = `${sheet.v} ${ui.dp} ${ui.t} ${page.rect}`;
    if (like !== seen || back) { seen = like; fillPage(page, playing, back); }
    live(sheet); // `sheet` may be a newer one by now: filling a list can bring other rows of it
  };
}
