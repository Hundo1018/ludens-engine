// The parts of the editor that the page draws: HTML over the canvas (docs/editor-web.md). The wasm module draws the scene
// and its messages. These files hold no editor state: they read GameMode.page_panel's JSON after every frame
// (editor/editor_mode.mojo) and act by sending lines (GameMode.page_line), so the journal, undo and the command line see every
// change. scripts/editor_panel_check.mjs plays taps on them.
//   panel.mjs     the root over the whole window; what counts as a press, how a list scrolls; what the parts are made with
//   bars.mjs      the tools, the top row, the shapes, the panel's tabs and its close button
//   props.mjs     the 屬性 tab
//   colour.mjs    the colour picker of its material
//   lists.mjs     the 物件 and 素材 tabs
//   asset.mjs     one asset's page
//   sheet.mjs     事件表, 狀態機 and 對話
//   board.mjs     a state machine as a picture
//   table.mjs     資料表
//   sim.mjs       模擬掉落
//   curve.mjs     路徑
//   graph.mjs     節點圖
//   side.mjs      顯示與鎖定, 問題, 合併, 效能 and 說明
//   menu.mjs      the menus and 更多
//   time.mjs      the timeline while playing
//   slide.mjs     the sliders of a cell of a data table
//   rows.mjs      a long list of which the page has only the rows near those on screen
//   controls.mjs  buttons, cells, the bar with - and +, text fields
//   icons.mjs     the icons (generated)
import { mountAsset } from "./asset.mjs";
import { mountBars } from "./bars.mjs";
import { mountCurve } from "./curve.mjs";
import { mountGraph } from "./graph.mjs";
import { ICONS } from "./icons.mjs";
import { mountAssets, mountEntities } from "./lists.mjs";
import { mountMenu } from "./menu.mjs";
import { mountProps } from "./props.mjs";
import { mountSheet } from "./sheet.mjs";
import { mountCheck, mountFilter, mountHeat, mountHelp, mountMerge } from "./side.mjs";
import { mountTable } from "./table.mjs";
import { mountTime } from "./time.mjs";

const PAGES = { props: ["屬性", mountProps], entities: ["物件", mountEntities], assets: ["素材", mountAssets], asset: ["素材", mountAsset], sheet: ["事件表", mountSheet],
  table: ["資料表", mountTable], filter: ["顯示與鎖定", mountFilter], check: ["問題", mountCheck], merge: ["合併", mountMerge], heat: ["效能", mountHeat], help: ["說明", mountHelp],
  curve: ["路徑", mountCurve], graph: ["節點圖", mountGraph] };

const make = (tag, cls = "", parent = null, text = "") => {
  const el = document.createElement(tag);
  if (cls) el.className = cls;
  if (text) el.textContent = text;
  parent?.append(el);
  return el;
};
const svg = (name, cls = "") => `<svg class="${cls}" viewBox="0 0 22 22" aria-hidden="true">${ICONS[name]}</svg>`;
// These two change nothing that is as it should be, and a text stays in its node: anything else makes the browser work out the styles again.
const setText = (el, text) => {
  if (el.textContent === text) return false;
  if (el.childNodes.length === 1 && el.firstChild.nodeType === Node.TEXT_NODE) el.firstChild.data = text; else el.textContent = text;
  return true;
};
const hide = (el, on) => { if (el.hidden !== on) el.hidden = on; };

/** Puts the parts on the page. `poll()` shows the module's state; the shell calls it after every frame. */
export function mountPanel({ game, canvas }) {
  let s = null; // the module's last answer
  let above = 0; // how much of the window's top the shell's console covers, in canvas px
  let dim = null; // where the shell's frame times (F3) lie over the parts: [x, y, w, h] in canvas px
  let last = "";
  const root = make("div", "panel");
  root.hidden = true;
  root.lang = "zh-Hant"; // which shapes a phone's font gives the characters
  root.addEventListener("mousedown", (e) => { if (e.target.tagName !== "INPUT") e.preventDefault(); }); // the canvas keeps the keyboard: Ctrl+Z stays the editor's undo
  // Chrome gives a finger to the nearest element under it that takes clicks. With this the canvas is one of them; without it the
  // scene is dead for up to 16 px beside every button.
  canvas.addEventListener("click", () => {});

  const acts = new WeakMap(); // button -> what it does
  const button = (parent, cls, label, act) => {
    const b = make("button", cls, parent, label);
    b.type = "button";
    acts.set(b, act);
    return b;
  };
  const press = (b) => {
    for (const [id, h] of held) if (h.b === b) drop(id); // two fingers on one button are one press
    acts.get(b)();
    show();
  };
  /** How wide `text` is, in font sizes. That depends on the phone's font: measured once for all texts that differ in their
   *  digits only, which are equally wide (tabular-nums). */
  const ruler = make("b", "ruler", root), widths = new Map();
  const width = (text, weight = 700) => {
    const like = text.replace(/\d/g, "0"), key = weight + like;
    if (!widths.has(key)) {
      ruler.style.fontWeight = weight;
      ruler.textContent = like;
      widths.set(key, ruler.getBoundingClientRect().width / 16 + 0.02);
    }
    return widths.get(key);
  };

  // A list (`.list`) as a finger expects it. The browser scrolls it, and it goes on after a flick: a finger that then comes down
  // only stops it. While another finger is down where nothing scrolls (it turns the camera), the browser scrolls for none:
  // the list then follows its finger here.
  const stops = new WeakMap(); // list -> a finger comes down on it: does that stop it?
  const away = new Set(), pulls = new Map(); // fingers beside the lists; finger on one -> its last height, once it pulls
  addEventListener("pointerdown", (e) => {
    if (e.pointerType !== "touch") return;
    if (e.target.closest(".panel .list")) pulls.set(e.pointerId, { y: e.clientY, on: false }); else away.add(e.pointerId);
  }, true);
  for (const type of ["pointerup", "pointercancel"]) addEventListener(type, (e) => { away.delete(e.pointerId); pulls.delete(e.pointerId); }, true);
  const makeList = (parent) => {
    const list = make("div", "list", parent);
    let panned = false; // the browser took the last finger on it for scrolling
    let moved = -Infinity; // when it last moved for that; -Infinity: it has come to rest
    let rested = -Infinity; // when the page heard that it had. A busy page hears this first and then of a finger that came earlier
    stops.set(list, (at) => { const glides = at - moved < 500 || at < rested; panned = false; moved = rested = -Infinity; return glides; });
    list.addEventListener("pointercancel", () => { panned = true; });
    list.addEventListener("scroll", () => { if (panned) moved = performance.now(); });
    list.addEventListener("scrollend", () => { if (moved > 0) rested = performance.now(); moved = -Infinity; });
    list.addEventListener("pointermove", (e) => {
      const f = pulls.get(e.pointerId);
      if (!f || !away.size || !(f.on ||= Math.abs(e.clientY - f.y) > 8 * ui.dp)) return;
      list.scrollTop += f.y - e.clientY;
      f.y = e.clientY;
      drop(e.pointerId);
    });
    return list;
  };

  // A press counts when the finger lifts on the button it went down on, as in the module's pages (Ui.face). The browser's own
  // click is lost once a thumb rolls a few px, and while another finger is down.
  const held = new Map(); // pointer -> the button it went down on, and at which height
  const drop = (id) => { const h = held.get(id); held.delete(id); h?.b.classList.remove("held"); return h; };
  const release = (el) => { for (const [id, h] of held) if (el.contains(h.b)) drop(id); }; // `el` goes away or under a menu: the fingers on it press nothing, though it may be back when they lift
  const counts = ({ b, y }, e) => {
    const r = b.getBoundingClientRect(); // empty once the button is gone
    if (b.disabled || e.clientX < r.left || e.clientX >= r.right || e.clientY < r.top || e.clientY >= r.bottom) return false;
    return !b.closest(".list") || Math.abs(e.clientY - y) <= 8 * ui.dp; // more is a drag, though the list may not have moved yet (ScrollState's slop)
  };
  root.addEventListener("pointerdown", (e) => {
    drop(e.pointerId); // the page may not have seen how an earlier press of the mouse ended
    const at = document.elementFromPoint(e.clientX, e.clientY); // under its middle; `target` is the button nearest to a thumb
    const b = at?.closest("button"), stopped = stops.get(at?.closest(".list"))?.(e.timeStamp); // when the finger touched the screen
    if (!b || b.disabled || e.button !== 0 || stopped) return;
    b.setPointerCapture(e.pointerId); // a mouse that lifts elsewhere ends here too
    held.set(e.pointerId, { b, y: e.clientY });
    b.classList.add("held");
  });
  root.addEventListener("pointermove", (e) => { const h = held.get(e.pointerId); h?.b.classList.toggle("held", counts(h, e)); });
  for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) root.addEventListener(type, (e) => {
    const h = drop(e.pointerId);
    if (h && e.type === "pointerup" && counts(h, e)) press(h.b);
  });
  root.addEventListener("click", (e) => { // no pointer made it: a screen reader, a script
    const b = e.detail === 0 && e.target.closest("button");
    if (!b) return;
    if (document.activeElement?.matches(".panel input")) document.activeElement.blur(); // what was typed goes out before the button takes its page away
    press(b);
  });

  /** What the parts are made with. */
  const ui = {
    px: 1, dp: 1, t: 1, // one canvas px, one dp and one text dp in CSS px
    make, svg, setText, hide, button, width, makeList, release, refresh: show,
    line: (text) => { try { game.pageLine(text); } catch (e) { console.error(String(e)); } },
    /** A line that changes only what the page gets: the answer is on the page when this returns. */
    ask: (text) => { ui.line(text); return poll(); }, // false: the page has no answer yet
    /** Puts an element where the module says (canvas px). */
    place: (el, [x, y, w, h]) => Object.assign(el.style, { left: `${x * ui.px}px`, top: `${y * ui.px}px`, width: `${w * ui.px}px`, height: `${h * ui.px}px` }),
  };
  /** A page of the panel, `s.page` while it is the one that is up: it lies where the module says. What `mount` returns fills it
   *  with the module's page; its third argument is whether the page was away; `away` of it runs while it is. */
  const mountPage = ([is, [name, mount]]) => {
    const el = make("section", `page ${is}`, root);
    el.hidden = true;
    el.setAttribute("role", "tabpanel");
    el.setAttribute("aria-label", name);
    const fill = mount(el, ui);
    return ({ page, playing }) => {
      const back = el.hidden;
      hide(el, page?.is !== is);
      if (el.hidden) { release(el); fill.away?.(); return; }
      ui.place(el, page.rect);
      el.style.setProperty("--under", `${page.under * ui.px}px`); // what scrolls goes on under the window's edge, but its end and the bar stay clear of it
      fill(page, playing, back);
    };
  };
  const parts = [mountTime(root, ui), mountBars(root, ui), ...Object.entries(PAGES).map(mountPage), mountMenu(root, ui)]; // a later one lies over an earlier one
  document.body.append(root);
  if (getComputedStyle(root).position !== "fixed") throw new Error("panel.css did not load");

  let back = null; // the button that had the focus when a menu came up
  /** A menu is up: what is behind it takes no tap and no key, and a screen reader does not read it. */
  function cover(on) {
    if (on === root.classList.contains("covered")) return;
    if (on) back = document.activeElement?.closest("button");
    root.classList.toggle("covered", on);
    for (const el of root.children) if (!el.classList.contains("menu")) el.inert = on;
    if (!on && document.activeElement === document.body) back?.focus({ preventScroll: true });
  }

  function show() { // the elements stay, so a tap is never lost
    hide(root, !s);
    if (!s) {
      release(root);
      return;
    }
    ui.px = canvas.clientWidth / canvas.width;
    ui.dp = s.k * ui.px;
    ui.t = ui.dp * s.text;
    root.style.setProperty("--dp", `${ui.dp}px`);
    root.style.setProperty("--t", `${ui.t}px`);
    cover(!!s.menu);
    root.classList.toggle("mirror", s.mirror);
    root.style.clipPath = above ? `inset(${above * ui.px}px 0 0)` : "";
    const [x, y, w, h] = (dim ?? []).map((v) => `${v * ui.px}px`);
    root.style.mask = dim ? `linear-gradient(#000 0 0), linear-gradient(rgb(0 0 0 / .82) 0 0) ${x} ${y} / ${w} ${h} no-repeat` : ""; // as dark as its ground
    root.style.maskComposite = dim ? "subtract" : "";
    for (const part of parts) part(s);
  }

  let showing = false; // a field that `show` takes away is left, and what it says then asks again: the next frame has the answer
  let took = 0, polls = 0;
  function poll() { // each frame. While playing the module shows how long a frame takes: this script's part is in it
    const t0 = performance.now(), done = update();
    took += performance.now() - t0;
    if (++polls < 30) return done;
    if (s?.time) game.pageLine(`took ${(took / polls).toFixed(3)}`);
    took = polls = 0;
    return done;
  }
  function update() { // the module's answer is compared as text, so an unchanged panel costs no layout
    if (showing) return false;
    const text = game.pagePanel();
    if (text === last) return true;
    last = text;
    ({ above, dim, panel: s } = text ? JSON.parse(text) : { above: 0, dim: null, panel: null });
    showing = true;
    try { show(); } finally { showing = false; }
    return true;
  }
  return { poll, root };
}
