// The sliders of a cell of a data table: one for a number with both bounds in the schema, one a component for such a vector. The page
// says where the finger is, the module which number that is, and the knob stands at the number the module has: never at a guess.
const NAMES = "xyzw";
const SLOP = 4; // px along the slider before a finger is on it: one that scrolls the page changes nothing
const KEYS = { ArrowLeft: "-", ArrowDown: "-", ArrowRight: "+", ArrowUp: "+", Home: "0", End: "1" };

/** `press`: a press for the module; `own`: the entry and the field of the open cell. Returns what shows a cell. */
export function mountSlides(root, ui, press, own) {
  const el = ui.make("div", "slides", root), all = [];
  let drag = null; // { by: a pointer or a key, of: the cell, i: which slider }
  let touch = null; // { by, i, x: where it came down, on: the knob, grip: how far from its middle }: a finger that has not moved along yet, so nothing changes
  const to = (what) => press(`slide ${drag.of} ${drag.i} ${what}`);
  const start = (by, i) => { drag = { by, of: own(), i }; press(`grab ${drag.of}`); };
  const end = (keep) => {
    if (!drag) return;
    const { of } = drag;
    drag = null;
    press(`let ${of} ${keep ? "keep" : "drop"}`);
  };

  const add = (i) => {
    const row = ui.make("div", "slide", el), name = ui.make("small", "", row), track = ui.make("div", "track", row);
    track.innerHTML = '<i class="line"></i><i class="gone"></i><i class="knob"></i>';
    track.setAttribute("role", "slider");
    const knob = track.lastElementChild;
    const move = (e) => {
      const r = track.getBoundingClientRect();
      to(Math.min(Math.max((e.clientX - touch.grip - r.left) / (r.width || 1), 0), 1).toFixed(5));
    };
    track.addEventListener("pointerdown", (e) => {
      if (drag || touch || e.button !== 0 || track.ariaDisabled === "true" || document.elementFromPoint(e.clientX, e.clientY)?.closest(".track") !== track) return;
      track.setPointerCapture(e.pointerId);
      const r = knob.getBoundingClientRect(), off = e.clientX - (r.left + r.right) / 2;
      touch = { by: e.pointerId, of: own(), i, x: e.clientX, on: Math.abs(off) <= r.width, grip: Math.abs(off) <= r.width ? off : 0 };
    });
    track.addEventListener("pointermove", (e) => {
      if (!drag && touch?.by === e.pointerId && touch.of === own() && Math.abs(e.clientX - touch.x) >= SLOP) start(e.pointerId, i);
      if (drag?.by === e.pointerId) move(e);
    });
    track.addEventListener("pointerup", (e) => {
      if (touch?.by !== e.pointerId) return;
      if (!drag && !touch.on && touch.of === own() && track.ariaDisabled !== "true") { start(e.pointerId, i); move(e); } // a tap beside the knob brings it there
      touch = null;
      end(true);
    });
    for (const type of ["pointercancel", "lostpointercapture"]) track.addEventListener(type, (e) => { // the page scrolls with that finger, say
      if (touch?.by !== e.pointerId) return;
      touch = null;
      end(false);
    });
    track.addEventListener("mousedown", (e) => e.preventDefault()); // a tap leaves the keys with the editor
    track.addEventListener("keydown", (e) => {
      if (e.ctrlKey || e.metaKey || e.altKey || track.ariaDisabled === "true") return;
      if (e.key === "Escape" && drag) { e.preventDefault(); e.stopPropagation(); end(false); return; }
      const what = KEYS[e.key];
      if (!what) return;
      e.preventDefault();
      e.stopPropagation(); // the arrows are not the editor's here
      if (drag ? drag.by !== "key" || drag.i !== i : e.repeat) return;
      if (!drag) start("key", i);
      to(what);
    });
    track.addEventListener("keyup", (e) => { if (KEYS[e.key] && drag?.by === "key") end(true); });
    track.addEventListener("blur", () => { if (drag?.by === "key") end(true); });
    return { row, name, track };
  };

  return ({ field, slides, range: [lo, hi], still }) => {
    if (drag && (drag.of !== own() || still || !slides[drag.i])) end(true); // the page went to another cell
    while (all.length < slides.length) all.push(add(all.length));
    ui.hide(el, !slides.length);
    all.forEach(({ row, name, track }, i) => {
      const slide = slides[i];
      ui.hide(row, !slide);
      if (!slide) return;
      const [at, text] = slide, part = slides.length > 1 ? NAMES[i] ?? String(i + 1) : "";
      ui.setText(name, part);
      ui.hide(name, !part);
      track.style.setProperty("--at", at);
      track.tabIndex = still ? -1 : 0;
      Object.assign(track, { ariaLabel: `${field} ${part}`.trim(), ariaValueMin: lo, ariaValueMax: hi, ariaValueNow: text, ariaDisabled: String(!!still) });
    });
  };
}
