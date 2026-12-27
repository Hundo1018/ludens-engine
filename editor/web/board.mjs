// A state machine as a picture: its states, four to a row (fewer where a name would have no room for four letters), and an arrow for every transition.
const COLUMNS = 4, SIDE = 10, TOP = 8, BESIDE = 26, BELOW = [18, 40]; // dp: around the states, between two of a row, and under a row, where arrows run: the more run under that row, the higher
const LANE = 6; // dp: how far from the cards arrows run
const HEAD = 6; // dp: how long the two strokes of an arrow's head are

/** Returns the element, `show(board)` for the module's (editor/sheet_page.mojo) and `mark(state, link)` for the state the machine
 *  is in and the transition it just took, -1 without, and `top()`, where the chosen state is on the screen. `press(id)`: a tap on a state. */
export function mountBoard(ui, press) {
  const { make, setText } = ui;
  const el = make("div", "board");
  el.innerHTML = `<svg aria-hidden="true" preserveAspectRatio="none"><path/><path class="from"/><path class="went"/></svg>`;
  const [others, from, went] = el.querySelectorAll("path");
  const cards = new Map(); // a state's number -> what it is made of
  let states = [], links = [], arrows = [], marks = "";
  let w = 0, h = 0, tops = [], columns = COLUMNS; // a state's size, in dp, where each row begins, and how many states are in one

  const middle = (i) => [SIDE + w / 2 + (i % columns) * (w + BESIDE), tops[Math.floor(i / columns)] + h / 2];
  const head = (x, y, dx, dy) => `M${x - HEAD * (dx + dy)} ${y - HEAD * (dy - dx)}L${x} ${y}L${x - HEAD * (dx - dy)} ${y - HEAD * (dy + dx)}`;
  /** The arrow of every transition, with the head where it reaches the second state. Neighbours: from middle to middle, under both
   *  cards. Others, and one whose opposite is there too (`back`): along the spaces between the cards, so it passes under no third
   *  one; what begins or ends at one side of a card, or runs in one space, is spread over it. */
  const draw = () => {
    const place = (i) => [i % columns, Math.floor(i / columns)], sides = new Map(), spaces = new Map(); // -> the arrows there
    const put = (map, key, one) => { if (!map.has(key)) map.set(key, []); map.get(key).push(one); };
    const ways = links.map(([a, b, back]) => {
      if (a < 0 || b < 0 || a === b) return null;
      const [c0, r0] = place(a), [c1, r1] = place(b);
      if (!back && Math.abs(c1 - c0) + Math.abs(r1 - r0) === 1) {
        if (c0 === c1) put(sides, `${c0} ${Math.min(r0, r1)}`, { to: c0, middle: true });
        return { a, b };
      }
      const way = { a, b, r0, r1, from: { to: c1 }, end: { to: c0 }, leave: { row: r1 < r0 ? r0 - 1 : r0 }, reach: { row: r1 > r0 ? r1 - 1 : r1 } };
      put(sides, `${c0} ${way.leave.row}`, way.from); // with those of the card on the other side of the space: no two run up one line
      put(sides, `${c1} ${way.reach.row}`, way.end);
      put(spaces, way.leave.row, way.leave);
      if (way.reach.row === way.leave.row) way.reach = way.leave; else put(spaces, way.reach.row, way.reach);
      return way;
    });
    for (const all of sides.values()) {
      const straight = all.some((end) => end.middle), ends = all.filter((end) => !end.middle).sort((p, q) => p.to - q.to), n = ends.length + (straight && ends.length % 2 ? 1 : 0); // an even number leaves the middle free
      ends.forEach((end, i) => { end.x = (w - 2 * HEAD - 8) * ((i + 1) / (n + 1) - 0.5); });
    }
    const rows = Math.ceil(states.length / columns), under = [];
    tops = [TOP];
    for (let r = 0; r < rows; r++) {
      const n = spaces.get(r)?.length ?? 0;
      under[r] = n || r < rows - 1 ? Math.min(Math.max(BELOW[0], 2 * LANE + 3 * n), BELOW[1]) : TOP;
      tops[r + 1] = tops[r] + h + under[r];
    }
    el.style.gridTemplateRows = under.map((dp) => `calc(${h + dp} * var(--dp))`).join(" "); // a state is as high as panel.css has it, at the top of its row
    for (const [r, all] of spaces) all.forEach((one, i) => { one.y = tops[r] + h + LANE + (under[r] - 2 * LANE) * (all.length > 1 ? i / (all.length - 1) : 0.5); });
    const aside = new Map(); // -> how many run in that space between two columns
    return ways.map((way) => {
      if (!way) return "";
      const [x0, y0] = middle(way.a), [x1, y1] = middle(way.b);
      if (!way.from) {
        const dx = x1 - x0, dy = y1 - y0, t = 1 - 1 / Math.max(Math.abs(dx) / (w / 2), Math.abs(dy) / (h / 2)), far = Math.hypot(dx, dy);
        return `M${x0} ${y0}L${x1} ${y1}` + head(x0 + dx * t, y0 + dy * t, dx / far, dy / far);
      }
      const { r0, r1, leave, reach } = way, to = x1 + way.end.x, y = y1 + (r1 > r0 ? -h / 2 : h / 2), [c1] = place(way.b);
      let d = `M${x0 + way.from.x} ${y0 + (r1 < r0 ? -h / 2 : h / 2)}V${leave.y}`;
      if (leave !== reach && columns > 1) { // between two columns
        const column = Math.min(c1 + 1, columns - 1), n = aside.get(column) ?? 0;
        aside.set(column, n + 1);
        d += `H${SIDE + column * (w + BESIDE) - BESIDE + 4 + ((n * 7) % 18)}V${reach.y}`; // 4, 11, 18, 7, 14, 21 ..: none beside the one before
      }
      return d + `H${to}V${y}` + head(to, y, 0, r1 > r0 ? 1 : -1);
    });
  };

  const mark = (state, link) => {
    if (marks === `${state} ${link}`) return;
    marks = `${state} ${link}`;
    states.forEach(([id], i) => {
      const card = cards.get(id);
      card.b.classList.toggle("now", i === state);
      setText(card.note, i === state ? "現在" : i ? "" : "起始");
    });
    went.setAttribute("d", link < 0 ? "" : arrows[link]);
  };

  const show = (board, playing) => {
    ({ states, links } = board);
    const keep = new Set(states.map(([id]) => id));
    for (const [id, card] of cards) if (!keep.has(id)) { card.b.remove(); cards.delete(id); }
    states.forEach(([id, name], i) => {
      if (!cards.has(id)) {
        const b = ui.button(el, "", "", () => press(id));
        cards.set(id, { b, name: make("b", "", b), note: make("small", "", b) });
      }
      const card = cards.get(id);
      if (el.children[i + 1] !== card.b) el.insertBefore(card.b, el.children[i + 1] ?? null);
      setText(card.name, name);
      card.b.disabled = playing;
      card.b.classList.toggle("on", i === board.chosen);
      card.b.setAttribute("aria-expanded", i === board.chosen);
    });
    const wide = el.clientWidth / ui.dp;
    const least = 60 * ui.t / ui.dp + 24; // four letters and what is beside them
    columns = Math.min(COLUMNS, Math.max(1, Math.floor((wide - 2 * SIDE + BESIDE) / (least + BESIDE))));
    el.style.setProperty("--columns", columns);
    w = (wide - 2 * SIDE - (columns - 1) * BESIDE) / columns;
    h = Math.max(56, 40 * ui.t / ui.dp); // as panel.css has it
    arrows = draw();
    el.firstChild.setAttribute("viewBox", `0 0 ${wide} ${el.clientHeight / ui.dp}`);
    others.setAttribute("d", arrows.filter((_, n) => links[n][0] !== board.chosen).join(""));
    from.setAttribute("d", arrows.filter((_, n) => links[n][0] === board.chosen).join(""));
    marks = "";
    mark(-1, -1);
  };
  return { el, show, mark, top: () => el.querySelector(".on").getBoundingClientRect().top };
}
