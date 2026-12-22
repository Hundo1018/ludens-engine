# Difficulty, assists, hints and the dialogue validator

ludens-engine #145. Three modules, all integer or fixed rules so a replay plays back the same way:

| Module | What |
|---|---|
| `game/difficulty.mojo` | `Difficulty`: profiles from a `difficulty` data table, player overrides, a log of every change; `assist_aim`, `assist_steer` |
| `game/hints.mojo` | `HintBook`: tutorial and contextual hints, each shown once, remembered in the save |
| `game/dialogue_check.mojo` | `check_dialogue`: problems in a core `DialogueGraph`, for CI and the editor |

Test: `pixi run -e wasm test-assist` (`tests/assist.mojo`, 37 checks).

## Difficulty profiles

Profiles are rows of a data table (`docs/data-tables.md`) read under `DIFFICULTY_SCHEMA`. A field a row leaves out
takes the schema default, which is "normal" (100 percent, no assist):

```
ludens-table 1 schema 1
difficulty.story.damage_taken = 25
difficulty.story.enemy_health = 50
difficulty.story.aim_assist = 60
difficulty.normal.damage_taken = 100
difficulty.hard.damage_taken = 150
```

| field | default | range | used by |
|---|---|---|---|
| `damage_taken` | 100 | 0 .. 1000 percent | `scale_taken(damage)` |
| `damage_dealt` | 100 | 0 .. 1000 percent | `scale_dealt(damage)` |
| `enemy_health` | 100 | 1 .. 1000 percent | `enemy_health(base)` (at least 1) |
| `ai_reaction_ms` | 250 | 0 .. 5000 | the game's AI, `get(Tune.ai_reaction_ms)` |
| `aim_assist` | 0 | 0 .. 100 | `assist_aim(..., strength_pct=get(Tune.aim_assist), cone_deg=get(Tune.aim_cone_deg))` |
| `aim_cone_deg` | 8 | 0 .. 45 | the cone's half angle |
| `steer_assist` | 0 | 0 .. 100 | `assist_steer(dir, lane, get(Tune.steer_assist))` |
| `auto_recover` | 0 | 0 .. 100 | health back per second out of combat, percent of the maximum |

```mojo
var d = Difficulty(table_load(DIFFICULTY_SCHEMA, "difficulty.schema", text, "difficulty.table"), "normal")
d.set_profile("story", tick)          # logged
d.set_assist(Tune.aim_assist, 40, tick)         # an options slider; stays across profile switches; -1 clears it
var hit = d.scale_taken(40)           # 10 on story
```

Every change is logged with its tick. A replay calls `replay_to(recorded_log, tick)` once per tick before the tick runs;
`hash()` covers the values, the overrides and the log, so a run whose choices differ hashes differently. In the test,
six changes over 80 ticks replay to the same hash (15097553238736431623). `to_bytes` / `load` save the profile by name,
the overrides and the log.

## Assists

- `assist_aim(aim, eye, targets, strength_pct, cone_deg)` returns the aim turned `strength_pct` of the way toward the
  target nearest to it inside the cone, and that target's index (-1 = none, aim unchanged). The cone uses core
  `geometry.trig.cos`, which gives the same bits on every target.
- `assist_steer(dir, lane, strength_pct)` pulls a 2D direction toward a lane direction.

Both return normalised directions. What the game does with them (turn the camera, the projectile, the stick) is the
game's.

## Hints

```mojo
var hints = HintBook(gap=600)                        # at most one hint every 600 ticks
var c = List[Cond]()
c.append(Cond(near_door, Cmp.eq, 1))
var door = hints.add("hint.door", priority=1, conds=c^, delay=120)
...
var h = hints.tick(flags, tick)                      # -1 or the hint to show now
if h >= 0:
    show(loc.get(hints.hints[h].key))
```

A hint shows when it was not shown before, its conditions (`Cond` from `game/narrative_cond.mojo`) have held for more than
`delay` ticks in a row, and the gap since the last hint has passed; among several, the highest priority. A player who
already does the right thing quickly never sees it. `dismiss(id)` marks a hint seen without showing it, `disabled`
turns all of them off. `to_bytes` / `load` keep seen hints by key, so a renamed or removed hint is skipped and a new
one is not marked seen.

## Dialogue validator

`check_dialogue(graph, flags, starts, keys, game_flags, preset)` returns one `DialogueIssue` per problem:

| kind | means |
|---|---|
| `Issue.unreachable` | no start reaches the node through any choice (conditions ignored) |
| `Issue.no_end` | no path from the node ends the conversation: a loop with no exit |
| `Issue.stuck` | every choice of the node has a condition and no flag's conditions cover every value (`>= n` with `< n`, `== n` with `!= n`, ranges whose gap `==` fills), so when none holds the player cannot go on; conditions on different flags are not combined |
| `Issue.missing_key` | a speaker, line or choice key is not in `keys` (the `loc_id` values of the string table) |
| `Issue.unknown_var` | a condition reads a flag that no choice writes, that has no starting value (`preset`) and that the game does not name (`game_flags`) |

`starts` are the nodes the game opens conversations at; for a `.ldlg` script (`docs/dialogue-format.md`) they are its
sections, its keys are the script's keys and `preset` its `var` lines. Example output from the test's broken graph:

```
no path from node 1 ends the conversation
no path from node 2 ends the conversation
line key 236571181 of node 2
no start reaches node 3
every choice of node 4 has a condition
choice 4 tests `rep`, which nothing sets
```
