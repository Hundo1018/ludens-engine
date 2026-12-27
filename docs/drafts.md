# Drafts, merge and the autosave

Editor step 7 (#10): the scene is kept in the browser, handed to another editor as a file, and two people's edits are
merged. Nothing leaves the device: the cloud and turning a draft into a git PR are not built (the user chose
local-only on 2026-12-13, so moving to another device means moving the file).

Code: `editor/draft.mojo` (file format, merge), `editor/scene_apply.mojo` (a scene text into the editor),
`editor/editor_mode.mojo` (更多 > 匯出草稿 and 合併草稿, the merge panel, `autosave_due` / `save_state` / `load_state`),
`app/main.mojo` (the host side of the autosave), tests `tests/editor_draft.mojo` and the `step 7` module of
`tests/editor_layout.mojo`, cross-check `scripts/check_draft_merge.py`.

## Autosave

- The host asks `GameMode.autosave_due()` once a frame. The editor answers true after 30 frames with no change (at most
  600 frames of waiting under steady edits) and when the scene changed since the last save.
- It then calls `save_state()`, writes the bytes to the `auto` slot (`platform/save_store.mojo`: container, checksum, two-file
  write; OPFS in the browser) and, at the next start, `load_state()` puts the scene back (`autosave_on_start()`).
- A play, a replay, or an edit already made at start: nothing is saved, or the saved scene is not put over the edit.
- The slot holds at most 4 MiB. A bigger scene is not autosaved; a message says so once and names 匯出草稿.

## Draft file (`.ludensdraft`)

A save container (`encode_save`) around text: a header line, the lineage (hashes of the scenes this one descends from, at
most 16), the scene, and the rows of the base that differ from the scene (a delta; 0 KiB when nothing was shared).
A cut-off, flipped or foreign file is refused with the reason in the log, and the scene stays as it was.

## Merge

`更多 > 合併草稿` asks the host for a file. The base is the scene last shared (`ed.base_text`), used only when
the draft's lineage holds it; otherwise nothing is known of a common start and every differing row is a conflict.

Rules, the same as `ludens merge` (`scripts/scene_merge.py`, `docs/scene-format.md` §5) for the rows both handle: a row
changed on one side takes that side; changed the same way on both takes it once; changed two ways is a conflict. The unit
of a conflict is a body, a joint, a material or a draw material (`body.N.*`), a whole list for `sheet`, `curve` and `graph`.
One addition: bodies are numbered by position, so when a side added or deleted bodies, joints or materials and both
sides changed structure rows, the editor reports one conflict on the scene structure instead of merging "cleanly" into
a wrong scene (the python tool does that about 2 % of the time).

No conflict: the merge is in at once. Conflicts: the panel lists one row each with 目前 (the scene) and 草稿 (the file), a tap
takes the other one; 套用 puts the merge in, 全用目前 / 全用草稿 set every row.

The scene can be edited while the list is open. A tap on the page first compares again with the scene as it is now
(`EditorMode.refresh_merge`); 套用 that finds a new conflict, or an edit of a body whose conflict takes 草稿 (it goes back to
目前), shows the list again and puts nothing in until the next 套用.

A merge is one undo step (`Editor.scene_commit`): the scene before it is kept with its own history, base and lineage, and
undo puts all of it back. A merge that changes nothing makes no step. The selection is dropped when the bodies are not the
same ones. The journal has it as `draft_merge <sha256>`
(`editor/journal.mojo`): the merged text, which the editor keeps by that hash. A replay in the same editor gives the same
scene; a journal taken elsewhere, without the text, is refused at that line.

## Measured (2026-12-17)

- `tests/editor_merge.mojo` 25 checks: edits of every kind made while the list is open, new clashes, playing, undo and redo; 65
  merges among random edits with 263 undos and redos, each back at the same scene and handles (#487).
- `tests/editor_draft.mojo` 26 checks. 10000 bodies (10564 KiB of scene text): two edits merge in 1.76 s, a draft file is
  written in 0.75 s and read in 0.30 s.
- `tests/editor_layout.mojo` `step 7`: 20 checks. Save, cancel, half a file, a foreign file, a merge with no conflict
  (1.4 ms), one conflict with swap and 套用, no dialog while playing, autosave due on frame 30 after the edit, reload,
  an edit already made, half an autosave.
- `scripts/check_draft_merge.py`: against `ludens merge`, 500 cases of 40 bodies and 300 of 3 bodies (the same body edited
  on both sides in about a fifth): the same verdict and the same merged rows, 0 differences.
- `editor-web-check` in Chrome: edit, wait for the autosave, reload the page, and the scene the page saves is the text it
  saved before, byte for byte.
