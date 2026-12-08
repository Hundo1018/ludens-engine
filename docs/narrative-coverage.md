# Narrative branch coverage

ludens-engine #169. `game/narrative_walk.mojo` plays dialogue and quests through every branch it can reach and reports
what it reached; the static checks of the same graphs are in `docs/difficulty-hints.md` (`check_dialogue`). Test:
`pixi run -e wasm test-narrative-walk` (`tests/narrative_walk.mojo`, 16 checks).

## Dialogue

```mojo
var flags = Flags()
var s = parse(text, "dlg.shop", flags)                 # game/dialogue_text.mojo
var ranges = List[FlagRange]()
ranges.append(FlagRange(flags.find("gold"), [0, 12, 32]))   # values the game can bring into the conversation
var w = walk_dialogue(s.graph, flags, s.section_node, ranges, max_depth=64, max_states=100000)
print(coverage_text("shop.ldlg", w, section_names))
```

A state is the node and every flag value. The walker starts at each start node with every combination of the
ranges, takes every open choice, applies its effect, and never visits a state twice. Report:

| field | meaning |
|---|---|
| `reached` / `unreached()` | nodes some state reached, and the others |
| `endings` | moves that ended the conversation (a choice to the end, or a node with no choices) |
| `stuck`, `stuck_example` | nodes where a state had choices and none was open, with the flag values of the first such state |
| `states`, `bound_hit` | states visited; whether `max_depth` or `max_states` stopped the walk (then "unreached" may be "not reached yet") |

CI output on the test scripts (`tests/data/dialogue/`):

```
shop_ink.ldlg: dialogue 7/7 nodes reached, 51 states, 10 endings, 0 stuck
shop_yarn.ldlg: dialogue 6/6 nodes reached, 24 states, 5 endings, 0 stuck
gate_twee.ldlg: dialogue 5/5 nodes reached, 8 states, 5 endings, 0 stuck
```

The hand-built graph of the test shows the other cases: a node no choice leads to is never reached, and a node whose
only choice needs `paid >= 5` is stuck when the game's recorded range of `paid` is 0 and 2.

## Quests

```mojo
var w = walk_quests(log, flags, start=[0, 1, 2], events=[EV_KILL, EV_TALK], ranges=[FlagRange(alarm, [0, 1])], max_depth=8)
```

A state is the quest log (its save bytes) and the flag values. A move is one game event the game can send, or one flag
set to one value of its range, each followed by `QuestLog.check`. Per quest the report gives the stages reached,
whether some state has it done (`can_finish`) or failed (`can_fail`), and `dead`: states where it is active and no
explored path ends it. The log is left as it was.

From the test, three quests over 31 states: `hunt` finishes, never dead; `escort` finishes or fails on the alarm flag;
`gem` reaches its second stage, whose objective is an event the game never sends, so it can never end (31 dead states).
