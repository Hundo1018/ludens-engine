# The editor in a browser: site, scene files, the 屬性 tab as HTML

The editor module (README "Editor module") is published with the demo game's site (`scripts/build_pages.py`, on every push
to main):

| Address | What opens |
|---|---|
| `https://hundo1018.github.io/ludens-engine/editor/` | the editor on its demo scene |
| `.../editor/?scenefile=hall.scene` | a hall of 413 bodies and 20 materials (`scripts/editor_hall.py`) |
| `.../editor/?scenefile=hall.scene&panel=html` | the same, with the 屬性 tab drawn by the page |

It needs WebGPU and 64-bit wasm memory; a phone is held in landscape.

## `?scenefile=NAME.scene`

The page fetches `NAME.scene` from beside itself and hands its text to the module (`GameMode.reset`). For the editor it is
the scene the session starts from: not an edit, no undo step, and the base a draft is merged against. An autosave of an
earlier session still replaces it when it arrives.

## `?panel=html`: who draws the 屬性 tab

The editor draws its panels with `ui/`. With this parameter one of them, the 屬性 tab, is HTML over the canvas
(`editor/web/panel.mjs`, `editor/web/panel.css`), to compare the two ways on the same editor. Everything else on the
screen stays the module's: the scene, the rail, the top row, the tabs and the close button.

- Module to page: `GameMode.page_panel(on)` returns the tab's content as JSON (`app_page_panel`, `game.pagePanel()`): its
  rectangle in canvas pixels, dp and text scale, each field's lowest and highest value over the selection with its limits,
  and the material. "" means the tab is not up, and the page hides its panel. The page asks once a frame and touches the
  DOM only when the text changed.
- Page to module: only console lines, the ones the module's own tab sends (`nudge_body x 0.50`, `set_body static 1`,
  `material_set mat1 color 0.90 0.80 0.80`), so undo, the journal and the command line see no difference.
- The page keeps no editor state. What it keeps is which value is chosen, the step size and which values are pinned while
  playing. Pins of the two versions are not shared.

`scripts/editor_panel_check.mjs` sends the same 58 taps to both versions, side by side in headless Chrome, and compares the
journal and the scene hash after every one; it fails too when the page's version costs over 1 ms more per frame. It runs in
`build-pages --check`.

A change of `panel.css` or `panel.mjs` needs no build: copy it to `build/editor-web/` (or serve it from there) and reload.
