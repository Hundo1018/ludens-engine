"""Walk every branch of dialogue and quests at run time and report what was reached (ludens-engine #169).

The dialogue validator (game/dialogue_check.mojo) reads a graph; this module plays it. Both walkers explore states
breadth first, de-duplicated by a hash of the state, bounded by `max_depth` (moves from a start) and `max_states`;
`bound_hit` says when a bound stopped the walk, so "never reached" may then mean "not reached yet".

`walk_dialogue(graph, flags, starts, ranges, max_depth, max_states)`: a state is (node, flag values). It starts at each
start node with every combination of the flag values in `ranges` (a `FlagRange` per flag the game can set before the
conversation: the recorded range of that flag), and takes every open choice (`DialogueGraph.open`, `choose`). It
reports the nodes reached and not reached, the endings (a choice to the end, or a node with no choices), and stuck states: a node with choices of which none is open.

`walk_quests(log, flags, start, events, ranges, max_depth, max_states)`: a state is the quest log's bytes and the flag
values. A move is one game event from `events` (`QuestLog.on_event`), or one flag set to one value of its range, each
followed by `QuestLog.check(flags)`. It reports, per quest, the stages reached, whether it can be completed or failed,
and dead states: the quest is active and no explored path leads to it being done or failed (it can no longer end).

`coverage_text(...)` prints a report per file for CI. The same input gives the same report.

Standard library, ludens-core's `gameplay/dialogue.mojo`, `gameplay/flow.mojo`, and game/quest.mojo."""
from gameplay.dialogue import DialogueGraph, DialogueState
from gameplay.flow import Flags
from game.quest import QuestStatus, QuestLog


@fieldwise_init
struct FlagRange(Copyable, Movable):
    var flag: Int
    var values: List[Int]


def _fnv(h: UInt64, v: UInt64) -> UInt64:
    var x = h
    for k in range(8):
        x = (x ^ ((v >> UInt64(8 * k)) & 0xFF)) * 0x100000001B3
    return x


def _state_hash(node: Int, values: List[Int]) -> UInt64:
    var h = _fnv(UInt64(0xCBF29CE484222325), UInt64(node + 1))
    for v in values:
        h = _fnv(h, UInt64(v))
    return h


def _combos(ranges: List[FlagRange]) -> List[List[Int]]:
    """Every combination of the ranges' values, first range slowest."""
    var out = List[List[Int]]()
    out.append(List[Int]())
    for r in ranges:
        var nxt = List[List[Int]]()
        for c in out:
            for v in r.values:
                var x = c.copy()
                x.append(v)
                nxt.append(x^)
        out = nxt^
    return out^


struct DialogueWalk(Movable):
    var reached: List[Bool]  # per node
    var stuck: List[Int]  # nodes where some state had choices and none open (each node once)
    var stuck_example: List[List[Int]]  # the flag values of the first stuck state at that node
    var endings: Int  # states that ended the conversation
    var states: Int
    var bound_hit: Bool

    def __init__(out self, nodes: Int):
        self.reached = List[Bool](length=nodes, fill=False)
        self.stuck = List[Int]()
        self.stuck_example = List[List[Int]]()
        self.endings = 0
        self.states = 0
        self.bound_hit = False

    def unreached(self) -> List[Int]:
        var out = List[Int]()
        for i in range(len(self.reached)):
            if not self.reached[i]:
                out.append(i)
        return out^

    def reached_count(self) -> Int:
        var n = 0
        for r in self.reached:
            if r:
                n += 1
        return n


def walk_dialogue(
    graph: DialogueGraph, flags: Flags, starts: List[Int], ranges: List[FlagRange], max_depth: Int = 64, max_states: Int = 100000,
) raises -> DialogueWalk:
    var out = DialogueWalk(len(graph.nodes))
    var seen = Dict[UInt64, Bool]()
    var q_node = List[Int]()
    var q_vals = List[List[Int]]()
    var q_depth = List[Int]()
    for s in starts:
        for combo in _combos(ranges):
            var vals = flags.values.copy()
            for i in range(len(ranges)):
                vals[ranges[i].flag] = combo[i]
            var h = _state_hash(s, vals)
            if h in seen:
                continue
            seen[h] = True
            q_node.append(s)
            q_vals.append(vals^)
            q_depth.append(0)
    var head = 0
    var work = flags.copy()
    var stuck_seen = List[Bool](length=len(graph.nodes), fill=False)
    while head < len(q_node):
        if out.states >= max_states:
            out.bound_hit = True
            break
        var node = q_node[head]
        var vals = q_vals[head].copy()
        var depth = q_depth[head]
        head += 1
        out.states += 1
        out.reached[node] = True
        for i in range(len(vals)):
            work.values[i] = vals[i]
        var st = graph.start(node)
        var open = graph.available(st, work)
        ref nd = graph.nodes[node]
        if nd.count == 0:
            out.endings += 1  # a node with no choices ends the conversation
        if nd.count > 0 and len(open) == 0 and not stuck_seen[node]:
            stuck_seen[node] = True
            out.stuck.append(node)
            out.stuck_example.append(vals.copy())
        if depth >= max_depth and len(open) > 0:
            out.bound_hit = True
            continue
        for c in open:
            for i in range(len(vals)):
                work.values[i] = vals[i]
            var s2 = graph.start(node)
            graph.choose(s2, work, c)
            if s2.done:
                out.endings += 1
                continue
            var nv = work.values.copy()
            var h = _state_hash(s2.node, nv)
            if h in seen:
                continue
            seen[h] = True
            q_node.append(s2.node)
            q_vals.append(nv^)
            q_depth.append(depth + 1)
    return out^


struct QuestWalk(Movable):
    var stages_reached: List[List[Bool]]  # per quest, per stage
    var can_finish: List[Bool]  # per quest: some explored state has it done
    var can_fail: List[Bool]
    var dead: List[Int]  # per quest: explored states where it is active and cannot end any more
    var states: Int
    var bound_hit: Bool

    def __init__(out self, log: QuestLog):
        self.stages_reached = List[List[Bool]]()
        self.can_finish = List[Bool]()
        self.can_fail = List[Bool]()
        self.dead = List[Int]()
        for q in range(len(log.defs)):
            self.stages_reached.append(List[Bool](length=len(log.defs[q].stages), fill=False))
            self.can_finish.append(False)
            self.can_fail.append(False)
            self.dead.append(0)
        self.states = 0
        self.bound_hit = False


struct _Explored(Movable):
    var bytes: List[List[UInt8]]
    var vals: List[List[Int]]
    var depth: List[Int]
    var status: List[List[QuestStatus]]  # per state, per quest
    var edges: List[List[Int]]  # per state: successor states
    var seen: Dict[UInt64, Int]

    def __init__(out self):
        self.bytes = List[List[UInt8]]()
        self.vals = List[List[Int]]()
        self.depth = List[Int]()
        self.status = List[List[QuestStatus]]()
        self.edges = List[List[Int]]()
        self.seen = Dict[UInt64, Int]()

    def add(mut self, b: List[UInt8], vals: List[Int], depth: Int, l: QuestLog, mut out: QuestWalk) -> Int:
        var h = _fnv(_state_hash(-1, vals), l.hash())
        var known = self.seen.get(h)
        if known:
            return known.value()
        var id = len(self.bytes)
        self.seen[h] = id
        self.bytes.append(b.copy())
        self.vals.append(vals.copy())
        self.depth.append(depth)
        var row = List[QuestStatus]()
        for q in range(len(l.defs)):
            row.append(l.status(q))
            if l.stage(q) >= 0 and l.stage(q) < len(out.stages_reached[q]):
                out.stages_reached[q][l.stage(q)] = True
            for p in l.states[q].passed:
                out.stages_reached[q][p] = True
        self.status.append(row^)
        self.edges.append(List[Int]())
        return id


def walk_quests(
    mut log: QuestLog, flags: Flags, start: List[Int], events: List[Int], ranges: List[FlagRange], max_depth: Int = 32,
    max_states: Int = 50000,
) raises -> QuestWalk:
    """`log` is used as scratch space and is left in its starting state; `start` are the quests started before the walk."""
    var out = QuestWalk(log)
    var nq = len(log.defs)
    var work = flags.copy()
    var before = log.to_bytes()
    for q in start:
        _ = log.start(q)
    log.check(work)
    _ = log.take_events()
    var origin = log.to_bytes()
    var ex = _Explored()
    _ = ex.add(origin, work.values, 0, log, out)
    var head = 0
    while head < len(ex.bytes):
        if len(ex.bytes) >= max_states:
            out.bound_hit = True
            break
        var me = head
        head += 1
        if ex.depth[me] >= max_depth:
            out.bound_hit = True
            continue
        var moves = len(events)
        for r in ranges:
            moves += len(r.values)
        for m in range(moves):
            log.load(ex.bytes[me])
            for i in range(len(ex.vals[me])):
                work.values[i] = ex.vals[me][i]
            if m < len(events):
                log.on_event(events[m])
            else:
                var k = m - len(events)
                for r in ranges:
                    if k < len(r.values):
                        work.set(r.flag, r.values[k])
                        break
                    k -= len(r.values)
            log.check(work)
            _ = log.take_events()
            var b = log.to_bytes()
            var nid = ex.add(b, work.values, ex.depth[me] + 1, log, out)
            if nid != me:
                ex.edges[me].append(nid)
    out.states = len(ex.bytes)
    # per quest: which states can reach done-or-failed (reverse fixed point over the explored edges)
    for q in range(nq):
        var ends = List[Bool](length=len(ex.bytes), fill=False)
        for s in range(len(ex.bytes)):
            if ex.status[s][q] == QuestStatus.done:
                out.can_finish[q] = True
            if ex.status[s][q] == QuestStatus.failed:
                out.can_fail[q] = True
            ends[s] = ex.status[s][q] == QuestStatus.done or ex.status[s][q] == QuestStatus.failed
        var changed = True
        while changed:
            changed = False
            for s in range(len(ex.bytes)):
                if ends[s]:
                    continue
                for t in ex.edges[s]:
                    if ends[t]:
                        ends[s] = True
                        changed = True
                        break
        for s in range(len(ex.bytes)):
            if ex.status[s][q] == QuestStatus.active and not ends[s] and ex.depth[s] < max_depth:
                out.dead[q] += 1
    log.load(before)
    return out^


def coverage_text(file: String, d: DialogueWalk, node_names: List[String]) -> String:
    """One line per file, then the nodes never reached and the stuck nodes, by name when `node_names` has them."""
    var n = len(d.reached)
    var s = file + ": dialogue " + String(d.reached_count()) + "/" + String(n) + " nodes reached, " + String(d.states)
    s += " states, " + String(d.endings) + " endings, " + String(len(d.stuck)) + " stuck"
    if d.bound_hit:
        s += " (bound hit: coverage may be higher)"
    for u in d.unreached():
        s += "\n  never reached: node " + String(u) + (" (" + node_names[u] + ")" if u < len(node_names) else "")
    for i in range(len(d.stuck)):
        var u = d.stuck[i]
        s += "\n  stuck: node " + String(u) + (" (" + node_names[u] + ")" if u < len(node_names) else "") + ", flags "
        for v in d.stuck_example[i]:
            s += String(v) + " "
    return s
