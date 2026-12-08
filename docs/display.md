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

## Not done here

Native shells (borderless, vsync off) are not built; the caps let them report it when they are.
