"""The editor's command lines and journal (ludens-engine #10, step 1 of the A2 plan): natively, no GPU.

Every change goes through a line (`editor.journal.run_line`, the same code `ludens script` runs). Checked here: the
commands the A2 screens need (add, delete with joints, rotate, resize, deselect, seek), undo and redo back to every
step's hash, a drag as one journal line and one undo step, the journal replayed on a fresh scene to the same hash,
the module (`EditorMode`) driven through its console lines, and extreme inputs: 1000 adds undone and redone, an empty
scene, seeking across snapshot edges, and 3000 corrupted lines that must each be refused with nothing changed.
`pixi run -e wasm test-editor`."""
from editor.command import Standard
from editor.demo_scene import demo
from editor.editor_mode import EditorMode
from editor.journal import Journal, run_line
from editor.scene_file import scene_hash
from editor.state import Editor
from embed.scene_io import body_record
from embed.world import EmbedWorld
from game.console import ConsoleLine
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


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def refused(mut ed: Editor, text: String) -> Bool:
    try:
        run_line[Standard](ed, text)
    except:
        return True
    return False


def commands(mut c: Check) raises:
    """Each new command does what it says, and is one undo step that returns the hash it had before."""
    var ed = demo()
    var h0 = scene_hash(ed)
    var w0 = ed.world.hash()
    var n0 = len(ed.world.bodies())
    line(ed, "add_box 3 1 0 0.5 0.25 0.5 2")
    var hb = ed.selection[0]
    var rb = body_record(ed.world, hb)
    c.ok(len(ed.world.bodies()) == n0 + 1 and len(ed.selection) == 1 and Float64(rb.size[1]) == 0.25 and Float64(rb.mass) == 2.0,
         "add_box adds a 0.5 x 0.25 x 0.5 box of 2 kg and selects it")
    line(ed, "add_sphere -3 2 0 0.4 0")
    var hs = ed.selection[0]
    c.ok(body_record(ed.world, hs).is_static, "add_sphere with mass 0 is static")
    line(ed, "rotate_body " + String(hb) + " 0 0.7071068 0 0.7071068")
    var q = ed.world.state(hb).rot
    c.ok(abs(Float64(q.y) - 0.7071068) < 1e-6 and abs(Float64(q.w) - 0.7071068) < 1e-6, "rotate_body sets the rotation")
    line(ed, "rotate_body " + String(hb) + " 0 2 0 2")
    q = ed.world.state(hb).rot
    c.ok(abs(Float64(q.y) - 0.7071068) < 1e-6, "rotate_body normalizes (0 2 0 2 -> 0 0.707 0 0.707)")
    line(ed, "resize_body " + String(hb) + " 1 1 1")
    c.ok(Float64(body_record(ed.world, hb).size[0]) == 1.0 and ed.world.is_alive(hb), "resize_body keeps the handle, new half extents")
    line(ed, "resize_body " + String(hs) + " 0.8")
    c.ok(abs(Float64(body_record(ed.world, hs).size[0]) - 0.8) < 1e-6, "resize_body on a sphere takes the radius")
    line(ed, "select " + String(hb))
    line(ed, "deselect")
    c.ok(len(ed.selection) == 0, "deselect clears the selection")
    line(ed, "delete_body " + String(hs))
    c.ok(not ed.world.is_alive(hs), "delete_body removes the body")
    # undo everything, one step at a time: 7 steps back to the scene as loaded, each step's scene on the way
    var scenes = List[UInt64]()  # the scene hash after step k is scenes[k]; scenes[0] is the scene as loaded
    var worlds = List[UInt64]()
    var steps = 0
    var each = True
    for _ in range(7):
        scenes.append(0)
        worlds.append(0)
    scenes.append(scene_hash(ed))
    worlds.append(ed.world.hash())
    while ed.can_undo():
        line(ed, "undo")
        steps += 1
        if steps <= 7:
            scenes[7 - steps] = scene_hash(ed)
            worlds[7 - steps] = ed.world.hash()
    for k in range(7):
        line(ed, "redo")
        if ed.world.hash() != worlds[k + 1] or scene_hash(ed) != scenes[k + 1]:
            each = False
            print("    redo step", k + 1, "differs")
    for k in range(7):
        line(ed, "undo")
        if scene_hash(ed) != scenes[6 - k]:
            each = False
            print("    undo to step", 6 - k, "differs")
    c.ok(each, "redo 7 steps: each step's world hash and scene again; undo 7 steps: each step's scene again")
    c.ok(steps == 7 and scene_hash(ed) == h0 and len(ed.world.bodies()) == n0, "7 undo steps put back the scene (scene hash; " + String(steps) + " steps)")
    c.ok(ed.world.hash() != w0, "the world hash differs after undoing the adds: the freed slots keep their generation")
    # refusals leave the world and the history as they were
    var h1 = ed.world.hash()
    var bad = List[String]()
    bad.append("add_box 0 0 0 0 1 1 1")  # a zero half extent
    bad.append("add_box nan 0 0 1 1 1 1")
    bad.append("add_box 0 inf 0 1 1 1 1")
    bad.append("add_box 0 0 0 1 1 1 -1")
    bad.append("add_sphere 0 0 0 -1 1")
    bad.append("add_box 1 2 3")
    bad.append("rotate_body 2 0 0 0 0")
    bad.append("rotate_body 2 nan 0 0 1")
    bad.append("delete_body 999999")
    bad.append("delete_body x")
    bad.append("move_body 999999 0 0 0")
    bad.append("move_body 2 0 nan 0")
    bad.append("resize_body 2 1 1")  # a box takes three sizes
    bad.append("resize_body 2 1 -1 1")
    bad.append("seek 3")  # not playing
    bad.append("tick 1")  # not playing
    bad.append("deselect now")
    bad.append("undo")  # nothing to undo
    bad.append("redo 2")
    bad.append("no_such_command 1 2")
    var all_refused = True
    for b in bad:
        if not refused(ed, b):
            all_refused = False
            print("    accepted:", b)
    c.ok(all_refused and ed.world.hash() == h1 and not ed.can_undo(), String(len(bad)) + " bad lines are refused; the hash and history do not change")


def joints(mut c: Check) raises:
    """A body a hinge holds: delete takes the joint with it and one undo brings both back; resize is refused."""
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(20.0, 1.0, 20.0, 0.0), 0.0, True)
    var a = w.add_box(Vec3(0.0, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 0.0, True)
    var b = w.add_box(Vec3(1.5, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = w.add_hinge_joint(a, b, Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0))
    var ed = Editor(w^)
    var h0 = ed.world.hash()
    c.ok(refused(ed, "resize_body " + String(b) + " 1 1 1") and ed.world.hash() == h0, "resize_body on a hinged body is refused")
    line(ed, "delete_body " + String(b))
    var live = 0
    for j in range(ed.world.joint_count()):
        if ed.world.joint_record(j).kind != 3:
            live += 1
    c.ok(not ed.world.is_alive(b) and live == 0, "delete_body removes the hinge with the body")
    line(ed, "undo")
    c.ok(ed.world.hash() == h0 and ed.world.is_alive(b), "one undo puts back the body (same handle) and its hinge: same hash")
    line(ed, "redo")
    line(ed, "undo")
    c.ok(ed.world.hash() == h0, "redo then undo: same hash again")


def journal(mut c: Check) raises:
    """A drag is one line and one undo step; ticks sum; refused lines and `save` are not journaled; the journal replayed
    on a fresh scene gives the same hash."""
    var ed = demo()
    var j = Journal()
    var h = ed.world.bodies()[1]
    for i in range(1, 21):  # a 20-frame drag of body 1 along x
        ed.request("move_body " + String(h) + " " + String(Float64(i) * 0.1) + " 4 0", 7)
    j.run_requests[Standard](ed)
    c.ok(len(j.lines) == 1 and j.lines[0] == "move_body " + String(h) + " 2.0 4 0", "a 20-line drag is one journal line: " + (j.lines[0] if len(j.lines) > 0 else String()))
    c.ok(len(ed.order) == 1, "a 20-line drag is one undo step (" + String(len(ed.order)) + ")")
    _ = j.run[Standard](ed, "add_box 4 1 0 0.5 0.5 0.5 1")
    _ = j.run[Standard](ed, "add_box 0 0 0 0 0 0 1")  # refused
    _ = j.run[Standard](ed, "save")
    _ = j.run[Standard](ed, "play")
    for _ in range(5):
        _ = j.run[Standard](ed, "tick 1")
    _ = j.run[Standard](ed, "seek 2")
    _ = j.run[Standard](ed, "tick 3")
    _ = j.run[Standard](ed, "stop")
    _ = j.run[Standard](ed, "undo")
    _ = j.run[Standard](ed, "redo")
    c.ok(j.refused == 1 and len(j.lines) == 9, "refused and save lines are not journaled; 5 ticks are one line (" + String(len(j.lines)) + " lines, " + String(j.refused) + " refused)")
    c.ok(j.lines[3] == "tick 5" and j.lines[5] == "tick 3", "consecutive ticks sum; a seek splits them")
    c.ok(j.export.find("body.") >= 0 or j.export.byte_length() > 100, "save puts the scene text in export (" + String(j.export.byte_length()) + " bytes)")
    var replay = demo()
    for l in j.script().split("\n"):
        line(replay, String(l))
    c.ok(replay.world.hash() == ed.world.hash(), "the journal replayed by run_line (what `ludens script` runs) gives the same hash")


def seeking(mut c: Check) raises:
    """Seek to frames on and next to the snapshot edges (every 30 frames): each hash equals that frame's hash in the run."""
    var ed = demo()
    var h_before = ed.world.hash()
    line(ed, "play")
    var seen = List[UInt64]()
    seen.append(ed.world.hash())
    for _ in range(100):
        line(ed, "tick 1")
        seen.append(ed.world.hash())
    var exact = True
    var frames = List[Int]()
    for f in [0, 1, 29, 30, 31, 59, 60, 61, 99, 100, 3]:
        frames.append(f)
    for k in frames:
        line(ed, "seek " + String(k))
        if ed.world.hash() != seen[k]:
            exact = False
            print("    seek", k, "hash", ed.world.hash(), "want", seen[k])
    c.ok(exact, "seek to 0, 1, 29, 30, 31, 59, 60, 61, 99, 100 and back to 3: each hash equals that frame of the run")
    c.ok(refused(ed, "seek 101") and refused(ed, "seek -1") and ed.play_frame == 3, "seek outside 0..100 is refused")
    line(ed, "tick 10")
    c.ok(ed.world.hash() == seen[13], "ticks after a seek go on to the same frames (frame 13)")
    c.ok(refused(ed, "add_box 0 5 0 1 1 1 1") and refused(ed, "undo"), "edits and undo are refused while playing")
    line(ed, "stop")
    c.ok(not ed.playing and ed.world.hash() == h_before, "stop after seeking: the world as before play")


def extremes(mut c: Check) raises:
    """1000 adds undone and redone; an empty scene; 3000 corrupted lines."""
    var ed = demo()
    var h0 = scene_hash(ed)
    for i in range(1000):
        line(ed, "add_box " + String(Float64(i % 40) * 1.1 - 22.0) + " " + String(2.0 + Float64(i // 40) * 1.1) + " 30 0.5 0.5 0.5 1")
    var h1000 = ed.world.hash()
    var undone = 0
    while ed.can_undo():
        line(ed, "undo")
        undone += 1
    c.ok(undone == 1000 and scene_hash(ed) == h0, "1000 add_box lines undone one by one: the scene as loaded (" + String(undone) + " steps)")
    while ed.can_redo():
        line(ed, "redo")
    c.ok(ed.world.hash() == h1000 and len(ed.world.bodies()) == 1007, "redone to the end: the hash after the 1000 adds")
    # an empty scene: nothing to select, undo, or delete; save still writes a scene
    var empty = Editor(EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0)))
    var je = Journal()
    var he = empty.world.hash()
    _ = je.run[Standard](empty, "deselect")
    _ = je.run[Standard](empty, "undo")
    _ = je.run[Standard](empty, "delete_body 0")
    _ = je.run[Standard](empty, "select 0")
    _ = je.run[Standard](empty, "save")
    c.ok(empty.world.hash() == he and je.refused == 3 and je.export.byte_length() > 0, "empty scene: deselect runs, undo / delete / select refused, save writes text")
    # corrupted lines: random bytes (printable and not), random words, numbers out of range; each must be refused or
    # do what it says, and never crash. A refused line leaves the hash and the history exactly as they were.
    var fz = demo()
    var jf = Journal()
    var seed: UInt64 = 0x9E3779B97F4A7C15
    var names = Standard.names()
    names.append("undo")
    names.append("redo")
    var broken = 0
    for _ in range(3000):
        seed = seed * 6364136223846793005 + 1442695040888963407
        var kind = Int((seed >> 33) % 4)
        var text = String()
        if kind == 0:  # raw bytes 1..255, up to 40 of them
            var n = Int((seed >> 20) % 40)
            for _ in range(n):
                seed = seed * 6364136223846793005 + 1442695040888963407
                text += chr(Int(1 + (seed >> 40) % 126))
        else:  # a real name with junk arguments
            text = names[Int((seed >> 13) % UInt64(len(names)))]
            var n = Int((seed >> 7) % 9)
            for _ in range(n):
                seed = seed * 6364136223846793005 + 1442695040888963407
                var pick = Int((seed >> 35) % 8)
                if pick == 0:
                    text += " nan"
                elif pick == 1:
                    text += " -inf"
                elif pick == 2:
                    text += " 1e400"
                elif pick == 3:
                    text += " " + String(Int((seed >> 17) % 2000) - 1000)
                elif pick == 4:
                    text += " x"
                elif pick == 5:
                    text += " 0"
                else:
                    text += " " + String(Float64(Int((seed >> 21) % 2000)) / 100.0)
        var h_before = fz.world.hash()
        var steps_before = len(fz.order)
        var ok = jf.run[Standard](fz, text)
        if not ok and (fz.world.hash() != h_before or len(fz.order) != steps_before):
            broken += 1
            print("    refused but changed:", text)
    if fz.playing:
        line(fz, "stop")
    c.ok(broken == 0, "3000 corrupted lines: " + String(jf.refused) + " refused, " + String(len(jf.lines)) + " ran, none left a change behind when refused")
    var long_line = String("tick ")
    for _ in range(5000):
        long_line += "1"
    c.ok(refused(fz, long_line), "a 5005-byte line is refused before it is parsed")
    var replay = demo()
    for l in jf.script().split("\n"):
        line(replay, String(l))
    if replay.playing:
        line(replay, "stop")
    c.ok(replay.world.hash() == fz.world.hash(), "the lines that ran out of the 3000, replayed: the same hash")


def module(mut c: Check) raises:
    """`EditorMode` (build/editor.wasm) driven through its console lines, as the browser check drives it."""
    var m = EditorMode.create()
    var names = List[String]()
    for spec in m.console_commands():
        names.append(spec.name)
    c.ok(len(names) == len(Standard.names()) + 3, "every command plus undo, redo, save is a console command (" + String(len(names)) + ")")
    var h0 = m.hash()
    var args = List[String]()
    for a in ["2", "1", "5", "0"]:
        args.append(a)
    _ = m.run_command(ConsoleLine("move_body", args^, 0, False))
    var bad = List[String]()
    bad.append("0")
    var threw = False
    try:
        _ = m.run_command(ConsoleLine("add_sphere", bad^, 0, False))
    except e:
        threw = String(e).find("add_sphere") >= 0
    c.ok(threw, "a refused console line raises with the reason (the console prints it)")
    _ = m.run_command(ConsoleLine("save", List[String](), 0, False))
    var exported = m.take_export()
    c.ok(exported.startswith("world.scene\n") and m.take_export().byte_length() == 0, "save hands the scene to the shell once as world.scene")
    var st = m.state()
    c.ok(st.find('"journal":["move_body 2 1 5 0"]') >= 0 and st.find('"refused":1') >= 0, "state() carries the journal and the refused count")
    _ = m.run_command(ConsoleLine("undo", List[String](), 0, False))
    c.ok(m.hash() == h0, "undo through the console: the scene's hash")


def main() raises:
    var c = Check()
    print("editor_journal: commands")
    commands(c)
    print("editor_journal: joints")
    joints(c)
    print("editor_journal: journal")
    journal(c)
    print("editor_journal: seeking")
    seeking(c)
    print("editor_journal: extremes")
    extremes(c)
    print("editor_journal: module")
    module(c)
    print("editor_journal:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_journal: " + String(c.failed) + " checks failed")
