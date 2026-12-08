"""Curves and node graphs as scene rows, and graph types by registration (ludens-engine #19, #20). Native, no GPU.
`pixi run -e wasm test-editor`.

- A curve written as `curve.<n>` rows and read back gives the same curve-asset bytes (`curve_to_bytes`), for values
  whose shortest decimal is long: 0.1, 1e-7, the largest and the smallest normal f32, a subnormal, -0.
- A graph written as `graph.<n>` rows and read back gives the same canonical text, type included.
- A graph type with 3 node kinds, defined here, is used by registering it next to the built-in one: nothing in
  editor/graph.mojo or the commands changes. Its graph validates; the animation type rejects the same graph.
- Two graph types with one name fail `check`, naming both packages; an unregistered type names the registered ones."""
from editor.command import StandardGraphs
from editor.builtin_anim_graph import AnimationGraph
from editor.curve import curve_to_bytes
from editor.ext import GraphKind, GraphType, GraphTypeRegistry, PortDef
from editor.graph import graph_from_text, graph_to_text
from editor.scene_text import (
    GRAPH_PREFIX, curve_from_text, curve_to_rows, lines_to_rows, numbered_rows, rows_to_lines, scene_rows_from_text, scene_rows_to_text,
)
from embed.scene_io import SceneField
from geometry.vec import Real, Vec3


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


struct DialogueGraph(GraphKind):
    """A test graph type with 3 node kinds: lines chain into a choice, which ends."""

    def __init__(out self):
        pass

    @staticmethod
    def type_name() -> String:
        return "dialogue"

    @staticmethod
    def source() -> String:
        return "tests.editor_scene_rows"

    def make(self) raises -> GraphType:
        var t = GraphType("dialogue")
        var flow_in = List[PortDef]()
        flow_in.append(PortDef(String("in"), String("flow"), True))
        var flow_out = List[PortDef]()
        flow_out.append(PortDef(String("next"), String("flow"), True))
        t.add_kind("start", List[PortDef](), flow_out.copy())
        t.add_kind("line", flow_in.copy(), flow_out.copy())
        t.add_kind("end", flow_in.copy(), List[PortDef]())
        return t^


struct DialogueAgain(GraphKind):
    def __init__(out self):
        pass

    @staticmethod
    def type_name() -> String:
        return "dialogue"

    @staticmethod
    def source() -> String:
        return "tests.other_plugin"

    def make(self) raises -> GraphType:
        return GraphType("dialogue")


def f32_from_bits(u: UInt32) -> Float32:
    var x = u
    return Pointer(to=x).unsafe_bitcast[Float32]()[]


def main() raises:
    var c = Check()

    # ---- curve rows
    var pts = List[Vec3]()
    pts.append(Vec3(Real(0.1), Real(0.2), Real(0.3), 0))
    pts.append(Vec3(Real(1e-7), Real(-3.7), Real(-0.0), 0))
    pts.append(Vec3(Real(f32_from_bits(0x7F7FFFFF)), Real(f32_from_bits(0x00800000)), Real(f32_from_bits(0x00000001)), 0))
    var rows = curve_to_rows(pts)
    var text = scene_rows_to_text(rows)
    var back = curve_from_text(text)
    c.ok(len(rows) == 3 and rows[0].path == "curve.1", "3 points are rows curve.1 .. curve.3")
    c.ok(curve_to_bytes(back) == curve_to_bytes(pts), "rows read back give the same curve-asset bytes (0.1, 1e-7, -0, max, min normal, subnormal)")
    c.ok(len(scene_rows_from_text(text)) == 0, "curve rows are not engine rows")
    var shuffled = String("curve.2 = 4 5 6\ncurve.10 = 7 8 9\ncurve.1 = 1 2 3\n")
    var sp = curve_from_text(shuffled)
    c.ok(len(sp) == 3 and sp[0][0] == 1 and sp[1][0] == 4 and sp[2][0] == 7, "rows are read in the order of n, not of the file")
    var failed = False
    try:
        _ = curve_from_text("curve.1 = 1 x 3\n")
    except e:
        failed = "curve.1" in String(e)
    c.ok(failed, "a bad number names its row")

    # ---- graph rows
    var g = graph_from_text("graph talk dialogue\nnode 1 start\nnode 2 line text=hi\nnode 3 end\nedge 1.next -> 2.in\nedge 2.next -> 3.in\n")
    var gtext = graph_to_text(g)
    var grows = lines_to_rows(gtext, GRAPH_PREFIX)
    var gback = graph_from_text(rows_to_lines(numbered_rows(scene_rows_to_text(grows), GRAPH_PREFIX)))
    c.ok(len(grows) == 6 and graph_to_text(gback) == gtext and gback.type_name == "dialogue", "a graph as graph.<n> rows reads back to the same canonical text, type included")
    c.ok(graph_to_text(graph_from_text("graph anim\nnode 1 clip\n")) == "graph anim\nnode 1 clip\n", "a header with no type keeps its old form")

    # ---- a graph type by registration only
    comptime Games = GraphTypeRegistry[AnimationGraph, DialogueGraph]
    Games.check()
    c.ok(len(Games.problems(g)) == 0, "the 3-kind dialogue type, registered beside the animation type, validates its graph")
    var as_anim = g.copy()
    as_anim.type_name = "animation"
    var p = Games.problems(as_anim)
    c.ok(len(p) >= 3 and "node 1" in p[0], "the animation type rejects the same graph, naming nodes (" + String(len(p)) + " problems)")
    var bad = g.copy()
    bad.remove_node(2)
    var pb = Games.problems(bad)
    c.ok(len(pb) == 1 and "node 3: required input `in` has no edge" in pb[0], "a dialogue end with no input is named")
    failed = False
    try:
        _ = StandardGraphs.problems(g)  # the built-ins alone do not know the dialogue type
    except e:
        failed = "unknown graph type `dialogue`" in String(e) and "animation" in String(e)
    c.ok(failed, "a type that is not registered is an error naming the registered ones")
    failed = False
    try:
        GraphTypeRegistry[DialogueGraph, DialogueAgain].check()
    except e:
        failed = "tests.editor_scene_rows" in String(e) and "tests.other_plugin" in String(e)
    c.ok(failed, "two graph types with one name: check names both packages")
    var untyped = graph_from_text("graph x\nnode 1 clip\n")
    var pu = StandardGraphs.problems(untyped)
    c.ok(len(pu) == 1 and "has no type" in pu[0], "a graph with nodes and no type is one problem")

    print("scene rows:", c.passed, "/", c.passed + c.failed, "checks")
    if c.failed > 0:
        raise Error("scene rows: " + String(c.failed) + " checks failed")
