# Input actions (#117)

A game reads actions (`jump`, `move`, `look`), never keys. The bindings are an asset; a player's changes are a separate, small
profile saved with the host's file storage and put over the defaults at start.

Code: `game/action_map.mojo` (map, rebinding, profile, input buffer), `game/controls.mojo` (the map to `GameInput` and the demo's `Intent`),
`game/game_input.mojo` (what `GameMode.step_input` reads),
`game/input_strings.mojo` (names of keys and buttons for prompts, as string tables), `app/controls.mojo` (`InputState` to `InputFrame`),
`app/profile.mojo` (profile through `os_file_*`), `shell/web/pad.ts` and `vpad.ts` (gamepad and on-screen pad events).
Asset: `game/data/demo.actions`, embedded in `game/demo_actions.mojo` by `scripts/gen_actions.py` (`pixi run -e wasm gen-actions`;
`lint` fails when the two differ).

## A game's own actions (#209)

A game names its actions in its own map and reads them by name; nothing in the host knows them.

```mojo
comptime MY_ACTIONS = """ludens-actions 1
action move stick deadzone=0.2
action attack button buffer_ms=120
action interact button
bind move.up key:KeyW
bind move.x pad:a0
bind attack key:KeyJ
bind attack mouse:0
bind interact key:KeyE
"""

struct MyGame(GameMode):
    def actions_text(self) -> String:
        return MY_ACTIONS

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        if input.pressed("attack"): ...         # also down / released / x / y / axis / buffer_ms
        var when = input.press_ms("attack")     # ms into this frame's window of input
        if input.pointer.pressed:               # canvas pixels, origin top-left; nx() / ny() are 0..1
            var ray = View(self.camera(), aspect).unproject(input.pointer.x, input.pointer.y, input.pointer.width, input.pointer.height)
```

- `GameMode.actions_text()` (game/mode.mojo): the map as text. The host parses it when the game starts (`Controls.for_game`) and puts a
  saved profile over it again (`ProfileStore.reapply`). "" (the default) is the demo map, so a game that does not override it runs as before.
- `GameMode.step_input(input, frame_dt)`: the host calls this one. `GameInput` (game/game_input.mojo) has every action of the map
  (`pressed`, `down`, `released`, `x`, `y`, `axis`, `buffer_ms`, `press_ms`, `presses`), the primary pointer (`PointerState`: `x`, `y` in canvas
  pixels, `width`, `height`, `nx()`, `ny()`, `down`, `pressed`, `released`, `press_ms`) and `intent`, the demo's reading of the same frame.
  The default `step_input` calls `step(input.intent, frame_dt)`, so a game that implements only `step` is unchanged; one that implements
  neither raises on its first frame. With the console open the game gets an empty `GameInput`. The batch runner (`game/batch.mojo`) passes
  `GameInput.from_intent`.
- `View.unproject(px, py, width, height)` (game/camera_view.mojo) is the ray under a pixel (from the eye for a perspective view, along the view
  direction for an orthographic one); `ViewRay.hit_plane` meets a plane with it, core `collision/world_query.mojo` casts it into the world.
  `View.screen(p, width, height)` is the other way. `tests/camera_view.mojo` checks that `unproject(screen(p))` passes within 1e-4 m of `p`.

### Event times

`press_ms` is when the press happened, in ms from the start of the window of input the frame consumes (the previous frame's start), so two
presses inside one 16.7 ms frame keep their order and spacing. The web shell sends every event through `app_input_at(..., t_ms)` with
`event.timeStamp` minus the time of the previous frame; a gamepad, polled once per frame, gets the time of the poll. An action bound to several
sources takes the earliest time of those that went down; a press with no time (an axis crossing its threshold, `app_input` without a time,
the Android shell today) reads 0; no press reads -1. The times are numbers the shell sends, not a clock the game reads, so a recorded input
replays with the same times. `tests/game_input.mojo` (native) and `tests/test_input.mjs` (wasm64 under node, `window.game.pressAt`) send
the same 7.5 ms press and read back 7.5.

### On the engine's ticks

A game on the engine's loop (`GameMode.tick_dt` > 0, docs/game-loop.md) implements `fixed_tick_input(input)` instead of `step_input`.
`FrameLoop.advance_input` passes each frame's `GameInput` through game/game_loop.mojo `InputLatch`: an action's `pressed` / `released`,
the pointer's `pressed` / `released` / `cancelled`, look deltas and raw touches go to the first tick after the frame that saw them, also when
that frame ran no tick (a 144 Hz display over a 60 Hz step), and to that tick only. `down`, sticks, the pointer position and the context are
the latest frame's. `press_ms` stays the time the press's own frame measured (the first press when several wait for one tick), and
`presses(name)` counts the presses that waited, so a button mashed faster than the tick rate loses none (`pressed` is true once). `take` in
one tick is not offered again in a later tick of the same frame, and the host applies every tick's `take` and context change once after the
frame. A pause drops what waits. `tests/frame_loop.mojo` section 7 checks 144 / 240 / 1000 Hz displays over 60 and 30 Hz steps: every press
counted once, look deltas summed to the pixel, a press and release shorter than a tick both seen, a 1 s frame's 8 ticks giving the edge to
the first only.

## Action map format

```
ludens-actions 1
action move stick deadzone=0.2 curve=1.0
action look look
action jump button buffer_ms=100
bind move.up key:KeyW
bind move.x pad:a0
bind move.y -pad:a1
bind look mouse:drag0
bind jump key:Space
bind jump pad:b0
```

| kind | value | slots | attributes |
|---|---|---|---|
| `button` | `down`, `pressed` (one frame), `released` | `main` | `buffer_ms` 0..1000, `trigger` press / hold / double / toggle, `hold_ms` (300), `window_ms` (250), `press` / `release` 0..1 (0.5) |
| `stick` | `x` right, `y` forward, each -1..1 | `up down left right` (keys, buttons), `x y` (axes) | `deadzone` 0..<1, `curve` > 0 |
| `look` | `x`, `y` in pixels | `main` | `invert_x`, `invert_y` on / off, `sensitivity` 0..20 (1) |

Every kind also takes `context=<name>` (below). An attribute left out is the behaviour from before it existed.

Sources are `device:code`. A leading `-` negates an axis (`-pad:a1`: the Gamepad API's y is down, a stick's forward is up).

| source | meaning |
|---|---|
| `key:KeyW`, `key:Space`, `key:ArrowUp` | a key, by DOM `KeyboardEvent.code` |
| `mouse:0`, `mouse:drag0` | a mouse button; pointer movement while that button is held (`look` only) |
| `pad:b0`, `pad:a0` | a button or axis of any gamepad (W3C standard mapping) |
| `vpad:b0`, `vpad:a0` | the same numbering on the on-screen pad (`shell/web/vpad.ts`) |

Errors name the line: `3: `Banana` is not a key name; use a DOM KeyboardEvent.code such as KeyW, Space, ArrowUp`.

## Wire format from the shell

| input | `app_input(kind, key, action, mods, x, y)` |
|---|---|
| keyboard | `KEY`, GLFW code, down / up |
| gamepad or on-screen pad button `b` of device `d` | `KEY`, code `400 + 20 d + b` (devices 0 to 2 gamepads, 3 on-screen pad) |
| axis `a` of device `d` | `AXIS` (5), `key = a`, `action = d`, `x = value` (wgpu-mojo `InputState.get_axis(d, a)`) |

Gamepad buttons are key codes so a press has an edge for free. Gamepads past index 2 are ignored.

## Raw touches (#10, step 2 of the A2 editor plan)

A game that recognizes its own gestures (the editor: drag to orbit, pinch to zoom and pan) says so with
`GameMode.touch_input` returning True. The shells then show no on-screen pad and send every finger through
`app_touch(app, id, action, x, y, t_ms)`: `id` as the platform numbers it, `action` 0 up, 1 down, 2 move, 3 cancel
(`ui/gesture.mojo` `TOUCH_*`), canvas pixels, `t_ms` into the coming frame's window (-1: not known). `app_touch_input`
tells a shell which way to go. Who sends what:

| shell | from | file |
|---|---|---|
| web | pointer events with `pointerType` touch, `pointerId` as the id | `shell/web/app.ts` `attachInput` |
| Android | `MotionEvent` pointers of `PadView` (down, pointer down, move, up, pointer up, cancel) | `PadView.java`, `w2c_android.c` (`EV_TOUCH`) |
| wasm2c, node | a touch script (`LUDENS_TOUCH_SCRIPT`, `scripts/touch_node.mjs`) | `shell/native/w2c_host.c` |

`game/touch.mojo` `TouchQueue` keeps a frame's events (at most 512; more are dropped and counted; a phase that does not
exist or a position that is not finite is refused) and hands them to the game as `GameInput.touches`, each timed on the
game's clock (the sum of the frames' dt, plus its offset in the frame), with `GameInput.touch_ms` the frame's end. Focus
lost (`app_release_input`) cancels every finger still down. `GestureRecognizer.touch(event)` follows each finger by id
(at most 10; an 11th, a second down for an id, a move or lift of an id that is not down are refused and counted) and
`tick(touch_ms)` reports what only time decides (a long press). Because each event is fed with its own time, a finger
down and up inside one frame is a tap, and the gestures do not depend on how a shell batched its events into frames.

A touch script (`tests/data/touch/*.txt`: `frame id phase x y t_ms`, a 7th field `raw` for events no touch screen
sends) is the shared test: native Mojo (`tests/editor_touch.mojo`), node and wasm2c (`w2c-host -- --touch`), Chrome
through real touch events (`editor-web-check`, CDP `Input.dispatchTouchEvent`) and the Android APK (`android-apk --
--wasm build/editor.wasm --run --touch ...`, the script played as `MotionEvent`s into `PadView`) must end on the same
gestures and camera.

## Analog sticks

A stick's analog vector `v` (length 1 is full travel, y forward) is shaped by the action's radial dead zone and response curve:
`m = |v|` clamped to 1; `m <= deadzone` gives 0; otherwise the length becomes `((m - deadzone) / (1 - deadzone)) ^ curve`,
direction unchanged. Keys give the unit steps -1, 0, 1 as before (W and D together are (1, 1), not normalised). The result is the larger of
the digital and analog vectors, so a keyboard and a pad do not add. The on-screen pad's stick is sent raw (`dead: 0` in
`DEFAULT_PAD`); the map's dead zone is the only one.

## Physical keys

A binding names the key's position, the DOM `code`. On an AZERTY keyboard the key labelled Z sits where QWERTY has W and the
browser reports `code = "KeyW"`, so `key:KeyW` moves forward on both. `shell/web/keys.ts` converts `code`, never `key`.

## Rebinding and the profile

`ActionMap.rebind(action, slot, binding, take)` replaces what the slot had on the binding's device (the gamepad bindings of
`jump` stay when its key changes). It returns the slots that already use the control (`move.up`, `jump.main`): with `take` False nothing
changes; with `take` True the control is removed from them. A key on a slot of another kind (a key on `move.x`) raises.

The profile lists only the slots that differ from the defaults, sources sorted:

```
ludens-profile 1
set jump.main key:KeyJ pad:b0 vpad:b0
```

`load_profile(text)` applies the rows it can and returns the ones it skipped (unknown action, slot or source, a control another slot
holds). The app writes `profile/actions.txt` after every rebind and requests it on its first frame; the result arrives through `os_poll`
within a frame or two.

`window.game` (docs/automation.md): `rebind("jump key:KeyJ")`, `rebind("move.up key:KeyI take")`, `resetBindings()`, `prompt("jump", "gamepad")`,
`axis(device, axis, value)`, `padButton(device, button, down)`. Exports: `app_rebind`, `app_bindings_reset`, `app_prompt`, `app_text_len`.

## Contexts (#197)

```
context gameplay
context menu over=gameplay block=move,look,fire
context console block=*
action confirm button context=menu
```

`context` rows come before the actions. The first one is always live at the bottom; an action without `context=` belongs to it. A map with
no `context` rows has one implicit context and behaves as before. `ActionMap.push_context(name)` puts a context on top (raises for an unknown
name, or when its `over=` context is not live); `pop_context()` takes it off (never the bottom one). An action is live when its context is
on the stack and no context above it names it in `block=` (`*` = every action under it). A blocked action reads as nothing held; if it was
held it reports `released` once. A button held when the stack changes, or pressed while it was blocked, is ignored until it is let go, so the
key that opened a menu does not act in it and the key that closed it does not act in the game. A game asks from its step with
`input.push_context("menu")` / `input.pop_context()`; the host applies the requests after the step (they hold from the next frame) and
`input.context` names the top one. The in-game console still gives the game an empty `GameInput` while it is open.

## Triggers, hysteresis, look settings (#197)

| `trigger=` | `down` | `pressed` |
|---|---|---|
| `press` (default) | while held | the frame it goes down |
| `hold` | once held for `hold_ms` | the frame it reaches `hold_ms`; a shorter tap does nothing |
| `double` | while the second press is held | a second press within `window_ms` of the first; a later one is a new first press |
| `toggle` | from one press to the next | each press that turns it on; `released` when the next press turns it off |

Timers advance by `InputFrame.dt_ms` (the frame's length; the host sets it from the frame's dt, a test leaves the 1000 / 60 default), so
the same inputs and frame lengths give the same states (`tests/input_triggers.mojo` replays 120 frames of all four twice, bit for bit).

`press=` / `release=` on a button bound to an axis are two thresholds: it goes down above `press` and lets go below `release`, and between
them it keeps its state, so a trigger resting near one value does not flicker. Without them both are 0.5 and the test is `> 0.5` as before.
They are attributes of the action, not of a `bind` row, so a rebind keeps them.

`invert_x`, `invert_y` and `sensitivity` scale a `look` action's pixels. A drag counts what the pointer moved while its button was
held: the first event of a pointer only places it (`InputState`), and what it moved in the frame before the press (a tap far from the
last one) is left out (`InputFrame.mouse_press_dx`). A shell that turns the camera with a virtual cursor sends the cursor's place before
the press, so the first drag on a touch screen loses nothing (`LookDrag` in `shell/web/pad.ts`, #379).

The player overrides `trigger`, `invert_x`, `invert_y` and `sensitivity` with `ActionMap.set_option(action, option, value)`, where
`toggle on` is `trigger toggle` and `toggle off` the map's own (hold-to-toggle for accessibility). The profile carries them as rows after
the bindings, only where they differ from the map: `set sprint.trigger toggle`, `set look.invert_y on`, `set look.sensitivity 1.5`. A profile
from before has no such rows and loads unchanged (`window.game.rebind("look.invert_y on")` sets one from a page or a test, and
`resetBindings()` puts settings back too); a bad value is skipped and named like a bad binding. `reset_options()` gives the map's back.

## Input buffer

`buffer_ms` on a button is passed to the game as `Intent.jump_buffer_ms` (for `jump`). The game keeps an `InputBuffer`: `press(window)`
when `Intent.jump` arrives, `take()` where the action can happen (it answers once), `age(dt_ms)` once per frame. The demo game
(`game/demo_mode.mojo`) buffers its jump: with `buffer_ms=100` a press in the 5 frames (60 Hz) before landing jumps on landing.
Its hash includes a pending press, and `save_state` (save version 2) stores it; `DemoMigrator` migrates version 1 saves with no
pending press. `game/data/demo.actions` ships `buffer_ms=100`, and the batch runner (`game/batch.mojo`, `SimInput.jump_buffer_ms`) takes the
same window from the map, so `ludens sim` and the wasm64 hook run the same buffered path. Turning the window on changed all 16 rows of
`tests/golden/sim_demo_table.txt` (the press at frame 0 is made while the ball is still falling and now fires on landing: 3 jumps per seed, not 2).

Every button action with `buffer_ms` now has its own buffer in the map: a press stays pending for `buffer_ms`, and the game takes it with
`input.take("fire")` (once; the host consumes it after the step) or reads `input.actions[i].buffered`. The demo game keeps its own
`InputBuffer` for `jump` as before, so its numbers do not change.

## Prompts

`prompt_text(map, loc, action, slot, device)` returns the name of the control that does the action on a device (`InputDevice.key`, `InputDevice.mouse`,
`InputDevice.pad`, `InputDevice.vpad`), "" when that device has none. Names come from `input_localizer()` (en and zh-TW; keys such as `input.key.space`,
`input.pad.b0`). The shell can fill `ActionMap.key_labels` with `"KeyW=Z"` pairs (from `navigator.keyboard.getLayoutMap()`) so an
AZERTY player sees Z; the shell does not do that yet.

## Not done here

- Swap on conflict; a rebinding screen; settings rows for `hold_ms` / `window_ms` (only the map sets them).
- The HUD hint (`hud.hint`) is still a fixed string; it does not use `prompt_text` yet.
- Gamepad right stick still turns the camera as a virtual mouse drag in `shell/web/app.ts`, not as an axis of `look`.
- Gamepad rumble, device hot-plug names, `navigator.keyboard.getLayoutMap()`.

## Checks

`pixi run -e wasm test-game` (`tests/action_map.mojo`, `game_controls`, `game_input`, `input_path`, `demo_mode`, `camera_view`), `test-pad`, `test-vpad`, `test-input`
(`tests/test_input.mjs`: the wasm64 app under node, axes, rebinding, profile restored by a second instance on the same storage).
