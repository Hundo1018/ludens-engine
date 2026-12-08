# Narrative state: quests, standing, barks

Issues #163, #164, #168. Code: `game/quest.mojo`, `game/standing.mojo`, `game/barks.mojo`, with conditions and the save
helpers in `game/narrative_cond.mojo`. Test: `tests/narrative.mojo` (`pixi run -e wasm test-narrative`).

These build on ludens-core's `gameplay/flow.mojo` (`Flags`, world values that conditions read) and stand beside
`gameplay/objectives.mojo` and `gameplay/dialogue.mojo`, which a Mojo game imports directly. All three are driven only by
the game's calls and a seed, so a replay that makes the same calls reaches the same `hash()`, and each saves to bytes for
`GameMode.save_state`. Text is stored as localization keys; the UI looks them up in the string tables (ui/loc.mojo).
Core's `GameFlow` checkpoint does not carry them yet: a game appends their `to_bytes()` to its own save.

## Quests (`QuestLog`)

```mojo
var hunt = QuestDef("hunt", "q.hunt")
var s0 = StageDef("q.hunt.s0", next=1)
_ = s0.objective(EV_KILL, 3, "q.hunt.kill", marker=7)
_ = s0.objective(EV_ITEM, 1, "q.hunt.bonus", optional=True)
s0.fail_events.append(EV_ALARM)
_ = hunt.stage(s0^)
...
var q = log.add(hunt^)
_ = log.start(q)
log.on_event(EV_KILL)         # every active quest's current stage
log.check(flags)              # fail conditions on flags
log.tick()                    # stage time limits
for e in log.take_events(): ...   # started, stage, objective, branch, done, failed
var entries = log.journal()   # title, status, stage text, objectives with progress and marker, passed stages
```

| rule | behaviour |
|---|---|
| stage without branches | ends when every required objective reaches its target; goes to `next` (-1 = quest done) |
| stage with branches | ends when the first branch objective is done; the other branches are closed and hidden from the journal |
| fail | a fail event of the current stage, all fail conditions holding at `check`, or the time limit running out at `tick` |
| save | by quest name: status, stage, progress, ticks left, passed stages, closed branches |

## Standing (`Standing`)

Affinity per character and reputation per faction, in thousandths (`FX` = 1000), clamped per subject. Tiers are shared
(`tier("friendly", 20 * FX)` in ascending order). `change(subject, delta, source, tick)` logs the change with its source
(`why(subject)` lists them) and raises a `TierEvent` when it crosses a tier; `decay(per, every)` moves values toward each
subject's `toward` in `tick()`. `to_flags(flags)` writes `standing.<name>` and `standing.<name>.tier` for `Cond`s.

## Barks (`BarkDirector`)

Lines (key, priority, cooldown, repeat limit, duration, sound cue) and rules (topic, speaker or any, flag conditions,
lines). `on_event(topic, speaker, flags, tick, x, y, z)` takes the available lines, the highest priority, then a seeded
choice; a busy speaker, or one inside the speaker cooldown, only takes a higher priority (marked `interrupted`).
`Bark.sound()` is the positioned cue for `GameMode.positioned_cues`.

## Measured

`tests/narrative.mojo`, 48 checks: a save in the middle of a stage loads to the same hash and the same next event gives
the same hash as the run that never saved; 2 000 random events with seed 7 give 62 barks and 68 blocked, the same
sequence twice, another with seed 8, and no line inside its cooldown or past its repeat limit.
