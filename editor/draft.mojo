"""Drafts and merging (ludens-engine #10, editor step 7): a scene saved on the device, handed to someone else as a file, and
merged back without losing either side's edits.

Two people (or a person and an agent) edit the same scene one after the other, with no live connection. A *draft* is a
file with the scene as its author left it and what is needed to put it together with another copy later:

    # ludens draft 1
    lineage 8231 4410 77        # hashes of the scenes this copy descends from, newest last (at most MAX_LINEAGE)
    scene 4821                  # the scene text, 4821 bytes follow
    <the scene text>
    base-delta                  # the scene this copy was last shared at ("base"), as its difference from the scene above
    body.3.pos.x = 1.5          #   a row whose base value differs from the scene's
    -body.7.friction            #   a row the scene has and the base does not

The payload is wrapped in the save container (`platform/save_store.mojo`: version, generation, checksum), so a damaged
or cut-off file is refused with its reason before any of it is read. The editor's autosave stores the same payload.

`merge_scenes(base, ours, theirs)` is a three-way merge by row (`path = value`), the format of editor/scene_text.mojo:

| rows | rule |
|---|---|
| a row the two sides have alike, or only one side changed | taken (the side that changed it) |
| both sides changed the same row to different values | a *conflict* (the merged text keeps `ours` until `resolve`) |
| `sheet.*`, `curve.*`, `graph.*` (numbered lines of one list) | all of a list or none: a list both sides changed is one conflict |
| bodies are added or deleted on one side (`bodies.count`, `joints.count`, `materials.count` differ from the base) and the other side changed any body, joint, material or sheet row | one conflict, "場景結構": a body is `body.<i>` by position, so a deleted body moves every later one and rows of the two sides no longer name the same body |

| an entry of a data table added or deleted on one side, any row of it changed on the other | one conflict on the entry: the edited cell alone would be left of it |

A row is never merged by value (two people moving one body to different places is a conflict, not an average). A
conflict lists its rows; `resolve` takes each conflict's rows from `ours` or from `theirs`, the rest of the merge stays.

`lineage` says whether a draft can be merged at all: the base text kept here must be a scene the draft descends from
(`lineage_has`). A draft with no common start merges against an empty base: rows both sides have alike are kept, every
other row is a conflict."""
from editor.scene_text import SCENE_HEADER
from embed.world import fnv1a
from platform.save_store import FileState, decode_save, encode_save
from std.collections import Dict

comptime DRAFT_VERSION = 1
comptime MAX_LINEAGE = 16
comptime DRAFT_HEADER = "# ludens draft 1\n"
comptime DRAFT_SUFFIX = ".ludensdraft"  # the host's accept list takes a dot and 1-16 letters or digits


def text_hash(text: String) -> UInt64:
    var b = List[UInt8](capacity=text.byte_length())
    for c in text.as_bytes():
        b.append(c)
    return fnv1a(b)


def lineage_has(lineage: List[UInt64], h: UInt64) -> Bool:
    for x in lineage:
        if x == h:
            return True
    return False


def lineage_add(mut lineage: List[UInt64], h: UInt64):
    """Append `h` as the newest (moved to the end when already there); only the newest MAX_LINEAGE stay."""
    var out = List[UInt64]()
    for x in lineage:
        if x != h:
            out.append(x)
    out.append(h)
    while len(out) > MAX_LINEAGE:
        _ = out.pop(0)
    lineage = out^


struct Row(Copyable, Movable):
    var path: String
    var text: String

    def __init__(out self, path: String, text: String):
        self.path = path
        self.text = text


def parse_rows(text: String) raises -> List[Row]:
    """Every `path = value` row, in order (comments and blank lines skipped). An error names its line (1-based)."""
    var out = List[Row]()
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
        out.append(Row(key, value))
    return out^


def rows_text(rows: List[Row]) -> String:
    var out = String(SCENE_HEADER)
    for r in rows:
        out += r.path + " = " + r.text + "\n"
    return out^


# ------------------------------------------------------------------ the payload


struct Draft(Movable):
    var scene: String
    var base: String
    var lineage: List[UInt64]

    def __init__(out self, scene: String, base: String, var lineage: List[UInt64]):
        self.scene = scene
        self.base = base
        self.lineage = lineage^


def _bytes(text: String) -> List[UInt8]:
    var b = List[UInt8](capacity=text.byte_length())
    for c in text.as_bytes():
        b.append(c)
    return b^


def _delta(scene: String, base: String) raises -> String:
    """The rows where `base` differs from `scene`: `path = value` for a base row the scene lacks or has otherwise,
    `-path` for a scene row the base lacks."""
    var s = Dict[String, String]()
    for r in parse_rows(scene):
        s[r.path] = r.text
    var b = Dict[String, String]()
    var out = String()
    for r in parse_rows(base):
        b[r.path] = r.text
        var v = s.get(r.path)
        if not v or v.value() != r.text:
            out += r.path + " = " + r.text + "\n"
    for r in parse_rows(scene):
        if r.path not in b:
            out += "-" + r.path + "\n"
    return out^


def draft_payload(scene: String, base: String, lineage: List[UInt64]) raises -> List[UInt8]:
    var t = String(DRAFT_HEADER)
    t += "lineage"
    for h in lineage:
        t += " " + String(h)
    t += "\nscene " + String(scene.byte_length()) + "\n" + scene + "\nbase-delta\n" + _delta(scene, base)
    return _bytes(t)


def draft_file(scene: String, base: String, lineage: List[UInt64], generation: Int = 1) raises -> List[UInt8]:
    """A draft as a file: the payload in the save container."""
    return encode_save(DRAFT_VERSION, generation, draft_payload(scene, base, lineage))


def _line_end(raw: String, pos: Int, why: String) raises -> Int:
    guard case .some(at) = raw.find("\n", pos) else:
        raise Error(why)
    return at


def _num(t: String) -> Optional[Int]:
    if t.byte_length() == 0 or t.byte_length() > 9:
        return None
    var n = 0
    for b in t.as_bytes():
        if b < 48 or b > 57:
            return None
        n = n * 10 + Int(b) - 48
    return n


def read_payload(payload: List[UInt8]) raises -> Draft:
    """Read what `draft_payload` wrote. Raises with the reason when the bytes are not one."""
    var raw = String(unsafe_from_utf8=payload)
    if not raw.startswith(DRAFT_HEADER):
        raise Error("not a ludens draft")
    var pos = DRAFT_HEADER.byte_length()
    var nl = _line_end(raw, pos, "the draft has no lineage line")
    if not String(raw[byte=pos:nl]).startswith("lineage"):
        raise Error("the draft has no lineage line")
    var lineage = List[UInt64]()
    var parts = List(String(raw[byte=pos:nl]).split())
    for i in range(1, len(parts)):
        var v = UInt64(0)
        var ok = parts[i].byte_length() > 0 and parts[i].byte_length() <= 20
        for c in parts[i].as_bytes():
            if c < 48 or c > 57:
                ok = False
                break
            v = v * 10 + UInt64(c - 48)
        if not ok:
            raise Error("the draft's lineage has `" + String(parts[i]) + "`")
        lineage.append(v)
    if len(lineage) > MAX_LINEAGE:
        raise Error("the draft's lineage has " + String(len(lineage)) + " entries (at most " + String(MAX_LINEAGE) + ")")
    pos = nl + 1
    nl = _line_end(raw, pos, "the draft has no scene")
    if not String(raw[byte=pos:nl]).startswith("scene "):
        raise Error("the draft has no scene")
    guard case .some(n) = _num(String(raw[byte = pos + 6 : nl])) else:
        raise Error("the draft's scene length is `" + String(raw[byte = pos + 6 : nl]) + "`")
    pos = nl + 1
    if pos + n + 1 > raw.byte_length():
        raise Error("the draft's scene is cut off (" + String(n) + " bytes expected)")
    var scene = String(raw[byte = pos : pos + n])
    pos += n
    if raw.as_bytes()[pos] != 10:
        raise Error("the draft's scene is longer than it says")
    pos += 1
    nl = _line_end(raw, pos, "the draft has no base")
    if String(raw[byte=pos:nl]) != "base-delta":
        raise Error("the draft has no base")
    # the base is the scene with the delta put over it
    var rows = parse_rows(scene)
    var at = Dict[String, Int]()
    for i in range(len(rows)):
        at[rows[i].path] = i
    var gone = Dict[String, Bool]()
    var added = List[Row]()
    var lines = List(String(raw[byte = nl + 1 :]).split("\n"))
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0:
            continue
        if line.startswith("-"):
            gone[String(line[byte=1:])] = True
            continue
        guard case .some(eq) = line.find("=") else:
            raise Error("the draft's base: expected `path = value`, got `" + line + "`")
        var key = String(line[byte=:eq].strip())
        var value = String(line[byte = eq + 1 :].strip())
        var k = at.get(key)
        if k:
            rows[k.value()].text = value
        else:
            added.append(Row(key, value))
    var base = List[Row]()
    for r in rows:
        if r.path not in gone:
            base.append(r.copy())
    for r in added:
        base.append(r.copy())
    return Draft(scene, rows_text(base), lineage^)


def read_draft(data: List[UInt8]) raises -> Draft:
    """Read a draft file (the save container around `draft_payload`); raises with the reason for a damaged or foreign file."""
    var d = decode_save(data)
    if d.state != FileState.valid:
        raise Error("not a readable draft: " + d.reason)
    if d.version != DRAFT_VERSION:
        raise Error("draft version " + String(d.version) + " is not one this editor reads (" + String(DRAFT_VERSION) + ")")
    return read_payload(d.payload)


# ------------------------------------------------------------------ the merge


struct Conflict(Copyable, Movable):
    var label: String  # what a person sees: "物件 3", "事件表", "場景結構"
    var paths: List[String]  # the rows `resolve` takes from one side
    var ours: Int  # how many of them differ from the base on our side
    var theirs: Int

    def __init__(out self, label: String):
        self.label = label
        self.paths = List[String]()
        self.ours = 0
        self.theirs = 0


struct Merged(Movable):
    var paths: List[String]  # the merged rows' paths in order: ours first, then the other side's new rows
    var texts: Dict[String, String]  # the merged value of each path (a path not in it is deleted)
    var ours: Dict[String, String]
    var theirs: Dict[String, String]
    var conflicts: List[Conflict]
    var from_theirs: Int  # rows taken from the other side without a conflict
    var kept_ours: Int  # rows only we changed

    def __init__(out self):
        self.paths = List[String]()
        self.texts = Dict[String, String]()
        self.ours = Dict[String, String]()
        self.theirs = Dict[String, String]()
        self.conflicts = List[Conflict]()
        self.from_theirs = 0
        self.kept_ours = 0

    def same_ours(self, other: Self, paths: List[String]) -> Bool:
        """Whether our side has the same value at each of `paths` as in `other` (a path neither has counts as the same)."""
        for p in paths:
            if self.ours.get(p) != other.ours.get(p):
                return False
        return True


def _segment(path: String, n: Int) -> String:
    """The first `n` dot-separated segments of `path`."""
    var count = 0
    var at = 0
    var bytes = path.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] == 46:
            count += 1
            if count == n:
                at = i
                return String(path[byte=:at])
    return path


def _first(path: String) -> String:
    return _segment(path, 1)


def unit_of(path: String) -> String:
    """The thing a row belongs to: `body.3`, `joint.2`, `draw_material.brick`, `material.0`, a list (`sheet`, `curve`,
    `graph`), a vector (`gravity`) or the row itself."""
    var f = _first(path)
    if f == "body_name" or f == "body_group":
        return "body." + String(path[byte = f.byte_length() + 1 :])
    if f == "body" or f == "joint" or f == "material" or f == "draw_material":
        return _segment(path, 2)
    if f == "table_value" or f == "table_gone":  # `table_value.loot.w005.damage` -> `entry.loot.w005`
        return "entry." + String(_segment(path, 3)[byte = f.byte_length() + 1 :])
    return f


def _is_entry(path: String) -> Bool:
    """The row says that an entry of a table was added or deleted."""
    return path.startswith("table_gone.") or (path.startswith("table_value.") and _segment(path, 3) == path)


def _is_list(unit: String) -> Bool:
    return unit == "sheet" or unit == "curve" or unit == "graph"


def _in_structure(path: String) -> Bool:
    var f = _first(path)
    return f == "body" or f == "body_name" or f == "body_group" or f == "joint" or f == "material" or f == "draw_material" or f == "sheet" or path == "bodies.count" or path == "joints.count" or path == "materials.count"


def _label(unit: String) -> String:
    var f = _first(unit)
    if f == "body":
        return "物件 " + String(unit[byte=5:])
    if f == "joint":
        return "關節 " + String(unit[byte=6:])
    if f == "draw_material":
        return "材質 " + String(unit[byte=14:])
    if f == "entry":
        return "資料表 " + String(unit[byte=6:])
    if unit == "sheet":
        return "事件表"
    if unit == "curve":
        return "路徑"
    if unit == "graph":
        return "節點圖"
    if unit == "gravity":
        return "重力"
    return unit


def _get(d: Dict[String, String], path: String) -> String:
    """The value, or the marker for absent (a row's text never holds a NUL)."""
    var v = d.get(path)
    if v:
        return v.value()
    return String("\0")


def _count(d: Dict[String, String], path: String) -> String:
    var v = d.get(path)
    if v:
        return v.value()
    return String("0")


def _dict(rows: List[Row]) -> Dict[String, String]:
    var d = Dict[String, String]()
    for r in rows:
        d[r.path] = r.text
    return d^


def merge_scenes(base: String, ours: String, theirs: String) raises -> Merged:
    """Three-way merge of the scene texts (see the module's table). `base` may be empty: nothing is then known of the common
    start. Raises when a text is not rows (the error names the text and the line)."""
    var base_rows = List[Row]()
    var our_rows = List[Row]()
    var their_rows = List[Row]()
    try:
        base_rows = parse_rows(base)
    except e:
        raise Error("base: " + String(e))
    try:
        our_rows = parse_rows(ours)
    except e:
        raise Error("ours: " + String(e))
    try:
        their_rows = parse_rows(theirs)
    except e:
        raise Error("theirs: " + String(e))
    var b = _dict(base_rows)
    var o = _dict(our_rows)
    var t = _dict(their_rows)
    var out = Merged()
    # every path once: ours in its order, then the new ones of theirs, then the base's (deleted on both sides)
    var order = List[String]()
    var known = Dict[String, Bool]()
    for r in our_rows:
        order.append(r.path)
        known[r.path] = True
    for r in their_rows:
        if r.path not in known:
            order.append(r.path)
            known[r.path] = True
    for r in base_rows:
        if r.path not in known:
            order.append(r.path)
            known[r.path] = True
    # bodies added or deleted: a position then names another body on that side
    var struct_o = _count(o, "bodies.count") != _count(b, "bodies.count") or _count(o, "joints.count") != _count(b, "joints.count") or _count(o, "materials.count") != _count(b, "materials.count")
    var struct_t = _count(t, "bodies.count") != _count(b, "bodies.count") or _count(t, "joints.count") != _count(b, "joints.count") or _count(t, "materials.count") != _count(b, "materials.count")
    var changed_o = False
    var changed_t = False
    var differ = False
    for p in order:
        if _in_structure(p):
            if _get(o, p) != _get(b, p):
                changed_o = True
            if _get(t, p) != _get(b, p):
                changed_t = True
            if _get(o, p) != _get(t, p):
                differ = True
    var whole = (struct_o or struct_t) and changed_o and changed_t and differ
    var structure = Conflict("場景結構")
    # a list (sheet, curve, graph) is decided as a whole, and so is an entry a side added or deleted: which side changed it
    var entries = Dict[String, Bool]()
    for p in order:
        if _is_entry(p) and (_get(o, p) != _get(b, p) or _get(t, p) != _get(b, p)):
            entries[unit_of(p)] = True
    var list_o = Dict[String, Bool]()
    var list_t = Dict[String, Bool]()
    for p in order:
        var u = unit_of(p)
        if _is_list(u) or u in entries:
            if _get(o, p) != _get(b, p):
                list_o[u] = True
            if _get(t, p) != _get(b, p):
                list_t[u] = True
    var by_unit = Dict[String, Int]()  # the conflict of a unit, an index into out.conflicts
    for p in order:
        var ov = _get(o, p)
        var tv = _get(t, p)
        var bv = _get(b, p)
        var pick = ov  # the merged value
        var conflict = False
        if whole and _in_structure(p):
            if ov != tv:
                conflict = True
                structure.paths.append(p)
                if ov != bv:
                    structure.ours += 1
                if tv != bv:
                    structure.theirs += 1
        elif ov == tv:
            pick = ov
        elif _is_list(unit_of(p)) or unit_of(p) in entries:
            var u = unit_of(p)
            var co = u in list_o
            var ct = u in list_t
            if co and ct:
                conflict = True
                var k = by_unit.get(u)
                if not k:
                    out.conflicts.append(Conflict(_label(u)))
                    by_unit[u] = len(out.conflicts) - 1
                    k = by_unit.get(u)
                out.conflicts[k.value()].paths.append(p)
                if ov != bv:
                    out.conflicts[k.value()].ours += 1
                if tv != bv:
                    out.conflicts[k.value()].theirs += 1
            elif ct:
                pick = tv
        elif ov == bv:
            pick = tv
        elif tv == bv:
            pick = ov
        else:
            conflict = True
            var u = unit_of(p)
            var k = by_unit.get(u)
            if not k:
                out.conflicts.append(Conflict(_label(u)))
                by_unit[u] = len(out.conflicts) - 1
                k = by_unit.get(u)
            out.conflicts[k.value()].paths.append(p)
            if ov != bv:
                out.conflicts[k.value()].ours += 1
            if tv != bv:
                out.conflicts[k.value()].theirs += 1
        if not conflict:
            if pick != ov and pick == tv:
                out.from_theirs += 1
            elif ov != bv and tv == bv:
                out.kept_ours += 1
        if pick != "\0":
            out.paths.append(p)
            out.texts[p] = pick
    if whole and len(structure.paths) > 0:
        out.conflicts.append(structure^)
    out.ours = o^
    out.theirs = t^
    return out^


def resolve(m: Merged, take_theirs: List[Bool]) raises -> String:
    """The merged scene text: each conflict's rows from `theirs` where `take_theirs[i]` is True, else from `ours` (the
    default). `take_theirs` has one entry per conflict, in the order of `m.conflicts`."""
    if len(take_theirs) != len(m.conflicts):
        raise Error("resolve: " + String(len(m.conflicts)) + " conflicts, " + String(len(take_theirs)) + " choices")
    var texts = m.texts.copy()
    var paths = m.paths.copy()
    var listed = Dict[String, Bool]()
    for p in paths:
        listed[p] = True
    for i in range(len(m.conflicts)):
        if not take_theirs[i]:
            continue
        for p in m.conflicts[i].paths:
            var v = m.theirs.get(p)
            if v:
                texts[p] = v.value()
                if p not in listed:
                    paths.append(p)
                    listed[p] = True
            else:
                _ = texts.pop(p, String())
    var rows = List[Row]()
    for p in paths:
        var v = texts.get(p)
        if v:
            rows.append(Row(p, v.value()))
    return rows_text(rows)
