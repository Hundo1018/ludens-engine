"""Draw material commands (#16, editor step 6b): make, change and delete the scene's materials, and say which material
bodies are drawn with. Each line is one undo step (`Editor.material_commit`); a line that changes nothing is refused.

    material_new <name> [<kind> [<handle>...]]       grey 0.8, roughness 0.5, metallic 0, layer 1; kind color, uv,
                                                     triplanar or pbr; the bodies named are drawn with it (one step)
    material_set <name> kind <k> | color <r> <g> <b> | roughness <x> | metallic <x> | layer <n>
    material_delete <name>                           its bodies go back to no material
    body_material <name|none> <handle>...            one step for every body named

A handle list may be the word `selection`: the editor's selection, which the panel sends (it can hold 10000 bodies)."""
from editor.ext import Command
from editor.state import Editor, MaterialDef, check_name, kind_of
from game.draw_item import MAT_COLOR


def _bodies(ed: Editor, args: List[String], start: Int, what: String) raises -> List[Int64]:
    """The bodies named by `args[start:]`: handles, or the word `selection` for the editor's selection (journaled by
    `select` / `select_many`, so a replay has the same one; a box selection of 10000 bodies does not fit one line)."""
    var out = List[Int64]()
    for k in range(start, len(args)):
        if args[k] == "selection":
            for h in ed.selection:
                if ed.world.is_alive(h):
                    out.append(h)
            continue
        var h: Int64
        try:
            h = Int64(Int(args[k]))
        except:
            raise Error(what + ": `" + args[k] + "` is not a handle")
        if not ed.world.is_alive(h):
            raise Error(what + ": " + args[k] + " is not a live body")
        out.append(h)
    return out^


struct MaterialNew(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "material_new"

    @staticmethod
    def source() -> String:
        return "editor.builtin_material"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """material_new <name> [kind [handle...]]: a new material, grey, roughness 0.5, metallic 0, layer 1, and the
        bodies named drawn with it, in one step (the panel's 新增)."""
        if len(args) < 1:
            raise Error("material_new: expected <name> [color|uv|triplanar|pbr [<handle>...]]")
        check_name(args[0])
        if args[0] == "none":
            raise Error("material_new: `none` means no material")
        var t = ed.materials.copy()
        t.add(MaterialDef.default(args[0], kind_of(args[1]) if len(args) >= 2 else MAT_COLOR))
        for h in _bodies(ed, args, 2, "material_new"):
            t.assign(h, args[0])
        ed.material_commit(t^, "material_new")


struct MaterialSet(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "material_set"

    @staticmethod
    def source() -> String:
        return "editor.builtin_material"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """material_set <name> <field> <values>: kind, color (three values 0..1), roughness, metallic (0..1), layer."""
        if len(args) < 3:
            raise Error("material_set: expected <name> <field> <value...>")
        var t = ed.materials.copy()
        var i = t.find(args[0])
        if i < 0:
            raise Error("material_set: no material `" + args[0] + "`")
        var values = List[String]()
        for k in range(2, len(args)):
            values.append(args[k])
        t.defs[i].set(args[1], values)
        ed.material_commit(t^, "material_set")


struct MaterialDelete(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "material_delete"

    @staticmethod
    def source() -> String:
        return "editor.builtin_material"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """material_delete <name>: the bodies that used it are drawn with no material."""
        if len(args) != 1:
            raise Error("material_delete: expected <name>")
        var t = ed.materials.copy()
        t.remove(args[0])
        ed.material_commit(t^, "material_delete")


struct BodyMaterial(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "body_material"

    @staticmethod
    def source() -> String:
        return "editor.builtin_material"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """body_material <name|none> <handle>...: draw these bodies with that material, or with none; one step."""
        if len(args) < 2:
            raise Error("body_material: expected <name|none> <handle>...")
        var t = ed.materials.copy()
        var hs = _bodies(ed, args, 1, "body_material")
        if len(hs) == 0:
            raise Error("body_material: no body (the selection is empty)")
        for h in hs:
            t.assign(h, args[0])
        ed.material_commit(t^, "body_material")
