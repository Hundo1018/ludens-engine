"""The sliders of a cell (ludens-engine #119): one for a number with both bounds in the schema, one for each component of
such a vector. A drag is one undo step and one journal line; while playing it takes effect between two frames."""
from std.random import random_float64, seed
from std.time import perf_counter_ns

from editor.command import Standard
from editor.journal import Journal, run_line
from editor.state import Editor
from editor.table_edit import slid_step, slid_text, slide_at, slide_range
from editor.table_page import TableMode, TablePage
from embed.world import EmbedWorld
from game.table import Field, FieldKind, parse_field_value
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


comptime SCHEMA = (
    "ludens-schema 1\nwaves.schema.version = 1\n"
    + "waves.schema.every.kind = integer\nwaves.schema.every.default = 10\nwaves.schema.every.min = 0\nwaves.schema.every.max = 600\n"
    + "waves.schema.radius.kind = real\nwaves.schema.radius.default = 0.3\nwaves.schema.radius.min = 0.05\nwaves.schema.radius.max = 2\n"
    + "waves.schema.tint.kind = vector\nwaves.schema.tint.size = 3\nwaves.schema.tint.min = 0\nwaves.schema.tint.max = 1\nwaves.schema.tint.default = 1 0.5 0\n"
    + "waves.schema.free.kind = integer\nwaves.schema.free.default = 3\nwaves.schema.free.min = 0\n"
    + "waves.schema.maybe.kind = real\nwaves.schema.maybe.optional = true\nwaves.schema.maybe.min = 0\nwaves.schema.maybe.max = 1\n"
    + "waves.schema.label.kind = string\nwaves.schema.label.default = \"x\"\n"
)
comptime TABLE = "ludens-table 1 schema 1\nwaves.first.every = 10\nwaves.first.radius = 0.3\nwaves.high.every = 900\nwaves.high.tint = 2 0.5 -3\nwaves.last.every = 40\n"
comptime SHEET = "event 1\n  when tick_mod $waves.first.every\n  do spawn_sphere b 0 6 0 $waves.first.radius 1\n"


struct Desk(Movable):
    """An editor with the table open and the page on one cell."""

    var ed: Editor
    var journal: Journal
    var page: TablePage

    def __init__(out self) raises:
        var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
        _ = w.add_box(Vec3(0.0, -0.5, 0.0, 0.0), Vec3(20.0, 0.5, 20.0, 0.0), 0.0, True)
        var ed = Editor(w^)
        var journal = Journal()
        var t = ed.shelf.put_blob(List[UInt8](String(TABLE).as_bytes()))
        var s = ed.shelf.put_blob(List[UInt8](String(SCHEMA).as_bytes()))
        _ = journal.run[Standard](ed, "table_open data/waves.schema " + s + " data/waves.table " + t)
        ed.sheet_text = String(SHEET)
        self.ed = ed^
        self.journal = journal^
        self.page = TablePage()
        self.page.open(self.ed)
        self.press("pick waves")

    def press(mut self, id: String) raises:
        _ = self.page.press("table_" + id, self.ed, self.journal)
        self.page.refresh(self.ed)

    def cell(mut self, entry: String, field: String) raises:
        while self.page.mode != TableMode.grid:
            _ = self.page.back()
        self.press("cell " + entry + " " + field)

    def value(self, entry: String, field: String) raises -> String:
        var v = self.ed.table_view_of(0)
        return v.cell(v.entry(entry).value(), v.schema.find(field).value()).text

    def json(mut self) raises -> String:
        self.page.refresh(self.ed)
        return self.page.json(self.ed)

    def ticks(mut self, n: Int) raises:
        for _ in range(n):
            _ = self.journal.run[Standard](self.ed, "tick 1")


def number(lo: Float64, hi: Float64, whole: Bool) -> Field:
    var f = Field("n")
    f.kind = FieldKind.integer if whole else FieldKind.real
    f.min = lo
    f.max = hi
    return f^


def main() raises:
    var c = Check()

    print("where a slider stands, and what it gives")
    var f = number(0, 600, True)
    c.ok(slid_text(f, 0) == "0" and slid_text(f, 1) == "600" and slid_text(f, 0.5) == "300" and slid_text(f, 0.3333) == "200", "an integer 0 to 600: whole numbers, both ends exact")
    f = number(0.05, 2, False)
    c.ok(slid_text(f, 0) == "0.05" and slid_text(f, 1) == "2" and slid_text(f, 0.25) == "0.54", "a real 0.05 to 2 goes in hundredths: " + slid_text(f, 0.25))
    c.ok(slid_text(f, -3) == "0.05" and slid_text(f, 7) == "2", "a finger beyond the ends")
    c.ok(slide_at(f, 0.05) == 0 and slide_at(f, 2) == 1 and slide_at(f, 900) == 1 and slide_at(f, -900) == 0, "a value out of range stands at the end")
    f = number(3, 3, True)
    c.ok(slide_range(f) is None, "min = max: nothing to slide")
    f = number(0.2, 0.8, True)
    c.ok(slide_range(f) is None, "no whole number between them: no slider")
    seed(7)
    var bad = 0
    var back = 0
    var first = String()
    for i in range(4000):
        var size = 10.0 ** random_float64(-4, 8)
        var lo = random_float64(-1, 1) * size
        var whole = i % 2 == 0
        f = number(lo, lo + 10.0 ** random_float64(-4, 8), whole)
        if slide_range(f) is None:
            continue
        for k in range(5):
            var t = Float64(k) / 4 if k % 2 == 0 else random_float64(0, 1)
            var text = slid_text(f, t)
            try:
                _ = parse_field_value(f, text)
            except e:
                bad += 1
                if first.byte_length() == 0:
                    first = String(f.min.value()) + " to " + String(f.max.value()) + ": " + String(e)
            if f.max.value() - f.min.value() < 1e-4 * abs(lo):
                continue  # the game's 32-bit numbers are too coarse for such a range
            if abs(slide_at(f, Float64(text)) - t) > (0.012 if not whole else 0.012 + 0.5 / (slide_range(f).value()[1] - slide_range(f).value()[0])):
                back += 1
                if first.byte_length() == 0:
                    first = String(f.min.value()) + " to " + String(f.max.value()) + " at " + String(t) + ": " + text
    c.ok(bad == 0, "4000 random ranges: every number is one the schema takes (" + String(bad) + " are not) " + first)
    c.ok(back == 0, "and the slider stands within 1.2 % of the finger (" + String(back) + " do not) " + first)

    f = number(-9e18, 9e18, True)
    c.ok(slide_range(f) is None, "integers past what a real holds exactly: no slider")
    f = number(0, 0.01, False)
    c.ok(slid_step(f, 0.003, True) == "0.0031" and slid_step(f, 0.003, False) == "0.0029", "a key goes a hundredth of a small range: " + slid_step(f, 0.003, True))
    f = number(0, 1e9, False)
    c.ok(slid_step(f, 3.3e8, True) == "340000000", "and of a large one: " + slid_step(f, 3.3e8, True))
    f = number(0, 600, True)
    c.ok(slid_step(f, 900, True) == "600" and slid_step(f, 0, False) == "0", "and stays between the ends")

    print("which cells have one")
    var d = Desk()
    d.cell("first", "every")
    c.ok('"slides":[[0.0167,"10"]],"range":["0","600"]' in d.json(), "an integer with both bounds: one")
    d.cell("first", "tint")
    c.ok('"slides":[[1.0,"1"],[0.5,"0.5"],[0.0,"0"]],"range":["0","1"]' in d.json(), "a vector: one for each component")
    d.cell("first", "free")
    c.ok('"slides":[]' in d.json(), "without a maximum: none")
    d.cell("first", "maybe")
    c.ok('"slides":[]' in d.json(), "an empty cell: none")
    d.cell("first", "label")
    c.ok('"slides":[]' in d.json(), "a string: none")
    d.cell("high", "every")
    c.ok('"slides":[[1.0,"900"]]' in d.json(), "900 of at most 600: at the end")

    print("a drag while editing")
    d.cell("first", "every")
    var steps = len(d.ed.order)
    var lines = len(d.journal.lines)
    d.press("grab first every")
    for i in range(200):
        d.press("slide first every 0 " + String(Float64(i) / 250))
    c.ok(d.value("first", "every") == "478" and len(d.ed.order) == steps + 1 and len(d.journal.lines) == lines + 1, "200 moves: the value is " + d.value("first", "every") + ", one undo step, one line")
    c.ok(d.journal.lines[lines] == "table_set waves first every 478", "the line is the last value: " + d.journal.lines[lines])
    d.press("slide first every 0 0.0166")
    c.ok(d.value("first", "every") == "10" and len(d.ed.order) == steps and len(d.journal.lines) == lines, "back where it began: no step, no line")
    d.press("slide first every 0 0.5")
    d.press("let first every drop")
    c.ok(d.value("first", "every") == "10" and len(d.ed.order) == steps and len(d.journal.lines) == lines, "a drag that is taken away: the value from before, no step, no line")
    d.press("slide first every 0 0.5")
    c.ok(d.value("first", "every") == "10", "without a finger on it nothing slides")
    d.press("grab first every")
    d.press("slide first every 0 0.5")
    d.press("let first every keep")
    d.press("grab first every")
    d.press("slide first every 0 0.75")
    d.press("let first every keep")
    c.ok(len(d.ed.order) == steps + 2 and d.value("first", "every") == "450", "two drags are two steps")
    _ = d.journal.run[Standard](d.ed, "undo")
    c.ok(d.value("first", "every") == "300", "undo takes one of them back")
    d.press("grab first every")
    d.press("slide first every 0 0.9")
    _ = d.journal.run[Standard](d.ed, "undo")
    d.press("slide first every 0 0.95")
    d.press("let first every drop")
    c.ok(d.value("first", "every") == "300", "another finger's undo ends the drag: " + d.value("first", "every"))
    d.press("grab first every")
    d.press("slide first every 0 0.9")
    d.press("value first every +")
    d.press("slide first every 0 0.1")
    d.press("let first every drop")
    c.ok(d.value("first", "every") == "541", "so does another finger's +: " + d.value("first", "every"))
    d.press("grab first every")
    d.press("slide last every 0 0.1")
    d.press("slide first radius 0 0.1")
    d.press("slide first every 1 0.1")
    d.press("slide first every 0 nan")
    d.press("slide first every 0 ")
    d.press("slide first every x 0.1")
    d.press("slide")
    d.press("let first every keep")
    c.ok(d.value("first", "every") == "541" and d.value("last", "every") == "40", "another cell, another component, words that are no number: nothing")

    print("the keys")
    d.press("grab first every")
    for _ in range(5):
        d.press("slide first every 0 +")
    d.press("slide first every 0 -")
    d.press("let first every keep")
    c.ok(d.value("first", "every") == "545", "+ and - go one step: " + d.value("first", "every"))
    d.cell("first", "tint")
    steps = len(d.ed.order)
    d.press("grab first tint")
    d.press("slide first tint 1 0.25")
    d.press("slide first tint 2 +")
    d.press("let first tint keep")
    c.ok(d.value("first", "tint") == "1 0.25 0.01" and len(d.ed.order) == steps + 1, "a vector: only that component changes: " + d.value("first", "tint"))
    d.cell("high", "tint")
    d.press("grab high tint")
    d.press("slide high tint 1 0.25")
    d.press("let high tint keep")
    c.ok(d.value("high", "tint") == "1 0.25 0", "two components out of range: the third can be set, and the cell is what the sliders show: " + d.value("high", "tint"))
    d.cell("high", "every")
    steps = len(d.ed.order)
    d.press("grab high every")
    d.press("slide high every 0 0.5")
    d.press("let high every drop")
    c.ok(d.value("high", "every") == "900" and len(d.ed.order) == steps, "a value out of range is there again when the drag is taken away")

    print("a drag while playing")
    d.cell("first", "every")
    steps = len(d.ed.order)
    var before = d.ed.world.hash()
    _ = d.journal.run[Standard](d.ed, "play")
    d.ticks(10)
    d.press("grab first every")
    for i in range(40):
        d.press("slide first every 0 " + String(0.02 + Float64(i) / 4000))
        d.ticks(1)
    d.press("let first every keep")
    d.ticks(60)
    var played = d.ed.world.hash()
    c.ok(d.value("first", "every") == "18" and len(d.ed.order) == steps and len(d.ed.play_cells) == 7, "a value a frame: " + d.value("first", "every") + ", " + String(len(d.ed.play_cells)) + " changes in the play, no undo step")
    var other = Desk()
    var script = d.journal.script()
    var at = 0
    for line in script.split("\n"):
        at += 1
        if at > 1 and line.byte_length() > 0:
            run_line[Standard](other.ed, String(line))
    c.ok(other.ed.playing and other.ed.world.hash() == played, "the journal run again gives the same world")
    d.press("grab first every")
    d.press("slide first every 0 0.0")
    c.ok(d.value("first", "every") == "18" and d.page.note.byte_length() > 0, "0, which `tick_mod` does not take, is refused: " + d.page.note)
    d.press("slide first every 0 0.5")
    d.press("let first every drop")
    c.ok(d.value("first", "every") == "18", "taken away while playing: " + d.value("first", "every"))
    d.press("grab first every")
    d.press("slide first every 0 0.5")
    _ = d.journal.run[Standard](d.ed, "stop")
    d.press("slide first every 0 0.7")
    d.press("let first every drop")
    c.ok(d.value("first", "every") == "545" and d.ed.world.hash() == before and len(d.ed.order) == steps, "停止 under the finger ends the drag; the scene and the table are as before")

    print("how long it takes")
    var schema = String("ludens-schema 1\nbig.schema.version = 1\n")
    for k in range(14):
        var name = "big.schema.f" + String(k)
        schema += name + ".kind = integer\n" + name + ".default = 1\n" + name + ".min = 0\n" + name + ".max = 100000\n"
    var rows = String("ludens-table 1 schema 1\n")
    for i in range(600):
        for k in range(14):
            rows += "big.w" + String(1000 + i) + ".f" + String(k) + " = " + String(i + k + 1) + "\n"
    var big = Desk()
    var t = big.ed.shelf.put_blob(List[UInt8](rows.as_bytes()))
    var s = big.ed.shelf.put_blob(List[UInt8](schema.as_bytes()))
    run_line[Standard](big.ed, "table_open data/big.schema " + s + " data/big.table " + t)
    big.page = TablePage()
    big.page.open(big.ed)
    big.press("pick big")
    big.press("cell w1300 f3")
    big.press("grab w1300 f3")
    var worst = 0.0
    var sum = 0.0
    for i in range(30):
        var t0 = perf_counter_ns()
        big.press("slide w1300 f3 0 " + String(0.1 + Float64(i) / 100))
        var ms = Float64(perf_counter_ns() - t0) / 1e6
        worst = max(worst, ms)
        sum += ms
    big.press("let w1300 f3 keep")
    c.ok(worst <= 100, "one move in a table of 600 x 14: " + String(sum / 30) + " ms, at most " + String(worst) + " ms (<= 100)")

    print("editor_table_slide:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_table_slide: " + String(c.failed) + " failed")
