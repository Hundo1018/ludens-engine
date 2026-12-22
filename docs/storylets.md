# Storylets

ludens-engine #170. Instead of one fixed graph, the game keeps a set of small scenes and a director picks the next one
from the world state. Test: `pixi run -e wasm test-storylets` (`tests/storylets.mojo`, 12 checks, on
`tests/data/dialogue/tavern.ldlg`).

## Writing them

Storylets live in a dialogue script (`docs/dialogue-format.md`): each is a section, and a comment line the dialogue
parser skips gives its rules.

```
# @storylet rumor_bandits ? rep >= 3, bandits_seen == 0 | weight 5 | cooldown 3 | max 2
# @storylet tavern_song | weight 1
# @storylet old_friend ? quest_hunt == 2 | weight 3 | max 1
=== rumor_bandits
barkeep: They say the bandits camp by the old mill.
* Thank him ~ bandits_seen = 1 -> END
```

| part | meaning |
|---|---|
| `? cond, cond` | all must hold: `flag op number`, op one of `== != < <= > >=`; affinity comes in through `Standing.to_flags`, quest state through the game's flags |
| `weight N` | relative chance among the eligible ones (default 1; 0 = never) |
| `cooldown N` | ticks (or the game's own unit: evenings, visits) before it may play again |
| `max N` | plays in all (0 = no limit) |

## Picking

```mojo
var flags = Flags()
var script = parse(text, "dlg.tavern", flags)
var d = StoryDirector(parse_storylets(text, flags), seed)
var id = d.pick(flags, tick)          # None when nothing is eligible
if id >= 0:
    start the conversation at script.section_node of the section named d.name(id)
```

`pick` draws one number from a SplitMix64 stream only when something is eligible, so the same seed, flags and ticks
give the same sequence; `to_bytes` / `load` keep the stream and the plays (by name), so a save in the middle goes on
the same way.

## Checking them

- `missing_sections(storylets, script.sections)`: storylets whose section is not in the script.
- `unmeetable(storylets, flags, ranges)`: storylets that no combination of the flags' recorded ranges (`FlagRange`)
  satisfies.
- The sections are dialogue, so `check_dialogue` (`docs/difficulty-hints.md`) and `walk_dialogue`
  (`docs/narrative-coverage.md`) check them like any other script.

## Measured

300 evenings of `tavern.ldlg`, seed 42, `rep` going from -6 to 22 and back, the hunt done from evening 100: rumor 2
(its limit), song 273, old friend 1 (its limit, after evening 100), fight 24 (only at rep <= -5, 2 apart at least),
royal visit 0. The same seed gives the same 300 picks; seed 7 another; a save and load at evening 150 the same as
without. Two storylets of weight 1 and 3 over 40 000 picks: the second 29 970 times (74.9 %). With rep's range
-10 .. 10, `royal_visit` (rep >= 100) is reported unmeetable.
