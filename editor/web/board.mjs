// A state machine as a picture: its states, four to a row (fewer where a name would have no room for four letters), and an arrow for every transition.
const COLUMNS = 4, SIDE = 10, TOP = 8, BESIDE = 26, BELOW = 18; // dp: around the states, between two of a row, and under a row, where the arrows back run
const HEAD = 6; // dp: how long the two strokes of an arrow's head are

/** Returns the element, `show(board)` for the module's (editor/sheet_page.mojo) and `mark(state, link)` for the state the machine
 *  is in and the transition it just took, -1 without, and `top()`, where the chosen state is on the screen. `press(id)`: a tap on a state. */
export function mountBoard(ui, press) {
  const { make, setText } = ui;
  const el = make("div", "board");
  el.innerHTML = `<svg aria-hidden="true" preserveAspectRatio="none"><path/><path class="from"/><path class="went"/></svg>`;
  const [others, from, went] = el.querySelectorAll("path");
  const cards = new Map(); // a state's number -> what it is made of
  let states = [], links = [], marks = "";
  let w = 0, h = 0, columns = COLUMNS; // a state's size, in dp, and how many are in a row

  const middle = (i) => [SIDE + w / 2 + (i % columns) * (w + BESIDE), TOP + h / 2 + Math.floor(i / columns) * (h + BELOW)];
  const head = (x, y, dx, dy) => `M${x - HEAD * (dx + dy)} ${y - HEAD * (dy - dx)}L${x} ${y}L${x - HEAD * (dx - dy)} ${y - HEAD * (dy + dx)}`;
  /** From one state's middle to the other's, under both, with the head where it reaches the second. `back`: the opposite arrow is
   *  there too, so this one leaves and arrives at their lower edges. */
  const arrow = ([a, b, back]) => {
    if (a < 0 || b < 0 || a === b) return "";
    const [x0, y0] = middle(a), [x1, y1] = middle(b), dx = x1 - x0, dy = y1 - y0;
    if (back) {
      const aside = dx > 0 ? 14 : -14, x = x1 - aside, y = y1 + h / 2;
      return `M${x0 + aside} ${y0 + h / 2}V${Math.max(y0, y1) + h / 2 + 7}H${x}V${y}` + head(x, y, 0, -1);
    }
    const t = 1 - 1 / Math.max(Math.abs(dx) / (w / 2), Math.abs(dy) / (h / 2)), n = Math.hypot(dx, dy);
    return `M${x0} ${y0}L${x1} ${y1}` + head(x0 + dx * t, y0 + dy * t, dx / n, dy / n);
  };

  const mark = (state, link) => {
    if (marks === `${state} ${link}`) return;
    marks = `${state} ${link}`;
    states.forEach(([id], i) => {
      const card = cards.get(id);
      card.b.classList.toggle("now", i === state);
      setText(card.note, i === state ? "現在" : i ? "" : "起始");
    });
    went.setAttribute("d", link < 0 ? "" : arrow(links[link]));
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
    el.firstChild.setAttribute("viewBox", `0 0 ${wide} ${el.clientHeight / ui.dp}`);
    others.setAttribute("d", links.filter(([a]) => a !== board.chosen).map(arrow).join(""));
    from.setAttribute("d", links.filter(([a]) => a === board.chosen).map(arrow).join(""));
    marks = "";
    mark(-1, -1);
  };
  return { el, show, mark, top: () => el.querySelector(".on").getBoundingClientRect().top };
}
