"""The node graph page's data (plan step 10b): labels, the sources an input may take, cycles, ids, parameters. Native only.
`pixi run -e wasm test-editor`."""
from editor.builtin_anim_graph import AnimationGraph
from editor.graph import Graph
from editor.graph_view import NONE_TEXT, next_node_id, node_title, param_keys, param_value, problem_words, reaches, source_choices, source_text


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


def sample() raises -> Graph:
    var g = Graph("anim")
    g.type_name = String("animation")
    g.add_node(1, "clip")
    g.add_node(2, "clip")
    g.add_node(3, "blend2")
    g.add_node(4, "output")
    g.connect(1, "out", 3, "a")
    g.connect(2, "out", 3, "b")
    g.connect(3, "out", 4, "pose")
    return g^


def main() raises:
    var c = Check()
    var t = AnimationGraph().make()
    var g = sample()
    var bad = sample()
    bad.add_node(7, "teleport")
    c.ok(source_text(g, 4, "pose") == "3.out" and source_text(g, 4, "x") == String(NONE_TEXT), "source_text")

    print("ids")
    c.ok(next_node_id(Graph("e")) == 0 and next_node_id(g) == 5, "next id: 0 for an empty graph, above the largest otherwise")
    var holes = Graph("h")
    holes.add_node(10, "clip")
    c.ok(next_node_id(holes) == 11, "ids need not start at 0")

    print("sources")
    c.ok(reaches(g, 1, 4) and not reaches(g, 4, 1) and reaches(g, 2, 2), "reaches follows edges one way; a node reaches itself")
    var a = source_choices(g, t, 3, "a")
    var names = String()
    for s in a:
        names += String(s.node) + " " + s.port + ";"
    c.ok(names == "1 out;2 out;", "blend2.a may take either clip, not itself and not downstream: " + names)
    var pose = source_choices(g, t, 4, "pose")
    c.ok(len(pose) == 3, "the output's input takes the 2 clips and the blend (" + String(len(pose)) + ")")
    c.ok(len(source_choices(g, t, 1, "out")) == 0, "a clip has no input `out`")
    c.ok(len(source_choices(g, t, 99, "a")) == 0 and len(source_choices(bad, t, 7, "a")) == 0, "unknown node or kind: nothing")
    var fl = Graph("f")
    fl.add_node(1, "param")
    fl.add_node(2, "blend_w")
    fl.add_node(3, "clip")
    var w = source_choices(fl, t, 2, "weight")
    c.ok(len(w) == 1 and w[0].node == 1 and w[0].port == "v", "a float input takes only float outputs")
    var chain = Graph("c")
    for i in range(40):
        chain.add_node(i, "blend2")
    for i in range(39):
        chain.connect(i, "out", i + 1, "a")
    c.ok(len(source_choices(chain, t, 0, "a")) == 0, "a 40-node chain: the head may take nothing (all downstream)")
    c.ok(len(source_choices(chain, t, 39, "b")) == 39, "the tail's b may take the 39 before it")

    print("parameters")
    var p = sample()
    p.set_param(1, "name", "walk")
    p.set_param(1, "speed", "2")
    var keys = param_keys(p, t, 1)
    c.ok(len(keys) == 2 and keys[0] == "name" and keys[1] == "speed", "declared parameters first, then the others on the node")
    c.ok(param_value(p, 1, "name") == "walk" and param_value(p, 1, "x") == "" and param_value(p, 9, "name") == "", "param_value")
    var kb = param_keys(p, t, 3)
    c.ok(len(kb) == 1 and kb[0] == "weight", "a blend declares weight though it is unset")

    print("problems")
    c.ok(problem_words(p, "node 3: required input `a` has no edge") == "混合 2 個：輸入 a 沒有接", "the only node of its kind is said by the kind: " + problem_words(p, "node 3: required input `a` has no edge"))
    c.ok(problem_words(p, "node 1: is part of, or fed by, a cycle") == "動畫片段 walk：形成循環", "a named node by its name: " + problem_words(p, "node 1: is part of, or fed by, a cycle"))
    p.add_node(8, "blend2")
    c.ok(node_title(p, 3) == "混合 2 個 #3" and node_title(p, 8) == "混合 2 個 #8" and problem_words(p, "node 8: required input `a` has no edge") == "混合 2 個 #8：輸入 a 沒有接", "two that read the same have their numbers, everywhere")
    p.set_param(2, "name", "walk")
    c.ok(node_title(p, 1) == "動畫片段 walk #1" and node_title(p, 2) == "動畫片段 walk #2", "two clips of one name too: " + node_title(p, 1))
    p.set_param(2, "name", "run")
    c.ok(node_title(p, 1) == "動畫片段 walk" and node_title(p, 2) == "動畫片段 run", "and none once their names differ")
    for m in ["", "node", "node x: y", "unknown graph type `ragdoll`"]:
        c.ok(problem_words(p, m) == m, "not understood, so as it is: `" + m + "`")
    print("editor_graph_view:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_graph_view failed")
