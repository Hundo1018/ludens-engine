// A long list. The browser scrolls it; the page has only the rows around those on screen, and asks the module for others before
// they are needed (`view`, editor/lists.mojo): 10,007 bodies cost the page what 60 do. A row is made for its key and goes with
// it, so a finger on a row that went away presses no other.
const ROW = 56, HEAD = 32; // dp: a row, the heading of a group
const ROWS = 60, LEAST = 8; // how many rows the page has, and how many of them at least above and below those in view

/** Returns what shows the module's list. `tab`: what `view` calls it; `press(key)`: a tap on a row; `choose`: rows can be
 *  selected, several at a time (their flag); otherwise the flag marks a row that has something wrong. */
export function mountRows(parent, ui, { tab, label, press, choose = false }) {
  const { make, setText } = ui;
  const list = ui.makeList(parent);
  list.classList.add("rows");
  const all = make("div", "all", list); // as high as all the rows
  const rows = new Map(); // key -> its elements
  const groups = new Map(); // heading -> what holds its rows
  let now = null; // the module's list
  let starts = []; // the first row of each group with a heading
  let show = 0; // the last `now.show`
  let top = 0, dp = 0; // how far it is scrolled, in dp, and what a dp was then
  let way = 0; // where it is going: 1 down, -1 up. Most of the rows out of view lie there: a flick can pass 20 rows per frame

  const heightOf = (i) => i * ROW + starts.filter((s) => s <= i).length * HEAD; // where row i begins
  const rowAt = (y) => { // a heading counts as the row under it
    const start = starts.findLast((s) => heightOf(s) - HEAD <= y) ?? 0;
    return start + Math.max(Math.floor((y - heightOf(start)) / ROW), 0);
  };

  /** Asks for other rows once a fifth of those above or below the ones in view is used up. */
  const need = () => {
    const first = rowAt(list.scrollTop / ui.dp), last = Math.min(rowAt((list.scrollTop + list.clientHeight) / ui.dp), now.count - 1);
    const more = Math.max(ROWS - 1 - last + first, 2 * LEAST), above = way ? (way > 0 ? LEAST : more - LEAST) : more >> 1, below = more - above;
    const count = Math.min(last - first + 1 + more, now.count), from = Math.max(Math.min(first - above, now.count - count), 0), end = now.from + now.rows.length;
    const few = (now.from > 0 && first - now.from < 0.8 * above) || (end < now.count && end - 1 - last < 0.8 * below);
    if (few && (from !== now.from || count !== now.rows.length)) ui.ask(`view ${tab} ${from} ${count}`);
  };
  list.addEventListener("scroll", () => {
    if (!now || !list.clientHeight) return; // another page is up
    const y = list.scrollTop / ui.dp;
    way = Math.sign(Math.round(y - top)) || way;
    top = y;
    need();
  });

  const create = (key) => {
    const el = make("div", "row"), b = ui.button(el, "", "", () => press(key));
    b.dataset.id = key;
    b.innerHTML = ui.svg("box");
    if (choose) b.setAttribute("role", "option");
    el.setAttribute("role", choose ? "none" : "listitem");
    return { el, b, name: make("span", "", b), note: make("small", "", b), set: choose ? b : el, icon: "box", last: "" };
  };
  /** `at`: the how manieth of its group's `of` rows it is, from 1. */
  const fill = (r, [, name, icon, note, flag], at, of) => {
    const text = JSON.stringify([name, icon, note, flag, at, of]);
    if (r.last === text) return;
    r.last = text;
    r.el.style.setProperty("--at", at);
    if (r.icon !== icon) r.b.firstChild.outerHTML = ui.svg(r.icon = icon);
    setText(r.name, name);
    setText(r.note, note);
    r.b.classList.toggle(choose ? "on" : "bad", !!flag);
    if (choose) r.b.setAttribute("aria-selected", !!flag);
    r.set.setAttribute("aria-posinset", at);
    r.set.setAttribute("aria-setsize", of);
  };

  /** What holds the rows of a group: as high as all of them. Without headings there is one, and it is the list's name that is
   *  read out. */
  const group = (name) => {
    const el = make("div");
    el.setAttribute("role", choose ? "listbox" : "list");
    el.setAttribute("aria-label", name || label);
    if (choose) el.setAttribute("aria-multiselectable", true);
    if (name) make("h3", "", el, name).setAttribute("aria-hidden", true);
    return el;
  };

  /** `back`: the page was away, and may have lost its place. */
  return (next, back) => {
    now = next;
    const parts = now.groups?.length ? now.groups : [["", now.count]];
    let at = 0;
    const from = parts.map(([, count]) => (at += count) - count);
    starts = now.groups ? from : [];
    for (const [name, el] of groups) if (!parts.some((p) => p[0] === name)) { el.remove(); groups.delete(name); }
    const homes = parts.map(([name, count], i) => {
      if (!groups.has(name)) groups.set(name, group(name));
      const el = groups.get(name);
      if (all.children[i] !== el) all.insertBefore(el, all.children[i] ?? null);
      el.style.setProperty("--y", heightOf(from[i]));
      el.style.setProperty("--n", count);
      return el;
    });
    all.style.setProperty("--y", heightOf(now.count) - (now.count ? 0 : starts.length * HEAD));

    const seen = new Map(); // a scene written by hand can have an asset twice
    const ids = now.rows.map(([key]) => { const n = seen.get(key) ?? 0; seen.set(key, n + 1); return n ? `${key}\n${n}` : key; });
    const keep = new Set(ids);
    for (const [id, r] of rows) if (!keep.has(id)) { r.el.remove(); rows.delete(id); }
    let g = homes.length - 1, after = null;
    for (let j = ids.length - 1; j >= 0; j--) { // from the last one: each goes before the one after it
      const i = now.from + j;
      while (i < from[g]) { g--; after = null; }
      if (!rows.has(ids[j])) rows.set(ids[j], create(now.rows[j][0]));
      const r = rows.get(ids[j]);
      if (r.el.parentNode !== homes[g] || r.el.nextSibling !== after) homes[g].insertBefore(r.el, after);
      after = r.el;
      fill(r, now.rows[j], i - from[g] + 1, parts[g][1]);
    }

    if (show !== now.show) { top = Math.max(heightOf(now.at) - ROW, 0); way = 0; } // the module wants this row in view: second from the top
    if (show !== now.show || back || dp !== ui.dp) list.scrollTop = top * ui.dp;
    show = now.show;
    dp = ui.dp;
    need(); // the last thing: it can bring a newer list here
  };
}
