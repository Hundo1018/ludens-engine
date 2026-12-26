// 路徑: a curve's control points seen from above, x to the right and z down. editor/curve_page.mojo says what the module gives for
// it and what a press does. The page fits the plot to its size; a finger takes the point nearest to it.
import { controls, titled } from "./controls.mjs";

const AXES = ["x", "y", "z"];
const SPAN = 4, PAD = 0.12; // the plot shows at least so many metres each way, and so much of them beside the points
const FAR = 1e9; // a coordinate beyond it, or none, does not count for the fit: the point is on the plot's edge
const PICK = 28, SLOP = 4; // dp: how near to a point a finger takes it, and how far it moves before the point does
const LEAST = 60; // dp: a plot less high shows nothing
const EDGE = 14; // dp: a point stays that far from the plot's edge, so its circle is whole
const NEAR = [16, 30]; // dp: a point with another one that near has no number

export function mountCurve(root, ui) {
  const { make, button, setText, hide } = ui;
  const { cell, choice, headButton, plusMinus, setNumber } = controls(ui);
  const press = (what) => ui.line(`press curve_${what}`);
  const title = titled(root, ui);
  const add = headButton(root, "", "add", () => press("add")), remove = headButton(root, "red", "delete", () => press("remove"));
  const plot = make("div", "plot", root);
  const seen = make("small", "", plot, "上視");
  const nothing = make("div", "empty", plot, "沒有點");
  plot.insertAdjacentHTML("beforeend", `<svg aria-hidden="true"><path/></svg>`);
  const line = plot.querySelector("path");
  const grid = make("div", "grid", root);
  const cells = AXES.map((axis, i) => {
    const c = cell(grid, () => press(`axis ${i}`));
    c.name.textContent = c.name.className = axis;
    return c;
  });
  const bar = plusMinus(root, (way) => press(way < 0 ? "less" : "more"));
  const step = cell(bar.el, () => press("step"));
  step.b.classList.add("step");
  step.name.textContent = "步距";

  let curve = { points: [], line: [] }, still = false; // the module's; playing: the points stay
  let view = null; // the middle of the plot, in metres, how many dp a metre is, and the plot's size in dp
  let drag = null; // the finger that has a point
  const dots = [];

  const fit = () => {
    const w = plot.clientWidth / ui.dp, h = plot.clientHeight / ui.dp;
    const seen = curve.points.filter((p) => p.every((v) => v !== null && Math.abs(v) <= FAR));
    const [x, z] = [0, 1].map((i) => {
      let low = Infinity, high = -Infinity;
      for (const p of seen) { low = Math.min(low, p[i]); high = Math.max(high, p[i]); }
      return seen.length ? { middle: (low + high) / 2, span: Math.max(high - low, SPAN) * (1 + 2 * PAD) } : { middle: 0, span: SPAN * (1 + 2 * PAD) };
    });
    view = { x: x.middle, z: z.middle, scale: Math.min(w / x.span, h / z.span, Math.max(w - 2 * EDGE, 1) / (x.span / (1 + 2 * PAD)), Math.max(h - 2 * EDGE, 1) / (z.span / (1 + 2 * PAD))), w, h };
  };
  const clamp = (v, most) => Math.min(Math.max(v, EDGE), most - EDGE);
  const at = ([x, z]) => [clamp(((x ?? -Infinity) - view.x) * view.scale + view.w / 2, view.w), clamp(((z ?? -Infinity) - view.z) * view.scale + view.h / 2, view.h)];

  /** For each of `spots`, if another one lies within NEAR of it: only those of its own and the next cells of a grid are looked at. */
  const crowded = (spots) => {
    const grid = new Map(), cellOf = ([x, y]) => [Math.floor(x / NEAR[0]), Math.floor(y / NEAR[1])], key = (i, j) => i * 65536 + j;
    spots.forEach((p, i) => { const k = key(...cellOf(p)), c = grid.get(k); if (c) c.push(i); else grid.set(k, [i]); });
    return spots.map(([x, y], i) => {
      const [cx, cy] = cellOf([x, y]);
      for (let u = cx - 1; u <= cx + 1; u++) for (let v = cy - 1; v <= cy + 1; v++) for (const j of grid.get(key(u, v)) ?? []) {
        if (j !== i && Math.abs(spots[j][0] - x) <= NEAR[0] && Math.abs(spots[j][1] - y) <= NEAR[1]) return true;
      }
      return false;
    });
  };

  /** What the plot shows, in the first of its corners where no point is. */
  const corner = (spots) => {
    const w = 24 * ui.t / ui.dp + 34, h = 16 * ui.t / ui.dp + 34; // the word, and round it the circle of a point with its number
    const taken = (right, low) => spots.some(([x, y]) => (right ? view.w - x : x) < w && (low ? view.h - y : y) < h);
    const at = [[0, 0], [1, 0], [0, 1], [1, 1]].find(([right, low]) => !taken(right, low));
    hide(seen, !at);
    if (at) seen.className = `${at[0] ? "right" : ""} ${at[1] ? "low" : ""}`;
  };

  const draw = () => {
    if (!drag) fit(); // the plot stays as it is under a finger
    const spots = curve.points.map(at), near = crowded(spots);
    while (dots.length > spots.length) dots.pop().b.remove();
    spots.forEach(([x, y], i) => {
      if (!dots[i]) {
        const b = button(plot, "", "", () => press(`pick ${i}`)); // a finger never gets here: `take`
        dots.push({ b, says: make("span", "", b, String(i + 1)), place: "", looks: -1 });
        b.setAttribute("aria-label", `點 ${i + 1}`);
      }
      const d = dots[i], on = i === curve.chosen, place = `${x.toFixed(2)} ${y.toFixed(2)}`;
      if (d.place !== place) { d.b.style.setProperty("--x", x.toFixed(2)); d.b.style.setProperty("--y", y.toFixed(2)); }
      d.place = place;
      const high = y < 12 + 16 * ui.t / ui.dp, bare = !on && near[i], looks = on + 2 * high + 4 * still + 8 * bare;
      if (d.looks === looks) return; // so it is for most points in most frames
      d.looks = looks;
      choice(d.b, on);
      d.b.classList.toggle("high", high); // its number goes below it
      d.b.disabled = still;
      hide(d.says, bare);
    });
    if (!drag) corner(spots);
    plot.querySelector("svg").setAttribute("viewBox", `0 0 ${view.w} ${view.h}`);
    line.setAttribute("d", curve.line.map((p, i) => `${i ? "L" : "M"}${at(p).map((v) => v.toFixed(1)).join(" ")}`).join(""));
  };

  /** Where a finger is on the plot, in dp. */
  const finger = (e) => { const r = plot.getBoundingClientRect(); return [(e.clientX - r.left) / ui.dp, (e.clientY - r.top) / ui.dp]; };
  const leave = () => { if (!drag) return; drag = null; draw(); };
  plot.addEventListener("pointerdown", (e) => { // takes the point nearest to the finger; of some at one place the chosen one, else the last: the one on top
    if (still || drag || e.button !== 0) return;
    const [x, y] = finger(e);
    let least = PICK, i = -1;
    curve.points.forEach((p, j) => { const [x1, y1] = at(p), far = Math.hypot(x1 - x, y1 - y); if (far < least || (far === least && i !== curve.chosen)) { least = far; i = j; } });
    if (i < 0) return;
    drag = { id: e.pointerId, i, from: [x, y], spot: at(curve.points[i]), count: curve.points.length, on: false };
    plot.setPointerCapture(e.pointerId);
    ui.ask(`press curve_pick ${i}`);
  });
  plot.addEventListener("pointermove", (e) => {
    if (e.pointerId !== drag?.id) return;
    const [x, y] = finger(e), dx = x - drag.from[0], dy = y - drag.from[1];
    if (!(drag.on ||= Math.hypot(dx, dy) > SLOP)) return;
    const to = [(clamp(drag.spot[0] + dx, view.w) - view.w / 2) / view.scale + view.x, (clamp(drag.spot[1] + dy, view.h) - view.h / 2) / view.scale + view.z];
    ui.line(`drag ${drag.i} ${to.map((v) => Number(v.toFixed(4))).join(" ")}`);
  });
  for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) plot.addEventListener(type, (e) => { if (e.pointerId === drag?.id) leave(); });

  return (page, playing, back) => {
    ({ curve } = page);
    still = playing;
    const none = !curve.points.length;
    title({ ...page, name: "路徑" }, playing ? "試玩中" : "");
    add.show(page, 1, "新增點");
    remove.show(page, 0, "刪除點");
    add.b.disabled = playing;
    remove.b.disabled = playing || none;
    hide(nothing, !none);
    hide(grid, none);
    hide(bar.el, none);
    cells.forEach(({ b, value }, i) => { choice(b, i === curve.axis); setNumber(value, curve.values[i] ?? ""); });
    setText(bar.name, AXES[curve.axis]);
    bar.name.className = AXES[curve.axis];
    setNumber(bar.value, curve.values[curve.axis] ?? "");
    bar.minus.disabled = bar.plus.disabled = playing;
    setText(step.value, curve.step);
    if (drag && (back || playing || drag.i !== curve.chosen || drag.count !== curve.points.length)) drag = null; // its point went away
    if (!drag) plot.style.visibility = plot.clientHeight < LEAST * ui.dp ? "hidden" : ""; // reading it lays the page out: not in each frame of a drag
    draw();
  };
}
