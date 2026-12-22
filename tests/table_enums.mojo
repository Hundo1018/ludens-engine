"""The enums scripts/gen_table.py writes for enumeration fields, on words that are hard to turn into case names
(tests/data/moods.schema): keywords, a hyphen, a leading digit, the enum's own method names, optional fields, lists.

    pixi run -e wasm test-tables"""
from game.table import table_load
from moods_table import MOODS_SCHEMA_TEXT, MoodsNext, MoodsSeen, MoodsState, moods_default_table, moods_row, moods_rows


def main() raises:
    var failed = 0
    var n = 0

    def ok(cond: Bool, label: String) {mut}:
        n += 1
        if not cond:
            failed += 1
        print("  [" + ("PASS" if cond else "FAIL") + "] " + label)

    var t = moods_default_table()
    var a = moods_row(t, "a")
    var b = moods_row(t, "b")
    var c = moods_row(t, "c")
    ok(len(moods_rows(t)) == 3, "three entries")
    ok(a.state == MoodsState.half_asleep and a.next is None and len(a.seen) == 0 and a.weight is None, "defaults: the schema's word, None for the optional fields, an empty list")
    ok(b.state == MoodsState._2nd and b.next == MoodsNext.True_, "a leading digit and a keyword")
    ok(len(b.seen) == 3 and b.seen[0] == MoodsSeen.from_word_ and b.seen[1] == MoodsSeen.in_ and b.seen[2] == MoodsSeen._9, "a list of enumeration words, in order")
    ok(b.weight == 0.0 and c.weight is None, "an optional 0 is not the same as none")
    ok(c.state == MoodsState.match_ and c.next is None, "`none` in the table is None")
    var round = True
    for w in ["in", "out", "match", "word", "half-asleep", "2nd"]:
        guard case .some(s) = MoodsState.from_word(w) else:
            round = False
            continue
        round = round and s.word() == w
    ok(round, "every word reads back as itself")
    ok(MoodsState.from_word("In") is None and MoodsState.from_word("") is None and MoodsState.from_word("half_asleep") is None, "another case, an empty word and a case name are not words")
    var refused = String()
    try:
        _ = table_load(MOODS_SCHEMA_TEXT, "s", "ludens-table 1 schema 1\nmoods.a.state = asleep\n", "t")
    except e:
        refused = String(e)
    ok("asleep" in refused, "the table parser refuses an unknown word: " + refused)
    print("table_enums: " + String(n - failed) + " / " + String(n) + " checks")
    if failed:
        raise Error("failed")
