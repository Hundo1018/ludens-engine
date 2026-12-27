// The editor's bars: the tools, the top row, the shapes, the panel's tabs and its close button, as buttons over the canvas.
// Which there are, where they go and which is lit comes from the module (editor/bars.mojo); a tap sends `press <id>`, so what a
// button does is written there alone. A tap between two buttons goes to the canvas, where the module knows it is on a bar.
const KINDS = ["top", "tools", "shapes", "handles", "tabs", "close"]; // in a short window tools lie over the top row; a screen reader reads them in this order
const ROLES = { tabs: "tablist", close: "group" }; // a toolbar has several buttons
const STATES = { top: "aria-expanded", tabs: "aria-selected" }; // what `on` means there; elsewhere the button stays pressed

/** Returns what shows the module's state. */
export function mountBars(root, ui) {
  const bars = KINDS.map((kind) => {
    const el = ui.make("div", `buttons ${kind}`, root);
    el.setAttribute("role", ROLES[kind] ?? "toolbar");
    return { kind, el, ground: ui.make("div", "ground", el), buttons: new Map() };
  });

  const create = (bar, { id, chip }) => {
    const el = ui.button(bar.el, "", "", () => ui.line(`press ${id}`));
    el.dataset.id = id;
    el.innerHTML = ui.svg("close"); // `fill` puts the right one in it
    if (bar.kind === "tabs") el.setAttribute("role", "tab");
    if (id === "more") el.setAttribute("aria-haspopup", "menu");
    if (chip) el.className = "chip";
    const label = (bar.kind === "top" || bar.kind === "close") && !chip ? null : ui.make("span", "", el); // null: only the icon shows
    const ends = chip ? [ui.make("i", "", el), ui.make("i", "", el)] : []; // it says something, its neighbours do something: a line on each side
    return { el, label, ends, icon: "", last: "" };
  };

  const fill = (bar, now, b, at) => {
    const { el, label } = at, { px, dp, t } = ui, [x, y, w, h] = b.box, [rx, ry, rw, rh] = b.rect;
    ui.place(el, b.box); // what lights up and takes the finger; the icon and the name are in the middle of `rect`
    el.style.padding = [ry - y, x + w - rx - rw, y + h - ry - rh, rx - x].map((v) => `${Math.max(v, 0) * px}px`).join(" ");
    if (at.icon !== b.icon) el.firstChild.outerHTML = ui.svg(at.icon = b.icon);
    if (label) {
      ui.setText(label, b.label);
      const [size, room] = b.chip ? [13 * t, rw * px - 38 * dp] : [11 * t, rw * px - 4 * dp];
      label.style.fontSize = `${Math.min(size, room / ui.width(b.label, 400))}px`;
    }
    const before = b.tone === "back" ? "返回" : b.id === "heat" ? "效能 " : ""; // the name of a page or a time alone does not say what the button is
    if (!label || before) el.setAttribute("aria-label", before + b.label);
    at.ends.forEach((line, i) => {
      ui.hide(line, i ? x + w >= now.rect[0] + now.rect[2] - 1 : x <= now.rect[0] + 1); // none at the bar's own end
      Object.assign(line.style, { top: `${(ry - y) * px + 16 * dp}px`, height: `${rh * px - 32 * dp}px` });
    });
    el.dataset.tone = b.tone;
    el.classList.toggle("on", !!b.on);
    if (b.on !== null && b.id !== "resume") el.setAttribute(STATES[bar.kind] ?? "aria-pressed", b.on); // 繼續 is lit, but opens nothing
    el.disabled = !b.enabled;
  };

  return (s) => {
    for (const bar of bars) {
      const now = s.bars.find((b) => b.kind === bar.kind);
      ui.hide(bar.el, !now);
      if (!now) continue;
      bar.el.setAttribute("aria-label", now.name);
      ui.hide(bar.ground, !now.rect);
      if (now.rect) ui.place(bar.ground, now.rect);
      let next = null;
      for (const b of now.buttons.toReversed()) {
        let at = bar.buttons.get(b.id);
        if (!at) {
          bar.buttons.set(b.id, at = create(bar, b));
          bar.el.insertBefore(at.el, next);
        }
        next = at.el;
        const text = `${ui.px} ${ui.t} ${JSON.stringify([b, now.rect])}`;
        if (at.last !== text) fill(bar, now, b, at);
        at.last = text;
      }
      for (const [id, { el }] of bar.buttons) ui.hide(el, !now.buttons.some((b) => b.id === id));
    }
  };
}
