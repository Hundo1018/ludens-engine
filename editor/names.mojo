"""The names people give to bodies, and the groups they put them in (#10). Both are for the editor alone: a game that runs the
scene does not read them.

    body_name.3 = 左邊的火把      # body.3 is called this; two bodies may have the same name
    body_group.3 = 大廳           # and is in this group: a group is the bodies that name it, one level, and has no place of its own

A body without a name is shown by its kind and slot (`body_name` of editor/lists.mojo). The table is kept by handle, so a
name stays with its body when others are added and removed; the entry of a body that is gone is never read, and its body
finds it again when an undo brings it back. Scene format v2 (docs/scene-format.md) has the same two as `<id>.name` and the
`group` component."""
from embed.scene_io import SceneField
from std.collections import Dict

comptime NAME_PREFIX = "body_name."
comptime GROUP_PREFIX = "body_group."
comptime MAX_LABEL = 64  # characters of a name or a group


def check_label(text: String) raises -> String:
    """`text` as a name: without the spaces around it, 1 to MAX_LABEL characters, no control characters, something to see."""
    var out = String(text.strip())
    var n = 0
    var seen = False
    for c in out.codepoints():
        n += 1
        var v = Int(c.to_u32())
        if v < 32 or (v >= 127 and v < 160) or v == 0x2028 or v == 0x2029:
            raise Error("a name has no control characters")
        seen = seen or not (v == 0xA0 or v == 0xAD or 0x2000 <= v <= 0x200F or 0x202A <= v <= 0x202F or 0x205F <= v <= 0x206F or v == 0x3000 or v == 0xFEFF or 0xFE00 <= v <= 0xFE0F)
    if not seen:
        raise Error("the name is empty")
    if n > MAX_LABEL:
        raise Error("a name has at most " + String(MAX_LABEL) + " characters")
    return out^


@fieldwise_init
struct NameChange(Copyable, Movable):
    """One body's name (or group, `group`) before and after a step; empty: none."""
    var body: Int64
    var group: Bool
    var before: String
    var after: String


struct NameTable(Copyable, Movable, Equatable):
    var names: Dict[Int64, String]  # body handle -> name; a body that is not here has none
    var groups: Dict[Int64, String]  # body handle -> group

    def __init__(out self):
        self.names = Dict[Int64, String]()
        self.groups = Dict[Int64, String]()

    def __eq__(self, other: Self) -> Bool:
        return _same(self.names, other.names) and _same(self.groups, other.groups)

    def change(self, body: Int64, group: Bool, var after: String) -> NameChange:
        """What gives `body` the name (or the group) `after`."""
        var before = self.groups.get(body) if group else self.names.get(body)
        return NameChange(body, group, before.or_else(String()), after^)

    def apply(mut self, changes: List[NameChange], forward: Bool):
        for c in changes:
            var text = c.after.copy() if forward else c.before.copy()
            if c.group:
                _put(self.groups, c.body, text^)
            else:
                _put(self.names, c.body, text^)

    def copy_use(mut self, src: Int64, dst: Int64):
        """Body `dst`, a copy of `src`, has its name and group. No undo step of its own: it belongs to the command that made
        `dst`, and steps only touch the bodies they name, so it is still there when that command is redone."""
        var name = self.names.get(src)
        if name:
            self.names[dst] = name.value()
        var group = self.groups.get(src)
        if group:
            self.groups[dst] = group.value()

    def members(self, group: String, bodies: List[Int64]) -> List[Int64]:
        """The bodies of `group` among `bodies`, in their order."""
        var out = List[Int64]()
        if group.byte_length() > 0:
            for h in bodies:
                var g = self.groups.get(h)
                if g and g.value() == group:
                    out.append(h)
        return out^

    def rows(self, bodies: List[Int64]) -> List[SceneField]:
        """The scene rows; `bodies` are the scene's body handles in `body.<i>` order (EmbedWorld.bodies)."""
        var out = List[SceneField]()
        if len(self.names) == 0 and len(self.groups) == 0:
            return out^
        for i in range(len(bodies)):
            var name = self.names.get(bodies[i])
            if name:
                out.append(SceneField(String(NAME_PREFIX) + String(i), name.value()))
            var group = self.groups.get(bodies[i])
            if group:
                out.append(SceneField(String(GROUP_PREFIX) + String(i), group.value()))
        return out^


def _same(a: Dict[Int64, String], b: Dict[Int64, String]) -> Bool:
    if len(a) != len(b):
        return False
    for e in a.items():
        var o = b.get(e.key)
        if not o or o.value() != e.value:
            return False
    return True


def _put(mut d: Dict[Int64, String], body: Int64, var text: String):
    if text.byte_length() > 0:
        d[body] = text^
    elif body in d:
        _ = d.pop(body, String())


def names_from_text(text: String, bodies: List[Int64]) raises -> NameTable:
    """The names and groups in a scene's text; `bodies` are the loaded scene's handles (`body.<i>` order). An error names
    the line (1-based)."""
    var t = NameTable()
    var lines = List(text.split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        var group = line.startswith(GROUP_PREFIX)
        if not group and not line.startswith(NAME_PREFIX):
            continue
        guard case .some(eq) = line.find("=") else:
            continue  # scene_rows_from_text reports it
        try:
            var number = String(line[byte = (GROUP_PREFIX if group else NAME_PREFIX).byte_length() : eq].strip())
            var at = -1
            try:
                at = Int(number)
            except:
                pass
            if at < 0 or String(at) != number:
                raise Error("`" + number + "` is not a body number")
            if at >= len(bodies):
                raise Error("body " + number + " is not in this scene (it has " + String(len(bodies)) + ")")
            var says = check_label(String(line[byte = eq + 1 :]))
            if group:
                t.groups[bodies[at]] = says^
            else:
                t.names[bodies[at]] = says^
        except e:
            raise Error("line " + String(i + 1) + ": " + String(e))
    return t^
