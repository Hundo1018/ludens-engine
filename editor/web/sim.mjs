// 模擬掉落, reached from a cell of a data table: how many kills the entry takes to drop, and one of the runs drop by drop.
// table.mjs shows them; editor/drop_page.mojo says what the module gives for them.
import { controls } from "./controls.mjs";
import { mountRows } from "./rows.mjs";

/** The numbers. */
export function mountSim(root, ui, press) {
  const { make, button, setText, hide, svg } = ui;
  const { withIcon, choice } = controls(ui);
  const el = ui.makeList(root);
  el.classList.add("sim");
  const says = make("b", "says", el);
  says.setAttribute("role", "status");
  const top = make("div", "runs", el), track = make("div", "track", top);
  track.setAttribute("role", "group");
  track.setAttribute("aria-label", "模擬次數");
  const counts = [[1000, "1000 次"], [10000, "1 萬次"], [100000, "10 萬次"]].map(([n, name]) => [n, button(track, "", name, () => press(`runs ${n}`))]);
  const run = withIcon(top, "act main", "dice", "執行", () => press("run"));
  const busy = make("div", "busy", el);

  const got = make("div", "got", el), left = make("div", "", got);
  left.setAttribute("aria-live", "polite"); // the result, when a run ends
  const worst = button(left, "worst", "", () => press("worst"));
  make("small", "", worst, "99 %");
  const p99 = make("b", "", worst);
  worst.insertAdjacentHTML("beforeend", svg("chevright"));
  const numbers = make("dl", "", left), [p50, p90, mean] = ["中位數", "90 %", "平均"].map((name) => {
    const line = make("div", "", numbers);
    make("dt", "", line, name);
    return make("dd", "", line);
  });
  const never = make("div", "never", left);
  const plot = make("div", "plot", got), title = make("small", "", plot, "掉落所需次數"), bars = make("div", "bars", plot), axis = make("div", "axis", plot);
  plot.setAttribute("role", "img");
  title.setAttribute("aria-hidden", true);
  make("span", "", axis, "0");
  const span = make("span", "", axis);

  let waits = false; // 執行 had the focus when it went off
  return { el, show: (sim, back) => {
    setText(says, sim.says);
    for (const [n, b] of counts) choice(b, n === sim.runs);
    waits ||= !sim.can && document.activeElement === run;
    run.disabled = !sim.can;
    if (waits && sim.can) { if (document.activeElement === document.body) run.focus(); waits = false; }
    hide(busy, !sim.busy);
    if (sim.busy) setText(busy, `模擬中 ${sim.busy.join(" / ")}`);
    const g = sim.got;
    hide(got, !g);
    if (back) el.scrollTop = 0;
    if (!g) return;
    setText(p99, g.p99);
    worst.disabled = !g.worst;
    setText(p50, g.p50);
    setText(p90, g.p90);
    setText(mean, g.mean);
    hide(never, !g.capped);
    setText(never, `未掉落 ${g.capped}`);
    setText(span, String(g.span));
    const most = Math.max(...g.bars);
    g.bars.forEach((n, i) => (bars.children[i] ?? make("i", "", bars)).style.setProperty("--n", n / most));
    plot.setAttribute("aria-label", `掉落所需次數：中位數 ${g.p50}，90 % ${g.p90}，99 % ${g.p99}，平均 ${g.mean}${g.capped ? `，未掉落 ${g.capped}` : ""}`);
  } };
}

/** One run: four drops in a row, each with its number; two, or one, when the text is large, or the numbers or the names are long. */
export function mountDrops(root, ui) {
  let count = 0, columns = 4;
  const fits = (n, wide, widest) => (wide - 24 - 6 * (n - 1)) / n - 4 > ((String(count).length * 0.62 * 12 + widest * 13 + 2) * ui.t) / ui.dp; // panel.css: the paddings of .drops, its two sizes of text
  const height = () => (4 / columns) * Math.max(40, (28 * ui.t) / ui.dp);
  const rows = mountRows(root, ui, { tab: "drops", label: "掉落", height, press: () => {}, fill: (r, [first, ...drops]) => {
    r.b.classList.add("drops"); // text only: a press does nothing
    r.b.tabIndex = -1;
    r.b.setAttribute("role", "group");
    r.b.setAttribute("aria-label", drops.map(([name, got], i) => `${Number(first) + i} ${name}${got ? " 掉落" : ""}`).join("，"));
    r.b.style.setProperty("--columns", columns);
    r.cells ??= Array.from({ length: 4 }, () => {
      const el = ui.make("span", "", r.b);
      return { el, at: ui.make("small", "", el), name: ui.make("b", "", el) };
    });
    r.cells.forEach(({ el, at, name }, i) => {
      const drop = drops[i];
      el.classList.toggle("got", !!drop?.[1]);
      ui.setText(at, drop ? String(Number(first) + i) : "");
      ui.setText(name, drop?.[0] ?? "");
    });
  } });
  return { el: rows.list, show: (list, wide, back) => { count = list.count; columns = [4, 2].find((n) => fits(n, wide, list.widest)) ?? 1; rows.show({ ...list, from: Math.min(list.from ?? 0, list.count) }, back); } };
}
