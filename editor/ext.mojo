"""Extension API: commands, panels, type drawers, asset importers and graph types (ludens-engine #18, E13).

A plugin is a Mojo package linked into the same module at build time (the module is statically linked and Mojo
cannot load code at run time). A command is an empty struct that conforms to `Command`; a build lists the commands
it contains as the type parameters of `Registry`, and that list is the registration order:

    comptime Commands = Registry[MoveBody, MyPluginCommand]
    Commands.check()                        # raises, naming both sources, if two commands share a name
    Commands.run(ed, "my_command", args)    # dispatch by name
    Commands.names()                        # for `ludens cmd --list`, in registration order

The registry is a type, so there is no table to fill in at run time and nothing a plugin can reach except the
`Editor` state it is handed. Feasibility is measured in tests/editor_ext.mojo.

What a build registers is also written in `plugins.toml` (one `[[plugin]]` table per package, its names per
registration point); `scripts/plugins.py` reads it, fails on a name registered twice naming both packages, and checks it
against the registries compiled into `ludens-core` (`ludens cmd --list`)."""
from editor.graph import Graph, GraphType, PortDef, validate  # re-exported for graph-type plugins (R4)
from editor.state import Editor
from ui.geom import Rect
from ui.immediate import Ui


trait Command(Defaultable, Deinitable):
    @staticmethod
    def name() -> String:
        """The name used on the command line and by the GUI."""
        ...

    @staticmethod
    def source() -> String:
        """The package that registers it; named in a duplicate-name error."""
        ...

    def run(self, mut ed: Editor, args: List[String]) raises:
        """Execute. Errors must leave the world unchanged (use `ed.begin` / `touch` / `commit`: an open transaction is aborted when the command raises)."""
        ...


trait CommandSet:
    """A set of commands the entry points dispatch into by name (`Registry[...]`)."""

    @staticmethod
    def names() -> List[String]:
        ...

    @staticmethod
    def run(mut ed: Editor, name: String, args: List[String]) raises:
        ...


struct Registry[*Cmds: Command](CommandSet):
    @staticmethod
    def names() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Cmds)):
            out.append(Self.Cmds[i].name())
        return out^

    @staticmethod
    def sources() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Cmds)):
            out.append(Self.Cmds[i].source())
        return out^

    @staticmethod
    def check() raises:
        """Fail on a repeated name, naming the two registering packages. A build runs this once at start."""
        var names = Self.names()
        var sources = Self.sources()
        for i in range(len(names)):
            for j in range(i + 1, len(names)):
                if names[i] == names[j]:
                    raise Error("duplicate command '" + names[i] + "' registered by " + sources[i] + " and " + sources[j])

    @staticmethod
    def run(mut ed: Editor, name: String, args: List[String]) raises:
        comptime for i in range(len(Self.Cmds)):
            if Self.Cmds[i].name() == name:
                try:
                    Self.Cmds[i]().run(ed, args)
                except e:
                    ed.abort()  # a transaction the command left open is rolled back
                    raise e^
                return
        raise Error("unknown command: " + name)


# ---- panels -------------------------------------------------------------------------------------------------------

comptime DOCK_LEFT = 0
comptime DOCK_RIGHT = 1
comptime DOCK_BOTTOM = 2
comptime DOCK_CENTER = 3
comptime DOCK_TOP = 4  # a strip across the top (the toolbar)
comptime DOCK_STRIP = 5  # a strip between the centre and the bottom dock (the timeline)


trait Panel(Defaultable, Deinitable):
    """A panel of the editor GUI (#10). Stateless: what it keeps between frames goes in `ed.gui` (editor.state.GuiStore),
    and what it changes it asks for with `ed.request(line)`, a command line the GUI runs through the command registry
    after every panel has drawn (so a GUI session is a list of command lines `ludens script` can replay)."""

    @staticmethod
    def name() -> String: ...

    @staticmethod
    def source() -> String:
        """The package that registers it; named by `ludens cmd --list`."""
        return String()

    @staticmethod
    def dock() -> Int:
        """Default dock position (`DOCK_*`); a panel that does not say docks in the centre."""
        return DOCK_CENTER

    def draw(self, mut ui: Ui, area: Rect, mut ed: Editor) raises:
        """Draw into `ui` inside `area` with `ui/` widgets. Edits go through `Registry.run`, not around it."""
        ...


trait PanelSet:
    """A set of panels the GUI lays out and draws (`PanelRegistry[...]`)."""

    @staticmethod
    def names() -> List[String]:
        ...

    @staticmethod
    def docks() -> List[Int]:
        ...

    @staticmethod
    def draw_all(mut ui: Ui, areas: List[Rect], mut ed: Editor) raises:
        ...


struct PanelRegistry[*Ps: Panel](PanelSet):
    @staticmethod
    def sources() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Ps)):
            out.append(Self.Ps[i].source())
        return out^

    @staticmethod
    def names() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Ps)):
            out.append(Self.Ps[i].name())
        return out^

    @staticmethod
    def docks() -> List[Int]:
        var out = List[Int]()
        comptime for i in range(len(Self.Ps)):
            out.append(Self.Ps[i].dock())
        return out^

    @staticmethod
    def check() raises:
        var names = Self.names()
        for i in range(len(names)):
            for j in range(i + 1, len(names)):
                if names[i] == names[j]:
                    raise Error("duplicate panel '" + names[i] + "' (registrations " + String(i) + " and " + String(j) + ")")

    @staticmethod
    def draw_all(mut ui: Ui, areas: List[Rect], mut ed: Editor) raises:
        """Draw every panel, in registration order, into the matching entry of `areas`."""
        comptime for i in range(len(Self.Ps)):
            Self.Ps[i]().draw(ui, areas[i], ed)


# ---- type drawers -------------------------------------------------------------------------------------------------


trait TypeDrawer(Defaultable, Deinitable):
    @staticmethod
    def type_name() -> String:
        """The 17.11 `TypeSchema` type name this drawer shows and edits."""
        ...

    def draw(self, mut ui: Ui, area: Rect, value: String) raises -> String:
        """Show `value` (text form) and return the text after editing; equal to `value` when unchanged."""
        ...


struct DrawerRegistry[*Ds: TypeDrawer]:
    @staticmethod
    def type_names() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Ds)):
            out.append(Self.Ds[i].type_name())
        return out^

    @staticmethod
    def has(type_name: String) -> Bool:
        comptime for i in range(len(Self.Ds)):
            if Self.Ds[i].type_name() == type_name:
                return True
        return False

    @staticmethod
    def draw(type_name: String, mut ui: Ui, area: Rect, value: String) raises -> String:
        comptime for i in range(len(Self.Ds)):
            if Self.Ds[i].type_name() == type_name:
                return Self.Ds[i]().draw(ui, area, value)
        raise Error("no drawer for type " + type_name)


# ---- asset importers ----------------------------------------------------------------------------------------------


trait Importer(Defaultable, Deinitable):
    @staticmethod
    def extension() -> String:
        """File extension without the dot, lower case."""
        ...

    def import_file(self, data: List[UInt8]) raises -> List[UInt8]:
        """Turn source bytes into the bytes stored in the asset library (#12)."""
        ...


struct ImporterRegistry[*Is: Importer]:
    @staticmethod
    def extensions() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Is)):
            out.append(Self.Is[i].extension())
        return out^

    @staticmethod
    def check() raises:
        var e = Self.extensions()
        for i in range(len(e)):
            for j in range(i + 1, len(e)):
                if e[i] == e[j]:
                    raise Error("duplicate importer for ." + e[i])

    @staticmethod
    def import_file(path: String, data: List[UInt8]) raises -> List[UInt8]:
        var ext = String()
        var parts = path.split(".")
        if len(parts) > 1:
            ext = String(parts[len(parts) - 1]).lower()
        comptime for i in range(len(Self.Is)):
            if Self.Is[i].extension() == ext:
                return Self.Is[i]().import_file(data)
        raise Error("no importer for ." + ext)


# ---- graph types --------------------------------------------------------------------------------------------------


trait GraphKind(Defaultable, Deinitable):
    """A node-graph type (#20): its node kinds and ports as a `GraphType` table. Adding a graph type is registering one
    of these; the node-graph data model, commands and checks do not change."""

    @staticmethod
    def type_name() -> String:
        """The name a graph's header gives (`graph <name> <type>`)."""
        ...

    @staticmethod
    def source() -> String:
        """The package that registers it; named in a duplicate-name error."""
        ...

    def make(self) raises -> GraphType:
        ...


trait GraphTypeSet:
    @staticmethod
    def names() -> List[String]:
        ...

    @staticmethod
    def problems(g: Graph) raises -> List[String]:
        ...


struct GraphTypeRegistry[*Ks: GraphKind](GraphTypeSet):
    @staticmethod
    def names() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Ks)):
            out.append(Self.Ks[i].type_name())
        return out^

    @staticmethod
    def sources() -> List[String]:
        var out = List[String]()
        comptime for i in range(len(Self.Ks)):
            out.append(Self.Ks[i].source())
        return out^

    @staticmethod
    def check() raises:
        var names = Self.names()
        var sources = Self.sources()
        for i in range(len(names)):
            for j in range(i + 1, len(names)):
                if names[i] == names[j]:
                    raise Error("duplicate graph type '" + names[i] + "' registered by " + sources[i] + " and " + sources[j])

    @staticmethod
    def find(type_name: String) raises -> GraphType:
        comptime for i in range(len(Self.Ks)):
            if Self.Ks[i].type_name() == type_name:
                return Self.Ks[i]().make()
        var known = String()
        for n in Self.names():
            known += (", " if known.byte_length() > 0 else "") + n
        raise Error("unknown graph type `" + type_name + "` (registered: " + known + ")")

    @staticmethod
    def problems(g: Graph) raises -> List[String]:
        """Every problem of `g` against its registered type, each naming the node. A graph with nodes and no type is
        one problem; a type that is not registered raises."""
        if g.type_name.byte_length() == 0:
            var out = List[String]()
            if len(g.nodes) > 0:
                out.append("graph `" + g.name + "` has no type (header `graph <name> <type>`, command graph_type)")
            return out^
        return validate(g, Self.find(g.type_name))
