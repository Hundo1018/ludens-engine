# Data tables, schemas and live tuning (#119)

Gameplay values live in table files, not in code. A table is a set of entries (weapons, enemies, recipes); each entry
has typed fields. A schema file declares the fields. `ludens check` fails the build on invalid data, naming the file,
the line and the column. This is the data shape ludens-core's rules framework (ROADMAP 17.70: attributes, tags, effects,
abilities, damage) reads.

Code: `game/table.mojo` (parse, validate), `game/tuning.mojo` (live edits, export), `game/tuning_panel.mojo` (the
panel), `scripts/gen_table.py` (typed accessors). Tests: `pixi run -e wasm test-tables`, `pixi run -e wasm tuning-web`.

## The table file

The scene row grammar (`docs/scene-format.md` §4): one `path = value` row per line, `#` comments, blank lines ignored.

```
ludens-table 1 schema 2
weapons.bow.ammo = arrows
weapons.bow.damage = 8
weapons.sword.damage = 12
weapons.sword.levels.1 = 5
weapons.sword.levels.2 = 10
weapons.sword.tint = 0.5 0.5 0.75
```

- The first row is the header: grammar version `1` and the schema version the file was written for. A different
  schema version is an error that says so (`upgrade the table`); there are no automatic upgrades yet (§9 of the scene
  format).
- The key is `<table>.<entry id>.<field>`. An entry id is letters, digits, `_` and `-`; `schema` is reserved.
  `<table>.<entry> = +` declares an entry whose fields are all at their defaults.
- A list field has one row per element: `<table>.<entry>.<field>.<index>`. The index is a number >= 0 and elements are
  ordered by its numeric value (`2` before `10`; `2.5` between `2` and `3`), so an element can be inserted without
  renumbering. Two indexes with the same value are an error.
- The file name is the table name: `weapons.table` holds table `weapons` and sits beside `weapons.schema`.
- Because each value is one row with its whole key, a diff or a merge works on rows exactly as for a scene, through
  the same key-wise merge driver (`ludens merge`, `scripts/scene_merge.py`, scene format §5). See "Merging" below.

Values use the lexical forms of the scene format (§3a): `true` / `false`, numbers, `"strings"` with `\"`, `\\` and `\n`
as the only escapes, words, `@<16 hex digits>[:name]` for an asset, `none`, and `?` (a value still to be filled, always an
error in a table).

## The schema file

```
ludens-schema 1
weapons.schema.version = 2
weapons.schema.damage.kind = integer
weapons.schema.damage.required = true
weapons.schema.damage.min = 0
weapons.schema.damage.max = 100
weapons.schema.reach.kind = real
weapons.schema.reach.default = 1.5
```

Rows are `<table>.schema.<field>.<attribute> = value`, plus `<table>.schema.version`. Field order is the order in which
a field first appears; accessors and the panel use it.

| kind | value in the table | attributes |
|---|---|---|
| `boolean` | `true`, `false` | |
| `integer` | `-3`, `12` (a real like `1.5` is an error) | `min`, `max` |
| `real` | `2.25` (finite) | `min`, `max` |
| `vector` | `0.5 0.5 0.75` | `size` (2 to 16, required), `min` / `max` for each component |
| `enumeration` | one of the words in `values` | `values` (required) |
| `ref` | an entry id of another table | `ref = <table>` (required) |
| `asset` | `@9c1d22aa5e0b7f31:icon/sword` | |
| `string` | `"Short blade"` | |
| `list` | rows `<field>.<index>` | `of` = boolean, integer, real, enumeration, ref, asset or string; `min` / `max` / `values` / `ref` apply to the elements; `min_count`, `max_count` |

Every non-list field needs exactly one of `required = true` (no row is an error), `default = <value>`, or
`optional = true` (no row means `none`, and `none` is a legal value). A list is empty unless it is `required`. A
non-optional field written as `none` is an error. `doc = "text"` is kept for tools and ignored by the parser. The
schema is checked too: a default outside its own range, a list without `of`, a `min` above a `max`, an unknown
attribute and a field with no kind are errors that name `weapons.schema` and the line.

Changing a default or the meaning of a field means raising `version`; tables written for the old version then fail
with the two version numbers until they are upgraded.

## Validation

`ludens check` validates the scene, then every `*.table` under the project's table directory (`tables = "data"` in
`ludens.toml`, default `data/`). Every problem is reported, not only the first; the exit code is 1 if there is any.

```
data/weapons.table:6: weapons.sword.damage: `many` is not a whole number
data/weapons.table:16: weapons.axe.damage: 250 is above the maximum 100
data/weapons.table:17: weapons.club.damage: required field has no row
data/weapons.table:19: weapons.crossbow.ammo: `quivers` is not an entry of table `ammo` (data/ammo.table)
```

The format is `<file>:<line>: <table>.<entry>.<field>: <message>`. For a missing required field the line is the
entry's first row. For a list element the key includes the index. `tests/game_table.mojo` asserts the exact text of
each error kind, and `tests/test_tables.py` runs the same through `ludens check`.

Assets: `check_assets(tables, known, errors)` reports an `asset` value whose id is not in the list `known`. The asset
database (#12) does not exist yet, so `ludens check` checks only the lexical form of an asset reference.
Entity references (`#id`) are a scene concept; a table refers to another table's entries with `ref`.

## Typed accessors

`scripts/gen_table.py game/data/demo.schema --table game/data/demo.table -o game/demo_table.mojo` writes, for a table
`demo`: the struct `DemoRow` with one typed field per schema field (`Bool`, `Int`, `Float64`, `String`,
`List[Float64]` for a vector, `List[...]` for a list, `Optional[...]` for an optional field), an `enum Demo<Field>` for
each enumeration field (one case per word, `word()` and `from_word(text)`; a word that is a Mojo keyword gets a `_` at the
end, `-` becomes `_`), `demo_rows(table)`, `demo_row(table, id)`,
and the schema and table text as constants so a wasm64 module needs no file. The accessors refuse a table read under a
different schema than the one they were generated from. `pixi run -e wasm lint` fails when the generated file is not
what the generator writes. `game/demo_mode.mojo` reads `speed`, `jump_speed`, `jump_enabled`, `gravity_y` and
`look_sensitivity` through `DemoRow`. The game reads the table text baked into the generated `game/demo_table.mojo`, not
`game/data/demo.table` at run time (a wasm64 module has no file access). A table exported from the panel or edited with
`ludens tune` therefore has no effect on the game until `pixi run -e wasm gen-table game/data/demo.schema --table
game/data/demo.table -o game/demo_table.mojo` regenerates that file; `pixi run -e wasm lint` and `test-tables` fail
while the two disagree; with the default table the game's hash is unchanged (`test-game`).

## Live tuning

`Tuner` (`game/tuning.mojo`) wraps a loaded table:

- `set(entry, field, text)` checks one edit against the schema (kind, range, enumeration word, `none`) and queues it.
  It does not touch the table. A later edit of the same cell replaces the queued one (a slider drag is many edits).
- `apply()` commits the queue in order. The game calls it before each tick, so a value changes between ticks, never in
  one.
- `export_text()` returns the table file with only the changed rows rewritten, or inserted before the first row with a
  greater key. Every other byte, comments included, is copied. An edit set back to the loaded value writes nothing.

`TuningPanel` (`game/tuning_panel.mojo`) draws the panel with `ui/` widgets from the schema: a slider for an integer or
real with both `min` and `max`, a checkbox for a boolean, a button per word for an enumeration, a slider per vector
component; other fields are shown as text. The Export button makes `frame` return True.

- **Web**: F2 opens the panel over the game (`GameMode.overlay`, `app/main.mojo`). Export downloads `demo.table` through
  `app_take_export` and a link click in `shell/web/app.ts`. The shell now sends the pointer in canvas pixels (the page may
  show the 960 x 540 canvas smaller); before, it sent CSS pixels. Test: `pixi run -e wasm tuning-web`.
- **The editor** (tests/editor_live_table.mojo, tests/editor_table_slide.mojo): a cell whose schema has both `min` and
  `max` has a slider, one per component of a vector; a drag is one step of 復原. The scene's event sheet takes a number from a table cell with the word
  `$<table>.<entry>.<field>`, wherever a line takes a number:

  ```
  event 0
    when tick_mod $waves.first.every
    do spawn_sphere b 0 6 0 $waves.first.radius $waves.first.mass
  ```

  Play and `ludens run` put the cells' numbers in (`editor/table_words.mojo`). Only integer and real cells are numbers; a
  word whose cell is missing keeps the sheet from running, and the 問題 page names the line. While the game plays, the cell
  page (or `table_set`) sets a cell between two frames: from the next frame on the sheet has the new number, and its
  variables, states and `once` events go on. A value the line does not take (`tick_mod` 0) is refused and nothing changes.
  Going back along the timeline brings the table of that frame back. 停止 puts the table back and offers the changed cells with the
  changed bodies (保留, one undo step); 匯出 writes the `.table` file as it is at that moment. A bug report carries the changed
  numbers. A scene saved while playing has the table as it was before play. Adding, copying and deleting entries, opening and
  closing a table wait for 停止.

  Limits: the word is typed, there is no picker for it. A sheet that could not start (a cell with 0 for `tick_mod`) starts
  when the cell is put right at frame 0; later in the play it waits for the next 試玩. After a page reload the table's files
  have to be opened again before the sheet runs. When a table file on disk is not the one the scene was saved with, the scene
  loads, `ludens check` lists the lines that need it and `ludens run` refuses, naming the file.
- **Command line**: `ludens tune data/weapons.table sword.damage 14` runs the
  same `Tuner.set`, `apply`, `export_text` and rewrites the file.

## Measurements

Parse time, native build, `pixi run -e wasm test-tables` (a table of N entries with 2 rows each, schema `ammo`). Two
runs on a shared machine, so the range is the spread between them:

| entries | rows | bytes | parse ms | ns per row |
|---:|---:|---:|---:|---:|
| 1 000 | 2 000 | 49 595 | 1.7 to 2.6 | 840 to 1 300 |
| 10 000 | 20 000 | 525 784 | 17.6 to 21.5 | 880 to 1 070 |
| 100 000 | 200 000 | 5 557 595 | 199 to 239 | 1 000 to 1 200 |

The time per row stays within 30 % across a 100-fold size range inside one run. Not measured: the wasm64 build, and
tables with list or vector fields.

## Merging

`*.table` and `*.schema` files merge key by key through `ludens merge`, the driver scenes use (#125; `docs/scene-format.md`
§5). `ludens new` writes `.gitattributes` (`*.table merge=ludens-scene`, and `*.scene`, `*.rows`, `*.schema`), ignores
`*.conflicts` in `.gitignore`, and sets the driver in git config when the project is in a git work tree; in a repository
made later, `ludens merge --install` sets it.

- An edit on one side is taken; the same edit on both sides once; a value changed two ways is a conflict on that key.
- Rows the two sides insert at one place (a new entry each, list elements between the same two indexes) all merge;
  git's line merge conflicts on these.
- An entry is the rows `<table>.<entry>.*`. Deleting it on one side while the other changes or adds any row of it is a
  conflict on the entry, not a fragment left behind.
- Comments merge with the row after them; the header (`ludens-table 1 schema <n>`) is one more key.
- On a conflict the table keeps ours' value, so it still loads, and `<file>.conflicts` lists each key with its base,
  ours and theirs values. git marks the file as conflicted, and `ludens check` fails while the `.conflicts` file exists.

Two list elements given the same index value in different spellings (`2.5` and `2.50`) are different keys to the
merge; the table check then reports the duplicate index. Test: `pixi run -e wasm test-merge` (a `ludens new` project in
git, `data/weapons.table` edited on two branches: git's line merge conflicts, `git merge` through the driver keeps every
edit and the result passes `ludens check`; a real conflict leaves the `.conflicts` file and `ludens check` fails until it
is resolved).

## In the editor

The editor's 資料表 page (更多 > 資料表, editor step 14a) edits tables as commands of
`editor/command`, so each edit is an undo step and a journal line that `ludens script` replays:

- `table_open <schema path> <sha256> <table path> <sha256>`: both files under `data/`, one table name; the bytes are
  picked through the host's file dialog (a `.table`, then its `.schema`) and kept by SHA-256. The schema must parse;
  the table may have errors, which the page shows cell by cell.
- `table_set <table> <entry> <field> <value>`: one cell, checked as `ludens check` checks a row (kind, range, word);
  a value equal to the file's legal value drops the edit.
- `table_add <table> <id> [<id to copy>]`: a row at the end, with the values of another one (list elements too) or none. An id is
  1 to 64 ASCII letters, digits, `_` and `-`, not `schema` and not one the table has.
- `table_remove <table> <id>`: the row and what was edited in it. A row that comes back under a deleted id starts anew.
- `table_close <table>`.

The scene file keeps `table.<name> = <schema path> <sha> <table path> <sha>` and one `table_value.<name>.<entry>.<field>`
row per edited cell, `table_value.<name>.<entry> = +` for an added row (its values are rows of their own, so what it was copied
from may change or go) and `table_gone.<name>.<entry> = 1` for a deleted one; the table file itself is not written. 匯出 saves the
`.table` with the edits written into their rows (comments and order kept; a new field goes after the entry's last row, a new entry
at the end). In a merge of drafts an entry that one side added or deleted is decided whole. The model is `editor/table_edit.mojo`: 600
entries x 14 fields parse in 17–18 ms, sorting by a column takes 0.12 ms, and the page parses again only when a command
or a picked file changed the table.

## Drop simulation

On an integer cell's page, 模擬掉落 treats the column as a loot table's weights (`gameplay/inventory.mojo` `LootTable`)
and the cell's row as the drop a player wants. 1000, 1 萬 or 10 萬 runs from seed 1 each count the kills until that drop:
the page shows the median, the mean, 90 % and 99 % (the worst 1 %, a button that lists that run drop by drop).
Run `r` uses seed `seed * 6364136223846793005 + r * 1442695040888963407 + 1` (`run_seed`, so any run can be replayed alone), and a draw is `LootTable.roll`'s: one Pcg32 `next_u32` modulo the
weight total, one more for the count; the editor finds the entry by binary search over running sums instead of the walk.
A run stops at 100000 kills and is counted as not dropped. The page runs 100000 draws a frame, so a rare drop does not
stop the editor. 顯示 % shows each cell of the column as a share of its total. Neither changes the table or the journal.

## Not done here

- Upgrade functions between schema versions; a version mismatch is an error.
- `ludens tune` (the in-game panel) is not a command of `editor/command` and has no undo; the editor's 資料表 page is.
- Editing list elements in the panel or the editor page (they are rows in the file; the page shows a list's count).
- Checking asset references against the asset database (#12).
