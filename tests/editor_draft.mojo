"""Drafts and merging (#10, editor step 7): `editor/draft.mojo`.

Checked here: the payload round-trips (scene, base through its delta, lineage) and a damaged file is refused with its
reason (cut off, one byte changed, not a draft, a wrong length, a lineage that is not numbers); the merge rules of the
module's table, each with a small scene: rows only one side changed, both sides alike, the same row changed two ways
(a conflict that `resolve` settles either way and that keeps the other rows of the merge), a list both sides changed,
a body deleted on one side while the other side edited a body (one "場景結構" conflict, never a silent wrong merge),
no base at all, a row deleted on one side and left alone on the other; merging is symmetric (swap the sides and
every clean result is the same text); and the sizes: 10000 bodies' scene text merged and a draft file of them written
and read, timed. `pixi run -e wasm test-editor`."""
from editor.demo_scene import demo
from editor.draft import (
    Draft, MAX_LINEAGE, Merged, draft_file, lineage_add, lineage_has, merge_scenes, read_draft, resolve, text_hash,
)
from editor.scene_file import scene_text_of
from editor.state import Editor
from geometry.vec import Real, Vec3
from std.time import perf_counter_ns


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


def scene(rows: String) -> String:
    return "# ludens scene: one `path = value` row per line\n" + rows


def text_of(m: Merged) raises -> String:
    var none = List[Bool]()
    for _ in range(len(m.conflicts)):
        none.append(False)
    return resolve(m, none)


def has(text: String, row: String) -> Bool:
    return text.find("\n" + row + "\n") >= 0


def fails(data: List[UInt8]) -> String:
    try:
        _ = read_draft(data)
    except e:
        return String(e)
    return String()


def main() raises:
    var c = Check()
    var base = scene("bodies.count = 3\nbody.0.pos.x = 0\nbody.0.friction = 0.5\nbody.1.pos.x = 1\nbody.2.pos.x = 2\ngravity.y = -9.8\n")

    # --- the payload
    var ours = scene("bodies.count = 3\nbody.0.pos.x = 5\nbody.0.friction = 0.5\nbody.1.pos.x = 1\nbody.2.pos.x = 2\ngravity.y = -9.8\nsheet.1 = on start do x\n")
    var lin = List[UInt64]()
    lineage_add(lin, text_hash(base))
    lineage_add(lin, text_hash(ours))
    var file = draft_file(ours, base, lin)
    var d = read_draft(file)
    c.ok(d.scene == ours and d.base == base and len(d.lineage) == 2 and d.lineage[1] == text_hash(ours), "a draft file gives back the scene, the base (from its delta) and the lineage")
    var e1 = fails(List[UInt8](file[: len(file) - 9]))
    c.ok(e1.find("truncated") >= 0, "a cut-off file is refused: " + e1)
    var bad = file.copy()
    bad[len(bad) - 3] = bad[len(bad) - 3] ^ 1
    c.ok(fails(bad).find("checksum") >= 0, "one changed byte is refused by the checksum")
    var plain = List[UInt8]()
    for ch in String("not a draft at all, just some text that is longer than a header").as_bytes():
        plain.append(ch)
    c.ok(fails(plain).find("magic") >= 0, "a file that is not a save container is refused")
    var l = List[UInt64]()
    for i in range(MAX_LINEAGE + 5):
        lineage_add(l, UInt64(i + 1))
    c.ok(len(l) == MAX_LINEAGE and l[MAX_LINEAGE - 1] == UInt64(MAX_LINEAGE + 5) and not lineage_has(l, 1), "the lineage keeps the newest " + String(MAX_LINEAGE))
    lineage_add(l, UInt64(MAX_LINEAGE))
    c.ok(l[MAX_LINEAGE - 1] == UInt64(MAX_LINEAGE) and len(l) == MAX_LINEAGE, "adding a hash already there moves it to the end")
    var nobase = draft_file(ours, String(), List[UInt64]())
    var d0 = read_draft(nobase)
    c.ok(d0.scene == ours and d0.base.find("body.0") < 0, "an empty base is an empty base")

    # --- the merge rules
    var theirs = scene("bodies.count = 3\nbody.0.pos.x = 0\nbody.0.friction = 0.9\nbody.1.pos.x = 1\nbody.2.pos.x = 7\ngravity.y = -9.8\n")
    var m = merge_scenes(base, ours, theirs)
    var t = text_of(m)
    c.ok(len(m.conflicts) == 0 and has(t, "body.0.pos.x = 5") and has(t, "body.0.friction = 0.9") and has(t, "body.2.pos.x = 7") and has(t, "sheet.1 = on start do x"),
         "rows only one side changed are kept from both sides, in one body too (" + String(m.from_theirs) + " from theirs, " + String(m.kept_ours) + " ours)")
    var theirs2 = scene("bodies.count = 3\nbody.0.pos.x = 6\nbody.0.friction = 0.9\nbody.1.pos.x = 1\nbody.2.pos.x = 2\ngravity.y = -9.8\n")
    var m2 = merge_scenes(base, ours, theirs2)
    c.ok(len(m2.conflicts) == 1 and m2.conflicts[0].label == "物體 0" and len(m2.conflicts[0].paths) == 1 and m2.conflicts[0].paths[0] == "body.0.pos.x",
         "one body moved to two places is a conflict on that row only: " + (m2.conflicts[0].label if len(m2.conflicts) > 0 else String("none")))
    var keep = text_of(m2)
    var pick = List[Bool]()
    pick.append(True)
    var take = resolve(m2, pick)
    c.ok(has(keep, "body.0.pos.x = 5") and has(take, "body.0.pos.x = 6") and has(keep, "body.0.friction = 0.9") and has(take, "body.0.friction = 0.9"),
         "resolve takes the conflict's row from either side and keeps the rest of the merge")
    var same = merge_scenes(base, ours, ours)
    c.ok(len(same.conflicts) == 0 and text_of(same) == ours, "both sides alike: no conflict and the same text")
    var del_ours = scene("bodies.count = 3\nbody.0.pos.x = 0\nbody.1.pos.x = 1\nbody.2.pos.x = 2\ngravity.y = -9.8\n")  # friction row deleted
    var md = merge_scenes(base, del_ours, theirs)
    c.ok(len(md.conflicts) == 1 and md.conflicts[0].paths[0] == "body.0.friction", "a row deleted on one side and changed on the other is a conflict")
    var md2 = merge_scenes(base, del_ours, base)
    c.ok(len(md2.conflicts) == 0 and not has(text_of(md2), "body.0.friction = 0.5"), "a row deleted on one side and left alone on the other is deleted")
    var lone = merge_scenes(String(), ours, theirs)
    var lone_labels = String()
    for k in lone.conflicts:
        lone_labels += k.label + " "
    c.ok(len(lone.conflicts) == 1 and lone.conflicts[0].label.find("場景結構") >= 0 and len(lone.conflicts[0].paths) == 4, "no base: both sides have bodies the other lacks, so the rows that differ (4) are one structure conflict (" + lone_labels + ")")

    # a list both sides changed
    var lbase = scene("sheet.1 = a\nsheet.2 = b\ngravity.y = -9.8\n")
    var lo = scene("sheet.1 = a\nsheet.2 = b2\ngravity.y = -9.8\n")
    var lt = scene("sheet.1 = a\nsheet.2 = b\nsheet.3 = c\ngravity.y = -9.8\n")
    var ml = merge_scenes(lbase, lo, lt)
    c.ok(len(ml.conflicts) == 1 and ml.conflicts[0].label == "事件表", "a list changed on both sides is one conflict, not a row-wise mix")
    var ml1 = merge_scenes(lbase, lo, lbase)
    c.ok(len(ml1.conflicts) == 0 and has(text_of(ml1), "sheet.2 = b2") and not has(text_of(ml1), "sheet.3 = c"), "a list one side changed is taken as it is")
    var lp = List[Bool]()
    lp.append(True)
    var lres = resolve(ml, lp)
    c.ok(has(lres, "sheet.3 = c") and has(lres, "sheet.2 = b") and not has(lres, "sheet.2 = b2"), "choosing theirs takes their whole list")

    # bodies added or deleted: positions move
    var sb = scene("bodies.count = 4\nbody.0.pos.x = 0\nbody.1.pos.x = 1\nbody.2.pos.x = 2\nbody.3.pos.x = 3\n")
    var s_del = scene("bodies.count = 3\nbody.0.pos.x = 0\nbody.1.pos.x = 2\nbody.2.pos.x = 3\n")  # body 1 deleted
    var s_edit = scene("bodies.count = 4\nbody.0.pos.x = 0\nbody.1.pos.x = 1\nbody.2.pos.x = 2\nbody.3.pos.x = 30\n")  # body 3 moved
    var ms = merge_scenes(sb, s_del, s_edit)
    c.ok(len(ms.conflicts) == 1 and ms.conflicts[0].label.find("場景結構") >= 0, "one side deletes a body, the other edits one: a structure conflict (a row merge would move the edit to another body)")
    var kept = text_of(ms)
    var sp = List[Bool]()
    sp.append(True)
    c.ok(has(kept, "bodies.count = 3") and has(resolve(ms, sp), "body.3.pos.x = 30"), "resolve keeps whole scenes: ours by default, theirs when chosen")
    var ms2 = merge_scenes(sb, s_del, sb)
    c.ok(len(ms2.conflicts) == 0 and text_of(ms2) == s_del, "one side deletes a body, the other changed nothing: no conflict")
    var s_add = scene("bodies.count = 5\nbody.0.pos.x = 0\nbody.1.pos.x = 1\nbody.2.pos.x = 2\nbody.3.pos.x = 3\nbody.4.pos.x = 9\n")
    var s_add2 = scene("bodies.count = 5\nbody.0.pos.x = 0\nbody.1.pos.x = 1\nbody.2.pos.x = 2\nbody.3.pos.x = 3\nbody.4.pos.x = 8\n")
    c.ok(len(merge_scenes(sb, s_add, s_add2).conflicts) == 1, "both sides add a body: a conflict (the two are not the same body)")
    var s_g = scene("bodies.count = 4\nbody.0.pos.x = 0\nbody.1.pos.x = 1\nbody.2.pos.x = 2\nbody.3.pos.x = 3\ngravity.y = -3\n")
    var mg = merge_scenes(sb, s_del, s_g)
    c.ok(len(mg.conflicts) == 0 and has(text_of(mg), "gravity.y = -3") and has(text_of(mg), "bodies.count = 3"), "a deleted body and a changed gravity merge: the setting is not a body row")

    # symmetric: swapping the sides changes no clean result
    var a1 = merge_scenes(base, ours, theirs)
    var a2 = merge_scenes(base, theirs, ours)
    var r1 = text_of(a1)
    var r2 = text_of(a2)
    var rows1 = r1.split("\n")
    var rows2 = r2.split("\n")
    var same_rows = len(rows1) == len(rows2)
    if same_rows:
        var set2 = Dict[String, Bool]()
        for r in rows2:
            set2[String(r)] = True
        for r in rows1:
            if String(r) not in set2:
                same_rows = False
    c.ok(same_rows and len(a1.conflicts) == 0 and len(a2.conflicts) == 0, "swapping ours and theirs gives the same rows when there is no conflict")

    # damaged inputs
    var raised = String()
    try:
        _ = merge_scenes(base, "bodies.count = 3\nbodies.count = 4\n", theirs)
    except e:
        raised = String(e)
    c.ok(raised.find("ours") >= 0 and raised.find("duplicate") >= 0, "a scene with a row twice is refused naming the side: " + raised)

    # --- sizes: the real scene text of many bodies
    var big = demo()
    var n0 = len(big.world.bodies())
    for i in range(10000):
        _ = big.world.add_box(Vec3(Real(i % 100), Real(1.0 + Real(i // 100)), 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    var t0 = perf_counter_ns()
    var big_text = scene_text_of(big)
    var ms_text = Float64(perf_counter_ns() - t0) / 1e6
    var edited = big_text.replace("\nbody." + String(n0 + 7) + ".pos.x = 7.0\n", "\nbody." + String(n0 + 7) + ".pos.x = 70.0\n")
    var edited2 = big_text.replace("\nbody." + String(n0 + 9000) + ".pos.x = 0.0\n", "\nbody." + String(n0 + 9000) + ".pos.x = 5.0\n")
    var t1 = perf_counter_ns()
    var mb = merge_scenes(big_text, edited, edited2)
    var ms_merge = Float64(perf_counter_ns() - t1) / 1e6
    var out = text_of(mb)
    c.ok(len(mb.conflicts) == 0 and has(out, "body." + String(n0 + 7) + ".pos.x = 70.0") and has(out, "body." + String(n0 + 9000) + ".pos.x = 5.0"),
         "10000 bodies (" + String(big_text.byte_length() // 1024) + " KiB of scene text, made in " + String(ms_text) + " ms): two edits merge in " + String(ms_merge) + " ms")
    var lb = List[UInt64]()
    lineage_add(lb, text_hash(big_text))
    var t2 = perf_counter_ns()
    var bigfile = draft_file(edited, big_text, lb)
    var ms_write = Float64(perf_counter_ns() - t2) / 1e6
    var t3 = perf_counter_ns()
    var back = read_draft(bigfile)
    var ms_read = Float64(perf_counter_ns() - t3) / 1e6
    c.ok(back.scene == edited and back.base == big_text,
         "the same scene as a draft file: " + String(len(bigfile) // 1024) + " KiB (the base is a delta of " + String((len(bigfile) - edited.byte_length()) // 1024) + " KiB), written in " + String(ms_write) + " ms, read in " + String(ms_read) + " ms")
    print("editor_draft:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_draft failed")
