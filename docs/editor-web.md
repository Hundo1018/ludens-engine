# The editor in a browser: site, scene files, HTML panels

The editor module (README "Editor module") is published with the demo game's site (`scripts/build_pages.py`, on every push
to main):

| Address | What opens |
|---|---|
| `https://hundo1018.github.io/ludens-engine/editor/` | the editor on its demo scene |
| `.../editor/?scenefile=hall.scene` | a hall of 413 bodies and 20 materials (`scripts/editor_hall.py`) |

It needs WebGPU and 64-bit wasm memory; a phone is held in landscape.

## On a phone

A phone's browser keeps its own bars in landscape. A 360 dp phone then has about 280 dp of height left: an estimate from
the bars (status bar 24 dp, address bar 56 dp), not a measurement on a phone. Two things deal with it:

- The page opens with one button, 開始 (`endSplash`, `shell/web/app.ts`). A tap takes the whole page fullscreen and then
  locks it to landscape: browsers allow fullscreen only after a tap, and the lock only in fullscreen. Out of fullscreen
  again (the back gesture) the button returns, as 繼續, in portrait only. There is no button with a mouse, in a browser
  without fullscreen or after it refused, or in landscape when the page was opened from the home screen.
- Between the bars, in landscape, the editor works as it is: a rail button that has no room in the rail goes to the start
  of the top row, 試玩 first (`editor/a2_layout.mojo`).

A camera cut-out is reported apart from the resize to fullscreen, so the shell watches the safe-area insets themselves.

`scripts/editor_start_check.mjs <chrome> <url of the editor>` starts the page in headless Chrome as a phone's browser would
and checks all of this; it runs in `build-pages --check`. It has not run on a real phone.

## `?scenefile=NAME.scene`

The page fetches `NAME.scene` from beside itself and hands its text to the module (`GameMode.reset`). For the editor it is
the scene the session starts from: not an edit, no undo step, and the base a draft is merged against. An autosave of an
earlier session still replaces it when it arrives.

## Panels are HTML

An editor panel is HTML over the canvas, in `editor/web/`: `panel.mjs` builds it and `panel.css` gives its look. The module
draws the scene and what a finger drags in it. Decided 2026-12-23, after both versions of the 屬性 tab had been tried on a
phone: a change of a panel's look shows after a reload (0.1 s measured) instead of a build (3 to 5 minutes), and the browser
does the text layout, the scrolling and the clipping that `ui/` has to write itself. The 屬性 tab is HTML now. The rail, the
top row, the tabs and the other pages are still drawn by the module with `ui/`; they move one page per pull request, and the
same pull request deletes the module's version. A new panel is written in HTML. `ui/` stays what games draw their HUD with.

- Module to page: `GameMode.page_panel()` returns what the open panel shows as JSON (`app_page_panel`, `game.pagePanel()`):
  its rectangle in canvas pixels, a menu lying over it (`cover`), dp and text scale, each field's lowest and highest value
  over the selection with its limits, and the material. "" means no panel, and the page hides it. The page asks once a frame
  and touches the DOM only when the text changed. The text does not grow with the selection: 1143 bytes in 2.2 ms with
  9922 bodies selected (native build; the tab the module drew took 2.8 to 6.9 ms a frame there).
- Page to module: only command lines, the ones the command line takes (`nudge_body x 0.50`, `set_body static 1`,
  `material_set mat1 color 0.90 0.80 0.80`), through `game.pageLine(line)` (`app_page_line`, `GameMode.page_line`). The
  editor queues them as it queues a tap on a control it draws, so undo, the journal and the command line see every change.
  They do not go through the console: it refuses lines after its 4096th, and a release build has none.
- The page keeps no editor state. What it keeps is what a tap means there: which value is chosen, the step size, which
  values are pinned while playing.
- What the module draws over the panel shows through it: a menu that reaches over it, and the shell's console at the top of
  the window (`above`, added by `app_page_panel`). While a menu is open the panel takes no taps: a tap beside the menu goes
  to the module, which closes it. In photo mode and under the licences and consent screens there is no panel.
- The browser scrolls the list. A press counts when the finger lifts on the button it went down on, so a thumb may roll and
  another finger may be down; a finger that stops the list after a flick presses nothing. While one finger turns the camera
  the browser scrolls for no other, so `panel.mjs` moves the list itself. The other way round nothing can be done: while a
  finger scrolls the list, the page is told of no other finger until it lifts.
- `scripts/build_web.py --editor` puts `panel.css` and `panel.mjs` into the page. When one of them does not load, the start
  screen says which. A shell without a page (Android, `docs/native-shell.md`) runs the module without the 屬性 tab's content.

Corners, gaps, colours and texts follow the module's own pages (`editor/skin.mojo`; README "Editor module").

`scripts/editor_panel_check.mjs` plays `tests/data/editor_props_taps.txt` with real touches in headless Chrome: 116 taps
with the 66 lines they send, recorded from the 屬性 tab the module drew until then, and compares the scene hash after each
tap with a page that got only the lines. It measures every control at six window sizes, and again with larger text, with a
font of wide digits (each phone has its own) and with the tools at the right (at least 48 dp, none cut, none on another), and
checks the shape rules (corners only on buttons that stand alone, no sentences). It flicks and stops the list, uses two fingers at once, a mouse, the console and photo mode,
taps 4200 times in one session, and fails when the panel costs over 0.5 ms of CPU per frame with 413 bodies selected (0.2 ms
measured). It takes about 30 s and runs in `build-pages --check`; its first lines list the parts.

A change of `panel.css` or `panel.mjs` needs no build: copy it to `build/editor-web/` (or serve it from there) and reload.
