# Display settings (issue #215)

`game/display.mojo` holds what the player chooses about the picture; the host keeps it in the profile file
(`profile/actions.txt`) as `display <key> <value>` rows after the access rows, only for settings that differ from their
defaults.

| key | values | default | web |
|---|---|---|---|
| `window` | `windowed`, `fullscreen`, `borderless` | `windowed` | fullscreen (applied on the next key or tap: the Fullscreen API needs a gesture); borderless: DEV_UNSUPPORTED |
| `scale` | 50 .. 100 (percent) | 100 | the canvas keeps its size on the page and its backing store shrinks; the browser scales the frame up. The HUD is drawn at the same lower resolution |
| `vsync` | `on`, `off` | `on` | `off`: DEV_UNSUPPORTED (requestAnimationFrame always follows the display) |
| `fps` | 0 (no cap), 30, 60, 120 | 0 | supported |

The shell says what it can do with `app_display_caps(DISPLAY_CAP_*)` once at start. `app_display_set("<key> <value>")`
returns 0, DEV_INVALID (-3) for an unknown key or value, or DEV_UNSUPPORTED (-5) for a value the platform cannot apply, and
saves the profile. A profile written on another platform keeps the rows this one cannot apply at their defaults and counts
them as problems. `app_display` gives the settings as JSON, `app_display_gen` a counter the shell compares each frame to
apply a change, `app_display_reset` the defaults. `window.game`: `display(line)`, `displayState()`, `resetDisplay()`.

The fps cap is `FrameCap.due(now_ms, fps, refresh_ms)`: the shell calls `app_frame_due` on every display refresh and skips
`app_frame` when it is 0. Slots are 1000 / fps ms apart; a refresh takes the slot up to half a refresh early, so jitter does
not drop frames, and the slots restart after a gap of more than four slots or a clock that went back.

## Measured

- `tests/game_display.mojo` (`test-game`): 26 checks. 10 s at 144 Hz with +-0.5 ms jitter: cap 60 draws 600 frames with
  gaps of 2 or 3 refreshes, cap 30 draws 300 (gaps 4 to 5), cap 120 draws 1200; on 60 Hz caps 60 and 120 draw every refresh.
- `tests/test_display.mjs` (`test-display`, wasm64 under node): 16 checks: the web caps, -5 for borderless and vsync off,
  -3 for `fps 45` and `scale 40`, the profile rows, a second instance reading them, a desktop profile on the web.
- `pixi run -e wasm game-shot` (headless Chrome): `scale 50` gives a 480x270 backing store shown 960 px wide and a 480x270
  frame capture; `fps 30` ran 60 frames in 2,016 ms over 121 refreshes; reset returns to 960x540.

## Icons and the start screen

`scripts/assets/make_icons.py` makes every icon the shells use from one 1024x1024 PNG, `assets/icon/icon.png` (the
committed one is a placeholder drawn by `--make-source`; replace it with the game's art and run the script again):

| Output | Sizes |
|---|---|
| `shell/web/icons/icon-*.png`, `shell/web/favicon.ico` | 16, 32, 48, 180 (Apple touch), 192, 512, a maskable 512 (icon inside the 80 % safe zone) |
| `shell/web/manifest.webmanifest` | names the web icons, background and theme colour |
| `assets/icon/app.ico` | Windows: 16, 24, 32, 48, 64, 128, 256 |
| `shell/android/.../res/mipmap-*dpi/` | `ic_launcher.png` 48 .. 192 px, the adaptive `ic_launcher_foreground.png` (66 of 108 dp), `mipmap-anydpi-v26/ic_launcher.xml` |

Sizes are shrunk with a box average in linear light; the bytes depend only on the source, so CI runs
`make_icons.py --check` and fails when a committed icon is not what the source gives. The current set is 22 files,
97,235 bytes; a run takes about 12 s.

`shell/web/index.html` shows a start screen (`#splash`: the 192 px icon and "Loading" on the page colour) until the first
frame is drawn, and removes it when start-up fails or the browser has no WebGPU, so the error text shows. A program that
fills the window keeps it for one tap on a touch screen (`docs/editor-web.md`, "On a phone"). The Android
manifest names `@mipmap/ic_launcher`.

## Text size on Steam Deck

Valve's Steam Deck review asks that the smallest text be at least 9 px tall at 1280x800 and recommends 12 px.
`ui/legibility.mojo` checks a finished `DrawList`: `legibility(dl, metrics, w, h, min_px)` measures each text by its cap
height on screen and reports texts under `min_px` and texts or fills whose ink leaves the screen (`DECK_W`, `DECK_H`,
`DECK_MIN_PX`, `DECK_GOOD_PX`). A game runs it on its own HUD in a test, the way `tests/game_deck.mojo` does for the demo.

- `tests/ui_legibility.mojo` (`test-ui`): 5 checks: an 11 px font gives 8.1 px capitals and is reported; 9 px capitals
  need a 12.28 px font; ink and fills outside the screen are reported.
- `tests/game_deck.mojo` (`test-game`): the demo HUD at 1280x800 and 1280x720, UI scale 100, 150 and 200 %, English and
  Traditional Chinese: 13 checks, no problem, smallest capitals 15.64 px. The F2 tuning overlay is left out: it uses the
  5x7 dot font, which has no cap height to measure.

## A mode that fills the window

A `GameMode` whose `fills_window()` is True (the editor module, #10) is not sized by the display settings: the web
shell sets the canvas to the window's CSS size times `devicePixelRatio` (at most 8192 a side), calls `app_resize`, and
sends the density with `app_set_density(app, px_per_dp)` (canvas pixels per CSS pixel); it does so again on resize,
rotation and a `resolution` media query change. Android sends `AConfiguration_getDensity / 160` at start and on a
configuration change; wasm2c and node take it from the touch window (`LUDENS_TOUCH_WINDOW` `w,h,px_per_dp,l,t,r,b`).
The density reaches the mode as `UiEnv.px_per_dp` through `set_ui_env`, before each step and before `hud_key`, so a
layout in dp is the same physical size on every screen. A headless Chrome that only changes the device scale factor
fires no `resize` and no `resolution` change; `scripts/editor_web_check.mjs` dispatches `resize` itself.

## Not done here

Native shells (borderless, vsync off) are not built; the caps let them report it when they are. A Windows `.ico` is made
but nothing embeds it yet.
