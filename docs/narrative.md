# Narrative state: quests, standing, barks

Issues #161 (quests as text), #163, #164, #168. Code: `game/quest.mojo`, `game/standing.mojo`, `game/barks.mojo`, with conditions and the save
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

### Quests as text (`game/quest_text.mojo`, `.lquest`)

```
event wolf_killed = 1
event talk_elder = 3
event alarm = 4
event herb_picked = 5
event spare = 6

=== hunt: The wolf hunt
-- track: Follow the tracks
* wolf_killed 3: Kill three wolves @7
- herb_picked: Gather a herb for the healer
fail on alarm
fail if reputation < 0 and guild_closed == 1
limit 3600
-- choose: Decide the pack's fate #hunt.fate
* spare: Let the last wolf go -> home
* wolf_killed: Kill the last wolf -> END
-- home: Tell the village
* talk_elder: Speak to the elder
```

| line | meaning |
|---|---|
| `event name = n` | (before the first quest) the name of an event number; or the game fills `EventNames` itself |
| `=== name: title`, `-- name: text` | a quest, a stage of it |
| `* event n: text @marker #key -> stage` | a required objective: `n` events (1 when left out), map marker, key; a target (a stage or `END`) makes it a branch |
| `- event n: text` | an optional objective; in a stage with branches every other objective is one, because the first branch ends the stage |
| `-> stage` | where a stage without branches goes; otherwise the next stage in the text, and after the last one the quest is done |
| `fail on event`, `fail if flag op n and ...`, `limit n` | the stage's fail events, its fail conditions (all must hold), its time limit in ticks |
| `# ...` | a comment line; `write_quests` does not keep it |

```mojo
var events = EventNames()
var script = parse_quests(text, "q", flags, events)   # raises "quest line 12: ..."
for q in script.quests:
    _ = log.add(q.copy())
```

Keys are `<prefix>.<quest>`, `<prefix>.<quest>.<stage>` and `<prefix>.<quest>.<stage>.<n>` unless a line names one with
`#key`; an objective's automatic key holds its position, so name the key of a line that will move after it is translated.
`script.texts` has every key with its text and context; `source_po(script.texts)` (`game/dialogue_text.mojo`) is them as
the `en.po` for `scripts/loc.py`. `write_quests` prints the canonical text, which parses to the same quests.

`tests/quest_text.mojo` (`pixi run -e wasm test-quest-text`): the parsed quests and the hand-built ones have the same hash
and journal at each of 4 000 random steps; 300 generated scripts (up to 6 quests of 40 stages, texts full of the format's
own marks) are the same after a round trip; 43 mistakes are each reported with their line.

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
