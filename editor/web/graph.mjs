// 節點圖: a graph as cards with wires, and the pages for one node. editor/graph_page.mojo says what the module gives for them and
// what a press does.
import { controls, titled } from "./controls.mjs";
import { mountRows, textRow } from "./rows.mjs";

const NEEDED = 1, NOT_FED = 2; // of an input
const UNSET = 0, NUMBER = 1, TEXT = 2; // what a parameter is: graph_page.mojo's PARAM_*

/** The nodes, each right of what feeds it, and a wire from its right edge to every input that it feeds. */
const mountCards = (parent, ui, press) => {
  const { make, setText } = ui, { choice } = controls(ui);
  const el = make("div", "board cards", parent);
  el.innerHTML = `<svg aria-hidden="true"><path/></svg>`;
  const [svg] = el.children, wires = svg.firstChild, cards = new Map(); // a node's id -> what it is made of
  let like = "", board = null; // what the wires were drawn for, and where the board was

  const fill = (card, [, kind, value, column, row, inputs, loose], feeds) => {
    const { b } = card, now = JSON.stringify([kind, value, column, row, inputs, loose, feeds]);
    if (card.like === now) return;
    card.like = now;
    b.style.gridArea = `${row + 1} / ${column + 1}`;
    setText(card.name, kind);
    card.name.style.setProperty("--w", ui.width(kind).toFixed(2));
    setText(card.value, value);
    b.classList.toggle("plain", !inputs.length);
    card.ins.replaceChildren(...inputs.map(([name, is]) => {
      const one = make("span", ["", "needed", "free"][is], null, name);
      make("i", "port", one);
      return one;
    }));
    card.out.className = `port out${loose ? " free" : ""}`;
    ui.hide(card.out, !loose && !feeds); // a node without an output
    const lacks = inputs.filter(([, is]) => is).map(([name, is]) => `${name}沒接${is === NEEDED ? "（必接）" : ""}`);
    b.setAttribute("aria-label", [kind, value, ...lacks].filter(Boolean).join("，"));
  };

  /** The wires as paths. One that would pass under a card, or that goes back, runs along the space between two rows, each at a
   *  height of its own; and how many the fullest of those spaces holds. */
  const draw = (nodes, links) => {
    const boxes = nodes.map(([id]) => cards.get(id).b.getBoundingClientRect()); // offsetLeft and the like are whole px
    const spaces = [...new Set([-2 * ui.dp, ...boxes.map((r) => r.bottom - board.top)])], tracks = new Map(); // where a space begins -> its wires
    const all = links.map(([a, b, input]) => {
      const port = cards.get(nodes[b][0]).ins.children[input];
      if (!port) return null;
      const f = boxes[a], t = boxes[b], p = port.getBoundingClientRect(), first = nodes[a][3], last = nodes[b][3];
      const one = { x0: f.right - board.left, y0: f.top + f.height / 2 - board.top, x1: t.left - board.left, y1: p.top + p.height / 2 - board.top, back: last <= first };
      if (!one.back && !nodes.some(([, , , column], i) => column > first && column < last && boxes[i].bottom - board.top > Math.min(one.y0, one.y1) && boxes[i].top - board.top < Math.max(one.y0, one.y1))) return one;
      const far = (y) => Math.abs(one.y0 - y) + Math.abs(one.y1 - y);
      one.space = spaces.reduce((best, y) => (far(y) < far(best) ? y : best));
      if (!tracks.has(one.space)) tracks.set(one.space, []);
      tracks.get(one.space).push(one);
      return one;
    });
    const gap = parseFloat(getComputedStyle(el).rowGap);
    for (const [y, those] of tracks) those.forEach((one, i) => { one.track = i; one.y = y + gap * (i + 1) / (those.length + 1); });
    const paths = all.map((one) => {
      if (!one) return "";
      const { x0, y0, x1, y1, y, back, track } = one;
      if (y === undefined) { const aside = Math.max(Math.abs(x1 - x0) / 2, 11 * ui.dp); return `M${x0} ${y0}C${x0 + aside} ${y0} ${x1 - aside} ${y1} ${x1} ${y1}`; }
      const turn = (back ? 11 + 3 * (track % 3) : 22) * ui.dp, [from, to] = back ? [x0, x1] : [x0 + turn, x1 - turn];
      return `M${x0} ${y0}C${x0 + turn} ${y0} ${x0 + (back ? turn : 0)} ${y} ${from} ${y}H${to}C${x1 + (back ? -turn : 0)} ${y} ${x1 - turn} ${y1} ${x1} ${y1}`;
    });
    return [paths.join(""), Math.max(0, ...[...tracks.values()].map((those) => those.length))];
  };

  return { el, show: ({ nodes, links, chosen }) => {
    const keep = new Set(nodes.map(([id]) => id));
    for (const [id, { b }] of cards) if (!keep.has(id)) { b.remove(); cards.delete(id); }
    const feeding = new Set(links.map(([a]) => a));
    nodes.forEach((node, i) => {
      const [id] = node;
      if (!cards.has(id)) {
        const b = ui.button(el, "", "", () => press(`node ${id}`));
        cards.set(id, { b, name: make("b", "", b), ins: make("span", "ins", b), value: make("small", "", b), out: make("i", "", b) });
      }
      const card = cards.get(id);
      if (el.children[i + 1] !== card.b) el.insertBefore(card.b, el.children[i + 1] ?? null); // a node that came back: the order is also that of a screen reader
      fill(card, node, feeding.has(i));
      choice(card.b, id === chosen);
    });
    const now = JSON.stringify([nodes, links, ui.dp, ui.t, el.clientWidth]);
    if (like === now) return;
    like = now;
    board = el.getBoundingClientRect();
    let [paths, most] = draw(nodes, links);
    const gap = Math.min(Math.max(12, 5 * (most + 1)), 40); // dp between two rows
    if (el.style.getPropertyValue("--below") !== String(gap)) {
      el.style.setProperty("--below", gap);
      board = el.getBoundingClientRect();
      [paths] = draw(nodes, links);
    }
    svg.setAttribute("viewBox", `0 0 ${board.width} ${board.height}`); // after the cards: the board is as high as they are
    wires.setAttribute("d", paths);
  } };
};

export function mountGraph(root, ui) {
  const { make, button, setText, hide } = ui;
  const { cell, choice, headButton, plusMinus, setNumber, textField, withIcon } = controls(ui);
  const press = (what) => ui.line(`press graph_${what}`);
  const title = titled(root, ui);
  const type = headButton(root, "", "type", () => press("types")), problems = headButton(root, "warned", "warn", () => press("problems"));
  const remove = headButton(root, "red", "delete", () => press(`remove ${graph.id}`));
  let graph = {}, seen = ""; // the module's; which view, of what, is up

  const list = ui.makeList(root);
  const first = withIcon(list, "act main", "type", "選擇類型", () => press("types"));
  const nothing = make("div", "empty", list, "沒有節點");
  const board = mountCards(list, ui, press);

  const node = ui.makeList(root); // its inputs, then its parameters
  node.classList.add("values");
  let parts = new Map(); // "in a", "param weight" -> its cell
  const bar = plusMinus(root, (way) => press(`${way < 0 ? "less" : "more"} ${graph.id}`));

  const makePart = (what, key, label, text) => {
    const { id } = graph;
    if (text) {
      const b = make("div", "cell", node);
      make("small", "", b, label);
      return { b, field: textField(b, label, (now) => ui.ask(`press graph_text ${id} ${key} ${now.replace(/\s/g, "_")}`)) };
    }
    const c = cell(node, () => press(`${what} ${id} ${key}`));
    c.name.textContent = label;
    return c;
  };
  const showNode = (playing) => {
    const was = parts, all = [...graph.inputs.map(([key, label, value]) => ["in", key, label, value]), ...graph.params.map(([key, label, value, is]) => ["param", key, label, value, is])];
    parts = new Map();
    for (const [what, key, label, value, is] of all) {
      const text = is === TEXT, id = `${graph.id} ${what} ${key} ${text}`;
      const part = was.get(id) ?? makePart(what, key, label, text);
      was.delete(id);
      parts.set(id, part);
      if (text) {
        part.field.show(value === null ? "" : value, value ?? "未設");
        part.field.el.disabled = playing;
        continue;
      }
      setText(part.value, value ?? "未設");
      const chosen = is === NUMBER && key === graph.chosen;
      if (is === NUMBER) choice(part.b, chosen);
      part.b.disabled = playing && is !== NUMBER;
      if (chosen) {
        setText(bar.name, label);
        setNumber(bar.value, value);
      }
    }
    for (const { b, field } of was.values()) { field?.el.blur(); b.remove(); }
    hide(bar.el, !graph.chosen);
    bar.minus.disabled = bar.plus.disabled = playing;
  };

  let still = false;
  const rows = mountRows(root, ui, { tab: "graph", label: "節點圖", height: () => Math.max(56, 32 * ui.t / ui.dp),
    fill: (r, values) => { textRow(ui)(r, values); r.b.disabled = still; },
    press: (key) => press(graph.view === "source" ? `from ${graph.id} ${key}` : `${graph.view === "kind" ? "kind" : "type"} ${key}`) });

  return (page, playing, back) => {
    ({ graph } = page);
    const { view } = graph, now = `${view} ${graph.id ?? ""}`, other = now !== seen;
    if (other) ui.release(root); // a finger presses only on the page it went down on
    seen = now;
    title({ ...page, name: graph.name }, playing ? "試玩中" : "");
    const all = view === "list", typed = graph.type !== null;
    hide(type.b, !all || !typed);
    hide(problems.b, !all || !graph.problems);
    hide(remove.b, view !== "node");
    if (all && typed) type.show(page, 0, graph.type);
    if (all && graph.problems) problems.show(page, 1, `問題 ${graph.problems}`);
    if (view === "node") remove.show(page, 0, "刪除");
    type.b.disabled = problems.b.disabled = remove.b.disabled = first.disabled = playing;
    hide(list, !all);
    hide(node, view !== "node");
    hide(rows.list, all || view === "node");
    if (view !== "node") { hide(bar.el, true); for (const { field } of parts.values()) field?.el.blur(); }
    if (all) {
      hide(first, typed);
      hide(nothing, !typed || graph.nodes.length > 0);
      hide(board.el, !graph.nodes.length);
      board.show(graph);
      if (back) list.scrollTop = 0;
    } else if (view === "node") {
      showNode(playing);
      if (other) node.scrollTop = 0;
    } else {
      still = playing;
      const icon = view === "source" ? "link" : "graph";
      rows.show({ count: graph.rows.length, from: 0, rows: graph.rows.map(([key, words]) => [key, words, icon, playing ? " " : ""]), show: 0, start: now }, back || other);
    }
  };
}
