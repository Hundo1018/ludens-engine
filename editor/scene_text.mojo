"""The flat text form of a scene (ludens-engine #9, slice 1): one `path = value` row per line.

`#` starts a comment, blank lines are ignored, and a path appears once. The rows are the engine's
(`scene_to_fields`), so a new scene property is a new row and this module does not change. Prefabs, nested scenes
and asset references are layered on top of these rows by the format work that follows in #9.

A scene can carry its event sheet (#24) as rows `sheet.<n> = <one line of the sheet>`, read in the order of `n`. They
are this format's rows, not the engine's: `scene_rows_from_text` leaves them out, `scene_sheet_from_text` returns them
as sheet text. In a scene's sheet a body is written `@<i>`, the i-th body of the scene (`body.<i>` rows), because a
handle is only known once the scene is loaded; `sheet_with_handles` puts the handles in.

The same way, the curve being edited (#19) is rows `curve.<n> = <x> <y> <z>` (control point n, from 1) and the node
graph (#20) rows `graph.<n> = <one line of its canonical text>` (`editor.graph.graph_to_text`), and the dialogue (#161)
rows `dialogue.<n> = <one line of its text>` (game/dialogue_text.mojo, comments and blank lines dropped). A number is written as
the shortest decimal that reads back to the same 64-bit value, so a save and a load give the same control-point bytes.
All four kinds are this format's rows: `scene_rows_from_text` leaves out every row that starts with one of
`EDITOR_PREFIXES`.

A scene names the assets it uses (#12, #15) as rows `asset.<name> = <source path>`, the path relative to the project
and imported by `ludens import`. `scene_asset_rows` returns them, and `ludens pack` puts exactly the artifacts of these
sources in a build."""
from std.collections import Dict
from geometry.vec import Real, Vec3
from embed.scene_io import SceneField
from editor.materials import MATERIAL_PREFIX
from editor.names import GROUP_PREFIX, NAME_PREFIX
from editor.tables import TABLE_GONE_PREFIX, TABLE_PREFIX, TABLE_VALUE_PREFIX

comptime SCENE_HEADER = "# ludens scene: one `path = value` row per line\n"
comptime SHEET_PREFIX = "sheet."
comptime DIALOGUE_PREFIX = "dialogue."
comptime CURVE_PREFIX = "curve."
comptime GRAPH_PREFIX = "graph."
comptime ASSET_PREFIX = "asset."


def _editor_row(key: String) -> Bool:
    return key.startswith(SHEET_PREFIX) or key.startswith(DIALOGUE_PREFIX) or key.startswith(CURVE_PREFIX) or key.startswith(GRAPH_PREFIX) or key.startswith(ASSET_PREFIX) or key.startswith(MATERIAL_PREFIX) or key.startswith(NAME_PREFIX) or key.startswith(GROUP_PREFIX) or key.startswith(TABLE_PREFIX) or key.startswith(TABLE_VALUE_PREFIX) or key.startswith(TABLE_GONE_PREFIX)


def scene_rows_to_text(rows: List[SceneField]) -> String:
    var out = String(SCENE_HEADER)
    for i in range(len(rows)):
        out += rows[i].path + " = " + rows[i].text + "\n"
    return out^


def scene_rows_from_text(text: String) raises -> List[SceneField]:
    """Parse rows. An error names its line (1-based)."""
    var rows = List[SceneField]()
    var seen = Dict[String, Int]()
    var lines = List(text.split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        guard case .some(eq) = line.find("=") else:
            raise Error("line " + String(i + 1) + ": expected `path = value`, got `" + line + "`")
        var key = String(line[byte=:eq].strip())
        var value = String(line[byte = eq + 1 :].strip())
        if key.byte_length() == 0:
            raise Error("line " + String(i + 1) + ": the row has no path")
        if key in seen:
            raise Error("line " + String(i + 1) + ": duplicate row `" + key + "` (first on line " + String(seen[key]) + ")")
        seen[key] = i + 1
        if _editor_row(key):
            continue  # this format's own rows: see numbered_rows
        rows.append(SceneField(key, value))
    return rows^


def _whole(t: String) -> Int:
    """A whole number >= 0 made of digits only, or -1."""
    if t.byte_length() == 0 or t.byte_length() > 9:
        return -1
    var n = 0
    for b in t.as_bytes():
        if b < 48 or b > 57:
            return -1
        n = n * 10 + Int(b) - 48
    return n


def scene_sheet_rows(text: String) raises -> List[SceneField]:
    """The scene's `sheet.<n>` rows in the order of n, as (row name, sheet line). An error names its line."""
    return numbered_rows(text, SHEET_PREFIX)


def numbered_rows(text: String, prefix: String) raises -> List[SceneField]:
    """The scene's `<prefix><n>` rows in the order of n, as (row name, value). An error names its line."""
    var nums = List[Int]()
    var out = List[SceneField]()
    var lines = List(text.split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        guard case .some(eq) = line.find("=") else:
            continue  # scene_rows_from_text reports it
        var key = String(line[byte=:eq].strip())
        if not key.startswith(prefix):
            continue
        var n = _whole(String(key[byte = prefix.byte_length() :]))
        if n < 1:
            raise Error("line " + String(i + 1) + ": `" + key + "` must be " + prefix + "<n> with n a whole number >= 1")
        var value = String(line[byte = eq + 1 :].strip())
        var at = len(nums)
        while at > 0 and nums[at - 1] > n:
            at -= 1
        nums.insert(at, n)
        out.insert(at, SceneField(key, value))
    return out^


def scene_sheet_from_text(text: String) raises -> String:
    """The event sheet a scene carries, one sheet line per `sheet.<n>` row; empty when it has none."""
    var rows = scene_sheet_rows(text)
    var out = String()
    for i in range(len(rows)):
        out += rows[i].text + "\n"
    return out^


def sheet_to_rows(sheet: String) -> List[SceneField]:
    """Sheet text as scene rows, numbered from 1; blank lines and comments are dropped."""
    var out = List[SceneField]()
    var lines = List(sheet.split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        out.append(SceneField(SHEET_PREFIX + String(len(out) + 1), line))
    return out^


def sheet_missing_refs(sheet: String, bodies: Int) -> Int:
    """How many words `@<i>` name no body of a scene with `bodies` bodies (a body was deleted after the line was written)."""
    var n = 0
    for line in sheet.split("\n"):
        for p in line.split():
            var w = String(p)
            if w.startswith("@"):
                try:
                    var idx = _whole(String(w[byte=1:]))
                    if idx < 0 or idx >= bodies:
                        n += 1
                except:
                    n += 1
    return n


def sheet_renumber(sheet: String, before: List[Int64], after: List[Int64]) -> String:
    """The sheet with each word `@<i>` naming body i of `before` rewritten to that body's index in `after` (#451). Bodies
    are numbered in slot order, so removing a body moves every later one down and a new body that reuses a freed slot moves
    later ones up. A word naming a body that `after` lacks becomes `@-1`, which names no body: the 問題 page lists it.
    Words that named no body before are kept. Returns `sheet` unchanged (same text) when no index moves."""
    if sheet.byte_length() == 0:
        return sheet
    var index = Dict[Int64, Int]()
    for i in range(len(after)):
        index[after[i]] = i
    var moved = False
    var map = List[Int]()
    for i in range(len(before)):
        var j = index.get(before[i], -1)
        map.append(j)
        if j != i:
            moved = True
    if not moved:
        return sheet
    var out = String()
    var changed = False
    var lines = List(sheet.split("\n"))
    for li in range(len(lines)):
        if li > 0:
            out += "\n"
        var line = String(lines[li])
        if "@" not in line:
            out += line
            continue
        var parts = List(line.split(" "))
        for k in range(len(parts)):
            var w = String(parts[k])
            if w.startswith("@"):
                var idx = _whole(String(w[byte=1:]))
                if idx >= 0 and idx < len(map) and map[idx] != idx:
                    w = "@" + String(map[idx])
                    changed = True
            if k > 0:
                out += " "
            out += w
    return out^ if changed else sheet


def sheet_with_handles(sheet: String, handles: List[Int64], missing_ok: Bool = False) raises -> String:
    """Replace every word `@<i>` by the handle of the scene's i-th body. An error names the sheet line (1-based).
    `missing_ok`: a word naming no body becomes handle -1 instead (no body has it), so the rest of the sheet can be checked."""
    var out = String()
    var lines = List(sheet.split("\n"))
    for i in range(len(lines)):
        var parts = List(lines[i].split())
        for k in range(len(parts)):
            var w = String(parts[k])
            if w.startswith("@"):
                var idx = _whole(String(w[byte=1:]))
                if (idx < 0 or idx >= len(handles)) and missing_ok:
                    w = "-1"
                elif idx < 0 or idx >= len(handles):
                    raise Error("line " + String(i + 1) + ": `" + w + "` is not a body of this scene (it has " + String(len(handles)) + ", numbered from 0)")
                else:
                    w = String(handles[idx])
            if k > 0:
                out += " "
            out += w
        out += "\n"
    return out^


def lines_to_rows(text: String, prefix: String) -> List[SceneField]:
    """Text as `<prefix><n>` rows numbered from 1; blank lines and comments are dropped."""
    var out = List[SceneField]()
    var lines = List(text.split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        out.append(SceneField(prefix + String(len(out) + 1), line))
    return out^


def rows_to_lines(rows: List[SceneField]) -> String:
    var out = String()
    for i in range(len(rows)):
        out += rows[i].text + "\n"
    return out^


def curve_to_rows(points: List[Vec3]) -> List[SceneField]:
    """One `curve.<n> = x y z` row per control point, numbered from 1."""
    var out = List[SceneField]()
    for i in range(len(points)):
        var p = points[i]
        out.append(SceneField(CURVE_PREFIX + String(i + 1), String(Float64(p[0])) + " " + String(Float64(p[1])) + " " + String(Float64(p[2]))))
    return out^


def curve_from_text(text: String) raises -> List[Vec3]:
    """The scene's curve control points (none when it has no `curve.<n>` rows). An error names the row."""
    var rows = numbered_rows(text, CURVE_PREFIX)
    var out = List[Vec3]()
    for i in range(len(rows)):
        var parts = List(rows[i].text.split())
        if len(parts) != 3:
            raise Error("row `" + rows[i].path + "`: expected <x> <y> <z>, got `" + rows[i].text + "`")
        var c = List[Real]()
        for k in range(3):
            try:
                c.append(Real(Float64(String(parts[k]))))
            except:
                raise Error("row `" + rows[i].path + "`: `" + String(parts[k]) + "` is not a number")
        out.append(Vec3(c[0], c[1], c[2], 0))
    return out^


def scene_asset_rows(text: String) raises -> List[SceneField]:
    """The scene's `asset.<name> = <path>` rows in file order. A name is letters, digits, `_` and `-`; the path is
    relative (no leading `/`, no `..`) and uses `/`. An error names its line."""
    var out = List[SceneField]()
    var lines = List(text.split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        guard case .some(eq) = line.find("=") else:
            continue
        var key = String(line[byte=:eq].strip())
        if not key.startswith(ASSET_PREFIX):
            continue
        var name = String(key[byte = ASSET_PREFIX.byte_length() :])
        var ok = name.byte_length() > 0
        for b in name.as_bytes():
            if not ((b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 45):
                ok = False
        if not ok:
            raise Error("line " + String(i + 1) + ": `" + key + "` must be asset.<name> with a name of letters, digits, `_` or `-`")
        var path = String(line[byte = eq + 1 :].strip())
        if path.byte_length() == 0 or path.startswith("/") or ".." in path or "\\" in path:
            raise Error("line " + String(i + 1) + ": `" + key + "` must name a relative path inside the project, got `" + path + "`")
        out.append(SceneField(key, path))
    return out^


def scene_asset_text(text: String) raises -> String:
    """The asset rows as they go back into a saved scene, one per line."""
    var out = String()
    for r in scene_asset_rows(text):
        out += r.path + " = " + r.text + "\n"
    return out^
