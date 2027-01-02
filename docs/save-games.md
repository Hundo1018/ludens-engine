# Save games (issue #122)

A game saves data (seed, scene, counters, body poses), not objects. The engine provides the container: slots, an
autosave slot, a profile kept apart from run saves, a version per save with a stepwise migration chain, a checksum, and a
two-file write that leaves the previous save loadable. Code: `platform/save_store.mojo` (format and store, standard
library only), `platform/file_cloud_save.mojo` (native files), `app/os_cloud_save.mojo` (browser storage through
`os_file_*`). The game's side is three `GameMode` methods (`game/mode.mojo`): `save_version`, `save_state`, `load_state`.

The payload is the game's. ludens-core's `gameplay/save.mojo` writes one that later builds can still read:
`SaveWriter` sections whose records are matched by field name (a field a newer build adds keeps its default), and
`save_bodies` / `load_bodies` for the pose and velocity of each dynamic body. Return its bytes from `save_state`; this
container then adds the slot, version, checksum and the safe write.

## File format

All integers little-endian. 30 header bytes, then the payload.

| offset | size | field |
|---:|---:|---|
| 0 | 4 | magic `4C 53 56 45` |
| 4 | 2 | `format`: the container layout, 1, or 2 (`SAVE_FORMAT`) when the save carries host data |
| 6 | 4 | `version`: the game's payload version, 1 or more |
| 10 | 8 | `generation`: counts the writes to the slot, starts at 1 |
| 18 | 4 | payload length |
| 22 | 8 | `checksum`: FNV-1a 64 over bytes 0-21 and the payload |
| 30 | n | payload; in format 2: host data length (4 bytes), host data, payload |

Host data is what the shell keeps beside the game's state: today the variables of player-made mods (`docs/mods.md`). A save
without any is written in format 1, byte for byte as before, so older builds still read it; an older build refuses a format 2
file as made by a newer build. The payload length counts everything after the header.

Every `format` version keeps the magic, `format`, payload length and checksum at these offsets, with the same checksum
coverage (bytes 0-21 and the payload). A build checks magic, length and checksum first and reads `format` only after the
checksum passes, so one damaged byte in `format` is a corrupt file (and the other copy is offered), not a "newer build"
refusal. A new format may add fields after offset 30 or change the payload encoding; it may not move these four.

## Version field and loading older saves

`version` is the game's. A build declares its current version (`GameMode.save_version`). A load returns the stored version:

- stored = current: `SaveStatus.ok`.
- stored < current: `SaveStatus.needs_migration`, and `needs_migration` is set on the event (it is also set on a `SaveStatus.backup_offered` event whose backup is older than the build). The game passes the payload through `migrate_payload(migrator, payload, stored,
  current)`, which calls the game's `Migrator.migrate(v, payload)` for v = stored, stored + 1, ..., current - 1. A missing
  step raises `save: no migration from version v to v+1`. Tested: a version 1 payload `[42]` becomes `[42, 3]` at version 2
  and `[42, 3, 7]` at version 3 (`tests/platform_save.mojo`).
- stored > current: `SaveStatus.newer`, no payload, the message `save version 5 is newer than this build (4); update the game to
  load it`. The slot is not marked writable, so this build cannot overwrite that save. A `format` greater than `SAVE_FORMAT`
  is refused the same way.

Versions of `format` (the container) and `version` (the payload) are separate: changing the header layout raises `format`,
changing what a game stores raises `version`.

## Corrupt or truncated files

A file is corrupt when: it is shorter than 30 bytes, the magic is wrong, the length is not 30 plus the payload length (cut short
or extended), or the checksum does not match. Each case has its own message (`truncated: 10 bytes, the header alone is 30`,
`not a save file (bad magic)`, `truncated or extended: ...`, `checksum mismatch`). The loader never returns a corrupt
payload, and never throws away a file.

- One file corrupt, the other valid: `SaveStatus.backup_offered`. The event carries the other file's payload, its version and
  generation, and a message naming the bad file and the fault. Nothing applies the backup by itself: the caller shows the
  message and decides.
- No valid file and at least one corrupt: `SaveStatus.corrupt`, no payload. The next save writes both files, so no corrupt file
  stays behind.
- Neither file exists: `SaveStatus.not_found`.
- A file larger than `max_payload` (default 4 MiB; the poll buffer is sized from it): the backend drops the result, and every load then waiting ends with `SaveStatus.corrupt` and a message naming `max_payload`. Those slots are not marked writable, since the unread file may be the newest save.
- Storage returns an error for a read: that file counts as corrupt with the message `the storage could not read it`.
- Storage reports a failed write: `SaveStatus.write_failed`, and the slot must be loaded again before the next save.

## Atomic write and backup

`os_file_*` has write and read only, no rename or delete. A slot is therefore two files, `<key>.0` and `<key>.1`, and a
save writes the file that does not hold the newest generation. A write that is cut off damages only that file; the other
holds the previous save, complete. A load reads both and takes the valid one with the higher generation. Tested by cutting
a write at every length from 0 to 33 bytes of a 34-byte file: the previous generation is offered each time.

A slot must be loaded before it is saved (`SaveStore.save` returns `None` and sets `last_error` otherwise), because the store
needs to know which file is free. Loading a slot first is also how a game lists its slots.

## Slots, autosave, profile

| API | key | files |
|---|---|---|
| `begin_load(slot, v)` / `save(slot, v, bytes)` | `run/<slot>` | `run/<slot>.0`, `run/<slot>.1` |
| `autosave(v, bytes)` | `run/auto` (`AUTOSAVE_SLOT`) | `run/auto.0`, `run/auto.1` |
| `begin_load_profile(v)` / `save_profile(v, bytes)` | `profile` | `profile.0`, `profile.1` |

Slot names are 1-32 of `A-Z a-z 0-9 - _`. The profile (settings, unlocks) is a separate slot with its own version and
generation: a corrupt run slot does not touch it (tested). Call `autosave` at a safe point, between ticks and not inside one.

## Suspend, resume and the autosave (#199)

The web shell calls `app_suspend(1)` when the page is hidden (`visibilitychange`) and `app_suspend(2)` on `pagehide`, and
`app_resume(hidden_ms)` when it is shown again. `app_suspend` lets go of every held key and calls `GameMode.on_suspend(reason)`;
a game that returns True (and has `save_version` > 0) gets its `save_state` written to the autosave slot right then. The
default `on_suspend` returns False: a game that never asked keeps its current behaviour. `on_resume(hidden_ms)` is where a game
decides whether to stay paused; the demo stays paused (it pauses in `on_suspend`).

The Android shell (`shell/native/w2c_android.c`) does the same on the activity's `onPause` (`app_suspend(1)` after
`app_wall_clock`) and `onResume` (`app_resume` with the time away). After `onPause` Android may kill the process without
another call, so the autosave is written there. CI (`scripts/android_apk.py --run`, the emulator job of
`.github/workflows/android.yml`) presses Home, checks that the autosave and metadata files are in the app's private
directory, comes back, then kills the process and launches it with the extra `ludens_restore`: the new process loads the
autosave to the hash logged at the suspend.

`SaveStore` refuses to write a slot it has not read, so the host reads the autosave slot once when the game starts (the payload
is not applied). `app_load_autosave` asks for it again and loads it into the game when the file arrives;
`app_load_autosave_state` reports 0 idle, 1 waiting, 2 loaded, -1 failed (no file, damaged, older version, or the game refused
it). `window.game`: `suspend(reason)`, `resume(ms)`, `loadAutosave()`, `autosaveState()`.

`tests/test_suspend.mjs` (`pixi run -e wasm test-suspend`): run the demo 93 frames, suspend, check that `saves/run/auto.0` is
written and 30 more frames change nothing; a second module instance on the same storage loads the autosave and reaches the
same state hash.

## Slot metadata for a load screen (#214)

`platform/save_meta.mojo` describes a slot without its save: `SlotMeta` holds the time it was written (`saved_at_ms`, the
host's Unix clock), the play time (`play_ms`), a summary the game writes (`GameMode.save_summary`, e.g. chapter and place) and
the size and checksum of a thumbnail. They live in files of their own beside the slot, so the save file's bytes and checksum
are the same with or without them:

| file | what | size |
|---|---|---|
| `<key>.0`, `<key>.1` | the save (unchanged) | 30 + payload |
| `<key>.m0`, `<key>.m1` | metadata, written to the same file number as the save it describes | 48 + summary (at most 1024 bytes, cut on a character boundary) + 8 |
| `<key>.t0`, `<key>.t1` | the thumbnail, RGBA rows, when the save had one | 8 + w * h * 4 + 8 (320x180: 230,416 bytes) |

`SaveStore.save_with_meta(slot, version, payload, meta, thumb, w, h)` and `autosave_with_meta` write them with the save (one
event once every file is written). `begin_load_meta(slot)` reads only the two metadata files; its event has `what ==
SavePart.meta`, `status` SaveStatus.ok and `meta`, or SaveStatus.not_found and an empty `meta` for a save written without metadata (every
save from before #214, or a plain `save`). It does not count as a load: `save` still needs `begin_load`.
`begin_load_thumbnail(slot, meta)` reads the pixels the metadata names; a thumbnail whose checksum is not `meta.thumb_hash`
(from another write) is refused. A cut metadata write leaves the other copy, which is listed instead; a plain `save` after a
`save_with_meta` leaves the older metadata in place, so compare `meta.generation` with the load's when that matters.

The host (app/main.mojo) writes metadata with every autosave on suspend: the time from `app_wall_clock(ms)` (the web shell sets
`Date.now()` before `app_suspend`), `play_ms` (game frames since the start, carried on from the autosave's metadata, read
when the game starts), and the game's summary. Thumbnails are off by default: `app_thumbnail_every(frames)` captures one every
`frames` drawn game frames (one extra scene draw and a readback each time), shrunk in the module to 320x180 by
`make_thumbnail` (cropped to 16:9 around the centre, box average, BGRA swapped); the next autosave carries the latest one.
`window.game`: `wallClock(ms)`, `thumbnailEvery(frames)`, `playMs()`, `autosaveMeta()` (`app_autosave_meta`, JSON).

Measured (`tests/platform_save_meta.mojo`, `pixi run -e wasm test-transport`, 20 checks): listing 10 slots, each with a
4,000-byte save and a 320x180 thumbnail, read 620 bytes (10 metadata files of 62 bytes) against 40,300 bytes of saves and
2,304,160 of thumbnails; the save file of a slot written with and without metadata is byte for byte the same.
`tests/test_suspend.mjs` checks the autosave's metadata (time, play time 1,550 ms after 93 frames, summary `arena, tick 93`,
no thumbnail file) and that a second instance reads it at start. `pixi run -e wasm game-shot` turns thumbnails on in headless
Chrome: `saves/run/auto.t0` is 230,416 bytes with 555 colours, `auto.m0` 71 bytes.

## Storage backends

| backend | where | notes |
|---|---|---|
| `MemoryCloudSave` | tests | in memory |
| `FileCloudSave(root)` | native | files under `root`; the write is done when the request returns |
| `OsCloudSave` | web (`app/os_cloud_save.mojo`) | `saves/<key>` in the origin-private file system. `os_file_write` sends no result, so the write ack means "queued", not "stored". `os_poll` is the host's one result queue: a clipboard packet seen by this backend is dropped and counted (`foreign()`) |

## The demo game

`DemoMode.save_state` version 1: seed u64, scene name (length u8 and bytes), yaw (Float64 bits) u64, tick u64, jumps u64,
paused u8, then the `EmbedWorld.save` blob. Version 2 adds the pending jump press after `paused`; version 3 (#146) adds the cheat
mark (`CheatMark.bits`, u8) and the number of crates `spawn` added (u8) after it. `DemoMigrator` steps 1 -> 2 -> 3, each inserting
zero bytes (docs/console.md). `load_state` parses everything, loads the world blob into a scratch world to find a
damaged blob, and only then rebuilds the scene for the seed and name, loads the world over it and sets the counters. Tuned values (`game/data/demo.table`) are settings and are not saved.
`tests/game_save.mojo` saves at frame 90, 150, 205 (paused) and 60 (scene `bare`), loads into a new `DemoMode` through a
`SaveStore` that was reset with `forget()`, plays the remaining frames and compares `hash()` and `state()` with the
uninterrupted run.

## Not done here

- No key or menu in the web shell saves or loads the demo: `shell/web/app.ts` and `game/demo_mode.mojo`'s intents are
  shared with other work. The API is what a shell or a game's menu calls.
- Two devices writing one slot (a cloud save conflict) is still open (`docs/platform.md`).
- No encryption or signing: the checksum detects damage, not tampering.
- The profile has no migration example beyond the shared chain; it uses the same `Migrator` mechanism.

A slot kept both on the device and in a `CloudSave`: `platform/save_sync.mojo` says which copy to use or hands both to the
game on a conflict (`docs/offline.md`).
