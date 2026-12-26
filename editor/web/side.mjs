// 顯示與鎖定, 問題, 合併, 效能 and 說明. editor/side_pages.mojo says what the module gives for them (效能: EditorMode._heat_json); a press names the kind of body, the
// problem, the conflict or the group of bodies it is for.
import { controls } from "./controls.mjs";
import { mountRows } from "./rows.mjs";

const words = (key) => key.split("\n")[0]; // rows.mjs gives the second row of the same words a key of its own
const height = (ui) => () => Math.max(56, (56 * ui.t) / ui.dp); // a row with three lines of text in it

/** The page's name on the panel's top row; what it returns puts it there. */
const titled = (root, ui) => {
  const el = ui.make("div", "title", root), name = ui.make("h2", "", el);
  return ({ rect: [x0, y0], title: [x, y, w, h], name: says }) => {
    ui.place(el, [x - x0, y - y0, w, h]);
    ui.setText(name, says);
  };
};

/** 顯示與鎖定: each kind of body with a lock and an eye. Neither on: it is seen and can be selected. */
export function mountFilter(root, ui) {
  const { icon } = controls(ui), title = titled(root, ui);
  const list = ui.makeList(root), rows = new Map();
  const create = (id, name) => {
    const el = ui.make("div", "kind", list), says = ui.make("b", "", el, name), count = ui.make("small", "", el);
    const [lock, hide] = [["lock", "鎖住"], ["hide", "隱藏"]].map(([what, label]) => {
      const b = icon(ui.button(el, "sq", "", () => ui.line(`press ${what} ${id}`)), "eye", `${name}，${label}`);
      return { b, icon: "" };
    });
    return { says, count, lock, hide };
  };
  const show = (part, on, name) => { // the icon is the state: an open or a closed lock, an open or a crossed eye
    if (part.icon === name) return;
    part.icon = name;
    part.b.innerHTML = ui.svg(name);
    part.b.classList.toggle("on", on);
    part.b.setAttribute("aria-pressed", on);
  };
  return (page) => {
    title(page);
    for (const [id, name, count, is] of page.list) {
      if (!rows.has(id)) rows.set(id, create(id, name));
      const r = rows.get(id);
      ui.setText(r.count, String(count));
      show(r.lock, is === 1, is === 1 ? "lock" : "unlock");
      show(r.hide, is === 2, is === 2 ? "eyeoff" : "eye");
    }
  };
}

/** 問題: a row goes where the problem is; the button some have repairs it. */
export function mountCheck(root, ui) {
  const { withIcon } = controls(ui), title = titled(root, ui);
  const nothing = ui.make("div", "empty", root, "沒有問題");
  let playing = false, made = 0;
  const rows = mountRows(root, ui, { tab: "check", label: "問題", height: height(ui), press: (what) => ui.line(`press check_go ${words(what)}`), fill: (r, [what, error, fix]) => {
    if (!r.says) {
      r.b.innerHTML = ui.svg("warn");
      r.says = ui.make("span", "", r.b);
    }
    ui.setText(r.says, what);
    r.b.classList.toggle("error", !!error);
    r.b.setAttribute("aria-label", `${error ? "錯誤" : "警告"}，${what}`);
    if (!fix) { r.fix?.remove(); r.fix = null; return; }
    r.fix ??= withIcon(r.el, "fix", "delete", "", () => ui.line(`press check_fix ${what}`));
    r.fix.disabled = playing;
    ui.setText(r.fix.lastChild, fix);
    r.fix.setAttribute("aria-label", `${fix}，${what}`);
  } });
  const foot = ui.make("div", "bar", root);
  withIcon(foot, "act", "clock", "效能", () => ui.line("press check_heat"));
  return (page, now, back) => {
    if (made !== page.list.made) ui.release(rows.list); // the same words may be another problem now
    made = page.list.made;
    rows.list.classList.toggle("large", ui.t > 1.25 * ui.dp); // longer texts need the third line
    title(page);
    playing = now;
    ui.hide(nothing, page.list.count > 0);
    rows.show(page.list, back);
    for (const { fix } of rows.rows.values()) if (fix) fix.disabled = playing;
  };
}

/** 合併: whose rows each conflict takes, those of the scene (目前) or those of the draft (草稿). */
export function mountMerge(root, ui) {
  const title = titled(root, ui), sides = ["目前", "草稿"];
  const rows = mountRows(root, ui, { tab: "merge", label: "衝突", press: (what) => ui.line(`press merge_take ${words(what)}`), fill: (r, [what, theirs]) => {
    if (!r.sides) {
      ui.make("span", "", r.b, what);
      const both = ui.make("i", "", r.b);
      r.sides = sides.map((name) => ui.make("b", "", both, name));
    }
    r.sides.forEach((el, i) => el.classList.toggle("on", i === theirs));
    r.b.setAttribute("aria-label", `${what}，${sides[theirs]}`);
  } });
  const foot = ui.make("div", "bar", root);
  const all = sides.map((name, i) => ui.button(foot, "act", `全用${name}`, () => ui.line(`press merge_${["ours", "theirs"][i]}`)));
  ui.button(foot, "act main", "套用", () => ui.line("press merge_apply"));
  let opens = 0;
  return (page, playing, back) => {
    if (opens !== page.list.start) ui.release(root); // another draft
    opens = page.list.start;
    title(page);
    for (const b of all) ui.hide(b, page.list.count < 2);
    rows.show(page.list, back);
  };
}

/** 效能: where a frame's time went, and the bodies that touch, the most contacts first: a tap selects them. */
export function mountHeat(root, ui) {
  const title = titled(root, ui), list = ui.makeList(root);
  const times = ui.make("div", "times", list), name = ui.make("h3", "", list), nothing = ui.make("div", "empty", list, "沒有接觸");
  const groups = ui.make("div", "groups", list), rows = new Map(); // the first body of a group -> its row
  groups.setAttribute("role", "list");
  const create = (id) => {
    const el = ui.make("div", "row"), b = ui.button(el, "", "", () => ui.line(`press heat_pick ${id}`));
    el.setAttribute("role", "listitem");
    return { el, b, name: ui.make("span", "", b), says: ui.make("small", "", b), bar: ui.make("i", "", b) };
  };
  return ({ list: heat, ...page }, playing, back) => {
    title(page);
    ui.setText(times, heat.times);
    ui.setText(name, `碰撞群組 ${heat.count}`);
    ui.hide(name, !heat.count);
    ui.hide(nothing, heat.count > 0);
    const ids = new Set(heat.groups.map(([id]) => id));
    for (const [id, { el }] of rows) if (!ids.has(id)) { el.remove(); rows.delete(id); }
    heat.groups.forEach(([id, bodies, points, ms, share, on], i) => {
      if (!rows.has(id)) rows.set(id, create(id));
      const r = rows.get(id);
      if (groups.children[i] !== r.el) { // a finger on a row that moves presses nothing
        ui.release(r.b);
        groups.insertBefore(r.el, groups.children[i] ?? null);
      }
      ui.setText(r.name, bodies);
      ui.setText(r.says, `接觸 ${points}　${ms} ms`);
      r.bar.style.setProperty("--n", share);
      r.b.classList.toggle("on", !!on);
      r.b.setAttribute("aria-pressed", !!on);
    });
    if (back) list.scrollTop = 0;
  };
}

/** 說明: text only. */
export function mountHelp(root, ui) {
  const title = titled(root, ui), list = ui.makeList(root);
  let last = "";
  return (page) => {
    title(page);
    const text = JSON.stringify(page.list);
    if (text !== last) {
      last = text;
      list.replaceChildren();
      for (const [name, lines] of page.list) {
        ui.make("h3", "", list, name);
        const el = ui.make(lines[0].length > 1 ? "dl" : "div", "", list);
        for (const [what, does] of lines) {
          ui.make(does ? "dt" : "div", "", el, what);
          if (does) ui.make("dd", "", el, does);
        }
      }
    }
  };
}
