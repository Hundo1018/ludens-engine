# Bug reports and playtests

ludens-engine #156. Test: `pixi run -e wasm test-bug-report` (`tests/bug_report.mojo`, 21 checks, then
`scripts/heatmap.py` on the sessions it recorded and its self-test).

## Bug reports that replay

`game/bug_report.mojo` works with any `GameMode`, because it only uses `save_state`, `load_state`, `reset`, `step` and
`hash`.

```mojo
var rec = BugRecorder(window=600, snapshot_every=120)   # keep the last 10 s at 60 Hz; window=0 keeps the session
# each tick, before the step
rec.before_step(game, intent, tick)
game.step(intent, dt)
# the tester presses the report key
var r = rec.report(game, tick, build_id, seed, scene, screenshot_png^, settings^, last_log_lines, note)
save(r.encode())
```

`report` takes the oldest snapshot still kept and every intent since, plus the hash now. A developer opens the file
and replays it:

```mojo
var r = decode_report(bytes)            # raises on a bad checksum, a truncation, a foreign file
var game = DemoMode.create()
var h = reproduce(game, r, 1.0 / 60.0)  # reset(seed, scene), load_state(snapshot), step the intents
# h == r.hash: same tick, same state
```

The file holds: build id, seed, scene, start and end tick, the hash, the snapshot, the intents, the screenshot (PNG
bytes from the host), the settings, the last log lines and the tester's note; the layout is in the module docstring.

Measured with the demo game, 1 500 ticks (native, CI container):

| kept | from tick | intents | snapshot | file | write | read | replay |
|---|---|---|---|---|---|---|---|
| last 600 ticks, snapshots every 120 | 840 | 660 | 2 978 B | 31 190 B | 93 µs | 102 µs | 4.6 ms |
| whole session | 0 | 1 500 | 1 910 B | 64 562 B | 182 µs | 195 µs | 13.9 ms |

Both replays reach hash 4755464830233202551, the hash of the recorded run. One intent fewer gives another hash; a
flipped byte, a cut file and a foreign file are refused.

Not done yet: the key in the web shell that calls `report` and saves the file with the canvas as the screenshot.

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
