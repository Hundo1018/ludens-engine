"""The 資料表 page's table model (ludens-engine #10, editor step 14a, T35): overrides written into the file's rows, the
grid of cells with the errors `ludens check` gives, search, sort and the out-of-range cells. Native only, no GPU.
`pixi run -e wasm test-editor`."""
from editor.table_edit import apply_overrides, check_cell_value, percent, table_order, table_view
from std.time import perf_counter_ns
from editor.command import Standard
from editor.journal import run_line
from editor.scene_apply import apply_scene_text
from editor.scene_file import scene_text_of
from editor.state import Editor
from editor.tables import tables_from_text
from embed.world import EmbedWorld
from geometry.vec import Vec3


struct Check:
    var passed: Int
    var failed: Int

    def __init__(out self):
        self.passed = 0
        self.failed = 0

    def ok(mut self, cond: Bool, label: String):
        if cond:
            self.passed += 1
            print("  [PASS]", label)
        else:
            self.failed += 1
            print("  [FAIL]", label)


def kind_word(i: Int) -> String:
    var w = List[String]()
    w.append("sword")
    w.append("bow")
    w.append("axe")
    w.append("spear")
    w.append("staff")
    return w[i % 5]


def schema14() -> String:
    """A 14-field weapons schema: every scalar kind, a vector and a list."""
    var s = String("ludens-schema 1\n# 600 weapons, 14 fields (editor step 14a)\nweapons.schema.version = 1\n")
    s += "weapons.schema.name.kind = string\nweapons.schema.name.default = \"\"\n"
    s += "weapons.schema.kind.kind = enumeration\nweapons.schema.kind.values = sword bow axe spear staff\nweapons.schema.kind.default = sword\n"
    s += "weapons.schema.damage.kind = integer\nweapons.schema.damage.required = true\nweapons.schema.damage.min = 0\nweapons.schema.damage.max = 100\n"
    s += "weapons.schema.reach.kind = real\nweapons.schema.reach.default = 1\nweapons.schema.reach.min = 0\nweapons.schema.reach.max = 10\n"
    s += "weapons.schema.speed.kind = real\nweapons.schema.speed.default = 1\nweapons.schema.speed.min = 0.1\nweapons.schema.speed.max = 5\n"
    s += "weapons.schema.weight.kind = real\nweapons.schema.weight.default = 2\nweapons.schema.weight.min = 0\nweapons.schema.weight.max = 50\n"
    s += "weapons.schema.price.kind = integer\nweapons.schema.price.default = 10\nweapons.schema.price.min = 0\nweapons.schema.price.max = 100000\n"
    s += "weapons.schema.rarity.kind = enumeration\nweapons.schema.rarity.values = common rare epic\nweapons.schema.rarity.default = common\n"
    s += "weapons.schema.two_handed.kind = boolean\nweapons.schema.two_handed.default = false\n"
    s += "weapons.schema.crit.kind = real\nweapons.schema.crit.default = 0.05\nweapons.schema.crit.min = 0\nweapons.schema.crit.max = 1\n"
    s += "weapons.schema.level.kind = integer\nweapons.schema.level.default = 1\nweapons.schema.level.min = 1\nweapons.schema.level.max = 60\n"
    s += "weapons.schema.tint.kind = vector\nweapons.schema.tint.size = 3\nweapons.schema.tint.min = 0\nweapons.schema.tint.max = 1\nweapons.schema.tint.default = 1 1 1\n"
    s += "weapons.schema.note.kind = string\nweapons.schema.note.optional = true\n"
    s += "weapons.schema.tags.kind = list\nweapons.schema.tags.of = string\n"
    return s^


def table600(bad: Int) -> String:
    """600 entries `w000` .. `w599`; every 7th is a 劍 (name contains 劍); `bad` entries have damage 250 (out of range)."""
    var s = String("ludens-table 1 schema 1\n# generated for tests/editor_table.mojo\n")
    for i in range(600):
        var id = "w" + (String("00") if i < 10 else (String("0") if i < 100 else String())) + String(i)
        var p = "weapons." + id + "."
        var dmg = (i * 37) % 101
        if i < bad:
            dmg = 250
        s += p + "name = \"" + (String("劍 ") if i % 7 == 0 else String("item ")) + String(i) + "\"\n"
        s += p + "kind = " + kind_word(i) + "\n"
        s += p + "damage = " + String(dmg) + "\n"
        s += p + "reach = " + String(Float64(i % 10) * 0.5) + "\n"
        s += p + "price = " + String(i * 13 % 997) + "\n"
        if i % 3 == 0:
            s += p + "tags.1 = \"sharp\"\n"
    return s^


def main() raises:
    var c = Check()
    print("overrides go into the file's rows")
    var t = String("ludens-table 1 schema 1\n# top\nweapons.a.damage = 1\n# between\nweapons.b.damage = 2\nweapons.b.reach = 3\n")
    var keys = List[String]()
    var vals = List[String]()
    keys.append("a.damage")
    vals.append("5")
    keys.append("a.reach")
    vals.append("2.5")
    keys.append("c.damage")
    vals.append("9")
    var out = apply_overrides(t, "weapons", List[String](), keys, vals)
    c.ok(out == "ludens-table 1 schema 1\n# top\nweapons.a.damage = 5\nweapons.a.reach = 2.5\n# between\nweapons.b.damage = 2\nweapons.b.reach = 3\nweapons.c.damage = 9\n",
        "an existing row is rewritten in place, a new one goes after its entry, a new entry at the end, comments stay:\n" + out)
    c.ok(apply_overrides(t, "weapons", List[String](), List[String](), List[String]()) == t, "no overrides: the file byte for byte")

    print("600 x 14, three cells out of range")
    var sch = schema14()
    var tab = table600(3)
    var t0 = perf_counter_ns()
    var v = table_view("weapons", sch, tab, List[String](), List[String](), List[String]())
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    c.ok(len(v.ids) == 600 and v.fields() == 14 and len(v.cells) == 8400, "600 entries, 14 fields, 8400 cells (" + String(ms) + " ms)")
    c.ok(v.bad_cells == 3 and len(v.errors) == 3 and len(v.loose) == 0, "3 out-of-range cells, each named (" + String(v.bad_cells) + ", " + String(len(v.errors)) + " errors)")
    var dmg = v.schema.find("damage").value()
    var c0 = v.cell(0, dmg)
    c.ok(c0.text == "250" and "250 is above the maximum 100" in c0.error and c0.error.startswith("weapons.table:"),
        "the bad cell shows 250 and `ludens check`'s message: " + c0.error)
    c.ok(v.cell(4, v.schema.find("rarity").value()).text == "common" and v.cell(4, v.schema.find("note").value()).text == "none", "a missing row shows the default, an optional field `none`")
    c.ok(v.cell(0, v.schema.find("tags").value()).text == "1 項" and v.cell(1, v.schema.find("tags").value()).text == "0 項", "a list shows its element count")

    print("search, sort, out-of-range only")
    var sw = table_order(v, "劍", -1, False, False)
    c.ok(len(sw) == 86 and sw[0] == 0 and sw[1] == 7, "search 劍: the 86 entries whose name has it, in file order (" + String(len(sw)) + ")")
    c.ok(len(table_order(v, "W59", -1, False, False)) == 10, "search is by id too, ASCII without case (W59 -> w590..w599)")
    t0 = perf_counter_ns()
    var by = table_order(v, "", dmg, True, False)
    var sort_ms = Float64(perf_counter_ns() - t0) / 1e6
    var sorted_ok = len(by) == 600
    for i in range(1, len(by)):
        if v.cell(by[i - 1], dmg).num < v.cell(by[i], dmg).num:
            sorted_ok = False
    c.ok(sorted_ok and v.cell(by[0], dmg).text == "250" and by[0] == 0 and by[1] == 1 and by[2] == 2,
        "sort by damage, largest first: the three 250s lead, in file order (stable), " + String(sort_ms) + " ms")
    var asc = table_order(v, "劍", dmg, False, False)
    var asc_ok = len(asc) == 86
    for i in range(1, len(asc)):
        var a = v.cell(asc[i - 1], dmg).num
        var b = v.cell(asc[i], dmg).num
        if a > b or (a == b and asc[i - 1] > asc[i]):
            asc_ok = False
    c.ok(asc_ok, "search and sort together: 86 swords by damage, smallest first, ties in file order")
    var bad = table_order(v, "", -1, False, True)
    c.ok(len(bad) == 3 and bad[0] == 0 and bad[2] == 2, "只看有問題的: the 3 entries")
    var kind = v.schema.find("kind").value()
    var byk = table_order(v, "", kind, False, False)
    c.ok(v.cell(byk[0], kind).text == "sword" and v.cell(byk[120], kind).text == "bow" and v.cell(byk[599], kind).text == "staff", "an enumeration sorts in the schema's order of its words (sword, bow, axe, spear, staff)")

    var shares = [(0.0, "0 %"), (0.0275, "2.8 %"), (0.0004, "0.04 %"), (0.0000123, "0.001 %"), (1e-9, "< 0.0001 %"), (0.9996, "99.96 %"), (1.0, "100 %"), (0.5, "50 %")]
    var wrong = String()
    for one in shares:
        if percent(one[0]) != one[1]:
            wrong += " " + String(one[0]) + " -> " + percent(one[0])
    c.ok(wrong == "", "a share that is not 0 or 1 never reads 0 % or 100 %" + wrong)
    print("edits")
    var ek = List[String]()
    var ev = List[String]()
    ek.append("w000.damage")
    ev.append("99")
    ek.append("w005.note")
    ev.append("\"from the editor\"")
    var v2 = table_view("weapons", sch, tab, List[String](), ek, ev)
    c.ok(v2.bad_cells == 2 and v2.cell(0, dmg).text == "99" and v2.cell(0, dmg).edited and v2.cell(0, dmg).error.byte_length() == 0,
        "an override fixes the cell: 2 bad cells left, the cell marked edited")
    c.ok(v2.cell(5, v2.schema.find("note").value()).text == "\"from the editor\"", "a field with no row gets one")
    var refused = 0
    for bad_text in [String("101"), String("-1"), String("12.5"), String("x"), String("none"), String("?")]:
        try:
            check_cell_value(v2, "w010", "damage", bad_text)
        except:
            refused += 1
    c.ok(refused == 6, "damage refuses 101, -1, 12.5, x, none and ? (" + String(refused) + "/6)")
    var legal = 0
    for good in [String("0"), String("100")]:
        try:
            check_cell_value(v2, "w010", "damage", good)
            legal += 1
        except:
            pass
    c.ok(legal == 2, "and takes 0 and 100: the bounds are inclusive")
    var other = 0
    try:
        check_cell_value(v2, "w999", "damage", "5")
    except:
        other += 1
    try:
        check_cell_value(v2, "w010", "tags", "\"a\"")
    except:
        other += 1
    try:
        check_cell_value(v2, "w010", "nope", "1")
    except:
        other += 1
    c.ok(other == 3, "no such entry, a list field, no such field: refused")

    print("a damaged file")
    var broken = table_view("weapons", sch, "weapons.a.damage = 1\nnot a row\nweapons.a.damage = 2\n", List[String](), List[String](), List[String]())
    c.ok(len(broken.loose) >= 2 and len(broken.ids) <= 1, "no header, a line without `=`, a duplicate row: listed, no crash (" + String(len(broken.loose)) + " messages)")
    var empty = table_view("weapons", "", "", List[String](), List[String](), List[String]())
    c.ok(len(empty.ids) == 0 and len(empty.loose) >= 1, "empty files: no entries, the errors listed")

    print("commands: open, set, undo, the scene file")
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var ed = Editor(w^)
    var ssha = ed.shelf.put_blob(List[UInt8](sch.as_bytes()))
    var tsha = ed.shelf.put_blob(List[UInt8](tab.as_bytes()))
    var open_line = "table_open data/weapons.schema " + ssha + " data/weapons.table " + tsha
    run_line[Standard](ed, open_line)
    c.ok(len(ed.tables) == 1 and ed.tables[0].name == "weapons" and len(ed.order) == 1, "table_open: one table, one undo step")
    run_line[Standard](ed, "table_set weapons w000 damage 99")
    run_line[Standard](ed, "table_set weapons w005 note \"two  words\"")
    var cv = ed.table_view_of(0)
    c.ok(cv.bad_cells == 2 and cv.cell(0, dmg).text == "99" and cv.cell(5, cv.schema.find("note").value()).text == "\"two  words\"" and len(ed.order) == 3,
        "two cells: one undo step each, the bad cell fixed, a value with a space kept whole")
    var refusals = 0
    for line in [String("table_set weapons w000 damage 101"), String("table_set weapons w000 damage 99"), String("table_set weapons nope damage 1"),
                 String("table_set nope w000 damage 1"), String("table_set weapons w000 tags 1"), String("table_set weapons w0.0 damage 1"),
                 String("table_open data/weapons.schema " + ssha + " data/other.table " + tsha), String("table_open ../weapons.schema " + ssha + " data/weapons.table " + tsha),
                 String("table_open data/weapons.schema " + tsha + " data/weapons.table " + tsha)]:
        try:
            run_line[Standard](ed, line)
        except:
            refusals += 1
    c.ok(refusals == 9 and len(ed.order) == 3, "out of range, the same value, no such entry or table, a list, a dotted entry, a mismatched name, `..`, a table as schema: all refused, no step (" + String(refusals) + "/9)")
    var text = scene_text_of(ed)
    c.ok(("table.weapons = data/weapons.schema " + ssha) in text and "table_value.weapons.w000.damage = 99" in text and "table_value.weapons.w005.note = \"two  words\"" in text,
        "the scene file names the table and keeps each edited cell as a row")
    var back = tables_from_text(text)
    c.ok(len(back) == 1 and back[0].keys == ed.tables[0].keys and back[0].values == ed.tables[0].values, "and reads them back")
    _ = ed.undo()
    c.ok(ed.table_view_of(0).cell(5, cv.schema.find("note").value()).text == "none" and len(ed.tables[0].keys) == 1, "undo: the note edit goes")
    _ = ed.redo()
    c.ok(len(ed.tables[0].keys) == 2, "redo: it comes back")
    try:
        run_line[Standard](ed, "table_set weapons w005 note none")
    except e:
        print("   ", e)
    c.ok(len(ed.tables[0].keys) == 1, "setting the file's own value (none) drops the edit instead of keeping a row")
    var w2 = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var ed2 = Editor(w2^)
    _ = ed2.shelf.put_blob(List[UInt8](sch.as_bytes()))
    _ = ed2.shelf.put_blob(List[UInt8](tab.as_bytes()))
    apply_scene_text(ed2, scene_text_of(ed))
    c.ok(len(ed2.tables) == 1 and ed2.table_view_of(0).cell(0, dmg).text == "99", "a scene put into another editor (autosave, draft) brings the table and its edits")
    var ed3 = Editor(EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0)))
    apply_scene_text(ed3, scene_text_of(ed))
    var missing = False
    try:
        _ = ed3.table_view_of(0)
    except e:
        missing = "not loaded" in String(e)
    c.ok(len(ed3.tables) == 1 and len(ed3.tables[0].keys) == 1 and missing, "without the files' bytes: the table and its edits kept, listed as not loaded")
    run_line[Standard](ed, "table_close weapons")
    c.ok(len(ed.tables) == 0, "table_close")
    _ = ed.undo()
    c.ok(len(ed.tables) == 1 and len(ed.tables[0].keys) == 1, "undo brings the table back with its edit")
    t0 = perf_counter_ns()
    for i in range(100):
        run_line[Standard](ed, "table_set weapons w" + String(100 + i) + " price " + String(i))
    var set_ms = Float64(perf_counter_ns() - t0) / 1e6 / 100
    c.ok(len(ed.tables[0].keys) == 101 and len(ed.table_view_of(0).errors) == 2, "100 more cells (" + String(set_ms) + " ms a line on 600 x 14)")
    while ed.undo():
        pass
    c.ok(len(ed.tables) == 0, "undo all: no table")

    print("editor_table:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_table failed")
