# Interaction design notes

Issue #206. These are the 24 terms from the December 2026 interaction review that the engine supports through
documentation instead of an API. Each term gets three short parts: what it means in a game, with an example; which engine
code helps; and when it does not apply. A checklist for new APIs follows.

## Space and memory

**Spatial continuity.** A thing on screen stays where the player last saw it, and moves there visibly instead of jumping.
Example: a menu that slides back to the item you came from. Helps: `ui/screen.mojo` (`ScreenStack` gives focus back to
the opener on pop and keeps each screen's scroll), `game/transition.mojo` (a fade or wipe between scenes instead of a
cut), core `procedural/` tweens. Does not apply: a deliberate cut, such as a jump scare or a hard scene change.

**Task resumption lag.** The time a player needs to pick a task up again after a break or an interruption. Example: a
returning player has forgotten their quest. Helps: `GameMode.on_suspend` / `on_resume(hidden_ms)` (decide what to
show after a long absence), `platform/save_meta.mojo` (`save_summary` text and a thumbnail on the load screen),
`docs/save-games.md`. Does not apply: arcade rounds that are short enough to restart.

**Cognitive offloading.** Keep information on screen or in the world, so the player does not have to remember it.
Example: a map marker for the next goal; a log of the last lines (`game/dialogue_view.mojo` `Backlog`). Helps: `ui/toast.mojo`
(`ToastQueue`), `game/captions.mojo`. Does not apply: memory is the challenge itself, as in a memory game.

## Acting directly

**Direct manipulation.** The player acts on the thing itself and sees the result at once. Example: drag an item into a
slot instead of picking "move" from a menu. Helps: drag and drop in `ui/immediate.mojo` (`drag_source`, `drop_target`,
with a keyboard and gamepad path), `ui/gesture.mojo`. Does not apply: actions with no visible object, such as a setting
that only affects networking.

**Affordance.** How a thing shows what can be done with it. Example: a door with a handle; a button that looks pressed
under the pointer. Helps: the hover, pressed and disabled states of `ui/immediate.mojo`, `Ui.hover_ms`, input prompts in
`docs/input.md` ("Prompts"). Does not apply: hidden secrets that are meant to be found.

**Gulf of execution.** The distance between what the player wants and the actions the game offers. Example: the player
wants to block and does not know the key. Helps: rebinding (`game/action_map.mojo`, `docs/input.md` "Rebinding and the
profile"), the input buffer (`buffer_ms`, `GameInput.take`) so an early press still counts. Does not apply: puzzles where
finding the action is the puzzle.

**Gulf of evaluation.** The distance between what happened and what the player can tell happened. Example: a hit with no
sound, flash or number. Helps: `GameMode.cues` and `positioned_cues` (`docs/audio.md`), `game/particles.mojo`,
`game/camera_shake.mojo` (`CameraShake`), `platform/haptics.mojo`. Does not apply: stealth, where hiding the result is
the design.

**Fitts's law.** The time to hit a target grows with its distance and shrinks with its size. Example: small close
buttons in a corner of a phone screen. Helps: `Ui.hit_pad` (a larger touch area than the drawn one),
`check_min_target` in `ui/testing.mojo`, `ui/legibility.mojo` for text size. Does not apply: aiming as a skill test,
where a small target is the point.

**Steering law.** Moving along a narrow path is slow, and it gets slower the longer and narrower the path is. Example: a
submenu that closes when the pointer leaves a thin strip. Helps: `Ui.pointer_speed` and `Ui.hover_ms` (wait before
closing), the modal dropdown of `ui/immediate.mojo`. Does not apply: a maze or a wire-loop game.

## Attention

**Change blindness.** A change the player does not see because it happened during a cut, a flash or a look away.
Example: an enemy appears while a menu was open. Helps: `game/transition.mojo` (`step_alpha` tells when a transition is
done), `ui/toast.mojo` for a lasting notice. Does not apply: a change that is hidden on purpose.

**Inattentional blindness.** A thing in plain view that is missed because the player is looking at something else.
Example: a health bar in a corner during a fight. Helps: `game/captions.mojo` (sound as text), `platform/haptics.mojo`,
cues. Does not apply: background details that are meant to be optional.

**Attentional capture.** A strong signal (motion, flashing, loud sound) takes attention whether the player wants it or
not. Example: a flashing reward pop-up during combat. Helps: `game/access.mojo` (`Access` reduce motion, flash limit
through `app/access_post.mojo`), the priority of `ToastQueue`. Does not apply: a real danger warning, which should
capture attention.

**Salience.** How much something stands out from what is around it. Example: the one door you can open is lit. Helps:
`game/access.mojo` high contrast, `ui/color.mojo` (`mix_oklab` for even contrast steps). Does not apply: a hidden-object
game.

**Visual weight.** How strongly an element pulls the eye, from its size, contrast and colour. Example: a "buy" button
heavier than "continue". Helps: the `Theme` of `ui/immediate.mojo`, `ui/color.mojo`. Does not apply: menus with one
option.

**Visual rhythm.** Repeated spacing and sizes that let the eye scan a screen. Example: an inventory grid with equal gaps.
Helps: `ui/layout.mojo` (gap, padding, align). Does not apply: a deliberately chaotic screen.

## Finding things

**Information scent.** Labels and hints that tell the player whether a path leads to what they want. Example: a tab named
"Controls" when the player looks for key bindings. Helps: `ui/loc.mojo` (`Localizer`, with context and maximum length per
key), the `tabs` widget. Does not apply: exploration where not knowing is the reward.

**Information foraging.** The player weighs how much effort a search costs against what it may find. Example: a long
list without sorting or search. Helps: `ui/scroll.mojo` (`ScrollState`, anchoring by key), keyed ids (`Ui.push_id`) so a
list can be sorted without losing focus. Does not apply: lists short enough to read at once.

**Progressive disclosure.** Show the common options first, the rest on request. Example: basic and advanced graphics
settings. Helps: `ui/screen.mojo` (`ScreenStack`), `tooltip` in `ui/immediate.mojo`. Does not apply: a setting the
player must see before playing (safety, accessibility presets).

**Semantic distance.** How far the player's words are from the game's. Example: the game says "mitigation" and the player
thinks "block". Helps: `ui/loc.mojo` string tables (labels live outside the code and can be changed without a build).
Does not apply: invented words that are part of the setting.

## Commitment and stickiness

**Premature commitment.** The game makes the player choose before they know enough. Example: a permanent class choice in
the first minute. Helps: save slots (`platform/save_store.mojo`) and a preview before a choice. Does not apply: a choice
that is meant to be made blind.

**Viscosity.** How much work a small change costs. Example: changing one binding means going through all of them again.
Helps: `ActionMap` rebinding one action at a time, `game/tuning.mojo` (live tuning without a build). Does not apply:
something that should be hard to change by accident (deleting a save).

## Who is in control

**Mixed-initiative interaction.** The player and the game take turns leading. Example: an assistant that suggests a
route, which the player may take or ignore. Helps: `GameInput.push_context` (input contexts per mode), core `ai/` for the
game's side. Does not apply: a game that is fully scripted or fully free.

**Adjustable autonomy.** The player sets how much the game does for them. Example: auto-aim strength; auto-play in a
dialogue (`DialogueView` `PlayMode.auto_play`). Helps: `game/access.mojo`, `game/action_map.mojo` look settings. Does not apply:
competitive modes where every player must have the same help.

**Trust calibration.** The player trusts an automatic system as much as it deserves. Example: a hit chance shown as 95 %
that misses too often feels like a lie. Helps: `docs/automation.md` (`game/batch.mojo`: run thousands of seeded games to
measure the real rate before showing a number), `platform/telemetry.mojo`. Does not apply: systems the player never sees.

## Checklist for a new API

- A setting the player can change is changeable while the game runs (a value read each frame), not only a compile-time
  seam. Example: `AccessPost` is chosen at compile time, so its passes cost a full-screen pass each even when the settings
  are off; the settings themselves are run-time values in `Access`.
- Count the files a change of one value touches. More than one (data file plus code) needs a reason.
- The API does not make the developer choose early what could be chosen later (a format, a layout, a backend).
- A new parameter's default is the current behaviour: `tests/golden/sim_demo_table.txt` and the other golden files do not
  change.
- The state can be stepped with a fixed tick and gives the same numbers on native and wasm64 (a test prints a hash on
  both, like `tests/test_rhythm.mjs`).
- The module gives state and arithmetic; the game draws. Nothing in `ui/` or `platform/` imports a game.
