# Dialogue presentation

ludens-core's `gameplay/dialogue.mojo` holds the conversation: nodes with a speaker key and a line key, choices with
conditions and effects, and the traversal state (node, done). This repo's `game/dialogue_view.mojo` (issue #216) holds how the current line
is shown: how many letters are visible, when auto play moves on, which lines skipping may pass, and the backlog. It gives
state only; the game draws the text box, the name plate and the backlog screen (with `ui/` or its HUD `DrawList`), and can
draw spoken lines through `game/captions.mojo` (`Captions.say`) to use the player's caption size and background.

## Letter by letter

`LineReveal.start(text, RevealConfig(chars_per_s, pause_short_ms, pause_long_ms))`, then `step(dt_ms)` each fixed step.
`visible_text()` (or `text[byte=:visible_bytes()]`) is what to draw; it never cuts a UTF-8 sequence.

- Every code point costs `1000 / chars_per_s` ms (a CJK character and a Latin letter both count one); spaces cost nothing.
- After `, ; :` and `、，；：` the next code point waits `pause_short_ms` more; after `. ! ?` and `。！？…`, `pause_long_ms`.
  Defaults: 40 a second, 120 ms, 300 ms. `chars_per_s = 0` shows each line at once.
- `add_pause(at, ms)` and `set_speed(from_cp, percent)` take code point positions.
- A line with markup (`[pause=400]`, `[speed=2]`, colours, variables: `docs/rich-text.md`) is parsed by
  `game.rich_text.parse` first; `LineReveal.start_rich(rt)` (or `DialogueView.show_rich`) then reveals `rt.plain` at the
  glyphs' own times, without the punctuation pauses above. Draw the first `visible()` glyphs of `rt` with
  `rich_text.layout`. `tests/game_dialogue_view.mojo` checks a line with a 400 ms pause and a speed change.
- `rich_text.Typewriter` is the smaller reveal for text outside a dialogue box: no press, no auto play, no backlog.
- `press()`: `Advance.revealed` (the rest of the line shows) or, when the line is already whole, `Advance.next`.

Times are integer microseconds from the line's start, so the same steps show the same letters on native and wasm64.

## Backlog, read lines, auto and skip

`DialogueView` combines a `LineReveal`, a `Backlog` and a `ReadSet`:

```mojo
var view = DialogueView()
view.show(node.speaker, node.line, loc.text(node.line), has_choices=node.count > 0)
# each fixed step and on the advance action:
if view.step(16) == ViewStep.next or (pressed and view.press() == ViewStep.next):
    ...  # advance the dialogue graph, then view.show(...) the next line, or view.end()
# after a choice: view.pick(choice.text)
```

| Mode | What happens once a line is whole |
|---|---|
| `PlayMode.manual` | nothing until a press |
| `PlayMode.auto_play` | `ViewStep.next` after `auto_base_ms + auto_per_char_ms * code points` (default 1000 + 50 ms each) |
| `PlayMode.skip` | a line already in the read set shows at once and is left after `skip_ms` (50); an unread line, or one followed by choices, sets the mode back to `PlayMode.manual` |

A press while auto or skip runs stops it. A line that is left is marked read and added to the backlog.

- `Backlog(capacity)` keeps the last lines as loc key ids (speaker, line, the choice picked after it or `NO_CHOICE`),
  oldest first. `encode()` gives bytes for `GameMode.save_state` (`LSBL`, version 1, 12 bytes a line); `decode` refuses
  anything else and then changes nothing.
- `ReadSet` holds the line keys seen. `rows()` writes one text row of ranges, `read 3-9 12 40-41`; `load_rows` reads every
  `read` row of a text and leaves other rows alone. Read lines belong to the player rather than to a save slot; the
  engine's profile has no game rows yet, so a game keeps this text in a file of its own or in every save.

## Measured

`tests/game_dialogue_view.mojo` (`test-game`): 37 checks.

- "Hello, world." at the defaults: 13 code points, 420 ms; 80 ms shows "Hel", the comma holds the line from 150 to 270 ms.
- "你好，世界。": 6 code points, 270 ms; the full-width comma holds from 75 to 220 ms; between 0 and 300 ms the visible bytes
  are always a multiple of 3.
- "abcd" with a 100 ms pause before c: 200 ms; then at 200 % speed: 150 ms.
- Auto play on "Auto line" (9 code points) holds 1,450 ms after the reveal. Skipping passes two read lines in 50 ms each and
  stops at the unread third and at a read line followed by choices.
- A 3-line backlog after 5 lines keeps the last 3; its bytes (48) round-trip; a wrong version is refused.
- 11 marks with one repeat give `read 3-9 12 40-41`; reading it back with `read x 5-2` gives the 10 ids and 2 bad fields.
