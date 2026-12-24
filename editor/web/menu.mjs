// The menu that is open: a body's, empty space's, the bodies at one place, 更多, and 保留 / 捨棄 after a play. What is in it comes
// from the module (editor/menus.mojo); a tap sends `press <id>`. A tap beside it goes to the canvas: the module closes it.

/** Returns what shows the module's state. */
export function mountMenu(root, ui) {
  const el = ui.make("div", "menu", root);
  el.hidden = true;
  let last = "null";
  return ({ menu }) => {
    if (menu) ui.place(el, menu.rect);
    const text = JSON.stringify(menu && [menu.name, menu.groups]);
    if (text === last) return;
    last = text;
    ui.release(root); // what is under it, or was in it, gets no press from a finger that was down before
    ui.hide(el, !menu);
    el.replaceChildren();
    if (!menu) return;
    el.setAttribute("role", "menu");
    el.setAttribute("aria-label", menu.name);
    if (menu.titled) ui.make("h2", "", el, menu.name);
    const list = ui.makeList(el);
    list.classList.toggle("columns", menu.groups.length > 1);
    list.setAttribute("role", "presentation");
    for (const [heading, items] of menu.groups) {
      const group = ui.make("div", "", list);
      group.setAttribute("role", heading ? "group" : "presentation");
      if (heading) {
        group.setAttribute("aria-label", heading);
        ui.make("h3", "", group, heading).setAttribute("aria-hidden", "true");
      }
      for (const [id, label, icon, enabled, lit] of items) {
        const b = ui.button(group, lit ? "on" : "", "", () => ui.line(`press ${id}`));
        b.dataset.id = id;
        b.setAttribute("role", "menuitem");
        b.innerHTML = ui.svg(icon);
        ui.make("b", "", ui.make("span", "", b), label).style.setProperty("--w", ui.width(label, lit ? 700 : 400).toFixed(2)); // one too long for the row gets smaller
        b.disabled = !enabled;
      }
    }
  };
}
