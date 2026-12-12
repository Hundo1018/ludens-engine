# Panel rendering: `ui/` in the module against page elements (#7)

Issue #7 asks what draws the editor's panels and the game's UI: the module itself through wgpu (`ui/`), or the
browser's page elements. The same content was built both ways and measured in Chrome and Firefox. Result: keep `ui/`
for both the editor and the game. The Chinese input method part of #7 is not measured yet (below).

## What was built

| | `ui/` in the module | page elements |
|---|---|---|
| Code | `editor/panel_spike.mojo` (`PanelSpikeMode`, a `GameMode`), `editor/spike/shell_game.mojo` | `scripts/panel_spike/dom.html` |
| Module | `build/panel-spike.wasm` (4,042,855 bytes) in the web shell, `scripts/build_web.py --spike` | none |
| Test | `tests/panel_spike.mojo` (5 checks, in `test-editor`) | `window.spike.state()` |

Both have the same content:

- **Inspector**: 200 editable fields in a scroll area, 50 of each kind: number and string (text field), bool
  (checkbox), vector (three text fields). Rows are 28 px. `ui/` builds only the rows in view; the page has all 200
  rows in the document.
- **Game HUD**: a health bar, a score label and a five-item menu with an eased highlight. The menu moves with ArrowUp /
  ArrowDown or the gamepad's d-pad (buttons 12 and 13) and confirms with Enter or button 0.
- **Scenes** (`?scene=`), each the same in both versions:
  - `static`: nothing changes.
  - `scroll`: the inspector scrolls 7 px a frame.
  - `typing`: field 1 gets one letter a frame and is emptied every 30 letters.
  - `menu`: the highlight moves down every 20 frames, and health and score change.

## How it was measured

`pixi run -e wasm panel-spike` (`scripts/panel_spike.py`) builds both and serves them. For each browser, version and
scene it opens a real 1280×720 window under Xvfb and measures 5 s with the frame rate limit off. It writes
`build/panel_spike.json`.

- **Chrome** 158 (Chrome for Testing), `--disable-frame-rate-limit --disable-gpu-vsync`, WebGPU on SwiftShader. The
  measuring script is `scripts/panel_spike.mjs`. It reports frames per second and, from CDP `Performance.getMetrics`,
  the renderer main thread's task time per frame. Layout and style time are counted separately.
- **Firefox** 162 through geckodriver 0.36 (`scripts/panel_spike_firefox.mjs`), with `layout.frame_rate = 0` and WebGPU
  on Mesa lavapipe. Firefox gives no main-thread metrics, so it has frames per second only.
- **Calls**: the shell page once more per scene with `?countcalls` (`shell/web/app.ts`, the same counters as
  `?selftest`). It counts wasm → JS `wgpu*` imports and browser WebGPU calls per frame.
- **Code size**: the module's name section (`llvm-nm -S`), summed per package.

The machine has 4 cores and no GPU. Headless Chrome loses its WebGPU device after a canvas draw, so headless runs
draw nothing. That is why every run uses a real window under Xvfb.

## Results

### Chrome: frames per second and main-thread time per frame

| scene | `ui/` fps | page fps | `ui/` ms | page ms | page layout + style ms |
|---|---:|---:|---:|---:|---:|
| static | 4382.7 | 39.4 | 0.128 | 0.129 | 0 |
| scroll | 2150.1 | 1676.2 | 0.356 | 0.275 | 0 |
| typing | 2010.1 | 523.1 | 0.377 | 1.608 | 0.133 |
| menu | 2192.5 | 1671.5 | 0.343 | 0.578 | 0.063 |

- In the `static` scene the page has nothing to draw, so Chrome makes few frames (39.4 fps).
- `ui/` main-thread time is mostly the wasm frame: script time is 0.262–0.289 ms in the three moving scenes.
- The page's typing frame costs 1.608 ms, 4.3 times the `ui/` frame. Most of it is not script (0.049 ms): it is the
  text field's own work in the browser.

### Firefox: frames per second

| scene | `ui/` fps | page fps |
|---|---:|---:|
| static | 258.0 | 61333.4 |
| scroll | 253.6 | 4668.0 |
| typing | 247.1 | 1018.6 |
| menu | 268.6 | 1133.6 |

- The `ui/` numbers in Firefox measure lavapipe, which draws the WebGPU frame on the CPU in Firefox's GPU process:
  about 3.9 ms a frame, about the same in every scene.
- With a real GPU this cost is mostly gone. These numbers are not a main-thread comparison.

### Calls per frame (`ui/`, both browsers the same)

| scene | `wgpu*` imports | browser WebGPU calls | draws | buffer writes |
|---|---:|---:|---:|---:|
| static | 23 | 19 | 3 | 3 |
| scroll, typing, menu | 25 | 21 | 3 | 5 |

A frame is one render pass with three draws: rectangles, text and the HUD. The two extra imports in a moving
scene are buffer writes.

### Module size

| part | bytes |
|---|---:|
| `ui/` text: `ui::sdf_font` 11,634, `ui::text` 755 | 12,389 |
| the rest of `ui/` (`ui::immediate` 10,417, `ui::batch` 7,489, `ui::loc` 3,007, image, scroll, draw) | 23,607 |
| `app::hud` (draws the HUD through `ui/`) | 16,278 |
| all code in `build/panel-spike.wasm` | 2,788,873 |
| font file loaded at run time, `NotoSansTC-Regular-24.lfont` | 6,516,944 |

- Text layout and the font code add about 12 KB to the module, and all of `ui/` adds about 36 KB.
- The large cost is the CJK font file, 6.5 MB, which is downloaded once and is not code.
- The page version uses the system's fonts, so it downloads no font.

## Decision

Keep drawing in the module with `ui/`, for both the editor and the game (#17). The editor GUI (#10,
`editor/gui_mode.mojo`) already works this way. The reasons, from the numbers above:

- **Main-thread cost.** In Chrome the main thread spends about the same time per frame on `ui/` as on the page while
  scrolling (0.356 against 0.275 ms). `ui/` costs less while typing (0.377 against 1.608 ms) and in the menu
  animation (0.343 against 0.578 ms).
- **One code path.** The same Mojo code runs in every shell (web, the native probe, Android). The page version would
  need an interface description protocol and a native widget implementation in every shell. It would also break rule 1
  (`README.md` "Rules"), because the shell would then know the editor's panels.
- **Calls are flat.** The `ui/` frame makes 23–25 `wgpu*` imports, whatever the panel holds.

What `ui/` costs, and what is still open:

- The 6.5 MB CJK font. A game that needs only Latin text ships a smaller `.lfont`.
- Input methods. `ui/` cannot take composed text by itself: it needs the host's text input imports (`os_text_input_*`,
  in the web shell's `os_host.mjs`; native and Android in PR #334) and a `GameMode` hook for the composition and the
  committed text. The Zhuyin and Pinyin check in #7 waits for that. In Chrome it can be simulated with CDP
  `Input.imeSetComposition`. A real input method needs a person at a device.
- Time in the GPU process is not in the main-thread numbers. Firefox on lavapipe shows that time, but not what a real
  GPU costs.

## Running it again

```
apt-get install -y mesa-vulkan-drivers xvfb       # a WebGPU adapter for Firefox without a GPU, and Xvfb
pixi run -e wasm panel-spike                       # builds, measures, prints the tables above
pixi run -e wasm panel-spike --no-build --window 3000 --firefox /path/firefox --geckodriver /path/geckodriver
```
