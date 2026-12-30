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
close button), the panel's tabs (屬性, 物件, and 素材 with the page of one asset), 事件表, 對話, 資料表 with its drop
simulation, 路徑, 節點圖, 顯示與鎖定, 問題, 合併, 效能 and 說明, the menus and the timeline: every panel. A new one is
written in HTML. `ui/` stays what games draw their HUD with.

| File | What |
|---|---|
| `editor/bars.mojo` | the bars as data: each button's id, name, icon, place and tone, whether it is chosen, whether it is off |
| `editor/lists.mojo`, `editor/asset_view.mojo` | 物件 and 素材 as data: their rows, and which of them the page has; one asset's page |
| `editor/sheet_page.mojo`, `editor/line_ids.mojo` | 事件表, 狀態機 and 對話 as data, and a number for each line that it keeps while others come and go |
| `editor/curve_page.mojo`, `editor/graph_page.mojo` | 路徑 and 節點圖 as data |
| `editor/table_page.mojo` | 資料表 as data: the open tables, the grid of one, one cell; the rows a search, a sort and 問題 leave |
| `editor/drop_page.mojo` | 模擬掉落 of a cell as data, and one of its runs drop by drop |
| `editor/side_pages.mojo` | 顯示與鎖定, 問題, 合併 and 說明 as data (效能: `EditorMode._heat_json`) |
| `editor/menus.mojo` | an open menu as data: 更多, the ones of a long press, 保留／捨棄 |
| `editor/web/panel.mjs` | the layer over the canvas: asks the module, tells a press from a scroll, moves the lists |
| `editor/web/bars.mjs`, `editor/web/props.mjs`, `editor/web/lists.mjs`, `editor/web/asset.mjs` | the bars, 屬性, 物件 and 素材, one asset's page |
| `editor/web/sheet.mjs`, `editor/web/board.mjs` | 事件表, 狀態機 and 對話; a machine's states and transitions as a picture |
| `editor/web/table.mjs`, `editor/web/slide.mjs` | 資料表; the sliders of a cell that has a least and a greatest number |
| `editor/web/sim.mjs` | 模擬掉落 and the drops of one run |
| `editor/reasons.mojo` | why a command was refused, in a few words of the page's language; without one, 沒有成功 |
| `editor/web/curve.mjs`, `editor/web/graph.mjs` | 路徑; 節點圖 with its cards and wires, and a node's page |
| `editor/web/side.mjs` | 顯示與鎖定, 問題, 合併, 效能 and 說明 |
| `editor/web/menu.mjs`, `editor/web/time.mjs` | the open menu; the timeline while playing |
| `editor/web/rows.mjs` | a long list: the page has only the rows near those on screen |
| `editor/web/controls.mjs` | what the pages are made of: buttons with an icon, cells with a value, the bar with − and ＋, a text field |
| `editor/web/icons.mjs` | the icons; `scripts/assets/make_editor_icons.py` writes it together with `editor/icons.mojo` |
| `editor/web/panel.css` | the look of all of them |

- Module to page: `GameMode.page_panel()` returns what is on the screen as JSON (`app_page_panel`, `game.pagePanel()`): dp and
  text scale, the open menu (`menu`: its rectangle, name and items in groups) and the timeline while playing (`time`), the bars (`EditorMode.bars`), and the page of the panel that is up (`page`,
  which `is` one of `props`, `entities`, `assets`, `asset`, `sheet`, `table`): its rectangle, and for 屬性 each field's lowest and highest value
  with its limits and the material, for the lists some of their rows, for one asset its values, its report and the points of
  its two views. Rectangles are canvas pixels. "" means there is nothing to draw. The page asks once a frame and touches the
  DOM only when the text changed. The text does not grow with the scene: 3460 bytes in 1.6 ms for 屬性 with 9922 bodies
  selected, 4251 bytes in 0.09 ms for 物件 with 10,007 bodies (native build).
- While a menu is open everything behind it is `inert`: no tap, no key, nothing for a screen reader. The button that had the
  focus gets it back.
- Every 30 frames while playing the page sends `took <ms>`, what its script took in a frame: 效能 lists it as 面板. The
  browser's own layout and paint are not in it.
- Arrows of a machine and wires of a graph that join no neighbours run in the spaces between the cards, each at a height of
  its own; the space grows with their number, up to 40 dp.
- Page to module: lines, through `game.pageLine(line)` (`app_page_line`, `GameMode.page_line`). The 屬性 tab sends the ones
  the command line takes (`nudge_body x 0.50`, `set_body static 1`, `material_set mat1 color 0.90 0.80 0.80`). The editor
  queues them as it queues a tap on a control it draws, so undo, the journal and the command line see every change. A button
  of the bars sends `press <id>` (`press sphere`, `press undo`), and `EditorMode.press` alone says what it does: a tool or a
  tab changes the editor, not the scene, and 復原 or 試玩 goes on to the command. An id names what the press does, not where
  the button is: a way back is `to_` and the page it leads to, 暫停 is `pause` or `page_pause`. So a press on a button that
  is off, or that went away since the page drew it, does nothing, and never what stands in its place now. The lines do not
  go through the console: it refuses them after its 4096th, and a release build has none.
- The value between - and + on 屬性 is a text field: a number typed there is `set_body <field> <value>` for the whole selection, or
  `material_set`. What is no number, or outside the field's limits, sends nothing and stays there marked in red.
- The colour picker of a material (`editor/web/colour.mjs`) sends `tint open` and `tint close`; in between the selected bodies show
  the material's own colour. A finger on it sends `tint <r> <g> <b>` (linear) as it moves: the scene is drawn with it, and nothing
  else changes. When it lifts, one `material_set <name> color` is the undo step, then `tint end`. An undo, another tab or a cancelled
  touch ends the drag without a line.
- A menu lies over everything: while one is open, a touch beside it goes to the canvas, and the module closes it. Its items send
  `press <id>` too (`press menu_delete`); one that is off, or that the menu no longer has, does nothing. A finger on the timeline
  sends `scrub <frame>` as it moves and `scrub end` when it leaves: play holds in between, and the drag is one `seek` line of
  the journal. The page also sends the end when a menu opens over that finger, or play stops.
- One frame, one page: when a press, a key or 復原 opens or closes something, the frame is laid out and drawn a second time
  (`EditorMode.step_input`), so that the bars, which the page reads after it, and what the module draws never show two
  different pages. A finger that was already down when the page changed does nothing until it is lifted: it may rest on a row
  of the module's page while another finger presses a button of the bars. The same when 復原 or another line changes the
  scene meanwhile: rows may have moved under it. And on the page: a finger on a button whose page goes away, or that a menu
  comes over, presses nothing when it lifts, even if the button is back by then.
- A row of a list is a button like any other: it sends `press entity 396` or `press asset assets/crate.glb`, the body's
  handle or the asset's path and never its place in the list. Two more lines change only what the page gets, so they are not
  journaled: `search <text>` from the field over 物件 or over a data table, and `view entities 120 60`, the 60 rows from the
  120th (`view cells` in a data table).
- A long list is as high as all its rows, and the browser scrolls it, but the page has at most 60 of them: those in view and
  more of the others where the list is going. When a fifth of these is used up it asks for others (`view`), and has them
  before the next picture. When the module wants a row in view (the body selected last, the top after a search) it says
  which, and the page scrolls. An asset's page starts at its top each time it is opened, by its row or by an import (`opens`
  goes up), and stays where it was while another tab is up. A slow phone that is flicked hard can be ahead of its rows for
  one picture; it then shows the lines between them (seen in 17 to 24 of some 230 pictures with the CPU slowed 4 times and
  10,007 rows).
- The search field is the browser's own: it opens the phone's keyboard, has a cursor and takes any input method. Its keys go
  no further, so Ctrl+Z there takes back letters. What an input method has not finished (ㄑㄧㄡ, qiu) looks for nothing yet,
  and a tap elsewhere drops it and does what it always does.
- The page keeps no editor state. What it keeps is what a tap means there: which value is chosen, the step size, which
  values are pinned while playing.
- What the module draws over these parts shows through them: a menu, and of the shell the console at the top of the window
  (`above`, added by `app_page_panel`) and the frame times (F3; `dim`: the parts fade there and still take taps). While a menu
  is open they take no taps: a tap beside the menu goes to the module, which closes it; on a button of the bars, a row or the
  timeline that is all it does. In photo mode and under the licences and consent screens there is none of them.
- A finger presses what lies under its middle. Chrome gives a thumb to the nearest element that takes clicks, so `panel.mjs`
  asks the page what is there, and gives the canvas a click listener: without one 609 of 9165 thumbs over the window went to
  a button though they were on the scene beside it. A button that is off lets the finger through to what is behind it.
- The browser scrolls the list. A press counts when the finger lifts on the button it went down on, so a thumb may roll
  and another finger may be down; a finger that stops the list after a flick presses nothing. With a mouse a list has a
  scroll bar: 6 dp wide in Chrome, the browser's thin one in Firefox, which has no way to set its width (the checks run
  in Chrome only). While one finger turns the camera the browser scrolls for no other, so `panel.mjs` moves the list
  itself. The other way round nothing can be done: while a finger scrolls the list, the page is told of no other finger
  until it lifts.
- `scripts/build_web.py --editor` puts every file of `editor/web/` into the page. When a script or the style sheet does not
  load, the start screen says so. A shell without a page (Android, `docs/native-shell.md`) shows the scene without the bars and
  the panel's pages: the editor is used in a browser.

Corners, gaps, colours and texts follow the rules at the top of `editor/web/panel.css` (README "Editor module").

`scripts/editor_panel_check.mjs` plays taps recorded from the module's own versions with real touches in headless Chrome: 132
steps over the buttons of the bars with what each one changed (`tests/data/editor_bars_taps.txt`), 116 taps in the 屬性 tab
with the 66 lines they send (`tests/data/editor_props_taps.txt`; the scene hash after each is compared with a page that got
only the lines), and 86 steps in 物件 and 素材 with their lines, the selection and the scene hash after each
(`tests/data/editor_lists_taps.txt`), and 339 steps in 事件表, 狀態機 and 對話 (`tests/data/editor_sheet_taps.txt`), 137
steps in 資料表 with its drop simulation (`tests/data/editor_tables_taps.txt`), 103 in 顯示與鎖定, 問題, 合併, 說明 and 效能 (`tests/data/editor_pages_taps.txt`), and 111 in 路徑 and 節點圖 (`tests/data/editor_graph_taps.txt`). It measures every control in 19 windows (at least 48 dp, none cut, none on another):
six sizes, and again with larger text, with a font of wide digits (each phone has its own), with the tools at the right,
beside a camera cut-out and with a mouse. In each it looks at 19 states of the lists and of an asset's page, at 18 of the sheet's, at 16 of the data tables' at 13 of the five small pages' and at 13 of 路徑 and 節點圖, compares names,
icons, colours and the points of the two views with what the module says, and checks the shape rules (corners only on buttons
that stand alone, no sentences). In a list of 10,007 bodies it jumps 40 times and flicks 8 times, and no row may be missing
in any frame; in the search field it types, with an input method too, and no key may reach the module. It flicks and stops
the lists, puts a thumb on 4042 places of the window, uses two fingers at once, a mouse, the console, the frame times and
photo mode, counts how often the bars change when a page opens (once), taps 4200 times in one session, and fails when these
parts cost over 0.5 ms of CPU per frame, with 413 bodies selected (0.24 ms measured), with 10,007 bodies in 物件 (0.19 ms) or
while playing (0.20 ms). On a slower machine the limit is as much higher as a fixed piece of work takes longer there (CI runs
on machines up to 1.7 times slower). It counts the cost once the browser has optimized the module, which takes a few seconds; before that
a frame costs 3.5 times as much. It takes 75 seconds and runs in `build-pages --check`; its first lines and those of
`scripts/editor_panel_lists.mjs`, `scripts/editor_panel_sheets.mjs`, `scripts/editor_panel_tables.mjs` and `scripts/editor_panel_look.mjs` (what lies on what) list the parts. In `tests/editor_layout.mojo` `bars_module` holds which buttons there are in
each state and what a press on each does, and `walk_module` presses 6000 buttons and rows at random, compares each frame with
the next; `tests/editor_lists.mojo` compares the rows sent
with a walk over every body and asset through 4400 random changes, and `tests/editor_sheet_page.mojo` the numbers of the
sheet's lines with where they went through 20,000 random edits.

A change in `editor/web/` needs no build: copy the file to `build/editor-web/` (or serve it from there) and reload.
