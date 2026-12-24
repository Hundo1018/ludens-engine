// One asset's page in the 素材 tab: what it looks like from above and from the front, a mesh's two values with one - and +,
// and what its importer says about it.
import { controls } from "./controls.mjs";

const VALUES = [["tris", "碰撞面數", ""], ["angle", "平滑角度", "°"]];
const VIEWS = [["上視", 2], ["前視", 1]]; // each shows x to the right, and this axis upwards
let chosen = 0; // which of the two values - and + change; it stays when another asset is opened

/** The points of a view as one path of dots: a line of no length has round ends. */
function dotted({ size, xyz }, axis) {
  const span = Math.max(size[0], size[axis], 1e-9);
  const to = (v, a) => ((v / 1000 - 0.5) * size[a]) / span + 0.5; // the shorter side is in the middle
  let d = "";
  for (let i = 0; i < xyz.length; i += 3) d += `M${to(xyz[i], 0).toFixed(4)} ${(1 - to(xyz[i + axis], axis)).toFixed(4)}h0`;
  return d;
}

function build(root, ui, path) {
  const { make, button, line, setText } = ui, { icon, withIcon, cell, setNumber, choice, plusMinus } = controls(ui);
  const top = make("div", "head lined", root);
  icon(button(top, "", "", () => line("press asset_back")), "chevleft", "返回");
  const name = make("h2", "", top);
  const remove = icon(button(top, "red", "", () => line(`press asset_remove ${path}`)), "delete", "移除");
  const nothing = make("div", "empty", root, "沒有載入");
  const again = withIcon(root, "act main", "import", "匯入", () => line("press asset_import"));

  const list = ui.makeList(root);
  const views = make("div", "views", list);
  const dots = VIEWS.map(([label]) => {
    const box = make("div", "", views);
    make("small", "", box, label);
    box.insertAdjacentHTML("beforeend", `<svg viewBox="0 0 1 1" role="img" aria-label="${label}"><path/></svg>`);
    return box.querySelector("path");
  });
  const values = make("div", "grid", list);
  const cells = VALUES.map(([, label], i) => {
    const c = cell(values, () => { chosen = i; });
    c.name.textContent = label;
    return c;
  });
  const own = make("div", "own", list);
  const defaults = withIcon(own, "act", "undo", "預設", () => line(`press asset_defaults ${path}`));
  const settings = make("span", "", own);
  const lines = make("div", "lines", list);
  const bar = plusMinus(root, (way) => line(`press asset_${VALUES[chosen][0]}_${way < 0 ? "less" : "more"} ${path}`));

  let made = ""; // the lines and dots on the page, as JSON
  return (a, can) => {
    setText(name, a.name);
    remove.disabled = !a.remove;
    nothing.hidden = again.hidden = a.loaded;
    again.disabled = !can;
    list.hidden = !a.loaded;
    const mesh = !!a.tris;
    bar.el.hidden = !mesh;
    root.classList.toggle("barred", mesh);
    if (!a.loaded) return;
    const view = JSON.stringify([a.lines, a.dots]);
    if (made !== view) {
      made = view;
      lines.replaceChildren();
      for (const text of a.lines) make("div", "", lines, text);
      views.hidden = !a.dots;
      if (a.dots) dots.forEach((el, i) => el.setAttribute("d", dotted(a.dots, VIEWS[i][1])));
    }
    values.hidden = !mesh;
    if (mesh) VALUES.forEach(([key, label, unit], i) => {
      const { value, less, more } = a[key], text = value + unit;
      setNumber(cells[i].value, text);
      choice(cells[i].b, chosen === i);
      if (chosen !== i) return;
      setText(bar.name, label);
      setNumber(bar.value, text);
      bar.minus.disabled = !less;
      bar.plus.disabled = !more;
    });
    own.hidden = a.defaults === null;
    defaults.disabled = !a.defaults;
    setText(settings, a.settings);
  };
}

/** Returns what shows the module's state. */
export function mountAsset(root, ui) {
  let made = 0, fill = null;
  return ({ asset, opens, import: can }) => {
    if (made !== opens) { // from the list, or by an import: it starts at its top. The buttons are new: a finger still on one of the last asset's presses nothing on this one
      made = opens;
      root.replaceChildren();
      fill = build(root, ui, asset.path);
    }
    fill(asset, can);
  };
}
