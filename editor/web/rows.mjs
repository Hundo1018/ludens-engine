// A long list. The browser scrolls it; the page has only the rows around those on screen, and asks the module for others before
// they are needed (`view`, editor/lists.mojo): 10,007 bodies cost the page what 60 do. A row is made for its key and goes with
// it, so a finger on a row that went away presses no other.
const HEAD = 32; // dp: the heading of a group
const ROWS = 60, LEAST = 8; // how many rows the page has, and how many of them at least above and below those in view

/** Fills a row with an icon, words and a note. */
export const textRow = (ui) => (r, [, words, icon, note]) => {
  if (r.icon !== icon) {
    r.b.querySelector("svg")?.remove();
    if (icon) r.b.insertAdjacentHTML("afterbegin", ui.svg(icon));
    r.icon = icon;
  }
  r.words ??= ui.make("span", "", r.b);
  r.note ??= ui.make("small", "", r.b);
  ui.setText(r.words, words);
  ui.setText(r.note, note);
};

/** Gives the second and later of the same name names of their own. */
const unique = () => {
  const seen = new Map();
  return (name) => { const n = seen.get(name) ?? 0; seen.set(name, n + 1); return n ? `${name}\n${n}` : name; };
};

/** Returns the scrolled element, `rows` (key -> what a row is made of), `inView()` and `show(list)`, which shows the module's list. `tab`:
 *  what `view` calls it; `press(key)`: a tap on a row; `fill(row, values)`: puts the module's values in the row's button `row.b`;
 *  `height(size)`: how high a row is, in dp, for its digit in the module's `sizes`; `choose`: rows can be selected, several at a
 *  time; `near`: a row the module wants in view goes there the shortest way, else to the second place from the top. */
export function mountRows(parent, ui, { tab, label, press, fill, height = () => 56, choose = false, near = false }) {
  const { make } = ui;
  const list = ui.makeList(parent);
  list.classList.add("rows");
  const all = make("div", "all", list); // as high as all the rows
  const rows = new Map();
  const groups = new Map(); // heading -> what holds its rows
  let now = null; // the module's list
  let ends = [], heads = new Set(), shape = ""; // where each row ends, in dp, with none open; the rows under a heading; what both were made for
  let open = null, more = 0; // the open row, and how much higher it is for that, in dp
  let show = 0, start; // the last `now.show` and `now.start`
  let top = 0, dp = 0; // how far it is scrolled, in dp, and what a dp was then
  let way = 0; // where it is going: 1 down, -1 up. Most of the rows out of view lie there: a flick can pass 20 rows per frame

  const endOf = (i) => (i < 0 ? 0 : ends[i] + (open && i >= open.row ? more : 0));
  const topOf = (i) => endOf(i - 1) + (heads.has(i) ? HEAD : 0);
  const rowAt = (y) => { // a heading counts as the row under it
    let low = 0, high = now.count - 1;
    while (low < high) { const mid = (low + high) >> 1; if (endOf(mid) > y) high = mid; else low = mid + 1; }
    return low;
  };

  /** The first and the last row in view. */
  const inView = () => { const y = (list.scrollTop - all.offsetTop + list.offsetTop) / ui.dp; return [rowAt(y), rowAt(y + list.clientHeight / ui.dp)]; };

  /** Asks for other rows once a fifth of those above or below the ones in view is used up. */
  const need = () => {
    if (!now.count) return;
    const [first, last] = inView();
    const spare = Math.max(ROWS - 1 - last + first, 2 * LEAST), above = way ? (way > 0 ? LEAST : spare - LEAST) : spare >> 1, below = spare - above;
    const count = Math.min(last - first + 1 + spare, now.count), from = Math.max(Math.min(first - above, now.count - count), 0), end = now.from + now.rows.length;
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
    if (choose) b.setAttribute("role", "option");
    el.setAttribute("role", choose ? "none" : "listitem");
    return { el, b, set: choose ? b : el, last: "", place: "" };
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

  /** `next.start`: another one than last time begins at the top. `back`: the page was away, and may have lost its place.
   *  `opened`: `{ key, row, el }`, the row that has `el` under its button. It stays on the page when it is out of view: a field
   *  in it may be typed in. */
  const showList = (next, back, opened = null) => {
    now = next;
    const parts = now.groups?.length ? now.groups : [["", now.count]];
    let n = 0;
    const first = parts.map(([, count]) => (n += count) - count); // of each group
    const like = JSON.stringify([now.count, now.sizes, now.groups, ui.t / ui.dp]);
    const was = opened && opened.key !== open?.key && opened.row < ends.length ? topOf(opened.row) : null; // where the row to open was
    if (like !== shape) {
      shape = like;
      heads = new Set(now.groups?.length ? first : []);
      let y = 0;
      ends = Array.from({ length: now.count }, (_, i) => (y += (heads.has(i) ? HEAD : 0) + height(now.sizes?.[i])));
      all.classList.toggle("even", !now.sizes); // the same height: the lines between them are there before they are
      all.style.setProperty("--row", height());
    }

    const heading = unique(), keep = new Set(), homes = parts.map(([name], i) => {
      const id = heading(name);
      keep.add(id);
      if (!groups.has(id)) groups.set(id, group(name));
      const el = groups.get(id);
      if (all.children[i] !== el) all.insertBefore(el, all.children[i] ?? null);
      return el;
    });
    for (const [id, el] of groups) if (!keep.has(id)) { el.remove(); groups.delete(id); }

    const key = unique(); // a scene written by hand can have an asset twice
    const shown = now.rows.map((row, j) => ({ i: now.from + j, id: key(row[0]), row }));
    if (opened && !shown.some(({ i }) => i === opened.row)) {
      const at = shown.findIndex(({ i }) => i > opened.row);
      shown.splice(at < 0 ? shown.length : at, 0, { i: opened.row, id: opened.key, row: opened.values });
    }
    const ids = new Set(shown.map(({ id }) => id));
    for (const [id, r] of rows) if (!ids.has(id)) { r.el.remove(); rows.delete(id); }
    let g = homes.length - 1, after = null;
    for (const one of shown.reverse()) { // from the last one: each goes before the one after it
      while (one.i < first[g]) { g--; after = null; }
      if (!rows.has(one.id)) rows.set(one.id, create(one.row[0]));
      const r = rows.get(one.id), at = one.i - first[g] + 1, text = JSON.stringify([one.row, at, parts[g][1]]);
      if (r.el.parentNode !== homes[g] || r.el.nextSibling !== after) homes[g].insertBefore(r.el, after);
      after = r.el;
      one.r = r;
      if (r.last === text) continue;
      r.last = text;
      r.set.setAttribute("aria-posinset", at);
      r.set.setAttribute("aria-setsize", parts[g][1]);
      fill(r, one.row);
    }

    const row = opened && rows.get(opened.key), opens = opened?.key !== open?.key;
    if (open && open.el !== opened?.el) open.el.remove();
    if (row && opened.el.parentNode !== row.el) row.el.append(opened.el);
    open = opened;
    more = open ? open.el.offsetHeight / ui.dp : 0;
    const put = (el, y, h) => { el.style.setProperty("--y", y); el.style.setProperty("--h", h); };
    for (const { i, r } of shown) {
      const y = topOf(i), h = ends[i] - (i ? ends[i - 1] : 0) - (heads.has(i) ? HEAD : 0), place = `${y} ${h}`;
      if (r.place !== place) put(r.el, y, h);
      r.place = place;
    }
    homes.forEach((el, i) => { const y = topOf(first[i]); put(el, y, endOf(first[i] + parts[i][1] - 1) - y); el.style.setProperty("--g", y); });
    all.style.setProperty("--y", endOf(now.count - 1));

    const wants = show !== now.show, begins = start !== now.start;
    if (begins) top = 0;
    else if (wants && !near) top = Math.max(topOf(now.at) - height(), 0);
    else if (was !== null) top += topOf(open.row) - was; // it opens where it was: the one open before may have closed above it
    if (begins || wants) way = 0;
    if (begins || wants || was !== null || back || dp !== ui.dp) list.scrollTop = top * ui.dp;
    show = now.show;
    start = now.start;
    dp = ui.dp;
    if (near && wants) shown.find(({ i }) => i === now.at)?.r.el.scrollIntoView({ block: "nearest" });
    if (row && opens) row.el.scrollIntoView({ block: "nearest" });
    top = list.scrollTop / ui.dp;
    need(); // the last thing: it can bring a newer list here
  };
  return { list, rows, show: showList, inView };
}
