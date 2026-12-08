"""A dialogue graph validator for CI and the editor (ludens-engine #145): unreachable nodes, dead ends, missing
localization keys and conditions on variables nothing sets.

`check_dialogue(graph, flags, starts, keys, game_flags)` looks at ludens-core's `gameplay/dialogue.mojo` `DialogueGraph`
and returns one `DialogueIssue` per problem (empty = clean):

| kind | what |
|---|---|
| `ISSUE_UNREACHABLE` | a node no start reaches through any choice |
| `ISSUE_NO_END` | a node from which no path ends the conversation (a loop with no way out) |
| `ISSUE_STUCK` | a node whose choices all have conditions: when none holds, the player cannot go on |
| `ISSUE_MISSING_KEY` | a speaker, line or choice key id that is not among `keys` (the ids of the string table) |
| `ISSUE_UNKNOWN_VAR` | a condition reads a flag that no choice of the graph writes, that has no starting value in the script and that the game does not name in `game_flags` |

Reachability ignores conditions (a choice may open later), so "unreachable" means unreachable whatever the flags.
Start nodes are the sections the game opens a conversation at. The ids in `keys` are `loc_id` values
(core `gameplay/loc_keys.mojo`); `game/dialogue_text.mojo` lists a script's keys.

Standard library and ludens-core's `gameplay/dialogue.mojo`, `gameplay/flow.mojo`."""
from gameplay.dialogue import CMP_NONE, DialogueGraph, EFF_NONE
from gameplay.flow import Flags

comptime ISSUE_UNREACHABLE = 0
comptime ISSUE_NO_END = 1
comptime ISSUE_STUCK = 2
comptime ISSUE_MISSING_KEY = 3
comptime ISSUE_UNKNOWN_VAR = 4


@fieldwise_init
struct DialogueIssue(Copyable, Movable):
    var kind: Int
    var node: Int  # -1 when it is about a choice only
    var choice: Int  # -1 when it is about a node
    var detail: String


def _has(ids: List[Int], v: Int) -> Bool:
    for x in ids:
        if x == v:
            return True
    return False


def check_dialogue(
    graph: DialogueGraph, flags: Flags, starts: List[Int], keys: List[Int], game_flags: List[String], preset: List[String] = List[String](),
) -> List[DialogueIssue]:
    """Every problem of `graph`, in node order (see the module docstring). `preset` names flags with a starting value."""
    var out = List[DialogueIssue]()
    var n = len(graph.nodes)
    # reachability from the starts, conditions ignored
    var reached = List[Bool](length=n, fill=False)
    var stack = List[Int]()
    for s in starts:
        if s >= 0 and s < n and not reached[s]:
            reached[s] = True
            stack.append(s)
    while len(stack) > 0:
        var v = stack.pop()
        ref nd = graph.nodes[v]
        for c in range(nd.first, nd.first + nd.count):
            var nx = graph.choices[c].next
            if nx >= 0 and not reached[nx]:
                reached[nx] = True
                stack.append(nx)
    # nodes that can end: a node with no choices, or a choice to -1, or a choice to a node that can end (fixed point)
    var ends = List[Bool](length=n, fill=False)
    var changed = True
    while changed:
        changed = False
        for v in range(n):
            if ends[v]:
                continue
            ref nd = graph.nodes[v]
            var e = nd.count == 0
            for c in range(nd.first, nd.first + nd.count):
                var nx = graph.choices[c].next
                if nx < 0 or ends[nx]:
                    e = True
            if e:
                ends[v] = True
                changed = True
    # flags written anywhere in the graph
    var written = List[Bool](length=len(flags.names), fill=False)
    for c in range(len(graph.choices)):
        ref ch = graph.choices[c]
        if ch.eff != EFF_NONE and ch.eff_flag >= 0 and ch.eff_flag < len(written):
            written[ch.eff_flag] = True
    for v in range(n):
        ref nd = graph.nodes[v]
        if not reached[v]:
            out.append(DialogueIssue(ISSUE_UNREACHABLE, v, -1, "no start reaches node " + String(v)))
        if not ends[v]:
            out.append(DialogueIssue(ISSUE_NO_END, v, -1, "no path from node " + String(v) + " ends the conversation"))
        if nd.count > 0:
            var all_cond = True
            for c in range(nd.first, nd.first + nd.count):
                if graph.choices[c].cmp == CMP_NONE:
                    all_cond = False
            if all_cond:
                out.append(DialogueIssue(ISSUE_STUCK, v, -1, "every choice of node " + String(v) + " has a condition"))
        if not _has(keys, nd.speaker):
            out.append(DialogueIssue(ISSUE_MISSING_KEY, v, -1, "speaker key " + String(nd.speaker) + " of node " + String(v)))
        if not _has(keys, nd.line):
            out.append(DialogueIssue(ISSUE_MISSING_KEY, v, -1, "line key " + String(nd.line) + " of node " + String(v)))
        for c in range(nd.first, nd.first + nd.count):
            ref ch = graph.choices[c]
            if not _has(keys, ch.text):
                out.append(DialogueIssue(ISSUE_MISSING_KEY, v, c, "choice key " + String(ch.text) + " of choice " + String(c)))
            if ch.cmp != CMP_NONE:
                var f = ch.cmp_flag
                var name = flags.names[f] if f >= 0 and f < len(flags.names) else String("#") + String(f)
                var known = f >= 0 and f < len(written) and written[f]
                for g in game_flags:
                    if g == name:
                        known = True
                for p in preset:
                    if p == name:
                        known = True
                if not known:
                    out.append(DialogueIssue(ISSUE_UNKNOWN_VAR, v, c, "choice " + String(c) + " tests `" + name + "`, which nothing sets"))
    return out^
