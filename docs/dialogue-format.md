# Dialogue writing format and Ink / Yarn / Twine import

Issue #161. Code: `game/dialogue_text.mojo` (parse, write), `scripts/dialogue_import.py` (importers),
`scripts/dialogue_paths.mjs` (records how a story plays in its original runtime). Test: `tests/dialogue_text.mojo` and the
importer selftest and `--check` (`pixi run -e wasm test-dialogue`). The graph it builds is ludens-core's
`gameplay/dialogue.mojo` `DialogueGraph`.

## The format (`.ldlg`)

```
var gold = 12
=== greet
merchant: Welcome, traveller.
merchant: Need anything? #shop.ask
* Buy a sword ? gold >= 10 ~ gold += -10 -> bought
* Ask about the war -> war
* Leave -> END
=== bought
merchant: A [em]fine[/em] choice.
~ sold = 1
-> END
=== war
Dark times.
```

| line | meaning |
|---|---|
| `var name = n` | (before the first section) a flag's starting value |
| `=== name` | a section; `start_of(name)` is its first line |
| `speaker: text` | a line; without `speaker:` the speaker is `narrator`. Text may hold rich-text markup (`docs/rich-text.md`) |
| `* text ? flag op n ~ flag = n -> target` | a choice of the line above: one condition (`==`, `!=`, `>=`, `<`, `>`, `<=`), one effect (`=`, `+=`), a target section or `END`; without `->` it goes to the next line |
| `-> target`, `~ flag = n` | after a line without choices: where it goes and what it sets |
| `#key` at the end of a line or choice | its localization key; otherwise `<prefix>.<section>.<n>` and `<prefix>.<section>.<n>.c<m>` |

A line without choices goes on to the next line of its section through a choice keyed `dlg.continue`; the host shows it
as "continue" or advances by itself. Speakers are keys `speaker.<name>`. `DialogueScript.keys`, `texts` and `contexts`
are the source strings for translators (#158);
`source_po(script.texts)` is them as the `en.po` that `scripts/loc.py` hands out (`docs/localization-workflow.md`). One line per statement, so a merge conflict is one line.

`parse(text, prefix, flags)` raises with the line number on: an unknown target, a choice or step with no line above it,
a key used for two texts, a section twice, a bad condition or effect, choices and steps on one line. `write(script)`
prints the canonical text; `parse(write(s))` is `s` (`same`).

## Importers

`python3 scripts/dialogue_import.py ink|yarn|twee <source> -o <out.ldlg>`. Anything outside the mapped subset stops the
import with the line number (exit 2); nothing is dropped silently.

| | maps | refuses |
|---|---|---|
| Ink | knots, text lines with `Name:` speakers, `*` and `+` choices with `{condition}`, `[...]` suppression and echo text, choice bodies, diverts (`END`, `DONE`), `VAR` integers and booleans, `~ x = n`, `~ x = x ± n`, `~ x += n` | gathers, nested choices, stitches, glue, tunnels, threads, inline conditionals and sequences, printed variables, functions, `INCLUDE`, `LIST`, `CONST`. Once-only `*` choices become sticky (the graph has no visit counts) |
| Yarn Spinner 2 | nodes, `Name:` lines, `->` options with `<<if>>` and indented bodies, `<<jump>>`, `<<stop>>`, `<<set>>` (a number or the variable ± a number), `<<declare>>` | other commands, inline expressions, nested options, `<<if>>` blocks outside options, text after an option group |
| Twine (Twee 3, Harlowe) | passages, text lines, `[[text->Target]]`, `[[Target<-text]]`, `[[text\|Target]]`, `[[Target]]`, `(set: $x to n)`, `(set: $x to it + n)`, `(if: $x is n)[[[link]]]` | every other macro, printed variables. A `(set:)` shown with links goes on each link (refused when a link tests or sets that flag) |

A body or text that starts with a set before its first line is refused for passages and nodes, and goes on the choice
for Ink choice bodies and Yarn option bodies.

## How the importers are checked

`tests/data/dialogue/` holds the samples (`shop.ink`, `shop.yarn`, `gate.twee`, `vault.twee`), their imports
(`<name>_<kind>.ldlg`, checked by `--check` to be what the importer writes now) and paths. A path file is the start
section, the choices (indices among the open ones) and the lines shown. Every path was recorded by running the source in
its own runtime with `scripts/dialogue_paths.mjs`:

| source | runtime | command |
|---|---|---|
| Ink, Yarn | inkjs 2.4.0, @mnbroatch/bondage 4.2.4 | `NODE_PATH=... node scripts/dialogue_paths.mjs ink\|yarn <source> <start> <choices> <out.path>` |
| Twine | Harlowe 3.3.9 in Chromium: the script builds the story page and clicks its links | `node scripts/dialogue_paths.mjs twine <source> <start> <choices> <out.path> <harlowe format.js>` |

None of them is a dependency of this repo. `tests/dialogue_text.mojo` plays every imported script with the recorded
choices and compares the lines: 13 paths (3 Ink, 3 Yarn, 7 Twine), all the same. `vault.twee` has a link behind `(if:)`
that opens with exactly two keys, and all four link forms.
