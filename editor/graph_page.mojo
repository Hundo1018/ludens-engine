"""節點圖 as the page draws it (editor/web/graph.mjs): a graph as cards with wires between them, and one node's page. `GraphPage`
holds which view is up and which node and input it is for. Nothing needs a finger to pull a wire: a tap on an input lists
the outputs that may feed it. Every edit is a command line.

The views (`GraphMode`) and what a press does in each (`press`); an id names its node, so a tap that comes after the node
went away does nothing:

- `list`: `graph_node <id>` opens a node, `graph_types` the types; the rail's 節點 (`add`) the kinds;
- `node`: `graph_in <id> <port>` lists what may feed an input; `graph_param <id> <key>` chooses the number that `graph_less <id>` and
  `graph_more <id>` change by 0.1, or gives one that has none 0; `graph_remove <id>`. `graph_text <id> <key> <text>` is a name that was
  typed, in whatever view the finger went to: a space becomes `_`, for a value is one word of a `graph_set` line;
- `source`: `graph_from <id> <node>.<port>`, or `-` for none;
- `kind`: `graph_kind <kind>` adds a node and opens it; `types`: `graph_type <type>`.

`json` is `graph` of the page's JSON: `view` and `name`, the title; then what the view shows:

- `list`: `type`, null without one, `problems`, how many, `chosen`, the node opened last, `nodes`:
  `[id, kind, value, column, row, [[input, 1 needed and not fed, 2 not fed, 0 fed], ...], 1 for an output that feeds nothing]`, and
  `links`: `[from, to, input]`, by their places in `nodes` and in the inputs;
- `node`: `id`, `inputs`: `[port, name, what feeds it]`, `params`: `[key, name, value, null without, what it is]` (PARAM_UNSET ...), and `chosen`, the
  number for - and +, "" without;
- the others: `rows`, `[what a press names, words]`, and `id` for `source`."""
from editor.command import StandardGraphs
from editor.graph import Graph, GraphType
from editor.graph_view import (
    NONE_TEXT, board_cells, kind_label, next_node_id, node_number, node_title, param_keys, param_value, port_label, source_choices,
    source_text, type_label,
)
from editor.json_out import json_text
from editor.state import Editor

comptime PARAM_UNSET = 0  # a tap makes it 0
comptime PARAM_NUMBER = 1
comptime PARAM_TEXT = 2  # it is typed
comptime PARAM_OTHER = 3  # no number, though its kind wants one: a tap makes it 0


enum GraphMode(Equatable, ImplicitlyCopyable, Writable):
    """The view of the node graph page."""

    case list  # every node
    case node  # one node: its inputs and parameters
    case kind  # which kind of node to add
    case source  # which output feeds the input being wired
    case types  # which graph type the graph is

    def code(self) -> Int:
        """The number `state()` prints."""
        match self:
            case .list:
                return 0
            case .node:
                return 1
            case .kind:
                return 2
            case .source:
                return 3
            case .types:
                return 4

    def word(self) -> String:
        match self:
            case .list:
                return "list"
            case .node:
                return "node"
            case .kind:
                return "kind"
            case .source:
                return "source"
            case .types:
                return "types"


def _is_number(t: String) -> Bool:
    try:
        _ = Float64(t)
        return t.byte_length() > 0
    except:
        return False


def _round2(v: Float64) -> Float64:
    """`v` rounded to two decimals, so repeated 0.1 steps do not pile up float noise (0.30000000000000004)."""
    return Float64(Int(v * 100.0 + (0.5 if v >= 0 else -0.5))) / 100.0


def _cut(text: String) -> Tuple[String, String]:
    """`text` before and after its first space."""
    var at = text.find(" ").or_else(text.byte_length())
    return (String(text[byte = : at]), String(text[byte = min(at + 1, text.byte_length()) :]))


def graph_typed(g: Graph) -> Bool:
    """The graph has a type, and it is one that this build knows."""
    try:
        _ = StandardGraphs.find(g.type_name)
        return True
    except:
        return False


struct GraphPage(Movable):
    var mode: GraphMode
    var sel: Int  # the node the page is on (GraphMode.node, GraphMode.source), or was last; -1 none
    var port: String  # the input being wired (GraphMode.source)
    var param: String  # the node's number that - and + change
    var _json: String
    var _made: String  # what `_json` is of

    def __init__(out self):
        self.mode = GraphMode.list
        self.sel = -1
        self.port = String()
        self.param = String()
        self._json = String()
        self._made = String()

    def open(mut self):
        self.mode = GraphMode.list
        self.sel = -1
        self._made = String()

    def refresh(mut self, ed: Editor):
        """Turns to the list when the node, or the type, that the view is of went away: an undo, a line."""
        var node = self.mode == GraphMode.node or self.mode == GraphMode.source
        var typed = self.mode == GraphMode.kind or self.mode == GraphMode.source
        if (node and ed.graph.node_index(self.sel) < 0) or (typed and not graph_typed(ed.graph)):
            self.mode = GraphMode.list

    def back(mut self) -> Bool:
        """A view up; False from the list, where the page shuts."""
        if self.mode == GraphMode.list:
            return False
        self.mode = GraphMode.node if self.mode == GraphMode.source else GraphMode.list
        return True

    def add(mut self, ed: Editor) -> Bool:
        """The rail's 節點: the kinds."""
        if self.mode != GraphMode.list or ed.playing or not graph_typed(ed.graph):
            return False
        self.mode = GraphMode.kind
        return True

    def press(mut self, id: String, mut ed: Editor) raises -> String:
        """What it did, for the log of taps; nothing when it did nothing."""
        self.refresh(ed)
        var w = _cut(id)
        var what = w[0].copy()
        var of = w[1].copy()
        ref g = ed.graph
        if what == "graph_text":
            var one = _cut(of)
            var typed = _cut(one[1])
            var text = typed[1].replace(" ", "_")
            var node = Int(one[0])
            if ed.playing or g.node_index(node) < 0 or text.byte_length() == 0 or text == param_value(g, node, typed[0]):
                return String()
            ed.request("graph_set " + one[0] + " " + typed[0] + " " + text)
            return "graph text " + typed[0]
        match self.mode:
            case .list:
                if what == "graph_node":
                    if g.node_index(Int(of)) < 0:
                        return String()
                    self.sel = Int(of)
                    self.mode = GraphMode.node
                    return "graph node " + of
                if what == "graph_types" and not ed.playing:
                    self.mode = GraphMode.types
                    return "graph type_open"
            case .node:
                return self._press_node(what, of, ed)
            case .kind:
                if what == "graph_kind" and not ed.playing:
                    self.sel = next_node_id(g)
                    self.mode = GraphMode.node
                    ed.request("graph_add " + String(self.sel) + " " + of)
                    return "graph add " + of
            case .types:
                if what == "graph_type" and not ed.playing:
                    self.mode = GraphMode.list
                    ed.request("graph_type " + of)
                    return "graph type " + of
            case .source:
                var one = _cut(of)
                if what != "graph_from" or ed.playing or one[0] != String(self.sel):
                    return String()
                var target = String(self.sel) + "." + self.port
                self.mode = GraphMode.node
                if one[1] != "-":
                    ed.request("graph_wire " + one[1] + " " + target)
                elif source_text(g, self.sel, self.port) != String(NONE_TEXT):
                    ed.request("graph_disconnect " + target)
                return "graph wire " + one[1]
        return String()

    def _press_node(mut self, what: String, of: String, mut ed: Editor) raises -> String:
        var one = _cut(of)
        if one[0] != String(self.sel):
            return String()
        var set = "graph_set " + one[0] + " "
        if what == "graph_param":
            if param_value(ed.graph, self.sel, one[1]).byte_length() > 0 and _is_number(param_value(ed.graph, self.sel, one[1])):
                self.param = one[1].copy()
                return "graph value " + self.param
            if ed.playing:
                return String()
            ed.request(set + one[1] + " 0")
            return "graph param set"
        if ed.playing:
            return String()
        if what == "graph_in":
            self.port = one[1].copy()
            self.mode = GraphMode.source
            return "graph input " + self.port
        if what == "graph_remove":
            self.mode = GraphMode.list
            ed.request("graph_remove " + one[0])
            return "graph remove"
        if what == "graph_less" or what == "graph_more":
            var more = what == "graph_more"
            self._choose(ed.graph)
            if self.param.byte_length() == 0:
                return String()
            var now = Float64(param_value(ed.graph, self.sel, self.param))
            ed.request(set + self.param + " " + String(_round2(now + (0.1 if more else -0.1))))
            return "graph param plus" if more else "graph param minus"
        return String()

    def _what(self, g: Graph, gt: GraphType, key: String) -> Int:
        """PARAM_UNSET ... of a parameter of the node that is up."""
        if gt.is_text_param(g.nodes[g.node_index(self.sel)].kind, key):
            return PARAM_TEXT
        var v = param_value(g, self.sel, key)
        if v.byte_length() == 0:
            return PARAM_UNSET
        return PARAM_NUMBER if _is_number(v) else PARAM_OTHER

    def _choose(mut self, g: Graph) raises:
        """`param` is one of the node's numbers: the first one unless a tap chose another."""
        var gt = StandardGraphs.find(g.type_name) if graph_typed(g) else GraphType(String("none"))
        var first = String()
        for key in param_keys(g, gt, self.sel):
            if self._what(g, gt, key) == PARAM_NUMBER:
                if key == self.param:
                    return
                if first.byte_length() == 0:
                    first = key.copy()
        self.param = first^

    def json(mut self, ed: Editor) raises -> String:
        self.refresh(ed)
        if self.mode == GraphMode.node:
            self._choose(ed.graph)
        var made = String(ed.edits) + "/" + String(len(ed.order)) + "/" + String(len(ed.redo_order)) + "/" + String(len(ed.graph.nodes)) + "/" + String(self.mode.code())
        made += "/" + String(self.sel) + "/" + self.port + "/" + self.param
        if made != self._made:  # laying out the cards and checking the graph is too slow for every frame
            self._made = made^
            self._json = self._view(ed.graph)
        return self._json.copy()

    def _view(self, g: Graph) raises -> String:
        var typed = graph_typed(g)
        var gt = StandardGraphs.find(g.type_name) if typed else GraphType(String("none"))
        var out = '{"view":"' + self.mode.word() + '","name":'
        var rows = List[Tuple[String, String]]()
        match self.mode:
            case .list:
                return out + json_text("節點圖 · " + g.name) + self._board(g, gt, typed) + "}"
            case .node:
                return out + json_text(node_title(g, self.sel)) + self._node(g, gt) + "}"
            case .kind:
                out += json_text("新增節點")
                for kd in gt.kinds:
                    rows.append((kd.name.copy(), kind_label(kd.name)))
            case .types:
                out += json_text("類型")
                for name in StandardGraphs.names():
                    rows.append((name.copy(), type_label(name)))
            case .source:
                out += json_text(node_title(g, self.sel) + " · " + port_label(self.port)) + ',"id":' + String(self.sel)
                rows.append((String("-"), String("不接")))
                var all = source_choices(g, gt, self.sel, self.port)
                for one in all:
                    var name = node_title(g, one.node)
                    for other in all:
                        if other.node == one.node and other.port != one.port:
                            name += " · " + port_label(one.port)
                            break
                    rows.append((String(one.node) + "." + one.port, name))
        out += ',"rows":['
        for i in range(len(rows)):
            out += ("," if i > 0 else "") + "[" + json_text(rows[i][0]) + "," + json_text(rows[i][1]) + "]"
        return out + "]}"

    def _board(self, g: Graph, gt: GraphType, typed: Bool) raises -> String:
        var out = ',"type":' + (json_text(type_label(g.type_name)) if typed else String("null")) + ',"problems":'
        out += (String(len(StandardGraphs.problems(g))) if typed else String("0")) + ',"chosen":' + String(self.sel) + ',"nodes":['
        if not typed:  # the type comes first
            return out + '],"links":[]'
        var cells = board_cells(g)
        for i in range(len(g.nodes)):
            ref n = g.nodes[i]
            var says = param_value(g, n.id, "name")
            if says.byte_length() == 0:
                for key in param_keys(g, gt, n.id):
                    var v = param_value(g, n.id, key)
                    if v.byte_length() > 0:
                        says = port_label(key) + " " + v
                        break
            out += ("," if i > 0 else "") + "[" + String(n.id) + "," + json_text(kind_label(n.kind) + node_number(g, n.id)) + "," + json_text(says) + "," + String(cells[i][0]) + "," + String(cells[i][1]) + ",["
            var kd = gt.find(n.kind)
            var used = kd >= 0 and len(gt.kinds[kd].outputs) == 0  # the output node feeds nothing by design
            for e in g.edges:
                used = used or e.src == n.id
            if kd >= 0:
                for j in range(len(gt.kinds[kd].inputs)):
                    ref p = gt.kinds[kd].inputs[j]
                    var fed = source_text(g, n.id, p.name) != String(NONE_TEXT)
                    out += ("," if j > 0 else "") + "[" + json_text(port_label(p.name)) + "," + String(0 if fed else (1 if p.required else 2)) + "]"
            out += "]," + String(0 if used else 1) + "]"
        out += '],"links":['
        var first = True
        for e in g.edges:
            var a = g.node_index(e.src)
            var b = g.node_index(e.dst)
            if a < 0 or b < 0:
                continue
            var at = 0
            var kd = gt.find(g.nodes[b].kind)
            if kd >= 0:
                for j in range(len(gt.kinds[kd].inputs)):
                    if gt.kinds[kd].inputs[j].name == e.dst_port:
                        at = j
            out += ("" if first else ",") + "[" + String(a) + "," + String(b) + "," + String(at) + "]"
            first = False
        return out + "]"

    def _node(self, g: Graph, gt: GraphType) raises -> String:
        var out = ',"id":' + String(self.sel) + ',"inputs":['
        var kd = gt.find(g.nodes[g.node_index(self.sel)].kind)
        if kd >= 0:
            for j in range(len(gt.kinds[kd].inputs)):
                ref p = gt.kinds[kd].inputs[j]
                var says = String("沒接")
                for e in g.edges:
                    if e.dst == self.sel and e.dst_port == p.name:
                        says = node_title(g, e.src)
                        break
                out += ("," if j > 0 else "") + "[" + json_text(p.name) + "," + json_text(port_label(p.name)) + "," + json_text(says) + "]"
        out += '],"params":['
        var first = True
        for key in param_keys(g, gt, self.sel):
            var v = param_value(g, self.sel, key)
            out += ("" if first else ",") + "[" + json_text(key) + "," + json_text(port_label(key)) + "," + (json_text(v) if v.byte_length() > 0 else String("null"))
            out += "," + String(self._what(g, gt, key)) + "]"
            first = False
        return out + '],"chosen":' + json_text(self.param)
