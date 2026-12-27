// What the pages of the panel are made of: buttons with an icon, cells, the bar with - and +, and text fields.

/** The page's name on the panel's top row, and under it a word that is read out; what it returns puts them there. */
/** A heading that is too long for its `room` (CSS px) goes on two lines, in smaller letters; `two`: there is height for them. */
export const fitTitle = (ui, el, says, room, two = true) => {
  const wide = ui.width(says);
  const twice = two && wide * 17 * ui.t > room, at = twice ? says.lastIndexOf(" · ") : -1;
  el.classList.toggle("twice", twice);
  if (at >= 0 ? el.children.length === 0 || el.textContent !== says : el.children.length) { // the part after the last dot on a line of its own
    el.replaceChildren(at < 0 ? says : says.slice(0, at));
    if (at >= 0) { ui.make("span", "dot", el, " · "); ui.make("small", "", el, says.slice(at + 3)); }
  }
  el.style.setProperty("--fit", `${(room / wide).toFixed(2)}px`); // beside a note there is one line: smaller letters
};
export const titled = (root, ui) => {
  const el = ui.make("div", "title", root), name = ui.make("h2", "", el), note = ui.make("small", "", el);
  note.setAttribute("role", "status");
  return ({ rect: [x0, y0], title: [x, y, w, h], name: says }, word = "") => {
    ui.place(el, [x - x0, y - y0, w, h]);
    ui.setText(name, says);
    ui.setText(note, word);
    el.classList.toggle("noted", !!word);
    fitTitle(ui, name, says, w * ui.px, !word);
  };
};

/** `ui`: what panel.mjs gives the parts. */
export function controls(ui) {
  const { make, button, setText } = ui;

  /** Only an icon; `label` is what a screen reader says. */
  const icon = (b, name, label) => { b.innerHTML = ui.svg(name); b.setAttribute("aria-label", label); return b; };
  /** An icon with its name beside it. */
  const withIcon = (parent, cls, name, label, act) => {
    const b = button(parent, `both ${cls}`, "", act);
    b.innerHTML = ui.svg(name);
    make("span", "", b, label);
    return b;
  };
  /** One of the buttons on the panel's top row; `show(page, i, label)` puts it on the page's place `i`. */
  const headButton = (parent, cls, name, act) => {
    const b = withIcon(parent, `more ${cls}`, name, "", act);
    return { b, show: ({ rect: [x0, y0], buttons }, i, label) => {
      const [x, y, w, h] = buttons[i];
      ui.place(b, [x - x0, y - y0, w, h]);
      setText(b.lastChild, label);
    } };
  };
  /** A value under its name. */
  const cell = (parent, act) => {
    const b = button(parent, "cell", "", act);
    return { b, name: make("small", "", b), value: make("b", "", b) };
  };
  /** A number or a name: one too long for its box gets smaller (panel.css). */
  const setNumber = (el, text) => { if (setText(el, text)) el.style.setProperty("--w", ui.width(text).toFixed(2)); };
  const choice = (b, on) => { b.classList.toggle("on", on); b.setAttribute("aria-pressed", on); };

  /** The one - and + of a page, with the chosen value between them; `nudge(way)` is what they do. With `typed` the value is a
   *  field to type in (`textField`'s `done`), which is `field`. */
  const plusMinus = (parent, nudge, typed) => {
    const el = make("div", "bar", parent);
    const minus = icon(button(el, "sq", "", () => nudge(-1)), "minus", "減少");
    const now = make("div", "now", el), name = make("small", "", now), field = typed && textField(now, "", typed), value = field ? field.el : make("b", "", now);
    const plus = icon(button(el, "sq", "", () => nudge(1)), "add", "增加");
    return { el, minus, name, value, plus, field };
  };

  const leaving = new WeakMap(); // text field -> what a tap elsewhere does to it, before it does what it would have done
  addEventListener("pointerdown", (e) => { if (e.target !== document.activeElement) leaving.get(document.activeElement)?.(); }, true);

  /** A text field. Its keys are its own: the module sees none go down, so Ctrl+Z takes back letters and Space moves no camera. */
  const input = (parent, label, hint, leave) => {
    const el = make("input", "", parent);
    Object.assign(el, { type: "text", enterKeyHint: hint, autocomplete: "off", autocapitalize: "off", spellcheck: false });
    el.setAttribute("autocorrect", "off");
    el.setAttribute("aria-label", label);
    leaving.set(el, leave);
    el.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.isComposing) return;
      if (e.key === "Enter" || e.key === "Escape") el.blur();
      if (e.key === "Tab" || e.code === "F5" || ((e.ctrlKey || e.metaKey) && (e.code === "KeyD" || e.code === "KeyF"))) e.preventDefault(); // the browser would go to a row out of view, load the page again, or open something of its own
    });
    el.addEventListener("beforeinput", (e) => { if (e.inputType === "insertLineBreak") el.blur(); }); // Enter on keyboards that send no key
    // The browser opens it by itself, but not for a tap that also stops a gliding list, nor while another finger is down.
    el.addEventListener("pointerup", (e) => { if (document.elementFromPoint(e.clientX, e.clientY) === el) el.focus(); });
    return el;
  };

  /** A field to search with; `show(text)` is for what the module says is in it. `typed` gets the text after every change, but not
   *  what an input method has not finished: ㄑㄧㄡ, qiu and 一土 are parts of a character that find nothing. Digits it does get: a
   *  phone's keyboard may compose them like a word. What is unfinished when a tap elsewhere ends it is dropped. */
  const searchField = (parent, label, typed) => {
    let said = "", leaves = false; // the text `typed` got last, or the module's; a tap elsewhere is ending it
    const say = () => { if (!leaves) typed(said = el.value); };
    const el = input(parent, label, "search", () => {
      leaves = true; // the browser finishes what is unfinished with it
      el.blur();
      leaves = false;
      el.value = said;
    });
    Object.assign(el, { inputMode: "search", maxLength: 200, placeholder: label });
    el.addEventListener("input", (e) => { if (!e.isComposing || /^\d+$/.test(e.data)) say(); });
    el.addEventListener("compositionend", say);
    return { show: (text) => { if (document.activeElement !== el && said !== text) el.value = said = text; } }; // while it is typed in, it leads
  };

  /** A field for a text of the module's: `show(text, shown)` gives it, and what stands there while it is not typed in. `done` gets
   *  what was typed, once, when the field is left, and says whether the module refused it: then it stays to be put right, marked as
   *  wrong, until Escape (`quiet`: then its reason can go too) or another `of`, what the text belongs to. Else the module's text is there again.
   *  A tap elsewhere keeps what an input method has not finished, which may be a word a phone's keyboard composes, but no bopomofo. */
  const textField = (parent, label, done, quiet = () => {}) => {
    let before = "", part = "", left = null; // the text without what is being composed, that, and what a tap elsewhere leaves
    const el = input(parent, label, "done", () => {
      left = /[\u3105-\u312f\u31a0-\u31bf]/.test(part) ? before : null;
      el.blur();
      left = null;
    });
    el.addEventListener("compositionstart", () => { before = el.value.slice(0, el.selectionStart) + el.value.slice(el.selectionEnd); });
    el.addEventListener("compositionupdate", (e) => { part = e.data; });
    el.addEventListener("compositionend", () => { part = ""; });
    el.maxLength = 1200; // the module takes a line of 4096 bytes
    let text = "", shown = "", whose, wrong = null; // the refused text
    const rest = () => {
      el.value = wrong ?? (text && shown);
      el.placeholder = text ? "" : shown;
      if (wrong === null) el.removeAttribute("aria-invalid"); else el.setAttribute("aria-invalid", true);
    };
    el.addEventListener("focus", () => { if (wrong === null && el.value !== text) el.value = text; });
    el.addEventListener("keydown", (e) => { if (e.key === "Escape" && !e.isComposing) { if (wrong !== null) quiet(); wrong = null; el.value = text; } }, true); // before `input` leaves it
    el.addEventListener("blur", () => {
      const now = left ?? el.value, was = text;
      if (now === wrong) return; // it was asked already
      wrong = null;
      rest();
      if (now === was || !done(now) || text !== was || !now.trim()) return;
      wrong = now;
      rest();
    });
    return { el, show: (is, says = is, of = whose) => { if (is !== text || of !== whose) wrong = null; whose = of; text = is; shown = says; if (document.activeElement !== el) rest(); } };
  };

  /** A field for a name that a button beside it takes: nothing is sent when it is left. `show(text, of)` puts the module's proposal in
   *  it, until something is typed for the same `of`; `wrong()` marks what the module refused; `changed(empty)` is told of every change. */
  const nameField = (parent, label, most, changed) => {
    const el = input(parent, label, "done", () => el.blur());
    el.maxLength = most;
    let whose, typed = false;
    el.addEventListener("input", () => { typed = true; el.removeAttribute("aria-invalid"); changed(!el.value.trim()); });
    return { el, wrong: () => el.setAttribute("aria-invalid", true), show: (text, of, afresh) => { // `afresh`: the page was opened
      if (!afresh && of === whose && (typed || el.value === text)) return;
      whose = of;
      typed = false;
      el.value = text;
      el.removeAttribute("aria-invalid");
      changed(!text);
    } };
  };

  return { icon, withIcon, nameField, headButton, cell, setNumber, choice, plusMinus, searchField, textField };
}
