# ui/

Shared UI toolkit for the game and the editor (ludens-engine #17).

| Module | What |
|---|---|
| `geom.mojo` | `Rect`, `Insets` |
| `layout.mojo` | Flex-style rows and columns: fixed size, grow, shrink, padding, gap, align (start, centre, end, stretch, baseline), justify; measure + arrange |
| `focus.mojo` | Directional focus navigation (arrow keys, d-pad, swipe) with Android's weighted distance, optional wrap |
| `draw.mojo` | The draw list: fill, stroke, text run (with a `TextStyle`: kerning, tabular digits, outline, shadow), clip push / pop. No GPU object and no font; `DrawList.hash()` covers every field of every command |
| `immediate.mojo` | Immediate-mode widgets (`button`, `checkbox`, `slider`, `label`) on a `Ui`: ids by call order or by key (`push_id` / `pop_id`, #202), layers (`begin_layer`, `modal_layer`), pointer clicks (press and release on the same widget), Enter / Space, arrow-key focus movement with Android's rule, sliders keep Left / Right, disabled widgets, a `Theme` |
| `gesture.mojo` | Touch gestures: tap, double tap (off by default), long press, drag, pinch, cancel; thresholds in a `GestureConfig` (`from_dp` scales the slop by the screen density) |
| `scroll.mojo` | `ScrollState` / `ScrollState2`: drag, release (velocity from the last 100 ms), inertia with `friction`, snap points, overscroll with a critically damped return, anchoring by key (#201); `Ui.begin_scroll` / `end_scroll` is the scroll area |
| `toast.mojo` | `ToastQueue`: notices with priority and lifetime, at most N visible, a full queue drops its oldest low-priority notice and counts it (#213) |
| `chart.mojo` | `bar_chart`, `step_chart` into a `DrawList`, `chart_points` for a renderer that draws real lines (#213) |
| `color.mojo` | OKLab and OKLCh to and from sRGB and XYZ, `mix_oklab` (blends with an even middle), `heat_map` / `heat_map_table` (a dark-to-light map spaced evenly in OKLab, all in sRGB) for debug heat maps (#205). Measured in `tests/ui_color.mojo`: sRGB primaries within 4.7e-6 of the published OKLab values, round trip within 1.3e-6 over 4,913 colours, the map's 255 steps vary by less than 0.01 % |
| `screen.mojo` | `ScreenStack`: push / pop screens, modal screens keep the pointer and arrow-key focus, focus returns to the opener on pop, each screen keeps its focus, scroll slots and a state while covered (#202) |
| `testing.mojo` | Test helpers: parity hashes, `check_min_target(ui, min_px)` (widgets whose pointer area is too small) |
| `sdf_font.mojo` | SDF font (`.lfont` from `scripts/assets/convert_font.py`): glyph lookup, wrapping with real advances, glyph quads, a missing glyph draws a box and is counted, a software rasteriser with the fragment shader's arithmetic. `FontMetrics` is the atlas-free part a game can hold |
| `scale.mojo` | `UiScale` (reference resolution, text scale 0.5 to 2, safe-area insets) and `UiEnv` (what the host tells a game) |
| `loc.mojo` | `Localizer` / `StringTable`: dot-keys with context and maximum length, fallback chain, plurals, run-time switch, pseudo-localization, validation, glyph coverage check |
| `text.mojo` | UTF-8 decoding and greedy line breaking: spaces, CJK between-character breaks, closing / opening marks (kinsoku), over-long words, newlines; glyph widths come from a `GlyphMetrics` the caller supplies |

Tests: `pixi run -e wasm test-ui` builds `tests/ui_*.mojo` with the standard library only on the include path, which is
the check that this directory stands alone.

Rules (checked by `scripts/check_layout.py`):

- Mojo and Markdown only.
- Imports the standard library, `wgpu` and `ui` itself. Never engine packages, `app/` or `editor/`,
  so the directory can become a standalone library without changes.

Still to come with #17: IME.

Pointer and touch (#203): `Ui.hit_pad` makes a widget's pointer area larger than what it draws; `Ui.cancel_pointer()` lets go of a
pressed widget with no click when the platform cancels the press (the web shell sends `pointercancel` as its own action, `ACTION.CANCEL`,
and the app passes it to `GameMode.overlay` as a release off the canvas, to a game as `PointerState.cancelled`); `Ui.hover_ms(id)` and
`Ui.pointer_speed()` (with `Ui.dt_ms`) are what a game needs to decide when to open a tooltip. `GestureRecognizer.cancel(now_ms)` ends
a drag or pinch and makes no tap. The tuning panel (`game/tuning_panel.mojo`, 22 px rows) uses `hit_pad = 1` and `tests/game_table.mojo`
checks every control answers in 24 x 24 px (WCAG 2.2 target size). The web shell captures the pointer on a mouse press, so a drag that
leaves the canvas ends with its own release.

Text (#116): `batch.build_batch_font` turns text runs into glyph quads; `app/hud.mojo` draws them from the atlas after the
rectangles (so text is always above panels). Font file and license: `assets/fonts/`. Checks: `test-ui` (`ui_sdf_font`, `ui_scale`,
`ui_loc`), `test-game` (HUD layout at 100 to 200 % text), `font-same` (native against wasm64), `text-shot` (headless Chrome frames),
`test-font` (importer self-test, asset hash and license). Right-to-left shaping and complex scripts are not done: follow-up.

Typography (#198): `.lfont` v2 carries the cap height, the x height and the font's pair kerning for the Latin glyphs (3351 pairs in
the committed Noto Sans TC; `scripts/assets/otf_kern.py` reads GPOS `kern`). `DrawList.text_styled(rect, text, colour, size,
TextStyle)` turns on, per run: `kerning`, `tabular_digits` (0-9 take the widest digit's advance, centred), `outline_px` /
`outline_color` (the SDF edge moved outwards by that many pixels, up to the atlas spread: 4 px at 24 px text) and `shadow_dx` /
`shadow_dy` / `shadow_color`. `FontMetrics.measure` / `wrap` / `text_height` take the style's `flags()`; `ink_bounds` gives the
drawn glyphs' box and `baseline(size)` the distance from a run's top to its baseline, for `ALIGN_BASELINE` rows and optical
centring. A default `TextStyle` takes the old code paths: the rasterised text hashes and `DrawList.hash()` of plain text did not
change (`font-same`); the glyph quads gained a ninth float (the outline's bias), so their hash did. Kerning stays off by default:
turning it on changes the pixels of Latin text (`text-shot`, `font-same` would be re-recorded). Checks: `ui_typography`
(test-ui), `test-text-gpu` (lavapipe against the CPU model, every channel within 1 of 255 when measured).

Screens and keyed ids (#202): wrap the widgets of one data item in `ui.push_id(item_key)` / `ui.pop_id()` and their ids follow the
item, not the row: after a sort or an insert focus and a held press stay on the same item (`ui_screen`: Enter clicks item 20 after a
row is inserted above it; with call-order ids it clicks item 30). `ScreenStack.push(ui, id, modal, initial_focus)` / `pop(ui)` with
each screen drawn between `ui.begin_layer(id)` and `ui.end_layer()`: a modal screen keeps arrow keys and the pointer to itself,
closing it gives focus back to the opener, and a covered page keeps its focus, `scroll` slots and `state`. No transition looks:
animate with ludens-core's springs or tweens.

Scrolling (#201): a `ScrollState` is the scroll position of a list, a page or a map (`ScrollState2`); defaults are no inertia,
no snapping, no overscroll. `ui_scroll` checks: a 0.6 px/ms fling with `friction = 0.997` slows monotonically to rest at 258.07 px
(258.05 px when stepped at 240 Hz), snap points, a pull 200 px past the top resisted to 31.2 px and returned to the edge in 51
frames without passing it, an anchored row that stays at y 110 when 5 rows are inserted above it, and the scroll area (a drag of
60 px scrolls and clicks nothing, a tap clicks, a wheel notch is 40 px). `ui-same` compares a scroll hash on native and wasm64.
`list_box` keeps its row-based `top` and is not ported to `ScrollState`.

More widgets (#213): `Ui.tabs`, `Ui.dropdown` (the open list is modal; Escape, `KEY_ESCAPE`, or a press outside closes it),
`Ui.tooltip(id, text, delay_ms)` (hover, a held touch or keyboard focus; kept inside `Ui.screen`, the safe area), drag and drop
with `Ui.drag_source` / `Ui.drop_target` (pointer past `drag_slop`, or Enter on a source and Enter on a target: a gamepad completes
it; a drop over nothing is counted in `drag_cancels`). Popups are drawn by `Ui.end_frame()` after everything else. `ui_more_widgets`
(34 checks) drives each by mouse, touch and keys; `ui-same`'s widget hash of a screen without them is unchanged
(17460538233730063827).
