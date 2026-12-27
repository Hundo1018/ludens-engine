"""Draw materials in the editor (#16, editor step 6b): `material_new`, `material_set`, `material_delete`,
`body_material`, and the scene rows `draw_material.<name>.*`.

Checked here: each line is one undo step and undo / redo give back the scene text exactly; refused lines (bad name,
kind, field, value, handle, a duplicate name, `none`, nothing changing, while playing) leave the scene and the history
unchanged; deleting a body and undoing it keeps its material, a duplicate gets the original's material; saving and
loading the text gives the same table; a scene that also has ludens-core's surface material rows (`material.<k>.*`)
keeps both; damaged rows are refused naming the line; the journal replayed in a fresh editor gives the same scene; and
the limits: 256 materials then refused, one line giving 10000 bodies a material. `pixi run -e wasm test-editor`."""
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import run_line
from editor.materials import MAX_MATERIALS, materials_from_text
from editor.scene_file import scene_hash, scene_text_of
from editor.scene_text import scene_rows_from_text
from editor.state import Editor
from embed.scene_io import import_scene, scene_from_fields
from embed.world import EmbedWorld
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


def line(mut ed: Editor, text: String) raises:
    run_line[Standard](ed, text)


def refused(mut ed: Editor, text: String) -> String:
    """The error of a line that must be refused, or empty when it ran."""
    try:
        run_line[Standard](ed, text)
    except e:
        return String(e)
    return String()


def reload(text: String) raises -> Editor:
    """What `ludens-core` `load` does with a scene's text (editor/core_main.mojo)."""
    var doc = scene_from_fields(scene_rows_from_text(text))
    var w = EmbedWorld(doc.dt, doc.gravity)
    import_scene(w, doc)
    var ed = Editor(w^)
    ed.materials = materials_from_text(text, ed.world.bodies())
    return ed^


def _step(x: Int) -> Int:
    return (x * 1103515245 + 12345) % 2147483648


def copies(mut c: Check) raises:
    """Copies of bodies that have a material, between undo and redo (#501)."""
    var ed = demo()
    var h = String(ed.world.bodies()[1])
    var texts: List[String] = [scene_text_of(ed)]
    for l in ["material_new brick uv", "body_material brick " + h, "duplicate_body " + h + " 5 5 5", "duplicate_body " + h + " 6 5 5"]:
        line(ed, String(l))
        texts.append(scene_text_of(ed))
    var wrong = 0
    for i in range(4):
        line(ed, "undo")
        wrong += 1 if scene_text_of(ed) != texts[3 - i] else 0
    c.ok(wrong == 0, "four undone: each text as it was")
    for i in range(4):
        line(ed, "redo")
        wrong += 1 if scene_text_of(ed) != texts[i + 1] else 0
    c.ok(wrong == 0, "four redone: the copies have the material again (" + String(wrong) + " wrong)")
    line(ed, "undo")
    line(ed, "add_box 0 9 0 1 1 1 1")
    var last = ed.world.bodies()[len(ed.world.bodies()) - 1]
    c.ok(not ed.materials.uses.get(last), "a new body after an undone copy has no material")

    ed = demo()
    var past: List[String] = [scene_text_of(ed)]  # the text after each step that can be undone, and what can be redone
    var future = List[String]()
    var x = 77
    var said = String()
    var redone = 0
    for i in range(3000):
        x = _step(x)
        var did = (x >> 8) % 10
        x = _step(x)
        var hs = ed.world.bodies()
        var of = String(hs[(x >> 8) % len(hs)])
        x = _step(x)
        var name = "m" + String((x >> 8) % 4)
        var says = String("undo")
        if did >= 3 and did < 6:
            says = "redo"
        elif did == 6:
            says = "duplicate_body " + of + " 1 2 3" if len(hs) < 40 else "delete_body " + of
        elif did == 7:
            says = "material_new " + name + " pbr " + of
        elif did == 8:
            says = "body_material " + name + " " + of
        elif did == 9:
            says = "material_delete " + name if i % 3 == 0 else ("delete_body " + of if len(hs) > 4 else "add_box 0 9 0 1 1 1 1")
        if refused(ed, says) != "":
            continue
        var text = scene_text_of(ed)
        if says == "undo":
            future.append(past.pop())
        elif says == "redo":
            past.append(future.pop())
            redone += 1
        else:
            past.append(text)
            future = List[String]()
        if text != past[len(past) - 1]:
            said = "step " + String(i) + ", " + says
            break
    c.ok(said == "" and redone > 300, "3000 random lines, " + String(redone) + " redone: undo and redo give the text back: " + said)


def main() raises:
    var c = Check()
    var ed = demo()
    var b = ed.world.bodies()
    var h1 = String(b[1])
    var h2 = String(b[2])
    var h3 = String(b[3])
    var texts = List[String]()
    texts.append(scene_text_of(ed))
    var lines = List[String]()
    lines.append("material_new brick uv")
    lines.append("material_set brick color 0.8 0.3 0.2")
    lines.append("material_set brick roughness 0.25")
    lines.append("material_set brick metallic 1")
    lines.append("material_set brick layer 7")
    lines.append("body_material brick " + h1 + " " + h2)
    lines.append("material_new gold pbr " + h3)
    lines.append("material_set gold kind triplanar")
    lines.append("body_material none " + h2)
    lines.append("material_delete brick")
    for l in lines:
        line(ed, l)
        texts.append(scene_text_of(ed))
    c.ok(len(ed.order) == len(lines), "10 lines, 10 undo steps (" + String(len(ed.order)) + ")")
    c.ok(ed.materials.of_body(b[3]) >= 0 and ed.materials.of_body(b[1]) < 0, "gold on body 3, body 1 lost brick with its deletion")
    var mid = texts[6]
    c.ok("draw_material.brick.kind = uv" in mid and "draw_material.brick.color = 0.8 0.3 0.2" in mid
         and "draw_material.brick.layer = 7" in mid and "draw_material.brick.bodies = 1 2" in mid,
         "the rows after 6 lines name brick's fields and bodies 1 2")
    var exact = True
    for i in range(len(lines)):
        _ = ed.undo()
        if scene_text_of(ed) != texts[len(lines) - 1 - i]:
            exact = False
    c.ok(exact and len(ed.materials.defs) == 0, "10 undos give back each scene text, the first with no material")
    for i in range(len(lines)):
        _ = ed.redo()
        if scene_text_of(ed) != texts[i + 1]:
            exact = False
    c.ok(exact, "10 redos give back each scene text")

    # refused lines change nothing
    var ed2 = demo()
    line(ed2, "material_new stone")
    var t0 = scene_text_of(ed2)
    var steps0 = len(ed2.order)
    var bad = List[String]()
    bad.append("material_new stone")  # exists
    bad.append("material_new none")
    bad.append("material_new a.b")
    var long_name = String()
    for _ in range(33):
        long_name += "x"
    bad.append("material_new " + long_name)
    bad.append("material_new m2 glass")
    bad.append("material_new m3 pbr 999999")
    bad.append("material_set stone color 1 2 3")
    bad.append("material_set stone color 0.5 0.5")
    bad.append("material_set stone roughness -0.1")
    bad.append("material_set stone metallic nan")
    bad.append("material_set stone layer 256")
    bad.append("material_set stone shine 1")
    bad.append("material_set nothere kind pbr")
    bad.append("material_set stone kind color")  # already color: nothing changes
    bad.append("material_delete nothere")
    bad.append("body_material stone 999999")
    bad.append("body_material nothere " + h1)
    bad.append("body_material none " + h1)  # has none: nothing changes
    bad.append("body_material stone")
    var all_refused = True
    for l in bad:
        var e = refused(ed2, l)
        if e.byte_length() == 0:
            all_refused = False
            print("    ran:", l)
    c.ok(all_refused and scene_text_of(ed2) == t0 and len(ed2.order) == steps0,
         String(len(bad)) + " bad lines refused, scene and history unchanged")
    line(ed2, "play")
    var e_play = refused(ed2, "material_set stone kind pbr")
    line(ed2, "stop")
    c.ok("while playing" in e_play and scene_text_of(ed2) == t0, "refused while playing: " + e_play)

    # delete a body with a material and undo; duplicate copies the material
    var ed3 = demo()
    var b3 = ed3.world.bodies()
    line(ed3, "material_new red color " + String(b3[2]))
    line(ed3, "delete_body " + String(b3[2]))
    c.ok("draw_material.red.bodies" not in scene_text_of(ed3), "the deleted body is not in red's rows")
    _ = ed3.undo()
    c.ok(ed3.materials.of_body(b3[2]) >= 0 and "draw_material.red.bodies = 2" in scene_text_of(ed3), "undo of the delete: body 2 is red again")
    line(ed3, "duplicate_body " + String(b3[2]) + " 5 5 5")
    var copy = ed3.selection[0]
    c.ok(copy != b3[2] and ed3.materials.of_body(copy) >= 0, "the duplicate is red too")
    _ = ed3.undo()
    var t_undone = scene_text_of(ed3)
    _ = ed3.redo()
    c.ok("draw_material.red.bodies = 2\n" in t_undone and ed3.materials.of_body(ed3.world.bodies()[len(ed3.world.bodies()) - 1]) >= 0,
         "undo of the duplicate drops it from the rows, redo brings it back red")

    # save and load
    var saved = scene_text_of(ed)
    var back = reload(saved)
    c.ok(scene_text_of(back) == saved and back.materials == ed.materials, "saved text loads to the same table and saves to the same text")
    # ludens-core's surface materials next to draw materials
    var ed4 = demo()
    ed4.world.set_material_friction(3, 0.2)
    line(ed4, "material_new wood color " + String(ed4.world.bodies()[1]))
    var both = scene_text_of(ed4)
    var back4 = reload(both)
    c.ok("material.0.friction = " in both and "draw_material.wood.kind = color" in both and scene_text_of(back4) == both,
         "a scene with core surface material rows and draw materials loads and saves both unchanged")
    # damaged rows
    var dmg = List[String]()
    dmg.append("draw_material.wood.kind = glass")
    dmg.append("draw_material.wood.color = 2 0 0")
    dmg.append("draw_material.wood.shine = 1")
    dmg.append("draw_material.wood.bodies = 99")
    dmg.append("draw_material.wood.bodies = x")
    dmg.append("draw_material.a b.kind = uv")
    dmg.append("draw_material.wood = 1")
    var named = True
    for d in dmg:
        var t = both + d + "\n"
        try:
            _ = reload(t)
            named = False
            print("    loaded:", d)
        except e:
            if "line " not in String(e):
                named = False
                print("    no line in:", String(e))
    c.ok(named, String(len(dmg)) + " damaged rows refused, each naming its line")

    # the journal in a fresh editor
    var fresh = demo()
    for l in lines:
        line(fresh, l)
    c.ok(scene_hash(fresh) == scene_hash(ed), "the 10 lines in a fresh editor give the same scene hash")

    # limits
    var ed5 = demo()
    var t_lim = perf_counter_ns()
    for i in range(MAX_MATERIALS):
        line(ed5, "material_new m" + String(i))
    var ms_lim = Float64(perf_counter_ns() - t_lim) / 1e6
    var e_lim = refused(ed5, "material_new one_more")
    c.ok(len(ed5.materials.defs) == MAX_MATERIALS and "at most" in e_lim,
         String(MAX_MATERIALS) + " materials in " + String(ms_lim) + " ms, the next refused: " + e_lim)
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    for i in range(10000):
        _ = w.add_box(Vec3(Real(i % 100) * 2.0, 1.0, Real(i // 100) * 2.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    var big = Editor(w^)
    line(big, "material_new crowd")
    var many = String("body_material crowd")
    var hs = big.world.bodies()
    for i in range(300):  # one line holds at most 4096 bytes: 300 handles
        many += " " + String(hs[i])
    var t_big = perf_counter_ns()
    line(big, many)
    var ms_big = Float64(perf_counter_ns() - t_big) / 1e6
    var t_save = perf_counter_ns()
    var big_text = scene_text_of(big)
    var ms_save = Float64(perf_counter_ns() - t_save) / 1e6
    c.ok(len(big.materials.uses) == 300 and "draw_material.crowd.bodies = 0 1 2" in big_text,
         "10000 bodies: one line of 300 handles gives them a material in " + String(ms_big) + " ms; the scene text in " + String(ms_save) + " ms")
    var sel = String("select_many")
    for i in range(300, 600):
        sel += " " + String(hs[i])
    line(big, sel)
    line(big, "material_new crowd2 uv selection")
    var e_empty = String()
    line(big, "deselect")
    e_empty = refused(big, "body_material crowd selection")
    c.ok(len(big.materials.uses) == 600 and "no body" in e_empty, "`selection` names the selected bodies (300 more); an empty selection is refused")
    copies(c)
    print("editor_material:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_material failed")
