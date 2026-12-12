"""Material commands (#16): make, change and delete the scene's materials, and say which material a body is drawn with.
Registered through `editor.ext` like any plugin's commands; each is one undo step (`Editor.material_commit`), and a
drag in the inspector (one merge key) is one step however many lines it sent.

    material_new <name> [color|uv|triplanar|pbr]     grey 0.8, roughness 0.5, metallic 0, layer 1
    material_set <name> kind <k> | color <r> <g> <b> | roughness <x> | metallic <x> | layer <n>
    material_delete <name>                           its bodies go back to no material
    body_material <handle> <name|none>"""
from editor.ext import Command
from editor.state import Editor, MaterialDef, check_name, kind_of
from game.draw_item import MAT_COLOR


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
        """material_new <name> [kind]: a new material, grey, roughness 0.5, metallic 0, layer 1."""
        if len(args) < 1 or len(args) > 2:
            raise Error("material_new: expected <name> [color|uv|triplanar|pbr]")
        check_name(args[0])
        if args[0] == "none":
            raise Error("material_new: `none` means no material")
        var t = ed.materials.copy()
        t.add(MaterialDef.default(args[0], kind_of(args[1]) if len(args) == 2 else MAT_COLOR))
        ed.material_commit(t^)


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
        ed.material_commit(t^)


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
        ed.material_commit(t^)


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
        """body_material <handle> <name|none>: draw the body with that material, or with none."""
        if len(args) != 2:
            raise Error("body_material: expected <handle> <name|none>")
        var h: Int64
        try:
            h = Int64(Int(args[0]))
        except:
            raise Error("body_material: `" + args[0] + "` is not a handle")
        if not ed.world.is_alive(h):
            raise Error("body_material: the handle is not a live body")
        var t = ed.materials.copy()
        t.assign(h, args[1])
        ed.material_commit(t^)
