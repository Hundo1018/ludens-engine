// Bug reports in the page (ludens-engine #156, docs/playtest.md): on with `?report`. A button (F10 on a keyboard) stops the
// game at that frame, takes its picture, asks for one note and saves a `.ludensbug` file. A report opened
// or dropped on the page puts the game at its frame and holds it there, with the tester's note and screenshot beside it.
//
// The recording and the file are the module's (app/bug_host.mojo); this file is the button, the two panels and the files.

const CSS = `
/* below the corner, where games write, and the pad's top row; above the pad's stick */
.bug-ask,.bug-at{position:fixed;z-index:12;margin:0;left:calc(env(safe-area-inset-left,0px) + 12px);top:calc(env(safe-area-inset-top,0px) + 64px)}
body:has(>.bug-at) .bug-ask{display:none}
.bug-ask,.bug button,.bug label{font:600 14px system-ui;min-height:48px;padding:0 16px;box-sizing:border-box;border:0;border-radius:4px;
  background:#2b3a55;color:#e6e9ee;cursor:pointer}
.bug label{display:inline-flex;align-items:center}
.bug label input{position:absolute;width:1px;height:1px;opacity:0}
.bug button:focus-visible,.bug label:focus-within,.bug-ask:focus-visible,.bug textarea:focus-visible{outline:2px solid #9cc2ff;outline-offset:1px}
.bug button.main{background:#2f6fd6;color:#fff}
.bug{box-sizing:border-box;margin:auto;border:0;border-radius:4px;padding:16px;width:min(480px,calc(100vw - 24px));max-height:calc(100dvh - 24px);
  overflow:auto;background:#171b24;color:#e6e9ee;font:14px system-ui;text-align:left}
.bug::backdrop{background:rgba(0,0,0,.55)}
.bug h2{font:600 16px system-ui;margin:0 0 12px}
.bug img{display:block;max-width:100%;max-height:28dvh;margin:0 auto 12px;background:#000}
.bug textarea{display:block;box-sizing:border-box;width:100%;min-height:72px;margin:0 0 12px;padding:8px;border:1px solid #6b7688;border-radius:0;
  background:#0d0f14;color:inherit;font:16px system-ui;resize:vertical}
.bug .row{display:flex;flex-wrap:wrap;gap:6px}
.bug .row .gap{flex:1}
.bug p{margin:0 0 12px;text-align:left;white-space:pre-wrap;overflow-wrap:anywhere}
.bug .bad{color:#ffb4a8}
.bug.bug-at{margin:0;width:min(300px,calc(100vw - 24px));max-height:calc(100dvh - 76px)}
`;

const ZH = {
  ask: "回報問題", note: "發生了什麼事", save: "儲存", cancel: "取消", open: "開啟回報", go: "繼續",
  at: (n: number) => `第 ${n} 格`, fails: (e: string) => `下一格出錯：${e}`, differs: "重播結果和回報不同", build: (a: string, b: string) => `版本不同：回報 ${a}，這裡 ${b}`,
  bad: "無法開啟這個檔案", none: "還沒有可以回報的畫面", saved: (f: string) => `已儲存 ${f}`,
};
const EN: typeof ZH = {
  ask: "Report", note: "What happened", save: "Save", cancel: "Cancel", open: "Open report", go: "Continue",
  at: (n) => `Frame ${n}`, fails: (e) => `The next frame fails: ${e}`, differs: "The replay differs from the report", build: (a, b) => `Different build: report ${a}, here ${b}`,
  bad: "This file cannot be opened", none: "Nothing to report yet", saved: (f) => `Saved ${f}`,
};

export interface BugHook {
  bugRecord(window?: number, every?: number): void;
  bugFreeze(error?: string): void;
  bugShot(): Uint8Array | null;
  bugFinish(note: string): Uint8Array;
  bugLoad(bytes: Uint8Array): { same: boolean; end: number; note: string; build: string; here: string; sameBuild: boolean; error: string; screenshot: Uint8Array };
  bugHold(on?: boolean): boolean;
}

export interface BugView {
  /** Call after every frame: the picture comes a few frames after it was asked for. */
  afterFrame(): void;
  open(bytes: Uint8Array): void;
  last: { name: string; bytes: Uint8Array } | null;
}

export function mountBugView(hook: BugHook, opts: { lang: string; window: number; error: () => string }): BugView {
  const t = /^zh/i.test(opts.lang) ? ZH : EN;
  const el = <K extends keyof HTMLElementTagNameMap>(tag: K, text = "", cls = "") => {
    const e = document.createElement(tag);
    if (text) e.textContent = text;
    if (cls) e.className = cls;
    return e;
  };
  const style = el("style", CSS);
  document.head.append(style);
  hook.bugRecord(opts.window, 600);

  let gotShot: ((png: Uint8Array | null) => void) | null = null;
  let form: HTMLDialogElement | null = null, shown: HTMLElement | null = null;
  let opened = false; // `shown` is an opened report: it has the only button that lets the game run on
  let draft = ""; // a cancelled note, back in the next panel
  const ask = el("button", t.ask, "bug-ask");
  ask.addEventListener("click", () => want());
  document.body.append(ask);
  const quiet = (e: HTMLElement) => { for (const k of ["keydown", "keyup", "pointerdown"]) e.addEventListener(k, (v) => v.stopPropagation()); }; // typing is not play
  const picture = (png: Uint8Array) => {
    const img = el("img");
    const url = URL.createObjectURL(new Blob([png as BlobPart], { type: "image/png" }));
    img.onload = img.onerror = () => URL.revokeObjectURL(url);
    img.src = url;
    img.alt = "";
    return img;
  };
  const panel = (...parts: (HTMLElement | string)[]) => { // the small one beside the game
    shown?.remove();
    opened = false;
    shown = el("section", "", "bug bug-at");
    quiet(shown);
    shown.append(...parts);
    document.body.append(shown);
    return shown;
  };
  const row = (...parts: HTMLElement[]) => { const r = el("div", "", "row"); r.append(...parts); return r; };
  const button = (text: string, run: () => void, cls = "") => { const b = el("button", text, cls); b.type = "button"; b.addEventListener("click", run); return b; };
  const say = (text: string, bad = false) => {
    if (form || opened) { // beside what is open, not over it
      const at = form ?? shown!;
      at.querySelector(".told")?.remove();
      const p = el("p", text, "told bad");
      p.setAttribute("role", "status");
      at.querySelector("h2")!.after(p);
      return;
    }
    const p = panel(el("p", text, bad ? "bad" : ""), row(button("OK", () => p.remove())));
    p.setAttribute("role", "status");
  };

  const want = () => {
    if (form || opened) return;
    try { hook.bugFreeze(opts.error()); } catch { say(t.none, true); return; }
    const held = hook.bugHold();
    hook.bugHold(true);
    const shot = new Promise<Uint8Array | null>((r) => { gotShot = r; setTimeout(() => r(null), opts.error() ? 0 : 5000); }); // no frame is drawn: no picture
    void write(shot, held);
  };
  const write = async (shot: Promise<Uint8Array | null>, held: boolean) => {
    const d = form = el("dialog", "", "bug");
    quiet(d);
    const note = el("textarea");
    note.placeholder = t.note;
    note.value = draft;
    note.setAttribute("aria-label", t.note);
    const file = el("input");
    file.type = "file";
    file.accept = ".ludensbug";
    const pick = el("label", t.open);
    pick.append(file);
    const gap = el("span", "", "gap");
    const title = el("h2", t.ask);
    d.append(title, note, row(pick, gap, button(t.cancel, () => d.close()), button(t.save, () => { void save(); }, "main")));
    d.addEventListener("close", () => { draft = saved ? "" : note.value; d.remove(); form = null; ask.blur(); if (!keep) hook.bugHold(held); });
    let saving = false, saved = false;
    let keep = false; // a report was opened: it holds the game itself
    file.addEventListener("change", async () => {
      const f = file.files?.[0];
      if (!f) return;
      const bytes = new Uint8Array(await f.arrayBuffer());
      file.value = "";
      form = null; // the report's panel takes its place
      keep = view.open(bytes, d);
      form = d;
      if (keep) d.close();
    });
    const save = async () => {
      if (saving) return;
      saving = true;
      await shot;
      if (!d.isConnected) return; // cancelled meanwhile
      const bytes = hook.bugFinish(note.value.trim());
      const name = `report-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, "-")}.ludensbug`;
      const a = el("a");
      const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: "application/octet-stream" }));
      a.href = url;
      a.download = name;
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 10000);
      view.last = { name, bytes };
      saved = true;
      d.close();
      say(t.saved(name));
    };
    document.body.append(d);
    shown?.remove();
    d.showModal();
    note.focus();
    const png = await shot;
    if (png && d.isConnected) title.after(picture(png));
  };

  addEventListener("keydown", (e) => {
    if (e.code !== "F10") return;
    e.preventDefault(); // Firefox opens its menu bar
    if (!e.repeat) want();
  }, true);
  const isFile = (e: DragEvent) => Array.from(e.dataTransfer?.types ?? []).includes("Files");
  addEventListener("dragover", (e) => { if (isFile(e)) e.preventDefault(); });
  addEventListener("drop", async (e) => {
    const f = e.dataTransfer?.files[0];
    if (!f) return;
    e.preventDefault(); // else the page goes to the file
    if (form) return;
    view.open(new Uint8Array(await f.arrayBuffer()));
  });

  const view = {
    last: null as BugView["last"],
    afterFrame() {
      const png = gotShot && hook.bugShot();
      if (png) { gotShot!(png); gotShot = null; }
    },
    open(bytes: Uint8Array, from: HTMLDialogElement | null = null): boolean {
      let r;
      try { r = hook.bugLoad(bytes); } catch (e) { console.warn(String(e)); form = from; say(t.bad, true); return false; }
      const parts: HTMLElement[] = [el("h2", t.at(r.error ? r.end - 1 : r.end))];
      if (r.error) parts.push(el("p", t.fails(r.error), "bad"));
      if (!r.same) parts.push(el("p", r.sameBuild ? t.differs : t.build(r.build, r.here), "bad"));
      if (r.screenshot.length) parts.push(picture(r.screenshot));
      if (r.note) parts.push(el("p", r.note));
      const p = panel(...parts, row(button(t.go, () => { p.remove(); opened = false; hook.bugHold(false); }, "main")));
      opened = true;
      return true;
    },
  };
  return view;
}
