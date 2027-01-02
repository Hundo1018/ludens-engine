"""The 物件 and 素材 lists and one asset's page as the page gets them (editor/lists.mojo, `AssetPage` of
editor/asset_view.mojo).

Checked here: through 4000 random steps the rows sent are the ones a walk over every body gives (bodies added and removed,
so that slots are used again; other shapes under the same handles; selections with bodies that are gone in them,
materials, searches, any part of the list asked for), and through 400 random imports, removals, undos and hand-written
rows the same for the assets; of 10,007 bodies and of 1000 assets only the rows asked for are sent, at most
MAX_LIST_ROWS, and with all 10,007 selected in under 2 ms; looking for a body puts it second from the top; an asset's
page sends what its buttons can do, and they run the lines recorded from the page the module drew; the points of its two
views fit 0 .. 1000 on each axis. `pixi run -e wasm test-editor`."""
from editor.asset_view import AssetPage, angle_line, dots_json, size_text, tris_line
from editor.assets import STATUS_OK
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import run_line
from editor.json_lite import JsonDoc, JsonKind, json_parse
from editor.json_out import json_text
from editor.lists import AssetList, LIST_ROWS, MAX_LIST_ROWS, EntityList, body_name
from editor.scene_text import scene_asset_rows
from editor.shelf import asset_kind
from editor.state import Editor
from embed.scene_io import body_record
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from std.time import perf_counter_ns

comptime HERO = "assets/hero.glb"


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


struct Dice:
    """A fixed sequence of whole numbers, the same in every run."""
    var x: Int

    def __init__(out self, seed: Int):
        self.x = seed

    def to(mut self, n: Int) -> Int:
        """0 .. n - 1."""
        self.x = (self.x * 1103515245 + 12345) % 2147483648
        return (self.x >> 8) % n


struct Sent(Movable):
    """A list as the page reads it: each row as one text, `key|name|icon|note|flag`, and `|place` of a group or a body in one."""
    var count: Int
    var start: Int
    var show: Int
    var at: Int
    var rows: List[String]
    var groups: String

    def __init__(out self, text: String) raises:
        var d = json_parse(List[UInt8](text.as_bytes()))
        self.count = d.int_of(0, "count", -1)
        self.start = d.int_of(0, "from", -1)
        self.show = d.int_of(0, "show", -1)
        self.at = d.int_of(0, "at", -1)
        self.rows = List[String]()
        self.groups = String()
        var rows = d.get(0, "rows")
        for i in range(d.length(rows)):
            var r = d.at(rows, i)
            if d.length(r) != 5 and d.length(r) != 6:
                raise Error("a row of " + String(d.length(r)) + " parts")
            var row = String()
            for j in range(4):
                row += d.nodes[d.at(r, j)].text + "|"
            row += String(Int(d.nodes[d.at(r, 4)].num))
            self.rows.append(row + ("|" + String(Int(d.nodes[d.at(r, 5)].num)) if d.length(r) == 6 else ""))
        var groups = d.get(0, "groups")
        for i in range(d.length(groups)):
            var g = d.at(groups, i)
            self.groups += d.nodes[d.at(g, 0)].text + " " + String(Int(d.nodes[d.at(g, 1)].num)) + ";"


def part_of(all: List[String], first: Int, rows: Int) -> Tuple[Int, List[String]]:
    """The rows a page that asked for `rows` rows from `first` should get, and where they start."""
    var n = min(max(rows, 1), MAX_LIST_ROWS)
    var start = max(min(first, len(all) - n), 0)
    var out = List[String]()
    for i in range(start, min(start + n, len(all))):
        out.append(all[i])
    return (start, out^)


def every_body(ed: Editor, query: String, folded: List[String] = List[String]()) raises -> List[String]:
    """Every group and body the query leaves, read the long way: one full record per body, one walk over them per group."""
    var out = List[String]()
    var part = String(query.strip()).lower()
    var hs = ed.world.bodies()
    var done = List[String]()
    for i in range(len(hs) + 1):  # the groups by their first body, then the bodies in none
        var group = ed.names.groups.get(hs[i]).or_else(String()) if i < len(hs) else String()
        if i < len(hs) and (group == "" or group in done):
            continue
        done.append(group)
        var under = List[String]()
        var size = 0
        var picked = 0
        for h in hs:
            if ed.names.groups.get(h).or_else(String()) != group:
                continue
            var kind = body_record(ed.world, h).kind
            var name = ed.names.names.get(h).or_else(body_name(kind, h))
            var on = False
            for s in ed.selection:
                on = on or s == h
            if part.byte_length() > 0 and part not in name.lower() and part not in group.lower():
                continue
            size += 1
            picked += 1 if on else 0
            var icon = "sphere" if kind == .sphere else ("capsule" if kind == .capsule else "box")
            under.append(String(h) + "|" + name + "|" + icon + "|" + ed.materials.uses.get(h).or_else(String()) + "|" + ("1" if on else "0") + ("|1" if group != "" else ""))
        if len(under) == 0:
            continue
        if group != "":
            out.append("g" + String(hs[i]) + "|" + group + "||" + (String(picked) + "/" if 0 < picked < size else "") + String(size) + "|" + ("1" if picked == size else "0") + ("|3" if group in folded else "|2"))
        if group == "" or group not in folded:
            out.extend(under^)
    return out^


def every_asset(ed: Editor) raises -> Tuple[List[String], String, Int]:
    """Every asset row by kind, the kinds with how many each has, and how many are not loaded or failed."""
    var out = List[String]()
    var groups = String()
    var failed = 0
    var rows = scene_asset_rows(ed.asset_text)
    for kind in range(4):
        var n = 0
        var label = String()
        for r in rows:
            if asset_kind(r.text).code() != kind:
                continue
            n += 1
            label = asset_kind(r.text).label()
            var ek = ed.shelf.entry(r.text)
            var note = String("沒有載入")
            var red = False
            if ek >= 0:
                red = ed.shelf.db.entries[ek].status != STATUS_OK
                note = String("失敗") if red else size_text(len(ed.shelf.db.entries[ek].artifact))
            if ek < 0 or red:
                failed += 1
            var icon = "box" if kind == 0 else ("play" if kind == 1 else "table")
            out.append(r.text + "|" + String(r.path[byte = 6 :]) + "|" + icon + "|" + note + "|" + ("1" if red else "0"))
        if n > 0:
            groups += label + " " + String(n) + ";"
    return (out^, groups^, failed)


def differs(got: List[String], want: List[String]) -> String:
    """"" when they are the same, else the first difference."""
    for i in range(max(len(got), len(want))):
        var a = got[i] if i < len(got) else String("nothing")
        var b = want[i] if i < len(want) else String("nothing")
        if a != b:
            return "row " + String(i) + ": `" + a + "`, not `" + b + "`"
    return String()


def read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def wav(frames: Int, seed: Int) -> List[UInt8]:
    """A mono 16-bit 8000 Hz RIFF WAVE file of `frames` samples."""
    var out = List[UInt8]()

    def put(mut out: List[UInt8], v: Int, n: Int):
        for k in range(n):
            out.append(UInt8((v >> (8 * k)) & 0xFF))

    out.extend(List[UInt8]("RIFF".as_bytes()))
    put(out, 36 + 2 * frames, 4)
    out.extend(List[UInt8]("WAVEfmt ".as_bytes()))
    put(out, 16, 4)
    put(out, 1, 2)
    put(out, 1, 2)
    put(out, 8000, 4)
    put(out, 16000, 4)
    put(out, 2, 2)
    put(out, 16, 2)
    out.extend(List[UInt8]("data".as_bytes()))
    put(out, 2 * frames, 4)
    for i in range(frames):
        put(out, (i * seed * 257) & 0xFFFF, 2)
    return out^


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def take(mut ed: Editor, path: String, var data: List[UInt8]) raises:
    line(ed, "asset_import " + path + " " + ed.shelf.put_blob(data^))


def add_any(mut w: EmbedWorld, kind: Int, x: Real) raises -> Int64:
    if kind == 0:
        return w.add_sphere(Vec3(x, 3.0, 0.0, 0.0), 0.5, 1.0, False)
    if kind == 1:
        return w.add_capsule(Vec3(x, 3.0, 0.0, 0.0), 0.3, 0.4, 1.0, False)
    return w.add_box(Vec3(x, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)


def objects(mut c: Check) raises:
    print("-- 物件: the rows")
    var ed = demo()
    var list = EntityList()
    list.refresh(ed)
    var hs = ed.world.bodies()
    ed.selection.append(hs[3])
    ed.materials.uses[hs[1]] = String('鋼 "2"')
    var sent = Sent(list.json(ed))
    var want = every_body(ed, "")
    c.ok(sent.count == 7 and sent.start == 0 and len(want) == 7 and differs(sent.rows, want) == "", "the demo's 7 bodies: " + differs(sent.rows, want))
    c.ok(sent.rows[3].endswith("|1") and sent.rows[2].endswith("|0") and '鋼 "2"' in sent.rows[1], "the selected one, a material with a quote in its name")

    print("-- 物件: a search")
    var show = sent.show
    list.search("球")
    sent = Sent(list.json(ed))
    c.ok(sent.count == 2 and differs(sent.rows, every_body(ed, "球")) == "" and sent.show == show + 1 and sent.at == 0, "球: 2 rows, and the page goes to the top")
    list.search("球")
    c.ok(Sent(list.json(ed)).show == show + 1, "the same text again moves nothing")
    list.search(" 球  ")
    c.ok(Sent(list.json(ed)).count == 2 and list.query == " 球  ", "blanks around it do not count, and stay in the field")
    list.search("nothing has this")
    sent = Sent(list.json(ed))
    c.ok(sent.count == 0 and len(sent.rows) == 0 and sent.start == 0, "no result: no rows")
    list.search("")
    c.ok(Sent(list.json(ed)).count == 7, "an empty text: every body again")
    _ = ed.world.add_sphere(Vec3(4.0, 3.0, 0.0, 0.0), 0.5, 1.0, False)
    list.search("球")
    list.refresh(ed)
    c.ok(Sent(list.json(ed)).count == 3, "a body added while a search is up: 3 spheres")

    print("-- 物件: a body in the place of a selected one that is gone")
    ed.world.remove(hs[3])
    var new = ed.world.add_sphere(Vec3(9.0, 3.0, 0.0, 0.0), 0.5, 1.0, False)
    list.search("")
    list.refresh(ed)
    sent = Sent(list.json(ed))
    c.ok((new & 0xFFFFFFFF) == (hs[3] & 0xFFFFFFFF) and new != hs[3] and sent.rows[3].startswith(String(new) + "|球 ") and sent.rows[3].endswith("|0"),
         "it has the slot, not the selection: " + sent.rows[3])

    print("-- 物件: other shapes under the same handles")
    var a = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var b = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var same = True
    for i in range(5):
        same = same and add_any(a, i % 3, Real(i)) == add_any(b, (i + 1) % 3, Real(i))
    ed.world = a^
    ed.selection = List[Int64]()
    list.search("膠囊")
    list.refresh(ed)
    var before = Sent(list.json(ed)).rows.copy()
    ed.world = b^
    list.refresh(ed)
    sent = Sent(list.json(ed))
    c.ok(same and differs(sent.rows, every_body(ed, "膠囊")) == "" and differs(sent.rows, before) != "", "another scene with the same handles: its capsules, not the old ones " + differs(sent.rows, every_body(ed, "膠囊")))


def groups_of(ed: Editor) -> List[Tuple[Int64, String]]:
    """Every live body that is in a group, with it, by slot."""
    var out = List[Tuple[Int64, String]]()
    for h in ed.world.bodies():
        var g = ed.names.groups.get(h).or_else(String())
        if g != "":
            out.append((h, g))
    return out^


def carry(ed: Editor, before: List[Tuple[Int64, String]], mut folded: List[String]) -> Int:
    """What is folded after a command: a group that has nobody left counts under its first body's new group, if that is a new
    one. How many did."""
    var n = 0
    for f in range(len(folded)):
        var new = String()
        var first = True
        var left = False
        var known = False
        for b in before:
            var now = ed.names.groups.get(b[0]).or_else(String())
            if b[1] == folded[f]:
                left = left or now == folded[f]
                if first:
                    new = now
                    first = False
        for b in before:
            known = known or b[1] == new
        if new != "" and not left and not known:
            folded[f] = new
            n += 1
    return n


def random_objects(mut c: Check) raises:
    print("-- 物件: 4000 random steps against a walk over every body")
    var ed = demo()
    var list = EntityList()
    var dice = Dice(7)
    var first = 0
    var rows = LIST_ROWS
    var wrong = String()
    var most = 0
    var folded = List[String]()
    var folded_found = List[String]()
    var searched = String()
    var moved = 0
    var texts = List[String]()
    for t in ["", "球", "方塊", "膠囊", "1", " 2 ", "球 1", "x", "塊 ", '"', "火把", "廳", "左", "TORCH", "torch b", "h"]:
        texts.append(String(t))
    for step in range(4000):
        var did = dice.to(16)
        var hs = ed.world.bodies()
        if did < 4 and len(hs) < 700:
            for _ in range(1 + dice.to(9)):
                _ = add_any(ed.world, dice.to(3), Real(dice.to(100)))
        elif did == 4 and len(hs) > 0:
            for _ in range(1 + dice.to(6)):
                var h = hs[dice.to(len(hs))]
                if ed.world.is_alive(h):
                    ed.world.remove(h)
        elif did == 5:
            ed.selection = List[Int64]()
            for h in hs:  # some of these go away later and stay selected here
                if dice.to(5) == 0:
                    ed.selection.append(h)
        elif did == 6 and len(hs) > 0:
            ed.materials.uses[hs[dice.to(len(hs))]] = "m" + String(dice.to(4))
        elif did == 7:
            var text = texts[dice.to(len(texts))]
            if text != list.query:
                first = 0
                folded_found = List[String]()
            list.search(text)
        elif did == 8:
            first = dice.to(900) - 60
            rows = dice.to(300) - 20
            list.window.view(first, rows)
        elif did == 9 and len(hs) > 0:
            var h = hs[dice.to(len(hs))]
            list.refresh(ed)
            var all = every_body(ed, list.query, folded if searched == "" else folded_found)
            var was = Sent(list.json(ed))
            list.find(h)
            var now = Sent(list.json(ed))
            var at = -1
            for i in range(len(all)):
                if all[i].startswith(String(h) + "|"):
                    at = i
            var group = ed.names.groups.get(h).or_else(String()) if ed.world.is_alive(h) else String()
            if at < 0 and group != "":  # in a folded group: that one's row, unless the search hides it
                for i in range(len(all)):
                    if all[i].startswith("g") and all[i].endswith("|3") and "|" + group + "||" in all[i]:
                        at = i
            if at < 0:
                if now.show != was.show or now.start != was.start:
                    wrong = "step " + String(step) + ": looking for a body the search hides moved the list"
            else:
                var n = min(max(rows, 1), MAX_LIST_ROWS)
                if now.show != was.show + 1 or now.at != at or not (now.start <= at < now.start + len(now.rows)) or (n > 2 and at > 0 and now.start > at - 1):
                    wrong = "step " + String(step) + ": a body at " + String(at) + " is not second from the top of what is sent from " + String(now.start)
                first = at - n // 2  # as many rows above it as below
        elif did == 10 and dice.to(20) == 0:
            var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
            for i in range(dice.to(200)):
                _ = add_any(w, dice.to(3), Real(i))
            ed.world = w^
        elif did >= 12 and did < 15 and len(hs) > 0:  # names and groups come and go, by the commands
            ed.selection = List[Int64]()
            for _ in range(1 + dice.to(9)):
                var h = hs[dice.to(len(hs))]
                if ed.world.is_alive(h) and not ed.is_selected(h):
                    ed.selection.append(h)
            var whole = ed.names.groups.get(hs[dice.to(len(hs))]).or_else(String()) if did == 14 else String()
            if whole != "":  # all of a group get another one
                ed.selection = ed.names.members(whole, hs)
            var words = ["", " 左邊的火把", " 大廳", " 火把", " Torch B"]
            var before = groups_of(ed)
            try:
                line(ed, ("name_selection" if did == 12 else "group_selection") + (words[dice.to(5)] if whole == "" else " 組 " + String(step % 7)))
            except:
                pass  # nothing changes
            moved += carry(ed, before, folded)
            moved += carry(ed, before, folded_found)
        elif did == 15 and len(hs) > 0:
            var h = hs[dice.to(len(hs))]
            var group = ed.names.groups.get(h).or_else(String()) if ed.world.is_alive(h) else String()
            list.refresh(ed)
            list.fold(h)
            if group != "":
                var kept = List[String]()
                for g in folded if searched == "" else folded_found:
                    if g != group:
                        kept.append(g)
                if len(kept) == len(folded if searched == "" else folded_found):
                    kept.append(group)
                if searched == "":
                    folded = kept^
                else:
                    folded_found = kept^
        list.refresh(ed)
        if String(list.query.strip()) != searched:
            searched = String(list.query.strip())
        var all = every_body(ed, list.query, folded if searched == "" else folded_found)
        var want = part_of(all, first, rows)
        var got = Sent(list.json(ed))
        most = max(most, len(all))
        if wrong == "" and (got.count != len(all) or got.start != want[0] or differs(got.rows, want[1]) != ""):
            wrong = "step " + String(step) + ": " + String(got.count) + " of " + String(len(all)) + " from " + String(got.start) + " not " + String(want[0]) + ", " + differs(got.rows, want[1])
        if wrong != "":
            break
    c.ok(wrong == "", "the rows, the count and where they start are right, up to " + String(most) + " bodies: " + wrong)
    c.ok(moved > 5, "a folded group stays folded under its new name, " + String(moved) + " times")


def many_objects(mut c: Check) raises:
    print("-- 物件: 10,007 bodies")
    var ed = Editor(EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0)))
    for i in range(10007):
        _ = add_any(ed.world, i % 3, Real(i))
    var hs = ed.world.bodies()
    var list = EntityList()
    list.refresh(ed)
    c.ok(len(Sent(list.json(ed)).rows) == LIST_ROWS and LIST_ROWS == 60, "60 rows are sent before the page asks for others")
    list.window.view(9990, 60)
    var sent = Sent(list.json(ed))
    c.ok(sent.count == 10007 and sent.start == 9947 and len(sent.rows) == 60 and sent.rows[59].startswith(String(hs[10006]) + "|"), "asked for past the end: the last 60")
    list.window.view(5000, 100000)
    c.ok(len(Sent(list.json(ed)).rows) == MAX_LIST_ROWS, "asked for 100,000: " + String(MAX_LIST_ROWS))
    list.window.view(-9, -9)
    sent = Sent(list.json(ed))
    c.ok(sent.start == 0 and len(sent.rows) == 1, "asked for -9 from -9: the first")
    list.window.view(4000, 60)
    list.find(hs[7000])
    sent = Sent(list.json(ed))
    c.ok(sent.at == 7000 and sent.rows[7000 - sent.start].startswith(String(hs[7000]) + "|") and sent.start <= 6999, "a body looked for: row 7000, second from the top")
    ed.selection = hs.copy()
    var text = String()
    var t0 = perf_counter_ns()
    for _ in range(100):
        list.refresh(ed)
        text = list.json(ed)
    var us = Float64(perf_counter_ns() - t0) / 100.0 / 1000.0
    sent = Sent(text)
    var all_on = True
    for r in sent.rows:
        all_on = all_on and r.endswith("|1")
    c.ok(all_on and us < 2000.0, "all selected: every row says so, " + String(us) + " us a frame (at most 2000)")
    c.ok(text.byte_length() < 60 * 64 + 200, String(text.byte_length()) + " bytes for 60 of 10,007 rows")
    line(ed, "name_selection 磚柱")
    line(ed, "group_selection 大廳")
    var t1 = perf_counter_ns()
    list.refresh(ed)
    var made = Float64(perf_counter_ns() - t1) / 1000.0
    t1 = perf_counter_ns()
    for _ in range(100):
        list.refresh(ed)
        text = list.json(ed)
    us = Float64(perf_counter_ns() - t1) / 100.0 / 1000.0
    t1 = perf_counter_ns()
    list.search("柱 77")
    var sought = Float64(perf_counter_ns() - t1) / 1000.0
    c.ok(us < 2000.0 and made < 20000.0 and sought < 20000.0, "all named and in one group: " + String(us) + " us a frame, " + String(made) + " us when names change, " + String(sought) + " us a search")
    c.ok(Sent(list.json(ed)).count == 112, "柱 77: the group and 111 bodies")
    ed.selection = List[Int64]()
    for i in range(len(hs)):
        ed.names.groups[hs[i]] = "組 " + String(i)
    ed.names_seen += 1
    list.search("")
    t1 = perf_counter_ns()
    list.refresh(ed)
    made = Float64(perf_counter_ns() - t1) / 1000.0
    c.ok(Sent(list.json(ed)).count == 20014 and made < 50000.0, "10,007 groups of one: 20,014 rows, made in " + String(made) + " us")


def assets(mut c: Check) raises:
    print("-- 素材: 400 random imports, removals, undos and hand-written rows")
    var ed = demo()
    var list = AssetList()
    var empty = String()
    list.refresh(ed)
    var none = Sent(list.json())
    c.ok(none.count == 0 and len(none.rows) == 0 and list.failed == 0 and none.groups == "", "none: no rows")
    var dice = Dice(3)
    var first = 0
    var rows = LIST_ROWS
    var wrong = String()
    var most = 0
    var ends = List[String]()
    for e in [".wav", ".glb", ".cap", ".vdb"]:
        ends.append(String(e))
    var steps = 0
    for step in range(400):
        var did = dice.to(10)
        if did < 6:
            var end = ends[dice.to(4)]
            var data = wav(20 + dice.to(50), step + 1)
            if end != ".wav":  # junk for every other kind: it stays in the list as failed
                data = List[UInt8](length=40 + dice.to(30), fill=UInt8(1 + dice.to(250)))
            try:
                take(ed, "a" + String(dice.to(3)) + "/f" + String(dice.to(40)) + end, data^)
                steps += 1
            except:
                pass  # the same bytes again
        elif did == 6:
            var known = scene_asset_rows(ed.asset_text)
            if len(known) > 0:
                try:
                    line(ed, "asset_remove " + known[dice.to(len(known))].text)
                except:
                    pass  # a hand-written row: nothing was imported for it
        elif did == 7:
            try:
                line(ed, "undo" if dice.to(3) > 0 else "redo")
            except:
                pass
        elif did == 8:
            ed.asset_text += "asset.hand" + String(step) + " = by/hand " + String(step) + ends[dice.to(4)] + "\n"
        else:
            first = dice.to(140) - 20
            rows = dice.to(100) - 5
            list.window.view(first, rows)
        list.refresh(ed)
        var all = every_asset(ed)
        var want = part_of(all[0], first, rows)
        var got = Sent(list.json())
        most = max(most, len(all[0]))
        if got.count != len(all[0]) or got.groups != all[1] or list.failed != all[2] or got.start != want[0] or differs(got.rows, want[1]) != "":
            wrong = "step " + String(step) + ": " + String(got.count) + " of " + String(len(all[0])) + ", " + got.groups + " not " + all[1] + ", failed " + String(list.failed) + " not " + String(all[2]) + ", " + differs(got.rows, want[1])
            break
    c.ok(wrong == empty and most > 60 and steps > 100, "rows by kind, how many each kind has and how many failed are right, up to " + String(most) + " assets: " + wrong)

    print("-- 素材: 1000 rows")
    var big = demo()
    for i in range(1000):
        big.asset_text += "asset.prop_" + String(i) + " = assets/prop_" + String(i) + (".glb" if i % 2 == 0 else ".wav") + "\n"
    var more = AssetList()
    more.refresh(big)
    more.window.view(480, 60)
    var sent = Sent(more.json())
    c.ok(sent.count == 1000 and len(sent.rows) == 60 and sent.start == 480 and sent.groups == "網格 500;音效 500;" and sent.rows[19].startswith("assets/prop_998.glb|") and sent.rows[20].startswith("assets/prop_1.wav|prop_1|play|沒有載入|0"),
         "60 of them, over the end of the meshes: " + sent.rows[20])
    var t0 = perf_counter_ns()
    var bytes = 0
    for _ in range(100):
        more.refresh(big)
        bytes = more.json().byte_length()
    var us = Float64(perf_counter_ns() - t0) / 100.0 / 1000.0
    c.ok(us < 500.0, String(us) + " us a frame (at most 500), " + String(bytes) + " bytes")

    print("-- 素材: a row that is not one")
    big.asset_text += "asset.bad name = x.glb\n"
    var refused = False
    try:
        more.refresh(big)
    except:
        refused = True
    c.ok(refused, "a name with a blank in it is an error, as when the scene is read")


def page(mut ed: Editor, mut p: AssetPage, path: String) raises -> JsonDoc:
    """The page of `path` as the browser reads it."""
    p.refresh(ed.shelf, path)
    return json_parse(List[UInt8](p.json(ed.shelf, path, ed.playing).as_bytes()))


def value(d: JsonDoc, key: String) raises -> String:
    """A value with - and + as `180 -+` (each sign only when it can be tapped); `null` for none."""
    var v = d.get(0, key)
    if d.kind(v) != JsonKind.object:
        return String("null")
    return String(d.int_of(v, "value", -1)) + " " + ("-" if d.nodes[d.get(v, "less")].num != 0 else "") + ("+" if d.nodes[d.get(v, "more")].num != 0 else "")


def yes(d: JsonDoc, key: String) -> String:
    var n = d.get(0, key)
    if n < 0:
        return String("absent")
    if d.kind(n) != JsonKind.boolean:
        return String("null")
    return String("yes") if d.nodes[n].num != 0 else String("no")


def asset_page(mut c: Check) raises:
    print("-- one asset: a mesh")
    var ed = demo()
    var p = AssetPage()
    take(ed, HERO, read("assets/starter/src/humanoid.glb"))
    var d = page(ed, p, HERO)
    c.ok(d.str_of(0, "path") == HERO and d.str_of(0, "name") == "hero.glb" and yes(d, "loaded") == "yes" and yes(d, "remove") == "yes" and yes(d, "defaults") == "no" and d.str_of(0, "settings") == "",
         "its file name; 移除 on, 預設 off with nothing set")
    c.ok(value(d, "tris") == "180 -" and value(d, "angle") == "5 -+", "180 collision triangles, 5 degrees; no + without a budget: " + value(d, "tris") + ", " + value(d, "angle"))
    var said = String()
    for i in range(d.length(d.get(0, "lines"))):
        said += d.nodes[d.at(d.get(0, "lines"), i)].text + ";"
    c.ok("碰撞 180 三角形" in said, "what the bake says: " + said)

    print("-- one asset: - and + run the lines the module's own page ran")
    # recorded from the drawn page on the same file: what was tapped, the line, and the triangles after it
    var way = List[String]()
    var want = List[String]()
    for w in ["tris -", "tris -", "angle +", "angle +", "angle -", "tris +", "tris +", "tris +"]:
        way.append(String(w))
    for w in ["simplify_tris=90", "simplify_tris=45", "simplify_tris=45 active_angle_deg=10", "simplify_tris=45 active_angle_deg=15", "simplify_tris=45 active_angle_deg=10",
              "simplify_tris=72 active_angle_deg=10", "simplify_tris=144 active_angle_deg=10", "active_angle_deg=10"]:
        want.append(String(w))
    var lines_ok = String()
    for i in range(len(way)):
        var up = 1 if way[i].endswith("+") else -1
        var l = tris_line(ed.shelf, HERO, up) if way[i].startswith("tris") else angle_line(ed.shelf, HERO, up)
        if l != "asset_settings " + HERO + " " + want[i]:
            lines_ok += way[i] + " gives `" + l + "`; "
            break
        line(ed, l)
    c.ok(lines_ok == "", "8 taps: " + lines_ok)
    d = page(ed, p, HERO)
    c.ok(d.str_of(0, "settings") == "active_angle_deg = 10" and yes(d, "defaults") == "yes" and value(d, "tris") == "180 -" and value(d, "angle") == "10 -+", "the settings that are left, and 預設 on: " + d.str_of(0, "settings"))

    print("-- one asset: how far the two values go")
    line(ed, "asset_settings " + HERO + " active_angle_deg=0 weld_tol=0.001 simplify_tris=4")
    d = page(ed, p, HERO)
    var col = d.int_of(d.get(0, "tris"), "value", -1)
    c.ok(value(d, "angle") == "0 +" and angle_line(ed.shelf, HERO, -1) == "" and (col > 4 or (value(d, "tris") == String(col) + " +" and tris_line(ed.shelf, HERO, -1) == "")),
         "0 degrees, no -; " + String(col) + " triangles: " + value(d, "tris"))
    c.ok(d.str_of(0, "settings") == "active_angle_deg = 0；weld_tol = 0.001；simplify_tris = 4", "three settings, as they were given: " + d.str_of(0, "settings"))
    c.ok("weld_tol=0.001" in angle_line(ed.shelf, HERO, 1) and "active_angle_deg=5" not in angle_line(ed.shelf, HERO, 1), "a setting the page has no button for stays, the default angle is not written: " + angle_line(ed.shelf, HERO, 1))
    line(ed, "asset_settings " + HERO + " active_angle_deg=178")
    c.ok(angle_line(ed.shelf, HERO, 1).endswith("active_angle_deg=180"), "178 and one more: 180")
    line(ed, angle_line(ed.shelf, HERO, 1))
    d = page(ed, p, HERO)
    c.ok(value(d, "angle") == "180 -" and angle_line(ed.shelf, HERO, 1) == "", "180 degrees, no +")
    line(ed, "play")
    d = page(ed, p, HERO)
    c.ok(yes(d, "remove") == "no" and yes(d, "defaults") == "no" and value(d, "angle") == "180 " and value(d, "tris") == "180 ", "while playing nothing can be tapped, and the values stay")
    line(ed, "stop")

    print("-- one asset: its points")
    d = page(ed, p, HERO)
    var dots = d.get(0, "dots")
    var xyz = d.get(dots, "xyz")
    var size = d.get(dots, "size")
    var n = len(p.view.dots) // 3
    var worst = 0.0
    var inside = d.length(xyz) == 3 * n and n > 100 and d.length(size) == 3
    for a in range(3):
        var lo = 1e300
        var hi = -1e300
        for i in range(n):
            lo = min(lo, p.view.dots[3 * i + a])
            hi = max(hi, p.view.dots[3 * i + a])
        var ends = 0
        for i in range(n if inside else 0):
            var q = d.nodes[d.at(xyz, 3 * i + a)].num
            inside = inside and q >= 0 and q <= 1000 and q == Float64(Int(q))
            ends |= 1 if q == 0 else (2 if q == 1000 else 0)
            worst = max(worst, abs(lo + q / 1000.0 * (hi - lo) - p.view.dots[3 * i + a]) / (hi - lo))
        inside = inside and ends == 3 and abs(d.nodes[d.at(size, a)].num - (hi - lo)) < 1e-9
    c.ok(inside and worst <= 0.000501, String(n) + " points, 0 .. 1000 along each side, at most " + String(worst) + " of a side off")

    var nan = 0.0 / _zero()
    var some = List[Float64]([0.0, 0.0, 5.0, nan, 1.0, 5.0, 2.0, 8.0, 5.0, 1.0, 1.0 / _zero(), 5.0, 0.5, 2.0, 5.0])
    c.ok(dots_json(some) == '{"size":[2.0,8.0,0.0],"xyz":[0,0,0,1000,1000,0,250,250,0]}' and dots_json(List[Float64]([nan, 0.0, 0.0])) == "null" and dots_json(List[Float64]()) == "null",
         "a point that is not a number is left out, a flat side is 0, and without points there are none: " + dots_json(some))

    print("-- one asset: sounds, caches, a failed one, one that is not loaded")
    take(ed, "assets/beep.wav", wav(4000, 5))
    d = page(ed, p, "assets/beep.wav")
    c.ok(value(d, "tris") == "null" and value(d, "angle") == "null" and yes(d, "defaults") == "null" and d.kind(d.get(0, "dots")) != JsonKind.object and d.length(d.get(0, "lines")) == 2, "a sound: two lines, nothing to set")
    take(ed, "assets/smoke.vdb", read("tests/data/simcache/smoke.vdb"))
    d = page(ed, p, "assets/smoke.vdb")
    c.ok(d.length(d.get(d.get(0, "dots"), "xyz")) > 0 and value(d, "tris") == "null", "a cache: its points")
    take(ed, "assets/broken.glb", List[UInt8](length=64, fill=7))
    d = page(ed, p, "assets/broken.glb")
    c.ok(yes(d, "loaded") == "yes" and value(d, "tris") == "null" and "匯入失敗" in d.nodes[d.at(d.get(0, "lines"), 1)].text, "a failed one says why")
    ed.asset_text += "asset.gone = props/no such file.glb\n"
    d = page(ed, p, "props/no such file.glb")
    c.ok(yes(d, "loaded") == "no" and d.str_of(0, "name") == "no such file.glb" and yes(d, "remove") == "yes", "one that was never imported")
    var again = page(ed, p, HERO)
    c.ok(value(again, "tris") == "180 -", "back to the first: its own values")


def _zero() -> Float64:
    """0, where the compiler does not see it."""
    return Float64(perf_counter_ns() * 0)


def texts(mut c: Check) raises:
    print("-- text as JSON")
    var wrong = String()
    for b in range(1, 128):  # every byte that is a character by itself, between two Chinese ones
        var s = "球" + chr(b) + "箱"
        var sent = "\\n" if b == 10 else ("\\u00" + chr(48 + b // 16) + String("0123456789abcdef"[byte = b % 16]) if b < 32 else ("\\" if b == 34 or b == 92 else "") + chr(b))
        var back = json_parse(List[UInt8](json_text(s).as_bytes())).nodes[0].text
        if json_text(s) != '"球' + sent + '箱"' or back != s:
            wrong += String(b) + " "
    c.ok(wrong == "", "quotes, backslashes and control characters escaped, and read back as it was: " + wrong)
    # bytes that are no text: a byte no character starts with, a cut character, one written too long, half a pair, past the last
    var cases: List[List[UInt8]] = [[255], [0xE7, 0x90], [0xC0, 0xAF], [0xED, 0xA0, 0x80], [0xF5, 0x80, 0x80, 0x80], List[UInt8]("\\ud800".as_bytes())]
    for bad in cases:
        for key in [False, True]:
            var b = List[UInt8]('{"'.as_bytes()) if key else List[UInt8]('"'.as_bytes())
            b.extend(bad.copy())
            b.extend(List[UInt8]('":1}'.as_bytes()) if key else List[UInt8]('"'.as_bytes()))
            var said = String()
            try:
                _ = json_parse(b^)
            except e:
                said = String(e)
            c.ok("not UTF-8" in said, String(len(bad)) + " bytes from " + String(bad[0]) + (" in a key" if key else " in a value") + " are refused: " + said)


def main() raises:
    var c = Check()
    texts(c)
    objects(c)
    random_objects(c)
    many_objects(c)
    assets(c)
    asset_page(c)
    print("editor_lists:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_lists: " + String(c.failed) + " checks failed")
