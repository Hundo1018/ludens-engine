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


def kind_label(kind: String) -> String:
    """A node kind as the page names it; a kind without a name here shows as it is."""
    if kind == "clip":
        return "動畫片段"
    if kind == "blend2":
        return "混合 2 個"
    if kind == "blend_w":
        return "混合多個"
    if kind == "param":
        return "參數"
    if kind == "output":
        return "輸出"
    return kind


def type_label(name: String) -> String:
    return "動畫" if name == "animation" else name


def port_label(port: String) -> String:
    if port == "a" or port == "b":
        return "輸入 " + port
    if port == "weight":
        return "權重"
    if port == "pose":
        return "姿勢"
    if port == "name":
        return "名稱"
    return port


def node_title(g: Graph, id: Int) -> String:
    """`動畫片段 run`: the kind, and the node's name parameter when it has one."""
    var i = g.node_index(id)
    if i < 0:
        return String()
    var name = param_value(g, id, "name")
    return kind_label(g.nodes[i].kind) + ("" if name.byte_length() == 0 else " " + name)


def board_cells(g: Graph) -> List[Tuple[Int, Int]]:
    """Where each node's card goes on the page, (column, row) in the order of `g.nodes`, four columns: a node stands right
    of everything that feeds it. A chain longer than four goes on in the rows below, so nothing needs a sideways drag."""
    var n = len(g.nodes)
    var depth = List[Int](length=n, fill=0)
    for _ in range(n):  # the longest way from a node without inputs; a graph has tens of nodes, a cycle stops after n rounds
        var moved = False
        for e in g.edges:
            var s = g.node_index(e.src)
            var d = g.node_index(e.dst)
            if s >= 0 and d >= 0 and depth[d] < depth[s] + 1 and depth[s] < n:
                depth[d] = depth[s] + 1
                moved = True
        if not moved:
            break
    var deepest = 0
    for d in depth:
        deepest = max(deepest, d)
    var out = List[Tuple[Int, Int]](length=n, fill=(0, 0))
    var base = 0
    for band in range(deepest // 4 + 1):  # four depths to a band of rows
        var used = [0, 0, 0, 0]
        for i in range(n):
            if depth[i] // 4 == band:
                var col = depth[i] % 4
                out[i] = (col, base + used[col])
                used[col] += 1
        base += max(max(used[0], used[1]), max(used[2], used[3]))
    return out^


def problem_words(g: Graph, msg: String) -> String:
    """`node 3: required input `a` has no edge`, as the pages say it: the node by its kind and name, or by its number
    where it has no name (two blends would read the same). A message this does not know stays as it is."""
    if not msg.startswith("node ") or ": " not in msg:
        return msg
    var who = String()
    try:
        var id = Int(String(msg[byte = 5 : msg.find(": ").or_else(-1)]))
        who = node_title(g, id)
        if param_value(g, id, "name").byte_length() == 0:
            who += " #" + String(id)
    except:
        return msg
    var rest = String(msg[byte = msg.find(": ").or_else(-1) + 2 :])
    var port = String()
    var a = rest.find("`").or_else(-1)
    if a >= 0:
        var tail = String(rest[byte = a + 1 :])
        var b = tail.find("`").or_else(-1)
        port = String(tail[byte = : b]) if b >= 0 else String()
    if rest.endswith("has no edge"):
        return who + "：" + port_label(port) + " 沒有接"
    if rest.startswith("unknown kind"):
        return who + "：沒有節點 " + port
    if rest.endswith("is fed by two edges"):
        return who + "：" + port_label(port) + " 接了兩條線"
    if " takes `" in rest:
        return who + "：" + port_label(port) + " 種類不合"
    if rest.startswith("has no "):
        return who + "：沒有接點 " + port
    if rest.endswith("a cycle"):
        return who + "：形成循環"
    return who + "：" + rest
