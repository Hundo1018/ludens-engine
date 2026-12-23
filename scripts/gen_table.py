#!/usr/bin/env python3
"""Generate the typed Mojo accessors of a data table from its schema (ludens-engine #119).

    pixi run -e wasm gen-table game/data/demo.schema --table game/data/demo.table -o game/demo_table.mojo
    pixi run -e wasm gen-table game/data/demo.schema --table game/data/demo.table -o game/demo_table.mojo --check

The output has, for a table `demo`: `DemoRow` (one typed field per schema field), `demo_rows(table)` and
`demo_row(table, id)` (they refuse a table whose schema signature differs from the one generated from), one Mojo `enum
Demo<Field>` per enumeration field with a case per word, and the schema and default table text as constants, so a wasm64
module needs no file. An optional field is an `Optional`. `--check` exits 1 when the file on disk differs from what would be written (the lint runs it).

The schema grammar is parsed by game/table.mojo; this script reads only what the accessors need (field order, kind,
`of`, `values`, `optional`) and `tests/game_table.mojo` runs the Mojo parser over the same files, so a field this
script reads differently shows up as a signature mismatch there."""
import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Words that cannot be a case name as they are: Mojo's keywords and the methods the generated enum has.
RESERVED = {
    "and", "as", "assert", "async", "await", "break", "case", "class", "comptime", "continue", "def", "del", "elif", "else",
    "enum", "except", "extension", "False", "finally", "for", "from", "global", "guard", "if", "import", "in", "is", "lambda",
    "let", "match", "mut", "None", "nonlocal", "not", "or", "out", "pass", "raise", "raises", "read", "ref", "return",
    "Self", "self", "struct", "trait", "True", "try", "union", "var", "where", "while", "with", "yield", "word", "from_word",
}
KINDS = {"boolean", "integer", "real", "vector", "enumeration", "ref", "asset", "string", "list"}
MOJO_SCALAR = {"boolean": "Bool", "integer": "Int", "real": "Float64", "ref": "String", "asset": "String", "string": "String"}


def read_rows(text: str, header: str, path: Path) -> list[tuple[int, str, str]]:
    rows = []
    first = True
    for n, raw in enumerate(text.split("\n"), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if first:
            first = False
            if line != header and not line.startswith(header + " "):
                sys.exit(f"{path}:{n}: the first row must be the header `{header}`")
            continue
        if "=" not in line:
            sys.exit(f"{path}:{n}: expected `path = value`, got `{line}`")
        key, value = (s.strip() for s in line.split("=", 1))
        rows.append((n, key, value))
    return rows


def read_schema(path: Path) -> tuple[str, list[dict]]:
    table = None
    fields: dict[str, dict] = {}
    for n, key, value in read_rows(path.read_text(encoding="utf-8"), "ludens-schema 1", path):
        parts = key.split(".")
        if len(parts) < 3 or parts[1] != "schema":
            sys.exit(f"{path}:{n}: {key}: a schema row is `<table>.schema.version` or `<table>.schema.<field>.<attribute>`")
        table = table or parts[0]
        if len(parts) == 4:
            f = fields.setdefault(parts[2], {"name": parts[2], "optional": False, "values": []})
            if parts[3] == "kind":
                if value not in KINDS:
                    sys.exit(f"{path}:{n}: {key}: `{value}` is not a kind")
                f["kind"] = value
            elif parts[3] == "of":
                f["of"] = value
            elif parts[3] == "values":
                f["values"] = value.split()
            elif parts[3] == "default":
                f["default"] = value
            elif parts[3] == "optional":
                f["optional"] = value == "true"
    if table is None:
        sys.exit(f"{path}: the schema has no rows")
    out = list(fields.values())
    for f in out:
        if "kind" not in f:
            sys.exit(f"{path}: {table}.schema.{f['name']}: no kind")
        if f["kind"] == "list" and f.get("of") not in KINDS:
            sys.exit(f"{path}: {table}.schema.{f['name']}: a list needs `of`")
    return table, out


def signature(fields: list[dict]) -> str:
    return " ".join(f"{f['name']}:{f['kind']}" + (f":{f['of']}" if f["kind"] == "list" else "") for f in fields)


def camel(name: str) -> str:
    return "".join(p.capitalize() for p in name.split("_"))


def mojo_str(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def is_enum(f: dict) -> bool:
    return "enumeration" in (f["kind"], f.get("of"))


def case_name(word: str) -> str:
    """The Mojo case for an enumeration word: `-` becomes `_`, a leading digit gets `_` before it, a reserved word `_` after."""
    c = word.replace("-", "_")
    if c[0].isdigit():
        c = "_" + c
    return c + "_" if c in RESERVED else c


def scalar_type(name: str, f: dict, kind: str) -> str:
    return name + camel(f["name"]) if kind == "enumeration" else MOJO_SCALAR[kind]


def field_type(name: str, f: dict) -> str:
    if f["kind"] == "vector":
        return "List[Float64]"
    if f["kind"] == "list":
        return f"List[{scalar_type(name, f, f['of'])}]"
    return scalar_type(name, f, f["kind"])


def enum_source(name: str, f: dict) -> list[str]:
    ty = name + camel(f["name"])
    cases = [case_name(w) for w in f["values"]]
    if len(set(cases)) != len(cases):
        sys.exit(f"{f['name']}: two words give the same case name: {' '.join(cases)}")
    out = [f"enum {ty}(Equatable, ImplicitlyCopyable, Writable):", f'    """The words of `{f["name"]}`."""', ""]
    out += [f"    case {c}" for c in cases]
    out += ["", "    def word(self) -> String:", '        """The word in the table file."""', "        match self:"]
    for c, w in zip(cases, f["values"], strict=True):
        out += [f"            case .{c}:", f'                return "{w}"']
    out += ["", "    @staticmethod", f"    def from_word(word: StringSpan) -> Optional[{ty}]:"]
    for c, w in zip(cases, f["values"], strict=True):
        out += [f'        if word == "{w}":', f"            return {ty}.{c}"]
    return [*out, "        return None", "", ""]


def read_expr(name: str, f: dict, v: str) -> str:
    """Mojo expression reading the field from `v`, a `Value`."""
    k = f["kind"]
    if k == "boolean":
        return f"{v}.nums[0] != 0.0"
    if k == "integer":
        return f"Int({v}.nums[0])"
    if k == "real":
        return f"{v}.nums[0]"
    if k == "vector":
        return f"{v}.nums.copy()"
    if k == "enumeration":
        return f"_{f['name']}_of(t, {v}.strs[0])"
    if k == "list":
        e = f["of"]
        if e == "boolean":
            return f"_bools({v}.nums)"
        if e == "integer":
            return f"_ints({v}.nums)"
        if e == "real":
            return f"{v}.nums.copy()"
        if e == "enumeration":
            return f"[_{f['name']}_of(t, w) for w in {v}.strs]"
        return f"{v}.strs.copy()"
    return f"{v}.strs[0]"


def generate(schema_path: Path, table_path: Path | None) -> str:
    table, fields = read_schema(schema_path)
    name = camel(table)
    up = table.upper()
    rel_schema = schema_path.relative_to(ROOT).as_posix() if schema_path.is_absolute() else schema_path.as_posix()
    out = [
        f'"""Typed accessors of the `{table}` data table. Generated by scripts/gen_table.py from {rel_schema}; do not edit',
        'by hand (`pixi run -e wasm lint` fails when this file is not what the generator writes)."""',
        "from game.table import Table, table_load",
        "",
        f"comptime {up}_SIGNATURE = {mojo_str(signature(fields))}",
        f"comptime {up}_SCHEMA_TEXT = {mojo_str(schema_path.read_text(encoding='utf-8'))}",
    ]
    if table_path is not None:
        out.append(f"comptime {up}_TABLE_TEXT = {mojo_str(table_path.read_text(encoding='utf-8'))}")
    out += ["", ""]
    for f in fields:
        if is_enum(f):
            out += enum_source(name, f)
    out += [f"struct {name}Row(Copyable, Movable):", "    var id: String"]
    for f in fields:
        ft = field_type(name, f)
        out.append(f"    var {f['name']}: " + (f"Optional[{ft}]  # None when the row is `none`" if f["optional"] else ft))
    out += ["", "    def __init__(out self, id: String):", "        self.id = id"]
    zero = {"Bool": "False", "Int": "0", "Float64": "0.0", "String": "String()"}
    for f in fields:
        ft = field_type(name, f)
        if f["optional"]:
            v = "None"
        elif f["kind"] == "enumeration":
            v = f"{ft}.{case_name(f.get('default') or f['values'][0])}"
        else:
            v = ft + "()" if ft.startswith("List") else zero[ft]
        out.append(f"        self.{f['name']} = {v}")
    out += ["", ""]
    for f in fields:
        if is_enum(f):
            ty = name + camel(f["name"])
            out += [
                f"def _{f['name']}_of(t: Table, word: String) raises -> {ty}:",
                f"    guard case .some(v) = {ty}.from_word(word) else:",
                f'        raise Error(t.file + ": `" + word + "` is not a word of {f["name"]}")',
                "    return v", "", "",
            ]
    if any(f["kind"] == "list" and f.get("of") == "boolean" for f in fields):
        out += ["def _bools(nums: List[Float64]) -> List[Bool]:", "    var out = List[Bool]()", "    for n in nums:", "        out.append(n != 0.0)", "    return out^", "", ""]
    if any(f["kind"] == "list" and f.get("of") == "integer" for f in fields):
        out += ["def _ints(nums: List[Float64]) -> List[Int]:", "    var out = List[Int]()", "    for n in nums:", "        out.append(Int(n))", "    return out^", "", ""]
    out += [
        f"def {table}_rows(t: Table) raises -> List[{name}Row]:",
        '    """Every entry of `t`, in file order. Raises when `t` was not read under the schema this file was generated from."""',
        f"    if t.schema.signature() != {up}_SIGNATURE:",
        f'        raise Error(t.file + ": the schema is `" + t.schema.signature() + "`, the accessors were generated for `" + {up}_SIGNATURE + "`")',
        f"    var out = List[{name}Row]()",
        "    for e in range(len(t.entries)):",
        f"        var r = {name}Row(t.entries[e].id)",
    ]
    for i, f in enumerate(fields):
        v = f"t.entries[e].values[{i}]"
        if f["optional"]:
            out += [f"        if not {v}.is_none:", f"            r.{f['name']} = {read_expr(name, f, v)}"]
        else:
            out.append(f"        r.{f['name']} = {read_expr(name, f, v)}")
    out += ["        out.append(r^)", "    return out^", "", "",
            f"def {table}_row(t: Table, id: String) raises -> {name}Row:",
            f"    var rows = {table}_rows(t)",
            "    for r in rows:",
            "        if r.id == id:",
            "            return r.copy()",
            f'    raise Error(t.file + ": table `{table}` has no entry `" + id + "`")',
            ""]
    if table_path is not None:
        out += ["", f"def {table}_default_table() raises -> Table:",
                '    """The table text this file was generated with, read under the schema it was generated with."""',
                f'    return table_load({up}_SCHEMA_TEXT, "{rel_schema}", {up}_TABLE_TEXT, "{table_path.as_posix()}")', ""]
    return "\n".join(out) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("schema")
    ap.add_argument("--table", help="a table file to embed as the default table")
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--check", action="store_true", help="exit 1 if the output file is not what would be written")
    a = ap.parse_args()
    text = generate(Path(a.schema), Path(a.table) if a.table else None)
    out = Path(a.output)
    if a.check:
        if not out.exists() or out.read_text(encoding="utf-8") != text:
            print(f"gen-table: {out} is out of date; run: pixi run -e wasm gen-table {a.schema} -o {a.output}" + (f" --table {a.table}" if a.table else ""), file=sys.stderr)
            return 1
        return 0
    out.write_text(text, encoding="utf-8")
    print(f"gen-table: wrote {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
