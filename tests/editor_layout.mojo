"""The A2 screen (ludens-engine #10, step 3 of the plan): the layout at many window sizes, picking under a finger, and the
editor module driven by touches on its controls and its scene. Natively, no GPU. `pixi run -e wasm test-editor`.

Layout: the boards' phone (844 x 390 dp) with and without the camera cut-out, a high-density phone, small and huge
windows, portrait, empty windows; every control inside the safe area, none overlapping, at least 48 dp, `hit` naming
each one. Picking: rays against boxes and spheres from outside, inside and behind, and every demo body found where it is
drawn. The module: a tap selects the nearest body and opens the panel, a tap on empty space clears the selection, a long
press over a stack lists it near to far and a row selects one, the rail's undo, redo and play, tabs, the close button,
a tap pressed and released inside one frame, a cancelled press, a finger that leaves a control, portrait, and the
entity list with 10000 bodies (time per frame printed). Writes build/editor_layout_native.json for the browser check."""
from editor.a2_layout import (
    A2Layout, HIT_CLOSE, HIT_NONE, HIT_PANEL, HIT_POPUP, HIT_RAIL, HIT_STATUS, HIT_TAB, MIN_TARGET_DP, PANEL_W_DP, RAIL_COUNT,
    RAIL_PLAY, RAIL_REDO, RAIL_UNDO, TAB_COUNT, TAB_ENTITIES, TARGET_DP,
)
from editor.editor_mode import EditorMode
from embed.scene_io import body_record
from editor.pick import NO_HIT, pixel_hits, ray_box, ray_sphere
from game.camera_view import View
from game.game_input import GameInput
from game.touch import TouchQueue
from geometry.vec import Real, Vec3
from std.time import perf_counter_ns
from ui.geom import Insets, Rect
from ui.gesture import TOUCH_CANCEL, TOUCH_DOWN, TOUCH_MOVE, TOUCH_UP
from ui.scale import UiEnv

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


def overlap(a: Rect, b: Rect) -> Bool:
    if a.w <= 0 or a.h <= 0 or b.w <= 0 or b.h <= 0:
        return False
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h


def inside(a: Rect, s: Rect) -> Bool:
    var e = Float32(0.01)
    return a.x >= s.x - e and a.y >= s.y - e and a.x + a.w <= s.x + s.w + e and a.y + a.h <= s.y + s.h + e


def controls(l: A2Layout) -> List[Rect]:
    var out = List[Rect]()
    for r in l.rail_buttons:
        if r.w > 0:
            out.append(r)
    if l.status.w > 0:
        out.append(l.status)
    for r in l.tabs:
        out.append(r)
    if l.close.w > 0:
        out.append(l.close)
    return out^


def center(r: Rect) -> Tuple[Float32, Float32]:
    return (r.x + r.w / 2, r.y + r.h / 2)


def check_layout(mut c: Check, name: String, w: Float32, h: Float32, k: Float32, ins: Insets, panel: Bool, want_fits: Bool):
    var l = A2Layout(w, h, k, ins, panel)
    var cs = controls(l)
    var ok_in = True
    var ok_size = True
    var ok_overlap = True
    var ok_hit = True
    for i in range(len(cs)):
        ok_in = ok_in and inside(cs[i], l.safe)
        ok_size = ok_size and cs[i].w >= MIN_TARGET_DP * k - 0.01 and cs[i].h >= MIN_TARGET_DP * k - 0.01
        for j in range(i + 1, len(cs)):
            ok_overlap = ok_overlap and not overlap(cs[i], cs[j])
    for i in range(RAIL_COUNT):
        var r = l.rail_buttons[i]
        if r.w > 0:
            var p = center(r)
            ok_hit = ok_hit and l.hit(p[0], p[1]) == HIT_RAIL + i
    for i in range(len(l.tabs)):
        var p = center(l.tabs[i])
        ok_hit = ok_hit and l.hit(p[0], p[1]) == HIT_TAB + i
    if l.close.w > 0:
        var p = center(l.close)
        ok_hit = ok_hit and l.hit(p[0], p[1]) == HIT_CLOSE
    if l.status.w > 0:
        var p = center(l.status)
        ok_hit = ok_hit and l.hit(p[0], p[1]) == HIT_STATUS
    if l.scene.w > 0:  # the scene's bottom right corner is no control
        ok_hit = ok_hit and l.hit(l.scene.x + l.scene.w - 2, l.scene.y + l.scene.h - 2) == HIT_NONE
    c.ok(ok_in, name + ": controls inside the safe area")
    c.ok(ok_size, name + ": controls at least 48 dp")
    c.ok(ok_overlap, name + ": no two controls overlap")
    c.ok(ok_hit, name + ": hit names each control, the scene is HIT_NONE")
    c.ok(l.fits == want_fits, name + ": fits " + String(l.fits))
    print("    ", name, "target", l.target, "px, scene", Int(l.scene_share() * 1000) / 10, "%")


def layouts(mut c: Check):
    print("layout")
    var none = Insets.none()
    check_layout(c, "844x390", 844, 390, 1, none, False, True)
    check_layout(c, "844x390 panel", 844, 390, 1, none, True, True)
    check_layout(c, "844x390 cut-out 40", 844, 390, 1, Insets(40, 0, 0, 0), True, True)
    check_layout(c, "2400x1080 at 2.625", 2400, 1080, 2.625, Insets(105, 0, 0, 0), True, True)
    check_layout(c, "640x360", 640, 360, 1, none, True, True)
    check_layout(c, "568x320", 568, 320, 1, none, True, True)
    check_layout(c, "480x280 too short", 480, 280, 1, none, True, False)
    check_layout(c, "7680x4320", 7680, 4320, 1, none, True, True)
    check_layout(c, "1280x800 tablet at 2", 2560, 1600, 2, Insets(0, 48, 0, 0), True, True)
    var l = A2Layout(844, 390, 1, Insets.none(), True)
    c.ok(l.panel.x == 844 - PANEL_W_DP and l.panel.w == PANEL_W_DP, "844x390 panel at x 497, as on the boards")
    c.ok(l.target == TARGET_DP and l.rail_buttons[5].y == 306, "844x390: 56 dp buttons, the sixth at y 306")
    var cut = A2Layout(844, 390, 1, Insets(40, 0, 0, 0), False)
    c.ok(cut.rail.w == 116 and cut.rail_buttons[0].x == 50, "cut-out 40: rail x 40-116, buttons at x 50 (the boards)")
    c.ok(cut.scene_share() > 0.85 and A2Layout(844, 390, 1, Insets.none(), True).scene_share() > 0.49, "scene share: > 85 % closed, > 49 % with the panel")
    var short = A2Layout(480, 280, 1, Insets.none(), False)
    var gone = 0
    for r in short.rail_buttons:
        if r.w == 0:
            gone += 1
    c.ok(short.target == MIN_TARGET_DP and gone == 1, "480x280: 48 dp buttons, the sixth does not fit (" + String(gone) + ")")
    var p = A2Layout(390, 844, 3, Insets.none(), True)
    c.ok(p.portrait and p.notice.w > 0 and p.panel.w == 0 and len(p.rail_buttons) == 0, "portrait: only the notice")
    c.ok(p.hit(195, 422) == HIT_NONE and p.hit(20, 20) == HIT_NONE, "portrait: no control takes a finger")
    var z = A2Layout(0, 0, 0, Insets.none(), True)
    c.ok(z.k == 1 and z.scene_share() == 0 and not z.fits and z.hit(0, 0) == HIT_NONE, "0x0 and density 0: nothing, no division by zero")
    var one = A2Layout(1, 1, 1, Insets.none(), True)
    c.ok(not one.portrait and not one.fits, "1x1: laid out, does not fit")
    var huge_ins = A2Layout(844, 390, 1, Insets(500, 300, 500, 300), True)
    c.ok(huge_ins.safe.w == 0 and huge_ins.safe.h == 0 and not huge_ins.fits, "insets larger than the window: empty safe area")
    var pop = l.popup_at(480, 380, 12)
    c.ok(inside(pop, l.scene) and pop.y + pop.h <= 390 and pop.x + pop.w <= l.panel.x + 0.01, "hit list near the bottom right: inside the scene")
    c.ok(pop.x < 480, "hit list flips to the finger's left when the right has no room")
    c.ok(Int((pop.h - 16) / 56) == 6, "12 rows: as many as fit (6)")
    c.ok(l.hit(pop.x + 5, pop.y + 5, pop) == HIT_POPUP, "hit: the popup first")


def picking(mut c: Check) raises:
    print("picking")
    var half = Vec3(1.0, 1.0, 1.0, 0.0)
    c.ok(ray_box(Vec3(-5.0, 0.0, 0.0, 0.0), Vec3(1.0, 0.0, 0.0, 0.0), half) == 4.0, "box from outside: 4")
    c.ok(ray_box(Vec3(0.0, 0.0, 0.0, 0.0), Vec3(1.0, 0.0, 0.0, 0.0), half) == 1.0, "box from inside: the exit, 1")
    c.ok(ray_box(Vec3(5.0, 0.0, 0.0, 0.0), Vec3(1.0, 0.0, 0.0, 0.0), half) == NO_HIT, "box behind: none")
    c.ok(ray_box(Vec3(-5.0, 2.0, 0.0, 0.0), Vec3(1.0, 0.0, 0.0, 0.0), half) == NO_HIT, "parallel outside a slab: none")
    c.ok(ray_box(Vec3(-5.0, 1.0, 0.0, 0.0), Vec3(1.0, 0.0, 0.0, 0.0), half) == 4.0, "grazing the face: hits")
    c.ok(ray_sphere(Vec3(0.0, 0.0, -5.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0), Vec3(0.0, 0.0, 0.0, 0.0), 1.0) == 4.0, "sphere: 4")
    c.ok(ray_sphere(Vec3(0.0, 0.0, 0.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0), Vec3(0.0, 0.0, 0.0, 0.0), 1.0) == 1.0, "sphere from inside: 1")
    c.ok(ray_sphere(Vec3(0.0, 2.0, -5.0, 0.0), Vec3(0.0, 0.0, 1.0, 0.0), Vec3(0.0, 0.0, 0.0, 0.0), 1.0) == NO_HIT, "sphere miss")
    var m = EditorMode.create()
    var view = View(m.camera(), Real(844.0 / 390.0))
    var found = 0
    var first = 0
    var hs = m.ed.world.bodies()
    for h in hs:
        var rec_pos = body_record(m.ed.world, h).pos
        var sp = view.screen(rec_pos, 844, 390)
        var hits = pixel_hits(m.ed.world, view, sp[0], sp[1], 844, 390)
        for x in hits:
            if x.handle == h:
                found += 1
        if len(hits) > 0 and hits[0].handle == h:
            first += 1
    c.ok(found == len(hs), "every demo body is in the hit list at its own centre (" + String(found) + "/" + String(len(hs)) + ")")
    c.ok(first >= len(hs) - 2, "the body is the nearest at its centre for most (" + String(first) + "); the rest are behind another")
    var sky = pixel_hits(m.ed.world, view, 420, 2, 844, 390)
    c.ok(len(sky) == 0, "the sky: nothing")


struct Run(Movable):
    var mode: EditorMode
    var queue: TouchQueue
    var w: Float64
    var h: Float64

    def __init__(out self) raises:
        self.mode = EditorMode.create()
        self.queue = TouchQueue()
        self.w = 844
        self.h = 390

    def frame(mut self) raises:
        var input = GameInput()
        input.pointer.width = self.w
        input.pointer.height = self.h
        input.pointer.x = -1
        input.pointer.y = -1
        input.touches = self.queue.frame(FRAME_MS)
        input.touch_ms = self.queue.now_ms()
        self.mode.step_input(input, FRAME_MS / 1000.0)

    def frames(mut self, n: Int) raises:
        for _ in range(n):
            self.frame()

    def tap(mut self, x: Float32, y: Float32, id: Int = 1, same_frame: Bool = False) raises:
        var t = self.queue.now_ms()
        self.queue.record(id, TOUCH_DOWN, Float64(x), Float64(y), Float64(t) + 2)
        if not same_frame:
            self.frame()
        self.queue.record(id, TOUCH_UP, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 8)
        self.frames(20)  # past the double-tap window

    def press(mut self, x: Float32, y: Float32, ms: Int, id: Int = 1) raises:
        self.queue.record(id, TOUCH_DOWN, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 2)
        self.frames(ms * 60 // 1000 + 2)
        self.queue.record(id, TOUCH_UP, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 2)
        self.frames(20)

    def screen_of(self, h: Int64) raises -> Tuple[Float32, Float32]:
        var view = View(self.mode.camera(), Real(self.w / self.h))
        var sp = view.screen(body_record(self.mode.ed.world, h).pos, Real(self.w), Real(self.h))
        return (Float32(sp[0]), Float32(sp[1]))


def has(s: String, part: String) -> Bool:
    return s.find(part) >= 0


def module(mut c: Check) raises -> String:
    print("module")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    var lay = r.mode.layout.copy()
    # the topmost box of the stack, tapped where it is drawn
    var target = hs[4]
    var p = r.screen_of(target)
    r.tap(p[0], p[1])
    var hits = pixel_hits(r.mode.ed.world, View(r.mode.camera(), Real(844.0 / 390.0)), p[0], p[1], 844, 390)
    var want = hits[0].handle
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == want, "tap on a body: the nearest under the finger is selected (" + String(want) + ")")
    c.ok(r.mode.panel_open and r.mode.tab == 0, "the panel opens on 屬性")
    c.ok(has(r.mode.journal.lines[len(r.mode.journal.lines) - 1], "select " + String(want)), "the tap is a journal line: " + r.mode.journal.lines[len(r.mode.journal.lines) - 1])
    # empty space (sky, above the stack): clears the selection
    var lay2 = r.mode.layout.copy()
    r.tap(lay2.scene.x + 40, 380)
    r.tap(lay2.scene.x + 200, 80)
    c.ok(len(r.mode.ed.selection) == 0, "tap on empty space: selection cleared")
    # a tap pressed and released inside one frame on the 實體 tab
    var tab = center(lay2.tabs[TAB_ENTITIES])
    r.tap(tab[0], tab[1], 2, True)
    c.ok(r.mode.tab == TAB_ENTITIES, "a tap inside one frame on a tab: the tab changes")
    # a row of the entity list selects its body
    var lay3 = r.mode.layout.copy()
    r.tap(lay3.content.x + 40, lay3.content.y + 56 * 2 + 20)
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == hs[2], "entity list row 3 selects body " + String(hs[2]))
    # close the panel; the scene widens
    var cl = center(lay3.close)
    r.tap(cl[0], cl[1])
    c.ok(not r.mode.panel_open and r.mode.layout.panel.w == 0, "close: the panel is gone")
    # a cancelled press on 試玩 does not play
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.queue.record(3, TOUCH_DOWN, Float64(play[0]), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(3, TOUCH_CANCEL, Float64(play[0]), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frames(3)
    c.ok(not r.mode.ed.playing, "a cancelled press on 試玩: not playing")
    # a finger that goes down on 試玩 and lifts in the scene: no click, and the camera did not turn
    var yaw = r.mode.cam_yaw
    r.queue.record(4, TOUCH_DOWN, Float64(play[0]), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(4, TOUCH_MOVE, Float64(play[0] + 200), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(4, TOUCH_UP, Float64(play[0] + 200), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frames(3)
    c.ok(not r.mode.ed.playing and r.mode.cam_yaw == yaw, "a finger from 試玩 into the scene: no click, the camera stays")
    # play and stop
    r.tap(play[0], play[1])
    c.ok(r.mode.ed.playing, "試玩: playing")
    r.frames(30)
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing, "停止: stopped")
    # an edit, then the rail's undo and redo
    var n = len(r.mode.ed.world.bodies())
    _ = r.mode.line("add_box 6 1 0 0.5 0.5 0.5 1")
    var undo = center(r.mode.layout.rail_buttons[RAIL_UNDO])
    var redo = center(r.mode.layout.rail_buttons[RAIL_REDO])
    r.frame()
    r.tap(undo[0], undo[1])
    c.ok(len(r.mode.ed.world.bodies()) == n, "復原: the added box is gone")
    r.frame()
    r.tap(redo[0], redo[1])
    c.ok(len(r.mode.ed.world.bodies()) == n + 1, "重做: it is back")
    # long press over the stack: the hit list, near to far, and its second row selects
    var stack = r.screen_of(hs[1])
    var view = View(r.mode.camera(), Real(844.0 / 390.0))
    var line_hits = pixel_hits(r.mode.ed.world, view, stack[0], stack[1], 844, 390)
    r.press(stack[0], stack[1], 700)
    c.ok(len(r.mode.popup_hits) == len(line_hits) and len(line_hits) >= 2 and r.mode.popup.w > 0, "long press over " + String(len(line_hits)) + " bodies: the hit list")
    var ordered = True
    for i in range(1, len(r.mode.popup_hits)):
        ordered = ordered and r.mode.popup_hits[i - 1].t <= r.mode.popup_hits[i].t
    c.ok(ordered, "the hit list is near to far")
    var pop = r.mode.popup
    r.tap(pop.x + pop.w / 2, pop.y + 8 + 56 + 20)
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == line_hits[1].handle, "its second row selects the second body (" + String(line_hits[1].handle) + ")")
    c.ok(r.mode.popup.w == 0 and r.mode.panel_open, "the list closes, the panel opens")
    # portrait: only the notice; fingers do nothing
    r.w = 390
    r.h = 844
    r.frame()
    var sel = len(r.mode.ed.selection)
    var yaw2 = r.mode.cam_yaw
    r.tap(195, 400)
    r.queue.record(5, TOUCH_DOWN, Float64(100), Float64(400), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(5, TOUCH_MOVE, Float64(300), Float64(400), Float64(r.queue.now_ms()) + 1)
    r.frame()
    c.ok(r.mode.layout.portrait and len(r.mode.ed.selection) == sel and r.mode.cam_yaw == yaw2, "portrait: no selection change, no camera turn")
    c.ok(r.mode.drawn.count() > 0, "portrait: the notice is drawn")
    # back to landscape, the held finger is forgotten
    r.w = 844
    r.h = 390
    r.queue.record(5, TOUCH_UP, Float64(300), Float64(400), Float64(r.queue.now_ms()) + 1)
    r.frames(3)
    c.ok(not r.mode.layout.portrait and r.mode.gestures.fingers() == 0, "landscape again: no finger held")
    var ui = r.mode.ui_report()
    print("    ui", ui)
    return ui^


def big_list(mut c: Check) raises:
    print("10000 bodies")
    var r = Run()
    for i in range(10000):
        _ = r.mode.line("add_box " + String(i % 100) + " " + String(i // 100) + " 30 0.2 0.2 0.2 0")
    r.mode.panel_open = True
    r.mode.tab = TAB_ENTITIES
    r.frames(2)
    var t0 = perf_counter_ns()
    r.frames(10)
    var ms = Float64(perf_counter_ns() - t0) / 1e6 / 10
    print("    a frame with the entity list of", len(r.mode.ed.world.bodies()), "bodies:", ms, "ms")
    c.ok(len(r.mode.ed.world.bodies()) == 10007, "10007 bodies listed")
    c.ok(r.mode.drawn.count() < 400, "only the visible rows are drawn (" + String(r.mode.drawn.count()) + " draw commands)")


def main() raises:
    var c = Check()
    layouts(c)
    picking(c)
    var ui = module(c)
    big_list(c)
    with open("build/editor_layout_native.json", "w") as f:
        f.write(ui)
    print("editor_layout:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_layout failed")
