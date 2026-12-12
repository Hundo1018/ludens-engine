"""The editor GUI (ludens-engine #10): panels driven by a scripted pointer, natively, with no GPU.

A click in the scene tree selects, a drag of a position field moves a body as one undo step, the toolbar undoes, redoes,
plays and stops, a click in the viewport picks the body under the pointer. The GUI's journal (the command lines it ran)
replayed through the CLI entry on the same scene gives the same world hash. `pixi run -e wasm test-editor`."""
from editor.command import Standard, StandardPanels
from editor.demo_scene import demo
from editor.entry import cli_run_in
from editor.gui import EditorGui, words
from editor.state import Editor
from editor.scene_text import scene_rows_from_text
from editor.scene_file import scene_text_of
from editor.materials import materials_from_text
from editor.reload import world_from_text
from game.draw_item import MAT_COLOR, MAT_PBR, MAT_TRIPLANAR
from embed.scene_io import body_record, import_scene, scene_from_fields
from embed.world import EmbedWorld
from physics.joints6 import JOINT_BROKEN
from geometry.vec import Vec3
from game.camera_view import View
from geometry.vec import Real
from ui.draw import CMD_TEXT
from ui.immediate import KEY_BACKSPACE, KEY_ENTER, KEY_ESCAPE, KEY_NONE
from editor.gui_mode import EditorMode
from game.game_input import GameInput
from std.math import acos

comptime W: Float32 = 1280
comptime H: Float32 = 720
# where the widgets are on a 1280 x 720 canvas (editor/gui.mojo dock_rect, editor/builtin_panels.mojo)
comptime PLAY_X: Float32 = 40
comptime UNDO_X: Float32 = 110
comptime REDO_X: Float32 = 180
comptime BOX_X: Float32 = 250
comptime DELETE_X: Float32 = 390
comptime SAVE_X: Float32 = 460
comptime BAR_Y: Float32 = 22
comptime TREE_X: Float32 = 100
comptime TREE_Y0: Float32 = 87  # the centre of row 0 (74 + 13)
comptime FIELD_X: Float32 = 1142
comptime FIELD_Y: Float32 = 197  # the x field; y is 30 below, z 60
comptime STRIP_Y: Float32 = 606  # the timeline strip's centre (H - 96 - 36 + 18)
comptime PAUSE_X: Float32 = 288
comptime TRACK_X: Float32 = 336  # the timeline track: 240 + 8 + 80 + 8
comptime TRACK_W: Float32 = 516  # 740 - 104 - 120
# the inspector's material section (#16) under a selected body
comptime MAT_ROW_Y: Float32 = 377  # `<` name `>` New
comptime MAT_PREV_X: Float32 = 1002
comptime MAT_NEXT_X: Float32 = 1190
comptime MAT_NEW_X: Float32 = 1242
comptime MAT_KIND_Y: Float32 = 409
comptime MAT_FIELD_X: Float32 = 1150  # the kind button
comptime MAT_RED_X: Float32 = 1072  # colour: red, green, blue side by side on one row
comptime MAT_RED_Y: Float32 = 439
comptime MAT_ROUGH_X: Float32 = 1080  # roughness and metallic on the next row, the layer on the one after
comptime MAT_ROUGH_Y: Float32 = 469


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


def frame(mut gui: EditorGui, mut ed: Editor, x: Float32, y: Float32, down: Bool) raises -> Int:
    """One GUI frame; returns how many draw commands it made."""
    var dl = gui.frame[Standard, StandardPanels](ed, x, y, down, KEY_NONE, W, H)
    return dl.count()


def click(mut gui: EditorGui, mut ed: Editor, x: Float32, y: Float32) raises:
    _ = frame(gui, ed, x, y, False)
    _ = frame(gui, ed, x, y, True)
    _ = frame(gui, ed, x, y, False)


def drag(mut gui: EditorGui, mut ed: Editor, x0: Float32, y0: Float32, dx: Float32, steps: Int, dy: Float32 = 0) raises:
    _ = frame(gui, ed, x0, y0, False)
    _ = frame(gui, ed, x0, y0, True)
    for i in range(1, steps + 1):
        _ = frame(gui, ed, x0 + dx * Float32(i) / Float32(steps), y0 + dy * Float32(i) / Float32(steps), True)
    _ = frame(gui, ed, x0 + dx, y0 + dy, False)


def screen_of(ed: Editor, p: Vec3) -> Tuple[Float32, Float32]:
    var view = View(ed.orbit_camera(Real(W / H)), Real(W / H))
    var s = view.screen(p, Real(W), Real(H))
    return (Float32(s[0]), Float32(s[1]))


def replay(script: List[String]) raises -> Editor:
    """The journal through the CLI entry on a fresh copy of the scene, as `ludens script` runs it."""
    var ed = demo()
    for line in script:
        var w = words(line)
        if w[0] == "undo":
            _ = ed.undo()
        elif w[0] == "redo":
            _ = ed.redo()
        else:
            cli_run_in[Standard](ed, w)
    return ed^


def main() raises:
    var c = Check()
    StandardPanels.check()
    c.ok(len(StandardPanels.names()) == 8, "eight built-in panels, no name twice")

    var ed = demo()
    var gui = EditorGui()
    var hs = ed.world.bodies()
    var h0 = ed.world.hash()
    var n = frame(gui, ed, 600, 300, False)
    c.ok(n > 20, "a frame draws the panels (" + String(n) + " draw commands)")
    var texts = 0
    for cmd in gui.ui.list.cmds:
        if cmd.kind == CMD_TEXT and cmd.text == "Inspector":
            texts += 1
    c.ok(texts == 1, "the inspector's title is drawn")

    # ---- scene tree: a click on row 2 selects the body with handle hs[2]
    click(gui, ed, TREE_X, TREE_Y0 + 26 * 2)
    c.ok(len(ed.selection) == 1 and ed.selection[0] == hs[2], "a click on tree row 2 selects body #2")
    c.ok(len(gui.journal) == 1 and gui.journal[0] == "select " + String(hs[2]), "the journal has the select line: " + (gui.journal[0] if len(gui.journal) > 0 else String("none")))

    # ---- inspector: drag the x field 50 px right = +1.0 m, one undo step
    var x0 = Float64(ed.world.state(hs[2]).pos[0])
    var steps_before = len(ed.order)
    drag(gui, ed, FIELD_X, FIELD_Y, 50, 10)
    var x1 = Float64(ed.world.state(hs[2]).pos[0])
    c.ok(abs(x1 - (x0 + 1.0)) < 2e-3, "a 50 px drag moves the body by 1.0 m in x (" + String(x0) + " -> " + String(x1) + ")")
    c.ok(len(ed.order) == steps_before + 1, "the ten frames of the drag are one undo step (" + String(len(ed.order) - steps_before) + ")")
    c.ok(len(gui.journal) == 2 and gui.journal[1].startswith("move_body " + String(hs[2]) + " "), "the drag leaves one move_body line: " + gui.journal[len(gui.journal) - 1])
    var h_moved = ed.world.hash()
    c.ok(h_moved != h0, "the move changed the world hash")

    # ---- toolbar: undo, redo
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.world.hash() == h0, "Undo puts the world hash back to before the drag")
    click(gui, ed, REDO_X, BAR_Y)
    c.ok(ed.world.hash() == h_moved, "Redo gives the hash after the drag again")

    # ---- viewport: a click on the higher sphere picks it
    var target = hs[len(hs) - 1]
    var view = View(ed.orbit_camera(Real(W / H)), Real(W / H))
    var sp = view.screen(ed.world.state(target).pos, Real(W), Real(H))
    click(gui, ed, Float32(sp[0]), Float32(sp[1]))
    c.ok(len(ed.selection) == 1 and ed.selection[0] == target, "a click on the sphere in the viewport selects it (pixel " + String(Int(sp[0])) + ", " + String(Int(sp[1])) + ")")
    # a click where the ray meets nothing clears the selection
    var empty_x = Float32(-1)
    var empty_y = Float32(-1)
    for yy in range(60, 200, 10):
        for xx in range(260, 960, 40):
            var ray = view.unproject(Real(xx), Real(yy), Real(W), Real(H))
            if empty_x < 0 and ed.world.raycast(ray.origin, ray.dir, 1000.0).body < 0:
                empty_x = Float32(xx)
                empty_y = Float32(yy)
    c.ok(empty_x >= 0, "the viewport has a pixel over empty space")
    click(gui, ed, empty_x, empty_y)
    c.ok(len(ed.selection) == 0, "a click on empty space clears the selection")

    # ---- play in editor: Play, 300 frames, Stop: the world is exactly as before
    var h_before_play = ed.world.hash()
    click(gui, ed, PLAY_X, BAR_Y)
    c.ok(ed.playing, "Play starts the world")
    for _ in range(300):
        _ = frame(gui, ed, 600, 300, False)
    c.ok(ed.world.hash() != h_before_play, "the world moved while playing")
    ed.request("move_body " + String(hs[2]) + " 0 5 0")
    var refused = gui.refused
    _ = frame(gui, ed, 600, 300, False)
    c.ok(gui.refused == refused + 1 and len(ed.messages) > 0 and ed.messages[len(ed.messages) - 1].find("stop first") >= 0, "an edit while playing is refused and logged")
    click(gui, ed, PLAY_X, BAR_Y)
    c.ok(not ed.playing and ed.world.hash() == h_before_play, "Stop: the world hash is the one before Play")

    # ---- the journal is a script: the CLI entry replays it to the same world
    var script = String()
    for l in gui.journal:
        script += l + " | "
    print("  journal:", script)
    c.ok(len(gui.journal) == 9, "nine journal lines (select, move, undo, redo, select, deselect, play, tick, stop; none for the refused edit): " + String(len(gui.journal)))
    var cli = replay(gui.journal)
    c.ok(cli.world.hash() == ed.world.hash(), "GUI session == the same lines through the CLI entry (hash " + String(ed.world.hash()) + ")")
    # the GUI keeps the world a drag left, the CLI too: the move survives the play/stop round trip
    c.ok(abs(Float64(cli.world.state(hs[2]).pos[0]) - x1) < 1e-9, "the replayed body is where the drag left it")

    handles(c)
    joints_and_save(c)
    timeline(c)
    typing(c)
    scaling(c)
    materials(c)
    print("editor_gui:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_gui failed")


def handles(mut c: Check) raises:
    """The viewport's handles: drag the x arrow, then the ring; one undo step each; the journal replays to the same hash."""
    var ed = demo()
    var gui = EditorGui()
    var hs = ed.world.bodies()
    var body = hs[1]
    click(gui, ed, TREE_X, TREE_Y0 + 26 * 1)
    var p0 = ed.world.state(body).pos
    var length = Real(22.0 * 0.15)
    var tip = screen_of(ed, p0 + Vec3(length, 0.0, 0.0, 0.0))
    var far = screen_of(ed, p0 + Vec3(length * 2, 0.0, 0.0, 0.0))
    var steps_before = len(ed.order)
    # drag the x arrow's tip to where the point one more arrow length along x shows: +length metres in x
    drag(gui, ed, tip[0], tip[1], far[0] - tip[0], 8, far[1] - tip[1])
    var p1 = ed.world.state(body).pos
    c.ok(abs(Float64(p1[0] - p0[0]) - Float64(length)) < 0.01 and abs(Float64(p1[1] - p0[1])) < 1e-6 and abs(Float64(p1[2] - p0[2])) < 1e-6,
         "dragging the x arrow along itself moves the body " + String(Float64(p1[0] - p0[0])) + " m in x only (want " + String(Float64(length)) + ")")
    c.ok(len(ed.order) == steps_before + 1, "the arrow drag is one undo step")
    c.ok(len(ed.selection) == 1 and ed.selection[0] == body, "the release that ends a handle drag does not pick")
    # the ring: 40 px right turns the body 0.4 rad about y
    var q0 = ed.world.state(body).rot
    var cs1 = screen_of(ed, p1)
    drag(gui, ed, cs1[0] + 46, cs1[1], 40, 8)
    var q1 = ed.world.state(body).rot
    var dot = Float64(q0.x * q1.x + q0.y * q1.y + q0.z * q1.z + q0.w * q1.w)
    var turned = 2.0 * acos(min(1.0, abs(dot)))
    c.ok(abs(turned - 0.4) < 1e-3, "a 40 px ring drag turns the body 0.4 rad (" + String(turned) + ")")
    c.ok(len(ed.order) == steps_before + 2, "the ring drag is one more undo step")
    c.ok(len(gui.journal) == 3 and gui.journal[2].startswith("rotate_body "), "select, move, rotate: three journal lines")
    var cli = replay(gui.journal)
    c.ok(cli.world.hash() == ed.world.hash(), "the handle session replayed through the CLI entry: same hash")
    click(gui, ed, UNDO_X, BAR_Y)
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.world.hash() == demo().world.hash(), "two Undo clicks: back to the scene as it opened")


def joints_and_save(mut c: Check) raises:
    """Delete a body held by a hinge: the joint goes with it, one Undo brings both back; Box adds and selects; Save."""
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(20.0, 1.0, 20.0, 0.0), 0.0, True)
    var a = w.add_box(Vec3(0.0, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 0.0, True)
    var b = w.add_box(Vec3(1.5, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = w.add_hinge_joint(a, b, Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0))
    var ed = Editor(w^)
    var gui = EditorGui()
    var h0 = ed.world.hash()
    click(gui, ed, TREE_X, TREE_Y0 + 26 * 2)
    click(gui, ed, DELETE_X, BAR_Y)
    c.ok(not ed.world.is_alive(b) and len(ed.selection) == 0, "Delete removes the selected body and clears the selection")
    var j = ed.world.joint_record(0)
    c.ok(j.kind == JOINT_BROKEN, "the hinge that held it is gone too (kind " + String(j.kind) + ")")
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.world.is_alive(b) and ed.world.hash() == h0, "one Undo: the body (same handle) and its hinge are back, hash as before")
    click(gui, ed, REDO_X, BAR_Y)
    c.ok(not ed.world.is_alive(b), "Redo deletes it again")
    var n = len(ed.world.bodies())
    click(gui, ed, BOX_X, BAR_Y)
    c.ok(len(ed.world.bodies()) == n + 1 and len(ed.selection) == 1 and ed.world.is_alive(ed.selection[0]), "Box adds a box and selects it")
    var w2 = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    _ = w2.add_box(Vec3(0.0, -1.0, 0.0, 0.0), Vec3(20.0, 1.0, 20.0, 0.0), 0.0, True)
    var a2 = w2.add_box(Vec3(0.0, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 0.0, True)
    var b2 = w2.add_box(Vec3(1.5, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = w2.add_hinge_joint(a2, b2, Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0))
    var cli = Editor(w2^)
    for line in gui.journal:
        var wd = words(line)
        if wd[0] == "undo":
            _ = cli.undo()
        elif wd[0] == "redo":
            _ = cli.redo()
        else:
            cli_run_in[Standard](cli, wd)
    c.ok(cli.world.hash() == ed.world.hash(), "delete, undo, redo, add through the CLI entry: same hash (" + String(len(gui.journal)) + " lines)")
    # Save: the scene text, which loads back to the same bodies
    click(gui, ed, SAVE_X, BAR_Y)
    var text = gui.export
    c.ok(text.byte_length() > 100 and len(gui.journal) == 5, "Save makes the scene text (" + String(text.byte_length()) + " bytes) and adds no journal line")
    var doc = scene_from_fields(scene_rows_from_text(text))
    var back = EmbedWorld(doc.dt, doc.gravity)
    import_scene(back, doc)
    c.ok(len(back.bodies()) == len(ed.world.bodies()), "the saved text loads back with the same " + String(len(back.bodies())) + " bodies")


def frame_keys(mut gui: EditorGui, mut ed: Editor, x: Float32, y: Float32, down: Bool, key: Int, typed: List[Int]) raises:
    _ = gui.frame[Standard, StandardPanels](ed, x, y, down, key, W, H, typed)


def track_x(k: Int, n: Int) -> Float32:
    return TRACK_X + TRACK_W * Float32(k) / Float32(n)


def timeline(mut c: Check) raises:
    """Play 100 frames keeping each frame's hash; Pause; a drag along the timeline and `seek` lines put the world at
    frame k bit for bit (17.39); Resume runs on from there; the journal replays; Stop restores the world."""
    var ed = demo()
    var gui = EditorGui()
    var h_before = ed.world.hash()
    var seen = List[UInt64]()
    for _ in range(201):
        seen.append(0)
    seen[0] = h_before
    ed.request("play")
    while ed.play_frame < 100:
        _ = frame(gui, ed, 600, 300, False)
        seen[ed.play_frame] = ed.world.hash()
    c.ok(ed.play_len == 100 and seen[100] != h_before, "100 play frames, each hash kept")
    # the Pause button takes effect on its release, so the frames of the click run on: the track holds n >= 100
    click(gui, ed, PAUSE_X, STRIP_Y)
    var at = ed.play_frame
    for _ in range(5):
        _ = frame(gui, ed, 600, 300, False)
    c.ok(ed.gui.flag("paused") and ed.play_frame == at, "Pause stops the frames (" + String(at) + ")")
    # drag the track from frame 80 to frame 37: one seek line, the world as play left it at frame 37
    var n = ed.play_len
    var lines = len(gui.journal)
    drag(gui, ed, track_x(80, n), STRIP_Y, track_x(37, n) - track_x(80, n), 6)
    c.ok(ed.play_frame == 37 and ed.world.hash() == seen[37], "a timeline drag to frame 37: hash equals frame 37 of the run (" + String(ed.play_frame) + ")")
    c.ok(len(gui.journal) == lines + 1 and gui.journal[len(gui.journal) - 1] == "seek 37", "the drag is one journal line: " + gui.journal[len(gui.journal) - 1])
    var exact = True
    var ks: List[Int] = [0, 1, 29, 30, 31, 59, 60, 61, 99, 100, 3]
    for k in ks:
        ed.request("seek " + String(k))
        _ = frame(gui, ed, 600, 300, False)
        if ed.world.hash() != seen[k] or ed.play_frame != k:
            exact = False
            print("    seek", k, "hash", ed.world.hash(), "want", seen[k])
    c.ok(exact, "seek to 0, 1, 29, 30, 31, 59, 60, 61, 99, 100 and back to 3: each hash equals that frame of the run")
    var refused = gui.refused
    ed.request("seek " + String(n + 1))
    _ = frame(gui, ed, 600, 300, False)
    c.ok(gui.refused == refused + 1 and ed.play_frame == 3, "seek past the furthest frame is refused")
    click(gui, ed, PAUSE_X, STRIP_Y)
    while ed.play_frame < 13:
        _ = frame(gui, ed, 600, 300, False)
    c.ok(not ed.gui.flag("paused") and ed.world.hash() == seen[13], "Resume from frame 3: frame 13 equals frame 13 of the first run")
    var cli = replay(gui.journal)
    c.ok(cli.world.hash() == ed.world.hash(), "the timeline session through the CLI entry: same hash (" + String(len(gui.journal)) + " lines)")
    click(gui, ed, PLAY_X, BAR_Y)
    c.ok(not ed.playing and ed.world.hash() == h_before, "Stop after seeking: the world as before Play")


def typing(mut c: Check) raises:
    """A clicked inspector field takes a typed number: Enter commits one move_body (one undo step), Escape cancels,
    Backspace removes; through EditorMode the digit keys of its action map are the typed text."""
    var ed = demo()
    var gui = EditorGui()
    var hs = ed.world.bodies()
    click(gui, ed, TREE_X, TREE_Y0 + 26 * 2)
    var p0 = ed.world.state(hs[2]).pos
    var lines0 = len(gui.journal)
    click(gui, ed, FIELD_X, FIELD_Y)
    c.ok(ed.gui.text("edit") == "insp.x", "a click on the x field starts typing into it")
    c.ok(len(gui.journal) == lines0 and ed.world.state(hs[2]).pos[0] == p0[0], "the click itself moves nothing (no journal line)")
    var none = List[Int]()
    var t25: List[Int] = [50, 46, 53]  # "2.5"
    frame_keys(gui, ed, FIELD_X, FIELD_Y, False, KEY_NONE, t25)
    var steps = len(ed.order)
    frame_keys(gui, ed, FIELD_X, FIELD_Y, False, KEY_ENTER, none)
    var p1 = ed.world.state(hs[2]).pos
    c.ok(Float64(p1[0]) == 2.5 and p1[1] == p0[1] and p1[2] == p0[2], "typing 2.5 and Enter puts x at 2.5 (" + String(Float64(p1[0])) + ")")
    c.ok(len(ed.order) == steps + 1 and gui.journal[len(gui.journal) - 1].startswith("move_body "), "one undo step, one move_body line")
    c.ok(ed.gui.text("edit") == "", "Enter ends the typing")
    click(gui, ed, FIELD_X, FIELD_Y + 30)
    var t9: List[Int] = [57]
    frame_keys(gui, ed, FIELD_X, FIELD_Y, False, KEY_NONE, t9)
    frame_keys(gui, ed, FIELD_X, FIELD_Y, False, KEY_ESCAPE, none)
    c.ok(ed.world.state(hs[2]).pos[1] == p0[1] and ed.gui.text("edit") == "", "Escape cancels a typed y")
    click(gui, ed, FIELD_X, FIELD_Y + 60)
    var t12: List[Int] = [49, 50]
    frame_keys(gui, ed, FIELD_X, FIELD_Y, False, KEY_NONE, t12)
    frame_keys(gui, ed, FIELD_X, FIELD_Y, False, KEY_BACKSPACE, none)
    # a press elsewhere (the empty log area) commits what was typed: "1"
    click(gui, ed, 600, 680)
    c.ok(Float64(ed.world.state(hs[2]).pos[2]) == 1.0, "Backspace removes the 2 of 12; a press elsewhere commits z = 1 (" + String(Float64(ed.world.state(hs[2]).pos[2])) + ")")
    var cli = replay(gui.journal)
    c.ok(cli.world.hash() == ed.world.hash(), "the typed session through the CLI entry: same hash")
    # the same through EditorMode: Digit keys are actions of its map, and while a field is typed into Z does not undo
    var m = EditorMode(demo())
    var steps_m = len(m.ed.order)
    var seq: List[String] = ["", "", "", "type_minus", "type_4", "undo", "type_enter", ""]
    var downs: List[Bool] = [False, True, False, False, False, False, False, False]
    m.ed.request("select " + String(hs[2]))
    for i in range(len(seq)):
        var g = GameInput()
        g.pointer.x = Float64(FIELD_X)
        g.pointer.y = Float64(FIELD_Y)
        g.pointer.width = Float64(W)
        g.pointer.height = Float64(H)
        g.pointer.down = downs[i]
        if seq[i] != "":
            g.set_button(seq[i], True, True)
        m.step_input(g, 1.0 / 60.0)
    c.ok(Float64(m.ed.world.state(hs[2]).pos[0]) == -4.0 and len(m.ed.order) == steps_m + 1,
         "EditorMode: Minus, Digit4, Enter put x at -4; the Z pressed while typing did not undo (" + String(Float64(m.ed.world.state(hs[2]).pos[0])) + ")")


def scaling(mut c: Check) raises:
    """The scale handles: drag a box's x square out to twice its distance from the centre and its half extent x doubles,
    one undo step; a sphere's square scales the radius; a body a joint holds is refused; the journal replays."""
    var ed = demo()
    var gui = EditorGui()
    var hs = ed.world.bodies()
    var box = hs[1]
    click(gui, ed, TREE_X, TREE_Y0 + 26 * 1)
    var st = ed.world.state(box)
    var half0 = body_record(ed.world, box).size
    var length = Real(22.0 * 0.15 * 0.6)
    var e = st.rot.rotate(Vec3(1.0, 0.0, 0.0, 0.0))
    var at = screen_of(ed, st.pos + e * length)
    var to = screen_of(ed, st.pos + e * (length * 2))
    var h0 = ed.world.hash()
    var steps = len(ed.order)
    drag(gui, ed, at[0], at[1], to[0] - at[0], 8, to[1] - at[1])
    var half1 = body_record(ed.world, box).size
    c.ok(abs(Float64(half1[0]) - 2.0 * Float64(half0[0])) < 0.01 and half1[1] == half0[1] and half1[2] == half0[2],
         "dragging the x square to twice its distance doubles half x (" + String(Float64(half0[0])) + " -> " + String(Float64(half1[0])) + ")")
    c.ok(len(ed.order) == steps + 1 and ed.world.is_alive(box) and len(ed.selection) == 1 and ed.selection[0] == box,
         "one undo step; the same handle, still selected")
    c.ok(gui.journal[len(gui.journal) - 1].startswith("resize_body " + String(box) + " "), "one resize_body line: " + gui.journal[len(gui.journal) - 1])
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.world.hash() == h0, "Undo: the box's size and the hash as before")
    click(gui, ed, REDO_X, BAR_Y)
    var sphere = hs[len(hs) - 1]
    ed.request("select " + String(sphere))
    _ = frame(gui, ed, 600, 300, False)
    var sst = ed.world.state(sphere)
    var se = sst.rot.rotate(Vec3(1.0, 0.0, 0.0, 0.0))
    var r0 = body_record(ed.world, sphere).size[0]
    var sat = screen_of(ed, sst.pos + se * length)
    var sto = screen_of(ed, sst.pos + se * (length * 0.5))
    drag(gui, ed, sat[0], sat[1], sto[0] - sat[0], 8, sto[1] - sat[1])
    var r1 = body_record(ed.world, sphere).size[0]
    c.ok(abs(Float64(r1) - 0.5 * Float64(r0)) < 0.01, "the sphere's square dragged halfway in halves the radius (" + String(Float64(r0)) + " -> " + String(Float64(r1)) + ")")
    var cli = replay(gui.journal)
    c.ok(cli.world.hash() == ed.world.hash(), "the scaling session through the CLI entry: same hash")
    # a hinged body cannot be resized: refused, logged, nothing changes
    var w = EmbedWorld(1.0 / 60.0, Vec3(0.0, -9.81, 0.0, 0.0))
    var a = w.add_box(Vec3(0.0, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 0.0, True)
    var b = w.add_box(Vec3(1.5, 3.0, 0.0, 0.0), Vec3(0.5, 0.5, 0.5, 0.0), 1.0, False)
    _ = w.add_hinge_joint(a, b, Vec3(0.75, 0.0, 0.0, 0.0), Vec3(-0.75, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0))
    var ej = Editor(w^)
    var gj = EditorGui()
    var hj = ej.world.hash()
    ej.request("resize_body " + String(b) + " 1 1 1")
    _ = frame(gj, ej, 600, 300, False)
    c.ok(gj.refused == 1 and ej.world.hash() == hj and ej.messages[len(ej.messages) - 1].find("joint") >= 0,
         "resize_body on a hinged body is refused: " + ej.messages[len(ej.messages) - 1])


def materials(mut c: Check) raises:
    """Materials (#16): New in the inspector makes a pbr material for the selected body, the kind button steps it, a drag
    of the red field is one undo step, `<` / `>` step through the materials; the bodies are drawn with them; the journal
    through the CLI entry gives the same material rows; the rows survive a save and a load; bad lines are refused and
    change nothing."""
    var ed = demo()
    var gui = EditorGui()
    var hs = ed.world.bodies()
    var body = hs[2]
    click(gui, ed, TREE_X, TREE_Y0 + 26 * 2)
    click(gui, ed, MAT_NEW_X, MAT_ROW_Y)
    c.ok(len(ed.materials.defs) == 1 and ed.materials.defs[0].name == "mat1" and ed.materials.of_body(body) == 0
         and ed.materials.defs[0].kind == MAT_PBR, "New: material mat1 (pbr), and the selected body uses it")
    c.ok(gui.journal[len(gui.journal) - 2] == "material_new mat1 pbr" and gui.journal[len(gui.journal) - 1] == "body_material " + String(body) + " mat1",
         "New leaves two lines: " + gui.journal[len(gui.journal) - 2] + " | " + gui.journal[len(gui.journal) - 1])
    var mode = EditorMode(demo())
    mode.ed = replay(gui.journal)
    var items = mode.scene()
    var drawn = 0
    for it in items:
        if it.material == MAT_PBR and abs(it.roughness - 0.5) < 1e-6:
            drawn += 1
    c.ok(drawn == 1, "the body is drawn with the pbr material (" + String(drawn) + " item)")
    click(gui, ed, MAT_FIELD_X, MAT_KIND_Y)
    c.ok(ed.materials.defs[0].kind == MAT_COLOR, "the kind button steps pbr -> color")
    click(gui, ed, MAT_FIELD_X, MAT_KIND_Y)
    click(gui, ed, MAT_FIELD_X, MAT_KIND_Y)
    c.ok(ed.materials.defs[0].kind == MAT_TRIPLANAR, "two more clicks: color -> uv -> triplanar")
    var steps = len(ed.order)
    drag(gui, ed, MAT_RED_X, MAT_RED_Y, -10, 5)  # 10 px left = -0.2
    var r = ed.materials.defs[0].r
    c.ok(abs(r - 0.6) < 1e-9, "a 10 px drag left takes red from 0.8 to 0.6 (" + String(r) + ")")
    c.ok(len(ed.order) == steps + 1, "the drag is one undo step (" + String(len(ed.order) - steps) + ")")
    drag(gui, ed, MAT_ROUGH_X, MAT_ROUGH_Y, 100, 5)  # roughness: +2.0, kept at 1
    c.ok(ed.materials.defs[0].roughness == 1.0, "a roughness drag past 1 stops at 1 (" + String(ed.materials.defs[0].roughness) + ")")
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.materials.defs[0].roughness == 0.5 and abs(ed.materials.defs[0].r - 0.6) < 1e-9, "Undo takes the roughness drag back, not the red one")
    click(gui, ed, REDO_X, BAR_Y)
    c.ok(ed.materials.defs[0].roughness == 1.0, "Redo puts it back")
    click(gui, ed, MAT_PREV_X, MAT_ROW_Y)
    c.ok(ed.materials.of_body(body) < 0, "`<` from mat1 is none")
    click(gui, ed, MAT_NEXT_X, MAT_ROW_Y)
    c.ok(ed.materials.of_body(body) == 0, "`>` from none is mat1")
    var cli = replay(gui.journal)
    var mine = ed.materials.text(ed.world.bodies())
    c.ok(cli.materials.text(cli.world.bodies()) == mine and mine.byte_length() > 0, "the journal through the CLI entry gives the same material rows:\n" + mine)

    # save and load: the material rows and which body uses them come back
    var text = scene_text_of(ed)
    var w = world_from_text(text)
    var loaded = materials_from_text(text, w.bodies())
    c.ok(loaded.text(w.bodies()) == mine, "the saved scene loads with the same material rows")
    c.ok(loaded.of_body(w.bodies()[2]) == 0, "body #2 of the loaded scene uses mat1")

    # refused lines change nothing
    var before = ed.materials.copy()
    var n_order = len(ed.order)
    var bad = List[String]()
    bad.append("material_new mat1")
    bad.append("material_new a.b")
    bad.append("material_new m2 shiny")
    bad.append("material_set mat1 color 1 0 2")
    bad.append("material_set mat1 roughness x")
    bad.append("material_set mat1 layer 300")
    bad.append("material_set mat1 gloss 1")
    bad.append("material_set nope roughness 1")
    bad.append("body_material " + String(body) + " nope")
    bad.append("body_material 999999 mat1")
    var refused = gui.refused
    for l in bad:
        ed.request(l)
    _ = frame(gui, ed, 600, 300, False)
    c.ok(gui.refused == refused + len(bad) and ed.materials == before and len(ed.order) == n_order,
         String(len(bad)) + " bad material lines refused, nothing changed: " + ed.messages[len(ed.messages) - 1])
    # delete: the body goes back to no material, and Undo brings both back
    ed.request("material_delete mat1")
    _ = frame(gui, ed, 600, 300, False)
    c.ok(len(ed.materials.defs) == 0 and ed.materials.of_body(body) < 0, "material_delete removes it and its use")
    click(gui, ed, UNDO_X, BAR_Y)
    c.ok(ed.materials == before, "Undo brings the material and its body back")
    # ?scene=materials-100: 100 boxes, a material each, drawn with it; an unknown scene is refused
    var grid = EditorMode(demo())
    _ = grid.reset(0, "materials-100")
    var gi = grid.scene()
    var kinds = List[Int](length=5, fill=0)
    for it in gi:
        kinds[it.material] += 1
    c.ok(len(grid.ed.materials.defs) == 100 and len(gi) == 101 and kinds[0] == 26 and kinds[1] == 25 and kinds[2] == 25 and kinds[4] == 25,
         "materials-100: 100 materials, 101 items (floor + 100), 25 each of color, uv, triplanar, pbr (" + String(kinds[0] - 1) + " " + String(kinds[1]) + " " + String(kinds[2]) + " " + String(kinds[4]) + ")")
    var refused_scene = False
    try:
        _ = grid.reset(0, "materials-101")
    except:
        refused_scene = True
    c.ok(refused_scene, "materials-101 is refused (1..100)")
