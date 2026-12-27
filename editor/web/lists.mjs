// The editor's 物件 and 素材 tabs: the list of the bodies and their groups with a search, the list of the assets with 匯入.
import { controls } from "./controls.mjs";
import { mountRows, textRow } from "./rows.mjs";

/** 物件. Returns what shows the module's state, as the other pages do. */
export function mountEntities(root, ui) {
  const top = ui.make("div", "search", root);
  top.innerHTML = ui.svg("search");
  const field = controls(ui).searchField(top, "搜尋", (text) => ui.ask(`search ${text}`));
  const nothing = ui.make("div", "empty", root, "沒有結果");
  const text = textRow(ui), fill = (r, row) => { // a sixth value: 1 a body in the group above, 2 a group, 3 one that is folded
    const [key, name, , , on, place] = row, group = place > 1;
    text(r, row);
    r.el.classList.toggle("member", place === 1);
    if (group && !r.fold) {
      r.el.classList.add("group");
      r.fold = ui.button(r.el, "", "", () => ui.line(`press fold ${key.slice(1)}`));
      r.el.prepend(r.fold);
    }
    if (group && r.folds !== place) {
      r.fold.innerHTML = ui.svg(place === 2 ? "chevdown" : "chevright");
      r.fold.setAttribute("aria-expanded", place === 2);
      r.folds = place;
    }
    r.fold?.setAttribute("aria-label", name);
    for (const b of [r.b, r.fold]) b?.classList.toggle("on", !!on);
    r.b.setAttribute("aria-selected", !!on);
  };
  const press = (key) => ui.line(key[0] === "g" ? `press group ${key.slice(1)}` : `press entity ${key}`);
  const rows = mountRows(root, ui, { tab: "entities", label: "物件", press, fill, choose: true });
  return ({ query, list }, playing, back) => {
    field.show(query);
    nothing.hidden = list.count > 0;
    rows.show(list, back);
  };
}

/** 素材. */
export function mountAssets(root, ui) {
  const { withIcon, setNumber } = controls(ui);
  const top = ui.make("div", "head", root);
  const add = withIcon(top, "act", "import", "匯入", () => ui.line("press asset_import"));
  const said = ui.make("b", "", ui.make("div", "said", top));
  const nothing = ui.make("div", "empty", root, "沒有素材");
  const text = textRow(ui), fill = (r, row) => { text(r, row); r.b.classList.toggle("bad", !!row[4]); };
  const rows = mountRows(root, ui, { tab: "assets", label: "素材", press: (key) => ui.line(`press asset ${key}`), fill });
  return ({ list, failed, import: can }, playing, back) => {
    add.disabled = !can;
    add.classList.toggle("main", !list.count); // the one thing to do on an empty page
    top.classList.toggle("lined", !!list.count);
    setNumber(said, list.count ? `${list.count} 個素材${failed ? `，失敗 ${failed}` : ""}` : "");
    said.classList.toggle("warn", failed > 0);
    nothing.hidden = list.count > 0;
    rows.show(list, back);
  };
}
