"""The handles in the scene (editor/gizmo.mojo): the whole editor module natively, driven by fingers, no GPU.

Checked: an arrow, the ground square, a ring and a cube each do what the finger did, from cameras all round; a drag is one
line and one undo step, one that ends where it began none, and the journal replays to the same bits; the camera stays while
a handle is dragged and moves under a second finger; a tap on a handle still picks; undo during a drag, turning the phone,
playing, the brush, a body behind the camera and a refused size let go or show nothing; the bar of the three kinds lies clear
of every other bar in 7 windows; the cost."""
from editor.command import Standard
from editor.editor_mode import EditorMode, Tool
from editor.gizmo import GizmoKind, axis_vector
from editor.journal import Journal
from embed.scene_io import SceneBody, body_record
from game.action_map import InputFrame
from game.camera_view import View
from game.controls import Controls
from game.game_input import PointerState
from game.touch import TouchQueue
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3, dot, normalize
from std.math import pi, sqrt
from std.time import perf_counter_ns
from ui.geom import Rect
from ui.gesture import TouchPhase

comptime FRAME_MS = 1000.0 / 60.0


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


struct Run(Movable):
    var mode: EditorMode
    var queue: TouchQueue
    var ctl: Controls
    var w: Float64
    var h: Float64

    def __init__(out self) raises:
        self.mode = EditorMode.create()
        self.ctl = Controls.for_game(self.mode.actions_text())
        self.queue = TouchQueue()
        self.w = 844
        self.h = 390

    def frame(mut self) raises:
        var ptr = PointerState()
        ptr.width = self.w
        ptr.height = self.h
        var input = self.ctl.poll_input(InputFrame(), ptr)
        input.touches = self.queue.frame(FRAME_MS)
        input.touch_ms = self.queue.now_ms()
        self.mode.step_input(input, FRAME_MS / 1000.0)
        self.ctl.apply(input)

    def frames(mut self, n: Int) raises:
        for _ in range(n):
            self.frame()

    def finger(mut self, phase: TouchPhase, x: Float32, y: Float32, id: Int = 1) raises:
        self.queue.record(id, phase, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 2)
        self.frame()

    def glide(mut self, x0: Float32, y0: Float32, x1: Float32, y1: Float32, steps: Int = 12) raises:
        for i in range(1, steps + 1):
            var f = Float32(i) / Float32(steps)
            self.finger(TouchPhase.move, x0 + (x1 - x0) * f, y0 + (y1 - y0) * f)

    def line(mut self, text: String) raises:
        self.mode.ed.request(text)
        self.frame()

    def handle(self, word: String) -> Optional[Tuple[Float32, Float32]]:
        for p in self.mode.gizmo.parts:
            if p.grip.word() == word:
                return p.middle()
        return None

    def screen(self, p: Vec3) -> Tuple[Float32, Float32]:
        var s = self.mode.view().screen(p, Real(self.w), Real(self.h))
        return (Float32(s[0]), Float32(s[1]))

    def lines(self) -> Int:
        return len(self.mode.journal.lines)

    def last(self) -> String:
        var n = len(self.mode.journal.lines)
        return self.mode.journal.lines[n - 1] if n > 0 else String()


def pull(mut r: Run, word: String, by: Vec3) raises -> Bool:
    """The finger takes a handle and goes to where the point under it is after moving `by` in the world."""
    guard case .some(p) = r.handle(word) else:
        return False
    var axis = 0 if word.endswith("x") else (1 if word.endswith("y") else 2)
    var at = r.mode.gizmo.at + axis_vector(axis) * (r.mode.gizmo.way[axis] * r.mode.gizmo.reach)
    if word == "move_ground":
        at = r.mode.gizmo.at + Vec3(0.6 * r.mode.gizmo.corner[0], 0.0, 0.6 * r.mode.gizmo.corner[1], 0.0) * r.mode.gizmo.reach
    var q = r.screen(at + by)
    # the finger has gone 12 px before the editor calls it a drag: what it does is counted from there
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], q[0], q[1])
    r.finger(TouchPhase.up, q[0], q[1])
    r.frames(20)
    return True


def select_box(mut r: Run) raises -> Int64:
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    for h in hs:
        var b = body_record(r.mode.ed.world, h)
        if b.kind == .box and not b.is_static:
            r.line("select " + String(h))
            r.frames(2)
            return h
    raise Error("no box")


def near(a: Real, b: Real, tol: Real) -> Bool:
    return abs(a - b) <= tol


def moving(mut c: Check) raises:
    print("move")
    var r = Run()
    r.frames(2)
    c.ok(len(r.mode.gizmo.parts) == 0 and r.mode.layout.handles.w == 0, "nothing selected: no handles and no bar")
    var h = select_box(r)
    c.ok(len(r.mode.gizmo.parts) == 4 and r.mode.layout.handles.w > 0, "a box selected: three arrows and the ground square, got " + String(len(r.mode.gizmo.parts)))
    var before = body_record(r.mode.ed.world, h).pos
    var hash = r.mode.ed.world.hash()
    var eye = r.mode.view().eye
    var n = r.lines()
    var steps = len(r.mode.ed.order)
    _ = pull(r, "move_x", Vec3(1.0, 0.0, 0.0, 0.0))
    var d = body_record(r.mode.ed.world, h).pos - before
    c.ok(d[0] > 0.5 and d[0] <= 1.01 and d[1] == 0 and d[2] == 0, "the x arrow, 1 m: only x, by " + String(d[0]))
    c.ok(r.lines() == n + 1 and len(r.mode.ed.order) == steps + 1, "one line and one undo step: " + r.last())
    var e2 = r.mode.view().eye - eye
    c.ok(dot(e2, e2) == 0, "the camera did not move")
    r.line("undo")
    c.ok(r.mode.ed.world.hash() == hash, "one undo brings the same bits back")
    # out and back
    n = r.lines()
    steps = len(r.mode.ed.order)
    var p = r.handle("move_y").or_else((Float32(0), Float32(0)))
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0], p[1] - 70)
    var mid = body_record(r.mode.ed.world, h).pos[1] - before[1]
    c.ok(mid > 0.2 and r.mode.gizmo.said.startswith("y +"), "up by " + String(mid) + ", said at the finger: " + r.mode.gizmo.said)
    var began = r.mode.gizmo.from_y
    r.glide(p[0], p[1] - 70, p[0], began)
    r.finger(TouchPhase.up, p[0], began)
    r.frames(20)
    c.ok(r.mode.ed.world.hash() == hash and r.lines() == n and len(r.mode.ed.order) == steps, "back where the drag began: the same bits, no line, no step")
    # the ground
    _ = pull(r, "move_ground", Vec3(-1.0, 0.0, 1.0, 0.0))
    d = body_record(r.mode.ed.world, h).pos - before
    c.ok(d[0] < -0.4 and d[2] > 0.4 and d[1] == 0, "the ground square: x " + String(d[0]) + ", z " + String(d[2]) + ", y stays")


def all_round(mut c: Check) raises:
    """Cameras all round: a pull along an arrow ends within a step of where the finger is."""
    print("cameras all round")
    var r = Run()
    var h = select_box(r)
    var tried = 0
    var bad = 0
    var worst = Real(0)
    var hidden = 0
    for yaw in range(12):
        for pitch in range(5):
            for a in range(3):
                r.mode.cam_yaw = Float64(Real(yaw) * Real(pi / 6) + 0.1)
                r.mode.cam_pitch = Float64(Real(pitch) * 0.3 + 0.05)
                r.frames(2)
                var word = "move_" + String("x" if a == 0 else ("y" if a == 1 else "z"))
                guard case .some(p) = r.handle(word) else:
                    hidden += 1
                    continue
                if not r.mode.layout.scene.contains(p[0], p[1]):
                    continue
                var before = body_record(r.mode.ed.world, h).pos
                # what the finger is over along the arrow, when the drag begins and at the end
                var axis = axis_vector(a) * r.mode.gizmo.way[a]
                var tip = r.mode.gizmo.at + axis * r.mode.gizmo.reach
                var q = r.screen(tip - axis * (r.mode.gizmo.reach * 1.5))
                if not r.mode.layout.scene.contains(q[0], q[1]):
                    continue
                r.finger(TouchPhase.down, p[0], p[1])
                r.glide(p[0], p[1], q[0], q[1], 24)
                var g = Vec3(0.0, 0.0, 0.0, 0.0) + r.mode.gizmo.from_at
                var start = r.mode.gizmo.from_along
                r.finger(TouchPhase.up, q[0], q[1])
                r.frames(20)
                if start == 0:
                    continue
                var want = dot(tip - axis * (r.mode.gizmo.from_reach * 1.5) - g, axis_vector(a)) - start
                var got = body_record(r.mode.ed.world, h).pos[a] - before[a]
                tried += 1
                worst = max(worst, abs(got - want))
                if abs(got - want) > 0.06:
                    bad += 1
                r.line("undo")
    c.ok(tried > 80 and bad == 0, String(tried) + " pulls, " + String(bad) + " more than half a step off, worst " + String(worst) + " m; hidden end-on: " + String(hidden))


def turning(mut c: Check) raises:
    print("turn")
    var r = Run()
    var h = select_box(r)
    r.mode.page_line("press handle_turn")
    r.frames(2)
    c.ok(r.mode.gizmo.kind == GizmoKind.turn and len(r.mode.gizmo.parts) == 3, "旋轉: three rings")
    r.mode.cam_pitch = Float64(0.8)
    r.frames(2)
    var at = r.mode.gizmo.at
    var reach = r.mode.gizmo.reach * 0.9
    # along the y ring's front half: 90 degrees from the point nearest the eye
    var eye = r.mode.view().eye - at
    eye[1] = 0
    eye = normalize(eye)
    var side = Vec3(eye[2], 0.0, -eye[0], 0.0)  # a quarter turn about y
    var rot = body_record(r.mode.ed.world, h).rot
    var before = rot.rotate(Vec3(1.0, 0.0, 0.0, 0.0))
    var s0 = r.screen(at + (eye * cos(Real(-0.7)) + side * sin(Real(-0.7))) * reach)
    r.finger(TouchPhase.down, s0[0], s0[1])
    var n = r.lines()
    for i in range(1, 41):
        var t = Real(-0.7) + Real(i) * Real(pi / 2 + 0.2) / 40
        var s = r.screen(at + (eye * cos(t) + side * sin(t)) * reach)
        r.finger(TouchPhase.move, s[0], s[1])
    r.finger(TouchPhase.up, r.mode.gizmo.last_x, r.mode.gizmo.last_y)
    r.frames(20)
    var after = body_record(r.mode.ed.world, h).rot.rotate(Vec3(1.0, 0.0, 0.0, 0.0))
    c.ok(r.last().startswith("turn_selection y ") and r.lines() == n + 1, "the y ring: " + r.last())
    var words = List(r.last().split(" "))
    var deg = Float64(String(words[len(words) - 1]))
    c.ok(deg >= 85 and deg <= 105, "a quarter of the ring is a quarter turn: " + String(deg))
    c.ok(dot(before, after) < 0.35, "and the box did turn")
    r.line("undo")
    # a ring seen from its edge
    r.mode.cam_pitch = Float64(0.02)
    r.frames(2)
    var m = r.handle("turn_y").or_else((Float32(0), Float32(0)))
    n = r.lines()
    r.finger(TouchPhase.down, m[0], m[1])
    r.glide(m[0], m[1], m[0] + 90, m[1])
    var right = r.last()
    r.finger(TouchPhase.up, m[0] + 90, m[1])
    r.frames(20)
    c.ok(r.lines() == n + 1 and right.startswith("turn_selection y ") and right != "turn_selection y 0" and not right.startswith("turn_selection y -"), "from its edge, to the right: " + right)


def sizing(mut c: Check) raises:
    print("size")
    var r = Run()
    var h = select_box(r)
    r.mode.page_line("press handle_size")
    r.frames(2)
    c.ok(r.handle("size_all") is not None and len(r.mode.gizmo.parts) == 4, "縮放, a box: three cubes and the middle")
    var before = body_record(r.mode.ed.world, h)
    _ = pull(r, "size_y", Vec3(0.0, 2.0, 0.0, 0.0))
    var b = body_record(r.mode.ed.world, h)
    c.ok(b.size[1] > before.size[1] + 0.2 and b.size[0] == before.size[0] and b.size[2] == before.size[2] and near(b.pos[1] - b.size[1], before.pos[1] - before.size[1], 0.0001), "its y side only, the bottom stays: " + r.last())
    r.line("undo")
    var p = r.handle("size_all").or_else((Float32(0), Float32(0)))
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0] + 132, p[1], 24)
    r.finger(TouchPhase.up, p[0] + 132, p[1])
    r.frames(20)
    b = body_record(r.mode.ed.world, h)
    c.ok(near(b.size[0] / before.size[0], 2.0, 0.15) and near(b.pos[1] - b.size[1], before.pos[1] - before.size[1], 0.0001), "the middle, 120 dp: twice the size, the bottom stays, " + r.last())
    r.line("undo")
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0] - 400, p[1], 24)
    c.ok(body_record(r.mode.ed.world, h).size[0] > 0 and r.last() == "scale_selection 0.05", "far to the left stops at " + r.last())
    r.finger(TouchPhase.up, p[0] - 400, p[1])
    r.frames(20)
    r.line("undo")
    # other shapes, and several
    r.line("add_capsule 0 3 0 0.4 0.8 1")
    for k in ["sphere", "capsule"]:
        var kinds = 0
        for g in r.mode.ed.world.bodies():
            var rec = body_record(r.mode.ed.world, g)
            if (rec.kind == .sphere) == (k == "sphere") and rec.kind != .box and not rec.is_static:
                r.line("select " + String(g))
                r.frames(2)
                kinds = len(r.mode.gizmo.parts)
                break
        c.ok(kinds == (1 if k == "sphere" else 3), String(k) + ": " + String(kinds) + " handles")


def letting_go(mut c: Check) raises:
    print("let go")
    var r = Run()
    var h = select_box(r)
    var p = r.handle("move_y").or_else((Float32(0), Float32(0)))
    var sel = len(r.mode.ed.selection)
    # a tap
    var n = r.lines()
    r.finger(TouchPhase.down, p[0], p[1])
    r.finger(TouchPhase.up, p[0], p[1])
    r.frames(20)
    c.ok(r.mode.gizmo.held is None, "a tap holds nothing")
    r.line("select " + String(h))
    r.frames(2)
    # undo while held
    p = r.handle("move_y").or_else((Float32(0), Float32(0)))
    var hash = r.mode.ed.world.hash()
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0], p[1] - 60)
    c.ok(r.mode.gizmo.held is not None and r.mode.ed.world.hash() != hash, "held")
    r.mode.page_line("press undo")
    r.frame()
    r.glide(p[0], p[1] - 60, p[0], p[1] - 90)
    var eye0 = r.mode.view().eye
    r.glide(p[0], p[1] - 90, p[0] + 200, p[1] - 40)
    var gone = r.mode.view().eye - eye0
    c.ok(r.mode.gizmo.held is None and r.mode.ed.world.hash() == hash and dot(gone, gone) == 0, "undo by another finger: let go, what was undone stays undone, and the camera does not follow the finger")
    r.finger(TouchPhase.up, p[0], p[1] - 90)
    r.frames(20)
    # a second finger
    r.line("select " + String(h))
    r.frames(2)
    p = r.handle("move_y").or_else((Float32(0), Float32(0)))
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0], p[1] - 40)
    var there = r.mode.ed.world.hash()
    var dist = r.mode.view().eye - r.mode.gizmo.at
    r.finger(TouchPhase.down, p[0] + 60, p[1], 2)
    for i in range(1, 13):
        r.finger(TouchPhase.move, p[0] + 60 + Float32(i) * 8, p[1], 2)
    var dist2 = r.mode.view().eye - r.mode.gizmo.at
    c.ok(r.mode.gizmo.held is None and r.mode.ed.world.hash() == there and dot(dist, dist) != dot(dist2, dist2), "a second finger: the camera moves, the body stays where it was")
    r.finger(TouchPhase.up, p[0] + 156, p[1], 2)
    r.finger(TouchPhase.up, p[0], p[1] - 40)
    r.frames(20)
    # the phone turned upright
    r.line("select " + String(h))
    r.frames(2)
    p = r.handle("move_y").or_else((Float32(0), Float32(0)))
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0], p[1] - 40)
    r.w = 390
    r.h = 844
    r.frames(2)
    c.ok(r.mode.gizmo.held is None and len(r.mode.gizmo.parts) == 0, "turned upright: let go, no handles")
    r.w = 844
    r.h = 390
    r.finger(TouchPhase.up, p[0], p[1])
    r.frames(20)
    r.mode.page_line("press play")
    r.frames(3)
    c.ok(r.mode.ed.playing and len(r.mode.gizmo.parts) == 0 and r.mode.layout.handles.w == 0, "playing: no handles, no bar")
    r.mode.page_line("press play")
    r.frames(3)
    r.line("select " + String(h))
    r.mode.tool = Tool.brush
    r.frames(2)
    c.ok(len(r.mode.gizmo.parts) == 0, "the brush: no handles")
    r.mode.tool = Tool.select
    # behind the camera
    var eye = r.mode.view().eye
    var back = eye - r.mode.view().fwd * 5
    r.line("move_body " + String(h) + " " + String(back[0]) + " " + String(back[1]) + " " + String(back[2]))
    r.frames(2)
    c.ok(len(r.mode.gizmo.parts) == 0, "a body behind the camera: no handles")
    _ = sel
    _ = n


def replays(mut c: Check) raises:
    print("several bodies, replay, cost")
    var r = Run()
    r.frames(2)
    for h in r.mode.ed.world.bodies():
        if not body_record(r.mode.ed.world, h).is_static:
            r.line("select " + String(h) + " add")
    r.frames(2)
    var many = len(r.mode.ed.selection)
    _ = pull(r, "move_x", Vec3(1.5, 0.0, 0.0, 0.0))
    r.mode.page_line("press handle_turn")
    r.frames(2)
    _ = pull(r, "turn_y", Vec3(1.0, 0.0, 1.0, 0.0))
    r.mode.page_line("press handle_size")
    r.frames(2)
    c.ok(len(r.mode.gizmo.parts) == 1, String(many) + " selected: only the middle sizes them")
    var other = EditorMode.create()
    var texts = r.mode.journal.lines.copy()
    var failed = 0
    for t in texts:
        try:
            other.journal.run[Standard](other.ed, t)
        except:
            failed += 1
    c.ok(failed == 0 and other.ed.world.hash() == r.mode.ed.world.hash(), String(len(texts)) + " lines replay to the same bits")
    var t0 = perf_counter_ns()
    for _ in range(2000):
        r.mode._place_handles()
    print("  placing the handles:", Float64(perf_counter_ns() - t0) / 2000 / 1000, "us")


def in_reach(mut c: Check) raises:
    """Whatever is selected, wherever it shows: every handle's end lies where nothing covers it, and no two are too near."""
    print("in reach")
    for s in [(844, 390), (740, 360), (568, 320), (800, 280)]:
        for m in range(2):
            var r = Run()
            r.w = Float64(s[0])
            r.h = Float64(s[1])
            r.mode.mirror = m == 1
            var h = select_box(r)
            r.mode.panel_open = True
            r.frames(2)
            var seen = 0
            var none = 0
            var out = 0
            var close = 0
            for kind in ["handle_move", "handle_size"]:
                r.mode.gizmo.kind = GizmoKind.of(0 if kind == "handle_move" else 2)
                for yaw in range(8):
                    for pitch in range(3):
                        r.mode.cam_yaw = Float64(yaw) * 0.8 + 0.13
                        r.mode.cam_pitch = Float64(pitch) * 0.4 + 0.1
                        r.frames(2)
                        for px in range(5):
                            for py in range(4):  # the box, 12 m away, at a grid of places in the window
                                var ray = r.mode.view().unproject(Real(r.w) * (Real(px) + 0.5) / 5, Real(r.h) * (Real(py) + 0.5) / 4, Real(r.w), Real(r.h))
                                var to = ray.at(12)
                                r.mode.ed.world.teleport(h, to, body_record(r.mode.ed.world, h).rot)
                                r.mode._place_handles()
                                seen += 1
                                ref g = r.mode.gizmo
                                if len(g.parts) < 2:
                                    none += 1
                                ref l = r.mode.layout
                                for i in range(len(g.parts)):
                                    var e = g.parts[i].middle()
                                    if not l.scene.contains(e[0], e[1]) or e[1] < l.bar.h or l.handles.contains(e[0], e[1]):
                                        out += 1
                                    for j in range(i):
                                        var f = g.parts[j].middle()
                                        if g.parts[i].grip.word() == "move_ground" or g.parts[j].grip.word() == "move_ground":
                                            continue
                                        if (e[0] - f[0]) * (e[0] - f[0]) + (e[1] - f[1]) * (e[1] - f[1]) < 27 * 27:
                                            close += 1
            c.ok(none == 0 and out == 0 and close == 0, String(s[0]) + " x " + String(s[1]) + (", left-handed" if m else "") + ", the panel open, " + String(seen) + " places: " + String(none) + " with fewer than two handles, " + String(out) + " ends covered, " + String(close) + " pairs within 27 px")
    # a wall 60 m long whose middle is out of the window, and one the camera stands beside
    var r = Run()
    r.frames(2)
    var view = r.mode.view()
    var beside = view.eye + view.fwd * 8 + view.right * 28
    r.line("add_box " + String(beside[0]) + " " + String(beside[1]) + " " + String(beside[2]) + " 30 1 0.2 1")
    r.frames(3)
    if len(r.mode.ed.selection) == 0:
        raise Error("no wall: " + r.mode.ed.messages[len(r.mode.ed.messages) - 1])
    var parts = len(r.mode.gizmo.parts)
    var before = body_record(r.mode.ed.world, r.mode.ed.selection[0]).pos
    var could = pull(r, "move_y", Vec3(0.0, 0.5, 0.0, 0.0))
    c.ok(parts >= 2 and could and body_record(r.mode.ed.world, r.mode.ed.selection[0]).pos[1] > before[1], "a wall of 60 m, its middle out of the window: " + String(parts) + " handles, and it moves")


def horizon(mut c: Check) raises:
    print("towards the horizon")
    var r = Run()
    var h = select_box(r)
    r.mode.cam_pitch = 0.45
    r.frames(2)
    var from_eye = r.mode.view().eye - r.mode.gizmo.at
    var most = sqrt(dot(from_eye, from_eye)) * 4.1
    for word in ["move_ground", "move_x", "move_z"]:
        guard case .some(p) = r.handle(word) else:
            continue
        var before = body_record(r.mode.ed.world, h).pos
        r.finger(TouchPhase.down, p[0], p[1])
        r.glide(p[0], p[1], p[0] + (Float32(0) if word == "move_ground" else Float32(300)), 2, 40)
        var d = body_record(r.mode.ed.world, h).pos - before
        var far = sqrt(dot(d, d))
        var held = r.mode.gizmo.held is not None
        r.finger(TouchPhase.up, p[0], 2)
        r.frames(20)
        c.ok(held and far > 0 and far <= most, String(word) + " to the top of the window: " + String(far) + " m, at most " + String(most))
        r.line("undo")
        r.frames(2)  # the handles are where the body is again


def feel(mut c: Check) raises:
    print("what the finger is on")
    var r = Run()
    var h = select_box(r)
    r.mode.page_line("press handle_size")
    r.frames(2)
    # near the middle it is the middle, whatever leads away from it
    var m = r.handle("size_all").or_else((Float32(0), Float32(0)))
    var wrong = 0
    for i in range(16):
        var t = Real(i) * Real(pi / 8)
        if case .some(g) = r.mode.gizmo.hit(m[0] + Float32(cos(t)) * 20, m[1] + Float32(sin(t)) * 20):
            wrong += 0 if g.word() == "size_all" else 1
        else:
            wrong += 1
    c.ok(wrong == 0, "20 px beside the middle, all round: the middle")
    # a cube goes with the finger
    var p = r.handle("size_y").or_else((Float32(0), Float32(0)))
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0], p[1] - 13, 2)
    var gap = r.handle("size_y").or_else((Float32(0), Float32(0)))[1] - r.mode.gizmo.last_y
    r.glide(p[0], p[1] - 13, p[0], p[1] - 80)
    var gap2 = r.handle("size_y").or_else((Float32(0), Float32(0)))[1] - r.mode.gizmo.last_y
    c.ok(abs(gap - gap2) < 8, "the cube stays under the finger: " + String(gap) + " px from it at first, " + String(gap2) + " after 67 more")
    r.finger(TouchPhase.up, p[0], p[1] - 80)
    r.frames(20)
    r.line("undo")
    # down and to the left: what it says is in the font
    r.mode.page_line("press handle_move")
    r.frames(2)
    p = r.handle("move_y").or_else((Float32(0), Float32(0)))
    r.finger(TouchPhase.down, p[0], p[1])
    r.glide(p[0], p[1], p[0], p[1] + 60)
    c.ok(r.mode.gizmo.said.startswith("y -"), "down: " + r.mode.gizmo.said)
    r.finger(TouchPhase.up, p[0], p[1] + 60)
    r.frames(20)
    _ = h


def bar_lies_well(mut c: Check) raises:
    print("the bar")
    var sizes = [(844, 390), (568, 320), (667, 375), (800, 280), (932, 430), (1280, 720), (640, 360)]
    for panel in range(2):
        for m in range(2):
            for s in sizes:
                var r = Run()
                r.w = Float64(s[0])
                r.h = Float64(s[1])
                _ = select_box(r)
                r.mode.mirror = m == 1
                r.mode.panel_open = panel == 1
                r.frames(3)
                ref l = r.mode.layout
                var bad = String()
                var me = l.handles
                if me.w > 0:
                    for b in r.mode.bars():
                        if b.kind == .handles:
                            continue
                        for q in b.buttons:
                            if q.box.x < me.x + me.w and me.x < q.box.x + q.box.w and q.box.y < me.y + me.h and me.y < q.box.y + q.box.h:
                                bad += " " + q.id
                    for q in l.handle_buttons:
                        if q.w < 48 * l.k - 0.01 or q.h < 48 * l.k - 0.01:
                            bad += " small"
                c.ok(bad.byte_length() == 0, String(s[0]) + " x " + String(s[1]) + (", panel" if panel == 1 else "") + (", left-handed" if m == 1 else "") + ": " + String(l.panel.w) + " wide panel, " + ("no room, no bar" if me.w == 0 else "three buttons of " + String(l.handle_buttons[0].w)) + bad)


def main() raises:
    var c = Check()
    moving(c)
    all_round(c)
    turning(c)
    sizing(c)
    letting_go(c)
    replays(c)
    in_reach(c)
    horizon(c)
    feel(c)
    bar_lies_well(c)
    print("editor_handles:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_handles failed")
