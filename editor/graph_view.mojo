"""The node graph page's data (plan step 10b, ludens-engine #20): what a phone shows of a `Graph` without wires to drag.

A graph on a phone is a list, not a canvas: one row per node (`node_label`), a node's page lists its input ports with
what feeds each (`source_text`) and its parameters, and tapping an input lists every output that may feed it
(`source_choices`: the signal types match and no cycle would form). Everything a finger does is one command line
(`graph_add`, `graph_wire`, `graph_disconnect`, `graph_set`, `graph_remove`, `graph_type`), so the journal replays it
and one undo step takes it back. Nothing here draws or touches the editor; tests/editor_graph_view.mojo checks it alone.
"""
from editor.graph import Graph, GraphType


comptime NONE_TEXT = "—"


def next_node_id(g: Graph) -> Int:
    """The smallest id above every node's, so an added node never reuses the id of a removed one still in the undo steps."""
    var top = 0
    for n in g.nodes:
        top = max(top, n.id + 1)
    return top


def source_text(g: Graph, id: Int, port: String) -> String:
    """What feeds input `port` of node `id`: `3.out`, or `NONE_TEXT`."""
    for e in g.edges:
        if e.dst == id and e.dst_port == port:
            return String(e.src) + "." + e.src_port
    return String(NONE_TEXT)


def node_label(g: Graph, t: GraphType, id: Int) -> String:
    """`3 blend2 ← 1.out 2.out`: the node's id and kind, then the source of each input in port order. An unknown kind or
    an unconnected input shows as it is (`NONE_TEXT`), so a problem is visible in the list."""
    var i = g.node_index(id)
    if i < 0:
        return String()
    var out = String(id) + " " + g.nodes[i].kind
    var k = t.find(g.nodes[i].kind)
    if k < 0:
        return out + " (?)"
    var first = True
    for p in t.kinds[k].inputs:
        out += (" ← " if first else " ") + source_text(g, id, p.name)
        first = False
    return out


def reaches(g: Graph, from_id: Int, to_id: Int) -> Bool:
    """Whether data flows from node `from_id` to node `to_id` (a node reaches itself)."""
    if from_id == to_id:
        return True
    var seen = List[Int]()
    var todo = List[Int]()
    todo.append(from_id)
    while len(todo) > 0:
        var cur = todo.pop()
        if cur == to_id:
            return True
        var known = False
        for s in seen:
            if s == cur:
                known = True
        if known:
            continue
        seen.append(cur)
        for e in g.edges:
            if e.src == cur:
                todo.append(e.dst)
    return False


@fieldwise_init
struct Source(Copyable, Movable):
    var node: Int
    var port: String
    var text: String  # `3 clip.out`, what the row says


def source_choices(g: Graph, t: GraphType, id: Int, port: String) -> List[Source]:
    """Every output that may feed input `port` of node `id`: its signal type equals the input's, and connecting it would
    close no cycle (the node itself and everything downstream of it are left out). Empty for an unknown node, kind or
    port. The order is by node id, then the kind's output order."""
    var out = List[Source]()
    var di = g.node_index(id)
    if di < 0:
        return out^
    var dk = t.find(g.nodes[di].kind)
    if dk < 0:
        return out^
    var signal = String()
    var found = False
    for p in t.kinds[dk].inputs:
        if p.name == port:
            signal = p.signal
            found = True
    if not found:
        return out^
    var ids = List[Int]()
    for n in g.nodes:
        ids.append(n.id)
    for a in range(len(ids)):  # ids ascending, a small insertion sort (a graph has tens of nodes)
        for b in range(a + 1, len(ids)):
            if ids[b] < ids[a]:
                var tmp = ids[a]
                ids[a] = ids[b]
                ids[b] = tmp
    for sid in ids:
        if reaches(g, id, sid):  # the node itself and its downstream: connecting from them would make a cycle
            continue
        var si = g.node_index(sid)
        var sk = t.find(g.nodes[si].kind)
        if sk < 0:
            continue
        for o in t.kinds[sk].outputs:
            if o.signal == signal:
                out.append(Source(sid, o.name, String(sid) + " " + g.nodes[si].kind + "." + o.name))
    return out^


def param_value(g: Graph, id: Int, key: String) -> String:
    """The value of parameter `key` of node `id`, empty when unset."""
    var i = g.node_index(id)
    if i < 0:
        return String()
    for k in range(len(g.nodes[i].keys)):
        if g.nodes[i].keys[k] == key:
            return g.nodes[i].vals[k]
    return String()


def param_keys(g: Graph, t: GraphType, id: Int) -> List[String]:
    """The parameters a node page shows: the ones its kind declares, then any other already on the node."""
    var out = List[String]()
    var i = g.node_index(id)
    if i < 0:
        return out^
    for key in t.params_of(g.nodes[i].kind):
        out.append(key)
    for key in g.nodes[i].keys:
        var have = False
        for o in out:
            if o == key:
                have = True
        if not have:
            out.append(key)
    return out^
