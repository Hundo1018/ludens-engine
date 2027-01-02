"""The data tables a scene edits (ludens-engine #10, editor step 14a, T35): which files, and the edited cells.

A scene names a table by one row and keeps each edited cell as one row; the table file itself is not rewritten until it
is exported, so the scene, the autosave and a draft carry the edits and the file stays as `ludens check` read it:

    table.<name> = <schema path> <schema sha256> <table path> <table sha256>
    table_value.<name>.<entry>.<field> = <text>
    table_value.<name>.<entry> = +          # an entry added here; its cells are the rows above
    table_gone.<name>.<entry> = 1           # an entry of the file that was deleted; one added again under its id is a new one

The bytes of the two files are kept by SHA-256 in the editor's shelf, as for imported assets: the page's file picker
puts them there, `ludens-core script` / `cmd` / a session read them from `<scene directory>/<path>`
(editor/asset_disk.mojo) and check the SHA-256. A table whose bytes are not loaded keeps its rows and is listed as such.
Standard library only."""
from embed.scene_io import SceneField

comptime TABLE_PREFIX = "table."
comptime TABLE_VALUE_PREFIX = "table_value."
comptime TABLE_GONE_PREFIX = "table_gone."
comptime MAX_ENTRY_ID = 64  # bytes of an id given here
comptime MAX_TABLES = 64
comptime MAX_TABLE_PATH = 200
comptime MAX_TABLE_VALUE = 1000  # bytes of one cell's text (a journal line is at most 4096)


struct EdTable(Copyable, Movable):
    var name: String  # the file name without `.table`; also the schema's table name
    var schema_path: String
    var schema_sha: String
    var table_path: String
    var table_sha: String
    var keys: List[String]  # `<entry>.<field>`, in the order they were first edited
    var values: List[String]  # the cell's text; `+` for the key `<entry>` of an entry added here
    var gone: List[String]  # the file's entries that are deleted

    def __init__(out self, name: String, schema_path: String, schema_sha: String, table_path: String, table_sha: String):
        self.name = name
        self.schema_path = schema_path
        self.schema_sha = schema_sha
        self.table_path = table_path
        self.table_sha = table_sha
        self.keys = List[String]()
        self.values = List[String]()
        self.gone = List[String]()

    def find(self, key: String) -> Int:
        for i in range(len(self.keys)):
            if self.keys[i] == key:
                return i
        return -1

    def added(self, entry: String) -> Bool:
        """The entry was added here: the file does not have it, or had another one under this id that is deleted."""
        return self.find(entry) >= 0

    def forget(mut self, entry: String):
        """Drops what is set of an entry."""
        var keys = List[String]()
        var values = List[String]()
        for i in range(len(self.keys)):
            if self.keys[i] != entry and not self.keys[i].startswith(entry + "."):
                keys.append(self.keys[i])
                values.append(self.values[i])
        self.keys = keys^
        self.values = values^

    def changes(self) -> Int:
        """How many edits the page counts: a cell of the file's, an entry added, an entry deleted."""
        var fresh = Dict[String, Bool]()
        for k in self.keys:
            if k.find(".") is None:
                fresh[k] = True
        var n = 0
        for k in self.keys:
            if case .some(dot) = k.find("."):
                n += 0 if String(k[byte=:dot]) in fresh else 1
            else:
                n += 1
        for id in self.gone:
            n += 0 if id in fresh else 1
        return n


struct TableStep(Copyable, Movable):
    """One undo step of the tables: all of them before and after (the edits are rows, a few kB at most)."""
    var before: List[EdTable]
    var after: List[EdTable]
    var linked: Bool  # `keep_tuned` changed bodies in the world step just before it: undo and redo take the two together

    def __init__(out self, var before: List[EdTable], var after: List[EdTable], linked: Bool = False):
        self.before = before^
        self.after = after^
        self.linked = linked


def same_tables(a: List[EdTable], b: List[EdTable]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i].name != b[i].name or a[i].schema_sha != b[i].schema_sha or a[i].table_sha != b[i].table_sha:
            return False
        if a[i].schema_path != b[i].schema_path or a[i].table_path != b[i].table_path or a[i].keys != b[i].keys or a[i].values != b[i].values or a[i].gone != b[i].gone:
            return False
    return True


def table_find(tables: List[EdTable], name: String) -> Int:
    for i in range(len(tables)):
        if tables[i].name == name:
            return i
    return -1


def _word_ok(s: String, dots: Bool) -> Bool:
    if s.byte_length() == 0:
        return False
    for c in s.as_bytes():
        var ok = (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95 or c == 45
        if not ok and not (dots and (c == 46 or c == 47)):
            return False
    return True


def check_table_path(path: String, suffix: String, what: String) raises:
    """Relative, `/`-separated, letters, digits, `_`, `-`, `.` and `/`, no `..` or empty part, ending in `suffix`."""
    if path.byte_length() == 0 or path.byte_length() > MAX_TABLE_PATH or not _word_ok(path, True) or not path.endswith(suffix):
        raise Error(what + ": `" + path + "` is not a relative path of letters, digits, _ - . / ending in " + suffix)
    for part in path.split("/"):
        if part.byte_length() == 0 or part == ".." or part == ".":
            raise Error(what + ": `" + path + "` has an empty, `.` or `..` part")


def table_name_of(path: String) -> String:
    """`data/weapons.table` -> `weapons`."""
    var slash = path.rfind("/")
    var base = String(path[byte = slash.value() + 1 :]) if slash else path
    var dot = base.rfind(".").or_else(0)
    return String(base[byte=:dot]) if dot > 0 else base


def check_cell_key(entry: String, field: String, what: String) raises:
    if not _word_ok(entry, False) or not _word_ok(field, False):
        raise Error(what + ": `" + entry + "." + field + "`: an entry and a field are letters, digits, _ and -")


def entry_id_ok(id: String) -> Bool:
    """An id the table file's rows can have (game/table.mojo)."""
    return _word_ok(id, False) and id != "schema" and id.byte_length() <= MAX_ENTRY_ID


def tables_to_rows(tables: List[EdTable]) -> List[SceneField]:
    var out = List[SceneField]()
    for t in tables:
        out.append(SceneField(TABLE_PREFIX + t.name, t.schema_path + " " + t.schema_sha + " " + t.table_path + " " + t.table_sha))
        for id in t.gone:
            out.append(SceneField(TABLE_GONE_PREFIX + t.name + "." + id, "1"))
        for i in range(len(t.keys)):
            out.append(SceneField(TABLE_VALUE_PREFIX + t.name + "." + t.keys[i], t.values[i]))
    return out^


def tables_from_text(text: String) raises -> List[EdTable]:
    """The tables of a scene's text, in the order of their `table.` rows. A `table_value.` or `table_gone.` row for a table the scene
    does not name, or a malformed row, is an error naming its line."""
    var out = List[EdTable]()
    var lines = List(text.split("\n"))
    var values = List[Tuple[Int, String, String, Bool]]()  # (line, key after the prefix, text, a `table_gone.` row)
    for i in range(len(lines)):
        var line = String(lines[i].strip())
        if line.byte_length() == 0 or line.startswith("#"):
            continue
        guard case .some(eq) = line.find("=") else:
            continue  # scene_rows_from_text reports it
        var key = String(line[byte=:eq].strip())
        var value = String(line[byte = eq + 1 :].strip())
        if key.startswith(TABLE_PREFIX):
            var name = String(key[byte = TABLE_PREFIX.byte_length() :])
            var w = List(value.split(" "))
            if len(w) != 4 or not _word_ok(name, False):
                raise Error("line " + String(i + 1) + ": `" + key + "` must be `<schema path> <sha256> <table path> <sha256>`")
            if len(out) >= MAX_TABLES:
                raise Error("line " + String(i + 1) + ": at most " + String(MAX_TABLES) + " tables")
            out.append(EdTable(name, String(w[0]), String(w[1]), String(w[2]), String(w[3])))
        elif key.startswith(TABLE_VALUE_PREFIX):
            values.append((i + 1, String(key[byte = TABLE_VALUE_PREFIX.byte_length() :]), value, False))
        elif key.startswith(TABLE_GONE_PREFIX):
            values.append((i + 1, String(key[byte = TABLE_GONE_PREFIX.byte_length() :]), value, True))
    for v in values:
        var rest = v[1]
        var dot = rest.find(".").or_else(0)
        var t = table_find(out, String(rest[byte=:dot])) if dot > 0 else -1
        if t < 0:
            raise Error("line " + String(v[0]) + ": `" + (TABLE_GONE_PREFIX if v[3] else TABLE_VALUE_PREFIX) + rest + "` names no `table.` row")
        var of = String(rest[byte = dot + 1 :])
        if v[3]:
            out[t].gone.append(of)
        else:
            out[t].keys.append(of)
            out[t].values.append(v[2])
    return out^
