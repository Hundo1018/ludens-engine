// The timeline while playing: the frames so far along the scene's bottom. A finger on it goes to the frame under it: `scrub <frame>`,
// and `scrub end` when it leaves; play holds in between. Marks: the errors of a report, where play changed a value, the latest stop.
const bars = (frames, inset = 10) => frames.map((f) => `M${f} ${inset}V${56 - inset}`).join(""); // the timeline is 56 dp high

/** Returns what shows the module's state. */
export function mountTime(root, ui) {
  const el = ui.make("div", "time", root);
  el.hidden = true;
  const watch = ui.make("div", "watch", el), now = ui.make("b", "now", el), track = ui.make("div", "track", el);
  track.innerHTML = `<i class="line"></i><i class="gone"></i><i class="knob"></i><svg preserveAspectRatio="none" aria-hidden="true"><path class="stop"/><path class="tune"/><path class="error"/><path class="error dark"/></svg>`;
  track.setAttribute("role", "slider");
  track.setAttribute("aria-label", "時間軸");
  track.setAttribute("aria-valuemin", 0);
  track.tabIndex = 0;
  const [stop, tune, error, dark] = track.querySelectorAll("path");
  const next = ui.button(el, "", "", () => ui.line("press next_error"));
  next.innerHTML = ui.svg("warn");
  const count = ui.make("b", "", ui.make("span", "", next));

  let time = null, finger = null; // the one that drags; a second one does nothing
  const to = (e) => {
    const r = track.getBoundingClientRect();
    ui.line(`scrub ${Math.round(Math.min(Math.max((e.clientX - r.left) / (r.width || 1), 0), 1) * time.len)}`);
  };
  const end = () => {
    if (finger === null) return;
    finger = null;
    ui.line("scrub end");
  };
  track.addEventListener("pointerdown", (e) => {
    if (finger !== null || e.button !== 0 || document.elementFromPoint(e.clientX, e.clientY)?.closest(".track") !== track) return;
    track.setPointerCapture(e.pointerId);
    finger = e.pointerId;
    to(e);
  });
  track.addEventListener("pointermove", (e) => { if (e.pointerId === finger) to(e); });
  track.addEventListener("mousedown", (e) => e.preventDefault()); // a tap leaves the keys with the editor
  track.addEventListener("keydown", (e) => { // also what a screen reader's "more" and "less" send
    const at = { ArrowLeft: time.frame - 1, ArrowDown: time.frame - 1, ArrowRight: time.frame + 1, ArrowUp: time.frame + 1, Home: 0, End: time.len }[e.key];
    if (at === undefined || finger !== null) return;
    e.preventDefault();
    e.stopPropagation();
    ui.line(`scrub ${Math.min(Math.max(at, 0), time.len)}`);
    ui.line("scrub end");
  });
  for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) track.addEventListener(type, (e) => { if (e.pointerId === finger) end(); });

  let marks = "", size = "";
  return (s) => {
    if (!s.time || s.menu) end(); // it stopped, or a menu opened over it: that finger is done
    time = s.time;
    ui.hide(el, !time);
    if (!time) return;
    const place = `${ui.px} ${ui.t} ${time.rect}`;
    if (place !== size) {
      ui.place(el, time.rect);
      el.classList.toggle("narrow", time.rect[2] < 7 * time.rect[3]); // beside the panel in a small window: no room for words
    }
    size = place;
    ui.hide(watch, !time.watch);
    ui.setText(watch, time.watch);
    const at = `第 ${time.frame} 幀`;
    if (ui.setText(now, at)) now.style.setProperty("--w", ui.width(at).toFixed(2));
    track.style.setProperty("--at", Math.min(time.frame / time.len, 1));
    track.setAttribute("aria-valuemax", time.len);
    track.setAttribute("aria-valuenow", time.frame);
    track.setAttribute("aria-valuetext", at);
    const text = JSON.stringify([time.len, time.stop, time.tunes, time.errors]);
    if (text !== marks) {
      marks = text;
      stop.ownerSVGElement.setAttribute("viewBox", `0 0 ${time.len} 56`);
      stop.setAttribute("d", time.stop < 0 ? "" : bars([time.stop]));
      tune.setAttribute("d", bars(time.tunes));
      error.setAttribute("d", bars(time.errors.filter(([, bad]) => !bad).map(([f]) => f), 0));
      dark.setAttribute("d", bars(time.errors.filter(([, bad]) => bad).map(([f]) => f), 0));
    }
    ui.hide(next, !time.next);
    if (time.next) {
      const at = `${time.next[0] || "-"}/${time.next[1]}`, full = `下一個錯誤 ${at}`, says = el.classList.contains("narrow") ? at : full;
      if (next.ariaLabel !== full) next.ariaLabel = full;
      if (ui.setText(count, says)) count.style.setProperty("--w", ui.width(says, 400).toFixed(2));
    }
  };
}
