// The editor's 物件 and 素材 tabs: the list of the bodies with a search, the list of the assets with 匯入.
import { controls } from "./controls.mjs";
import { mountRows, textRow } from "./rows.mjs";

/** 物件. Returns what shows the module's state, as the other pages do. */
export function mountEntities(root, ui) {
  const top = ui.make("div", "search", root);
  top.innerHTML = ui.svg("search");
  const field = controls(ui).searchField(top, "搜尋", (text) => ui.ask(`search ${text}`));
  const nothing = ui.make("div", "empty", root, "沒有結果");
  const text = textRow(ui), fill = (r, row) => {
    text(r, row);
    r.b.classList.toggle("on", !!row[4]);
    r.b.setAttribute("aria-selected", !!row[4]);
  };
  const rows = mountRows(root, ui, { tab: "entities", label: "物件", press: (key) => ui.line(`press entity ${key}`), fill, choose: true });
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
