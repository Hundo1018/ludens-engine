# Bug reports and playtests

ludens-engine #156. Tests: `pixi run -e wasm test-bug-report` (`tests/bug_report.mojo`, 36 checks, then
`scripts/heatmap.py` on the sessions it recorded and its self-test), `test-bug-report-app` (the wasm app under node, 17
checks) and `test-bug-report-web` (headless Chrome, 50 checks, pictures in `build/shots/bug_*.png`).

## Bug reports that replay

Open the page with `?report`. The tester presses F10 or the Report button: the game stands still, a panel
shows the picture of that frame and one field for a note, and Save downloads `report-<date>.ludensbug`. The developer opens
the same build with `?report` and drops the file on the page (or uses "Open report" in the panel). The game replays to that
frame and stands there; Continue runs it on. The panel says when the hash or the build differs.

`?report` keeps the last 3600 frames, `?report=600` the last 600, `?report=0` the whole session. When the game crashes, the
report still works: it opens one frame before the failure with the error's text, and Continue runs the frame that failed.

The file holds the last frames' whole input and time, the console lines, a snapshot of the game to start from, the seed and
scene, build id, settings, the last log lines, the screenshot, the note and the hash; the layout is in the docstring of
`game/bug_report.mojo`. Opening a report never touches the player's autosave.

| `window.game` | |
|---|---|
| `bugRecord(window, every)` | record the last `window` frames (0 = all) with a snapshot every `every`; -1 stops |
| `bugReport(note, png)` | the file's bytes as of now; `bugFreeze(error)`, `bugShot()` and `bugFinish(note, png)` are its steps |
| `bugLoad(bytes)` | replay a file and hold the game there: `{same, start, end, hash, reported, seed, scene, build, sameBuild, error, note, log, settings, screenshot}` |
| `bugHold(on)` | hold the game still or let it run on |

`game/bug_report.mojo` works with any `GameMode`, since it only uses `save_state`, `load_state`, `reset`, the step and
`hash`; the app's side is `app/bug_host.mojo`, the page's `shell/web/bug_view.ts`. Without the shell:

```mojo
var rec = BugRecorder(window=600, snapshot_every=120)   # window=0 keeps the session
rec.restart(seed, scene)                                # after each reset
rec.before_frame(game, loop, input, dt, commands)       # each frame, right before loop.advance_input(game, input, dt)
save(rec.report(game, build_id, png^, settings^, log, note).encode())

var r = decode_report(bytes)                            # raises on a bad checksum, a truncation, a foreign file
var h = reproduce(fresh_game, fresh_loop, r)            # h == r.hash: same frame, same state
```

A game without `save_state` (`save_version` 0) is recorded from its start and kept whole.

Not in the file, so a run that depends on it may end at another hash (the panel then says so): file dialogs, store and ad
results, typed text, a page panel's lines, the tuning panel, and the screen's size and insets.

Measured with the demo game, 1 500 frames of mixed frame times (native, cloud container):

| kept | from frame | frames | snapshot | file | record, per frame | write | read | replay |
|---|---|---|---|---|---|---|---|---|
| last 600 frames, snapshots every 120 | 844 | 656 | 3 334 B | 36 186 B | 0.24 µs | 115 µs | 237 µs | 3.7 ms |
| whole session | 0 | 1 500 | 1 910 B | 74 526 B | 0.17 µs | 233 µs | 495 µs | 12.0 ms |

Both replays reach the hash of the recorded run. A flipped byte, a cut file and a foreign file are refused and leave the
running game as it was. A file changed on purpose, with its checksum made right again, can still trap in ludens-core's
world loader; the page reports it as a file that cannot be opened.

## Playtest analytics

Sessions are recorded with the telemetry of `docs/telemetry.md` (opt-in, numbers only). Two kinds were added for this:

| kind | key | values |
|---|---|---|
| `EV_POSITION` (6), `Telemetry.position` | level | x, y, z, sampled at a fixed interval, so a count is time spent |
| `EV_FEEDBACK` (7), `Telemetry.feedback` | prompt | the option picked, -1 = dismissed |

Deaths use `EV_DEATH` as before.

`game/feedback.mojo` `FeedbackPrompts` decides when to ask: a prompt waits for an event the game reports (`on_event`,
for example the end of a level), is asked at most `per_session` times and not again within `cooldown` ticks, and only
one is open at a time. `answer` records the choice through `Telemetry`, so it is sent only if the player opted in.

`scripts/heatmap.py` reads batch files, keeps one level, bins positions and deaths on the x / z plane and prints the
totals, the busiest cells and the feedback answers as JSON; `--out` writes a PNG (time spent in green, deaths in red):

```
python3 scripts/heatmap.py sessions/*.ltel --level 1 --cell 500 --out heat.png
```

The test records three sessions of the demo game (positions every 30 ticks, a death every 73 ticks, one feedback answer
each): 120 samples, 48 deaths, answers `{"0": 1, "2": 1, "4": 1}` for prompt 0. The heatmap tool reads the three batch
files back and its totals match what the game recorded.

Not done yet: drawing the heatmap over the level in the editor (#10).
