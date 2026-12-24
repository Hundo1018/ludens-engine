// What the pages of the panel are made of: buttons with an icon, cells, the bar with - and +, and text fields.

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
  /** A value under its name. */
  const cell = (parent, act) => {
    const b = button(parent, "cell", "", act);
    return { b, name: make("small", "", b), value: make("b", "", b) };
  };
  /** A number or a name: one too long for its box gets smaller (panel.css). */
  const setNumber = (el, text) => { if (setText(el, text)) el.style.setProperty("--w", ui.width(text).toFixed(2)); };
  const choice = (b, on) => { b.classList.toggle("on", on); b.setAttribute("aria-pressed", on); };

  /** The one - and + of a page, with the chosen value between them; `nudge(way)` is what they do. */
  const plusMinus = (parent, nudge) => {
    const el = make("div", "bar", parent);
    const minus = icon(button(el, "sq", "", () => nudge(-1)), "minus", "減少");
    const now = make("div", "now", el), name = make("small", "", now), value = make("b", "", now);
    const plus = icon(button(el, "sq", "", () => nudge(1)), "add", "增加");
    return { el, minus, name, value, plus };
  };

  /** A text field; `show(text)` is for what the module says is in it. `typed` gets the text after every change, but not what an
   *  input method has not finished: ㄑㄧㄡ, qiu and 一土 are parts of a character that find nothing. Digits it does get: a
   *  phone's keyboard may compose them like a word. Its keys are its own: the module sees none go down, so Ctrl+Z takes back letters
   *  and Space moves no camera. A tap elsewhere ends it and does what it would have done; what is unfinished is dropped. */
  const textField = (parent, label, typed) => {
    const el = make("input", "", parent);
    let said = "", leaves = false; // the text `typed` got last, or the module's; a tap elsewhere is ending it
    const say = () => { if (!leaves) typed(said = el.value); };
    Object.assign(el, { type: "text", inputMode: "search", enterKeyHint: "search", autocomplete: "off", autocapitalize: "off", spellcheck: false, maxLength: 200, placeholder: label });
    el.setAttribute("autocorrect", "off");
    el.setAttribute("aria-label", label);
    el.addEventListener("input", (e) => { if (!e.isComposing || /^\d+$/.test(e.data)) say(); });
    el.addEventListener("compositionend", say);
    el.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.isComposing) return;
      if (e.key === "Enter" || e.key === "Escape") el.blur();
      if (e.key === "Tab" || e.code === "F5" || ((e.ctrlKey || e.metaKey) && (e.code === "KeyD" || e.code === "KeyF"))) e.preventDefault(); // the browser would go to a row out of view, load the page again, or open something of its own
    });
    el.addEventListener("beforeinput", (e) => { if (e.inputType === "insertLineBreak") el.blur(); }); // Enter on keyboards that send no key
    addEventListener("pointerdown", (e) => {
      if (e.target === el) return;
      leaves = true; // the browser finishes what is unfinished with it
      el.blur();
      leaves = false;
      el.value = said;
    }, true);
    // The browser opens it by itself, but not for a tap that also stops a gliding list, nor while another finger is down.
    el.addEventListener("pointerup", (e) => { if (document.elementFromPoint(e.clientX, e.clientY) === el) el.focus(); });
    return { show: (text) => { if (document.activeElement !== el && said !== text) el.value = said = text; } }; // while it is typed in, it leads
  };

  return { icon, withIcon, cell, setNumber, choice, plusMinus, textField };
}
