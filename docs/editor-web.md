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

An editor panel is HTML over the canvas, in `editor/web/`. The module draws the scene and what a finger drags in it. Decided
2026-12-23, after both versions of the 屬性 tab had been tried on a phone: a change of a panel's look shows after a reload
(0.1 s measured) instead of a build (3 to 5 minutes), and the browser does the text layout, the scrolling and the clipping
that `ui/` has to write itself. HTML now: the bars of buttons (the tools, the top row, the shapes, the panel's tabs and its
close button) and the 屬性 tab. The menus, the timeline and the other pages are still drawn by the module with `ui/`; they
move one page per pull request, and the same pull request deletes the module's version. A new panel is written in HTML.
`ui/` stays what games draw their HUD with.

| File | What |
|---|---|
| `editor/bars.mojo` | the bars as data: each button's id, name, icon, place and tone, whether it is chosen, whether it is off |
| `editor/web/panel.mjs` | the layer over the canvas: asks the module, tells a press from a scroll, moves the lists |
| `editor/web/bars.mjs`, `editor/web/props.mjs` | the bars, the 屬性 tab |
| `editor/web/icons.mjs` | the icons; `scripts/assets/make_editor_icons.py` writes it together with `editor/icons.mojo` |
| `editor/web/panel.css` | the look of all of them |

- Module to page: `GameMode.page_panel()` returns what is on the screen as JSON (`app_page_panel`, `game.pagePanel()`): dp and
  text scale, a menu lying over it (`cover`), the bars (`EditorMode.bars`), and while the 屬性 tab shows a selection its
  rectangle, each field's lowest and highest value with its limits, and the material (`props`). Rectangles are canvas pixels.
  "" means there is nothing to draw. The page asks once a frame and touches the DOM only when the text changed. The text does
  not grow with the selection: 3267 bytes in 1.7 ms with 9922 bodies selected (native build).
- Page to module: lines, through `game.pageLine(line)` (`app_page_line`, `GameMode.page_line`). The 屬性 tab sends the ones
  the command line takes (`nudge_body x 0.50`, `set_body static 1`, `material_set mat1 color 0.90 0.80 0.80`). The editor
  queues them as it queues a tap on a control it draws, so undo, the journal and the command line see every change. A button
  of the bars sends `press <id>` (`press sphere`, `press undo`), and `EditorMode.press` alone says what it does: a tool or a
  tab changes the editor, not the scene, and 復原 or 試玩 goes on to the command. An id names what the press does, not where
  the button is: a way back is `to_` and the page it leads to, 暫停 is `pause` or `page_pause`. So a press on a button that
  is off, or that went away since the page drew it, does nothing, and never what stands in its place now. The lines do not
  go through the console: it refuses them after its 4096th, and a release build has none.
- One frame, one page: when a press, a key or 復原 opens or closes something, the frame is laid out and drawn a second time
  (`EditorMode.step_input`), so that the bars, which the page reads after it, and what the module draws never show two
  different pages. A finger that was already down when the page changed does nothing until it is lifted: it may rest on a row
  of the module's page while another finger presses a button of the bars. The same when 復原 or another line changes the
  scene meanwhile: rows may have moved under it.
- The page keeps no editor state. What it keeps is what a tap means there: which value is chosen, the step size, which
  values are pinned while playing.
- What the module draws over these parts shows through them: a menu, and of the shell the console at the top of the window
  (`above`, added by `app_page_panel`) and the frame times (F3; `dim`: the parts fade there and still take taps). While a menu
  is open they take no taps: a tap beside the menu goes to the module, which closes it; on a button of the bars, a row or the
  timeline that is all it does. In photo mode and under the licences and consent screens there is none of them.
- A finger presses what lies under its middle. Chrome gives a thumb to the nearest element that takes clicks, so `panel.mjs`
  asks the page what is there, and gives the canvas a click listener: without one 609 of 9165 thumbs over the window went to
  a button though they were on the scene beside it. A button that is off lets the finger through to what is behind it.
- The browser scrolls the list. A press counts when the finger lifts on the button it went down on, so a thumb may roll and
  another finger may be down; a finger that stops the list after a flick presses nothing. While one finger turns the camera
  the browser scrolls for no other, so `panel.mjs` moves the list itself. The other way round nothing can be done: while a
  finger scrolls the list, the page is told of no other finger until it lifts.
- `scripts/build_web.py --editor` puts every file of `editor/web/` into the page. When a script or the style sheet does not
  load, the start screen says so. A shell without a page (Android, `docs/native-shell.md`) shows the scene without the bars and
  the 屬性 tab: the editor is used in a browser.

Corners, gaps, colours and texts follow the module's own pages (`editor/skin.mojo`; README "Editor module").

`scripts/editor_panel_check.mjs` plays taps recorded from the module's own versions with real touches in headless Chrome:
132 steps over the buttons of the bars with what each one changed (`tests/data/editor_bars_taps.txt`), and 116 taps in the
屬性 tab with the 66 lines they send (`tests/data/editor_props_taps.txt`; the scene hash after each is compared with a page
that got only the lines). It measures every control at six window sizes, and again with larger text, with a font of wide
digits (each phone has its own), with the tools at the right and beside a camera cut-out (at least 48 dp, none cut, none on
another), and checks the shape rules (corners only on buttons that stand alone, no sentences). It flicks and stops the list,
puts a thumb on 4042 places of the window, uses two fingers at once, a mouse, the console, the frame times and photo mode,
counts how often the bars change when a page opens (once), taps 4200 times in one session, and fails when these parts cost
over 0.5 ms of CPU per frame, with 413 bodies selected (0.22 ms measured) or while playing (0.15 ms). It counts the cost once
the browser has optimized the module, which takes a few seconds; before that a frame costs 3.5 times as much. It takes about
a minute and runs in `build-pages --check`; its first lines list the parts. In `tests/editor_layout.mojo` `bars_module` holds
which buttons there are in each state and what a press on each does, and `walk_module` presses 6000 buttons and rows at
random, compares each frame with the next, and now and then lifts a finger that rested on a row meanwhile.

A change in `editor/web/` needs no build: copy the file to `build/editor-web/` (or serve it from there) and reload.
