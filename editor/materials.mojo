"""Draw materials as scene data (#16, editor step 6b): a named material is a shading model, a base colour, roughness, metallic and a texture
array layer, and a body names the material it is drawn with. The renderer already shades by those fields
(`game.draw_item.DrawItem`: `material`, `color`, `roughness`, `metallic`, `layer`; app/material.mojo); this module is
the part an editor edits and a scene file keeps.

In a scene file a material is five rows and the bodies that use it one more, all under `draw_material.<name>.`
(not `material.`: ludens-core writes its surface table, friction and softness, as `material.<k>.` rows):

    draw_material.brick.kind = uv            # color | uv | triplanar | pbr (game.draw_item MAT_COLOR, MAT_UV, MAT_TRIPLANAR, MAT_PBR)
    draw_material.brick.color = 0.8 0.3 0.2  # linear 0..1, multiplied with the texture
    draw_material.brick.roughness = 0.5      # 0..1, read by pbr
    draw_material.brick.metallic = 0         # 0..1, read by pbr
    draw_material.brick.layer = 1            # the texture array layer uv and triplanar sample (0 white, 1 the checker)
    draw_material.brick.bodies = 0 3         # the scene's bodies (as `body.<i>` numbers them) drawn with it

Materials are written sorted by name, so a scene's material rows are the same text however they were made. A body
with no material is drawn as before (the editor's own colours, MAT_COLOR)."""
from embed.scene_io import SceneField
from game.draw_item import MAT_COLOR, MAT_PBR, MAT_TRIPLANAR, MAT_UV
from std.collections import Dict

comptime MATERIAL_PREFIX = "draw_material."
comptime MAX_MATERIALS = 256  # a scene's draw materials; the 257th is refused
comptime MAX_LAYER = 255  # a layer above what the renderer loaded samples white (app/render3d.mojo)
comptime MAX_NAME = 32


def kind_name(kind: Int) -> String:
    if kind == MAT_UV:
        return "uv"
    if kind == MAT_TRIPLANAR:
        return "triplanar"
    if kind == MAT_PBR:
        return "pbr"
    return "color"


def kind_of(name: String) raises -> Int:
    if name == "color":
        return MAT_COLOR
    if name == "uv":
        return MAT_UV
    if name == "triplanar":
        return MAT_TRIPLANAR
    if name == "pbr":
        return MAT_PBR
    raise Error("material kind `" + name + "` is not one of color, uv, triplanar, pbr")


def next_kind(kind: Int) -> Int:
    """color -> uv -> triplanar -> pbr -> color: what the inspector's kind button steps through."""
    if kind == MAT_COLOR:
        return MAT_UV
    if kind == MAT_UV:
        return MAT_TRIPLANAR
    if kind == MAT_TRIPLANAR:
        return MAT_PBR
    return MAT_COLOR


def check_name(name: String) raises:
    """Letters, digits, `_` and `-`, 1 to MAX_NAME bytes: a name is one word of a command line and part of a row path."""
    var n = name.byte_length()
    if n == 0 or n > MAX_NAME:
        raise Error("a material name is 1 to " + String(MAX_NAME) + " letters, digits, `_` or `-`")
    for b in name.as_bytes():
        var ok = (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 45
        if not ok:
            raise Error("material name `" + name + "`: only letters, digits, `_` and `-`")


def unit(text: String, what: String) raises -> Float64:
    """A number in 0..1."""
    var v: Float64
    try:
        v = Float64(text)
    except:
        raise Error(what + ": `" + text + "` is not a number")
    if not (v >= 0.0 and v <= 1.0):
        raise Error(what + ": " + text + " is outside 0..1")
    return v


@fieldwise_init
struct MaterialDef(Copyable, Movable, Equatable):
    var name: String
    var kind: Int  # MAT_COLOR, MAT_UV, MAT_TRIPLANAR or MAT_PBR
    var r: Float64
    var g: Float64
    var b: Float64
    var roughness: Float64
    var metallic: Float64
    var layer: Int

    @staticmethod
    def default(name: String, kind: Int) -> Self:
        return Self(name, kind, 0.8, 0.8, 0.8, 0.5, 0.0, 1)

    def __eq__(self, other: Self) -> Bool:
        return (
            self.name == other.name and self.kind == other.kind and self.r == other.r and self.g == other.g and self.b == other.b
            and self.roughness == other.roughness and self.metallic == other.metallic and self.layer == other.layer
        )

    def set(mut self, field: String, values: List[String]) raises:
        """Set one field from command words: `kind <k>`, `color <r> <g> <b>`, `roughness <x>`, `metallic <x>`, `layer <n>`."""
        var want = 3 if field == "color" else 1
        if len(values) != want:
            raise Error("material " + field + ": expected " + String(want) + " value" + ("s" if want > 1 else ""))
        if field == "kind":
            self.kind = kind_of(values[0])
        elif field == "color":
            self.r = unit(values[0], "color")
            self.g = unit(values[1], "color")
            self.b = unit(values[2], "color")
        elif field == "roughness":
            self.roughness = unit(values[0], "roughness")
        elif field == "metallic":
            self.metallic = unit(values[0], "metallic")
        elif field == "layer":
            var n: Int
            try:
                n = Int(values[0])
            except:
                raise Error("layer: `" + values[0] + "` is not a whole number")
            if n < 0 or n > MAX_LAYER:
                raise Error("layer: " + values[0] + " is outside 0.." + String(MAX_LAYER))
            self.layer = n
        else:
            raise Error("material field `" + field + "` is not one of kind, color, roughness, metallic, layer")


struct MaterialTable(Copyable, Movable, Equatable):
    """The scene's materials, sorted by name, and which material each body (by handle) is drawn with."""

    var defs: List[MaterialDef]
    var uses: Dict[Int64, String]  # body handle -> material name; a body that is not here has none

    def __init__(out self):
        self.defs = List[MaterialDef]()
        self.uses = Dict[Int64, String]()

    def __eq__(self, other: Self) -> Bool:
        if len(self.defs) != len(other.defs) or len(self.uses) != len(other.uses):
            return False
        for i in range(len(self.defs)):
            if not (self.defs[i] == other.defs[i]):
                return False
        for e in self.uses.items():
            var o = other.uses.get(e.key)
            if not o or o.value() != e.value:
                return False
        return True

    def find(self, name: String) -> Int:
        for i in range(len(self.defs)):
            if self.defs[i].name == name:
                return i
        return -1

    def add(mut self, var d: MaterialDef) raises:
        if self.find(d.name) >= 0:
            raise Error("material `" + d.name + "` exists")
        if len(self.defs) >= MAX_MATERIALS:
            raise Error("a scene has at most " + String(MAX_MATERIALS) + " materials")
        var at = len(self.defs)
        for i in range(len(self.defs)):
            if self.defs[i].name > d.name:
                at = i
                break
        self.defs.insert(at, d^)

    def remove(mut self, name: String) raises:
        var i = self.find(name)
        if i < 0:
            raise Error("no material `" + name + "`")
        _ = self.defs.pop(i)
        var gone = List[Int64]()
        for e in self.uses.items():
            if e.value == name:
                gone.append(e.key)
        for h in gone:
            _ = self.uses.pop(h)

    def of_body(self, h: Int64) -> Int:
        """Index in `defs` of the material body `h` is drawn with, or -1."""
        var n = self.uses.get(h)
        if not n:
            return -1
        return self.find(n.value())

    def assign(mut self, h: Int64, name: String) raises:
        """Draw body `h` with material `name`; `none` takes its material away."""
        if name == "none":
            if h in self.uses:
                _ = self.uses.pop(h)
            return
        if self.find(name) < 0:
            raise Error("no material `" + name + "`")
        self.uses[h] = name

    def copy_use(mut self, src: Int64, dst: Int64):
        """Body `dst` (a copy of `src`) is drawn with `src`'s material. Not an undo step of its own: it belongs to the
        command that made `dst`, and an entry for a body that is gone again is never read (rows list live bodies)."""
        var n = self.uses.get(src)
        if n:
            self.uses[dst] = n.value()

    def rows(self, bodies: List[Int64]) -> List[SceneField]:
        """The scene rows; `bodies` are the scene's body handles in `body.<i>` order (EmbedWorld.bodies)."""
        var out = List[SceneField]()
        for d in self.defs:
            var p = String(MATERIAL_PREFIX) + d.name + "."
            out.append(SceneField(p + "kind", kind_name(d.kind)))
            out.append(SceneField(p + "color", String(d.r) + " " + String(d.g) + " " + String(d.b)))
            out.append(SceneField(p + "roughness", String(d.roughness)))
            out.append(SceneField(p + "metallic", String(d.metallic)))
            out.append(SceneField(p + "layer", String(d.layer)))
            var used = String()
            for i in range(len(bodies)):
                var n = self.uses.get(bodies[i])
                if n and n.value() == d.name:
                    used += (" " if used.byte_length() > 0 else "") + String(i)
            if used.byte_length() > 0:
                out.append(SceneField(p + "bodies", used))
        return out^

    def text(self, bodies: List[Int64]) -> String:
        """The rows as `path = value` lines: what a test compares."""
        var out = String()
        for r in self.rows(bodies):
            out += r.path + " = " + r.text + "\n"
        return out^


def materials_from_text(text: String, bodies: List[Int64]) raises -> MaterialTable:
    """The `draw_material.` rows of a scene's text; `bodies` are the loaded scene's handles (`body.<i>` order). An error
    names the line (1-based)."""
    var t = MaterialTable()
    var pending = List[Tuple[String, String, Int]]()  # (name, bodies text, line): read after every material exists
    var lines = text.split("\n")
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if not line.startswith(MATERIAL_PREFIX):
            continue
        var eq = line.find("=").or_else(-1)
        if eq < 0:
            continue  # scene_rows_from_text reports it
        var key = String(line[byte = MATERIAL_PREFIX.byte_length() : eq].strip())
        var value = String(line[byte = eq + 1 :].strip())
        var dot = key.find(".").or_else(-1)
        if dot <= 0:
            raise Error("line " + String(i + 1) + ": expected `draw_material.<name>.<field>`")
        var name = String(key[byte=:dot])
        var field = String(key[byte = dot + 1 :])
        try:
            check_name(name)
            if field == "bodies":
                pending.append((name, value, i + 1))
                continue
            if field != "kind" and field != "color" and field != "roughness" and field != "metallic" and field != "layer":
                raise Error("material field `" + field + "` is not one of kind, color, roughness, metallic, layer, bodies")
            var k = t.find(name)
            if k < 0:
                t.add(MaterialDef.default(name, MAT_COLOR))
                k = t.find(name)
            var words = List[String]()
            for w in value.split():
                words.append(String(w))
            t.defs[k].set(field, words)
        except e:
            raise Error("line " + String(i + 1) + ": " + String(e))
    for p in pending:
        for w in p[1].split():
            var idx: Int
            try:
                idx = Int(String(w))
            except:
                raise Error("line " + String(p[2]) + ": `" + String(w) + "` is not a body number")
            if idx < 0 or idx >= len(bodies):
                raise Error("line " + String(p[2]) + ": body " + String(idx) + " is not in this scene (it has " + String(len(bodies)) + ")")
            try:
                t.assign(bodies[idx], p[0])
            except e:
                raise Error("line " + String(p[2]) + ": " + String(e))
    return t^


@fieldwise_init
struct MaterialStep(Copyable, Movable):
    """One undo step of the material table: the whole table before and after (a table is small: at most MAX_MATERIALS
    definitions and one entry per body that has a material)."""
    var before: MaterialTable
    var after: MaterialTable
