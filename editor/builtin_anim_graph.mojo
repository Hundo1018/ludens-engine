"""The animation graph type (ludens-engine #20): the first graph type, registered through `editor.ext.GraphKind` like
any plugin's. Its node kinds follow engine 17.6: clips feed blends, a blend weight is a float, one output takes the
final pose."""
from editor.ext import GraphKind, GraphType, PortDef


def _pose(*names: String) -> List[PortDef]:
    var out = List[PortDef]()
    for n in names:
        out.append(PortDef(n, String("pose"), True))
    return out^


struct AnimationGraph(GraphKind):
    def __init__(out self):
        pass

    @staticmethod
    def type_name() -> String:
        return "animation"

    @staticmethod
    def source() -> String:
        return "editor.builtin_anim_graph"

    def make(self) raises -> GraphType:
        var t = GraphType("animation")
        t.add_kind("clip", List[PortDef](), _pose("out"))
        t.add_kind("blend2", _pose("a", "b"), _pose("out"))
        var wi = _pose("a", "b")
        wi.append(PortDef(String("weight"), String("float"), False))
        t.add_kind("blend_w", wi, _pose("out"))
        var fl = List[PortDef]()
        fl.append(PortDef(String("v"), String("float"), True))
        t.add_kind("param", List[PortDef](), fl)
        t.add_kind("output", _pose("pose"), List[PortDef]())
        t.add_param("clip", "name", text=True)
        t.add_param("blend2", "weight")
        t.add_param("param", "name", text=True)
        return t^
