"""模擬掉落 as the page draws it (editor/web/sim.mjs): an integer column of a data table read as drop weights, and how many kills
one entry takes to drop (step 14b, T37). `TablePage` holds it and says which cell it is for; the runs are editor/table_sim.mojo's,
rolled as ludens-core `LootTable.roll` rolls, from a fixed seed. A view: nothing is changed or journaled.

`DropPage.sim_json` is `sim` of the table page's JSON:

- `says`: the chance of one kill, or why the column cannot be weights; `runs`: how many are chosen; `can`: 執行 is on;
- `busy`: null, or `[runs done, runs]`; `got`: null until all are done, then `p99`, `p50`, `p90` and `mean` as words, `worst`,
  whether a run at the 99 % can be shown, `capped`, the runs in which nothing dropped, `span`, the kills of the 99 %, and `bars`,
  how many runs took how many kills: BINS counts from 0 to `span`, the last one what is past it.

`DropPage.seq_json` is `drops`, one run drop by drop: the rows near those in view (`RowWindow`), DROP_COLUMNS drops in each:
`[number of the first, [entry, 1 for the one that is waited for], ...]`; `start` goes up with every run that is opened; `long`: a name
of the table is too long for four in a row."""
from editor.json_out import json_bool, json_text
from editor.lists import RowWindow
from editor.table_edit import TableView, entry_name, percent
from editor.table_sim import LootSim, SIM_CAP, loot_sequence, loot_sim_start
from game.table import real_text

comptime SIM_SEED = 1  # the same table gives the same numbers on every device
comptime SIM_FRAME_DRAWS = 100000  # draws per frame (about 9 ms native with asserts): a long simulation runs over frames instead of stopping the page
comptime BINS = 24
comptime DROP_COLUMNS = 4
comptime LONG_NAME = 4.8  # what fits beside a number of four digits in a quarter of the panel, in ems


def _kills_text(n: Int) -> String:
    return ("超過 " + String(SIM_CAP)) if n > SIM_CAP else String(n) + " 次"


def _ems(text: String) -> Float64:
    """About how wide the text is: 1 for a Chinese character, 0.55 for a letter or a digit."""
    var w = 0.0
    for c in text.codepoints():
        w += 0.55 if Int(c) < 0x2E80 else 1.0
    return w


def _weights(view: TableView, field: Int) -> Tuple[List[Int], String]:
    """The column as integer weights, one per entry in file order; or why it cannot be."""
    var w = List[Int]()
    for e in range(len(view.ids)):
        ref c = view.cells[e * view.fields() + field]
        if not c.has_num or c.error.byte_length() > 0 or c.num < 0 or Float64(Int(c.num)) != c.num:
            return (List[Int](), view.ids[e] + " 的 " + view.schema.fields[field].name + " 不是 0 以上的整數")
        w.append(Int(c.num))
    return (w^, String())


struct DropPage(Movable):
    var runs: Int  # 1000, 10000 or 100000
    var sim: LootSim  # the last run of 執行 (runs 0: none yet)
    var seq: List[Int]  # the entries that one of its runs dropped
    var rows: RowWindow  # of those
    var opens: Int
    var long: Bool
    var _key: String  # what `sim` was run on

    def __init__(out self):
        self.runs = 10000
        self.sim = LootSim()
        self.seq = List[Int]()
        self.rows = RowWindow()
        self.opens = 0
        self.long = False
        self._key = String()

    def running(self) -> Bool:
        return self.sim.runs > 0 and not self.sim.finished()

    def keep(mut self, key: String) -> Bool:
        """`key`: the table's state and the cell. False: the numbers were for another one, or another count, and are gone."""
        if self.sim.runs == 0 or self._key == key + "/" + String(self.runs):
            return True
        self.sim = LootSim()
        return False

    def choose(mut self, text: String) -> Bool:
        for n in [1000, 10000, 100000]:
            if String(n) == text:
                self.runs = n
                return True
        return False

    def start(mut self, view: TableView, e: Int, field: Int, key: String) raises -> Bool:
        """執行; False when it is off."""
        var w = _weights(view, field)[0].copy()
        if self.running() or len(w) == 0 or w[e] <= 0:
            return False
        self.sim = loot_sim_start(w, e, self.runs, SIM_SEED)
        self._key = key + "/" + String(self.runs)
        return True

    def show_worst(mut self, view: TableView, field: Int) raises -> Bool:
        """The drops of a run at the 99 %; False when there is none."""
        if not self.sim.finished() or self.sim.worst_run < 0:
            return False
        self.seq = loot_sequence(_weights(view, field)[0], SIM_SEED, self.sim.worst_run, self.sim.kills[self.sim.worst_run])
        self.rows.first = 0
        self.opens += 1
        self.long = False
        for i in range(len(view.ids)):
            self.long = self.long or _ems(entry_name(view, i)) > LONG_NAME
        return True

    def sim_json(self, view: TableView, e: Int, field: Int) -> String:
        var weights = _weights(view, field)
        ref w = weights[0]
        var total = 0
        for n in w:
            total += n
        var says = weights[1].copy() if len(w) == 0 else "掉落率 " + percent(Float64(w[e]) / Float64(max(total, 1)))
        var out = '{"says":' + json_text(says) + ',"runs":' + String(self.runs) + ',"can":' + json_bool(len(w) > 0 and w[e] > 0 and not self.running())
        out += ',"busy":' + ("[" + String(self.sim.done) + "," + String(self.sim.runs) + "]" if self.running() else String("null"))
        if not self.sim.finished():
            return out + ',"got":null}'
        ref s = self.sim
        var span = max(s.percentile(0.99), 1)
        out += ',"got":{"p99":' + json_text(_kills_text(s.percentile(0.99))) + ',"p50":' + json_text(_kills_text(s.percentile(0.5))) + ',"p90":' + json_text(_kills_text(s.percentile(0.9)))
        out += ',"mean":' + json_text(real_text(Float64(Int(s.mean * 10 + 0.5)) / 10) + " 次") + ',"worst":' + json_bool(s.worst_run >= 0)
        out += ',"capped":' + String(s.capped) + ',"span":' + String(span) + ',"bars":['
        var bars = List[Int](length=BINS, fill=0)
        for v in s.kills:
            bars[min((v * (BINS - 1)) // span, BINS - 1)] += 1
        for i in range(BINS):
            out += ("," if i > 0 else "") + String(bars[i])
        return out + "]}}"

    def seq_json(self, view: TableView, e: Int) -> String:
        var n = len(self.seq)
        var count = (n + DROP_COLUMNS - 1) // DROP_COLUMNS
        var start = self.rows.start(count)
        var out = "{" + self.rows.json(count) + ',"start":' + String(self.opens) + ',"long":' + json_bool(self.long) + ',"rows":['
        for i in range(start, min(start + self.rows.rows, count)):
            out += ("," if i > start else "") + "[" + String(i * DROP_COLUMNS + 1)
            for j in range(i * DROP_COLUMNS, min((i + 1) * DROP_COLUMNS, n)):
                out += ",[" + json_text(entry_name(view, self.seq[j])) + (",1]" if self.seq[j] == e else ",0]")
            out += "]"
        return out + "]}"
