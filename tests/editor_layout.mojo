"""The A2 screen (ludens-engine #10, step 3 of the plan): the layout at many window sizes, picking under a finger, and the
editor module driven by touches on its controls and its scene. Natively, no GPU. `pixi run -e wasm test-editor`.

Layout: the boards' phone (844 x 390 dp) with and without the camera cut-out, a high-density phone, the lower windows a
phone browser's bars leave (640 x 212 .. 932 x 420), small and huge windows, portrait, empty windows; every control inside
the safe area, none overlapping, at least 48 dp, `hit` telling them from the scene. Picking: rays against boxes and spheres from
outside, inside and behind, and every demo body found where it is drawn. The module: the same screen 280 dp high, 試玩
in its top row; a tap selects the nearest body and opens the panel, a tap on empty space clears the selection, a long
press over a stack lists it near to far and a row selects one, the rail's undo, redo and play, tabs, the close button,
a tap pressed and released inside one frame, a cancelled press, a finger that leaves a control, portrait, and what the
page gets of 10000 bodies (time per frame printed). Step 3b: the top row (and what it drops on small windows), the
asset strip, left-hand mode at every size (every control the mirror of the right-hand one, the cut-out still avoided);
the brush placing assets on the ground and on bodies, above the horizon, undone in one step; a body's menu (copy,
paste as one `duplicate_body` keeping shape and rotation, delete, paste of a deleted body refused), empty space's menu;
the filter (hidden bodies not drawn, locked ones not picked, a selected body let go); freeze; 更多 hiding the strip and
mirroring, then the mirrored rail working; a brush tap among 10000 bodies (time printed). The bars and the panel's tabs:
what the module hands the page to draw (`bars`, `page_panel`) and the lines the page sends back (`page_line`), so a tap on a
bar's button here is the line `press <id>` (`Run.tap`); the page's side of it, the HTML, is tested in a browser
(scripts/editor_panel_check.mjs), what the two lists hold in tests/editor_lists.mojo. Writes build/editor_layout_native.json for the browser check."""
from editor.a2_layout import (
    EDGE_DP, GAP_DP, MIN_TARGET_DP, PANEL_W_DP, RAIL_BRUSH, RAIL_COUNT, RAIL_MARQUEE, RAIL_PLAY, RAIL_REDO, RAIL_SELECT, RAIL_UNDO, TARGET_DP,
    TOP_COUNT, TOP_FILTER, TOP_FREEZE, TOP_MORE, TOP_STATUS, A2Layout, Tab, Tool, UiHit,
)
from editor.hotspot import heat_report
from editor.editor_mode import EditorMode, GraphMode, LineDoc, Popup, SheetMode, TableMode, Visibility
from editor.bars import Bar, BarButton, BarKind
from editor.icons import DISC
from editor.json_lite import json_parse
from editor.json_out import json_number
from editor.editor_mode import FLASH_FRAMES, Page
from embed.scene_io import BODY_BOX, body_record
from editor.scene_file import scene_hash, scene_text_of
from editor.builtin import body_field, body_value
from editor.pick import NO_HIT, pixel_hits, ray_box, ray_sphere
from game.camera_view import View
from game.draw_item import MAT_COLOR, MAT_PBR
from game.files import FILE_CANCELLED, FILE_OK, FILE_OPEN, FILE_SAVE, FileResult
from editor.report import REPORT_SUFFIX
from editor.draft import DRAFT_SUFFIX
from editor.curve_view import PlotView, fit_view, to_plot
from editor.command import StandardGraphs
from editor.graph_view import param_value, source_text
from editor.sheet_edit import sheet_event_count, sheet_lines
from editor.table_sim import geometric_percentile
from game.dialogue_text import parse as parse_dialogue
from gameplay.flow import Flags
from editor.scene_text import sheet_with_handles
from game.eventsheet import Sheet
from game.action_map import InputFrame, key_code
from game.controls import Controls
from game.game_input import GameInput, PointerState
from game.touch import TouchQueue
from geometry.vec import Real, Vec3
from std.time import perf_counter_ns
from ui.geom import Insets, Rect
from ui.gesture import TouchPhase
from ui.scale import UiEnv

comptime FRAME_MS = 1000.0 / 60.0
comptime CORNER_DP = Float32(4)  # the one radius a box in the editor may have
comptime BUTTON_GAP_DP = Float32(6)  # at least, between two buttons that stand alone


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
    for r in l.top:
        if r.w > 0:
            out.append(r)
    for r in l.strip_buttons:
        if r.w > 0:
            out.append(r)
    for r in l.tabs:
        out.append(r)
    if l.close.w > 0:
        out.append(l.close)
    return out^


def center(r: Rect) -> Tuple[Float32, Float32]:
    return (r.x + r.w / 2, r.y + r.h / 2)


def check_layout(mut c: Check, name: String, w: Float32, h: Float32, k: Float32, ins: Insets, panel: Bool, want_fits: Bool,
                 strip: Bool = False, mirror: Bool = False):
    var l = A2Layout(w, h, k, ins, panel, strip, mirror)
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
    for r in cs:
        var p = center(r)
        ok_hit = ok_hit and l.hit(p[0], p[1]) == UiHit.panel
    if mirror and l.scene.w > 0:  # the right-hand layout with the insets swapped, reflected
        var ri = Insets(ins.right, ins.top, ins.left, ins.bottom)
        var rh = A2Layout(w, h, k, ri, panel, strip, False)
        var same = True
        for i in range(len(l.rail_buttons)):
            same = same and abs(l.rail_buttons[i].x - (w - rh.rail_buttons[i].x - rh.rail_buttons[i].w)) < 0.01 and l.rail_buttons[i].y == rh.rail_buttons[i].y
        for i in range(len(l.top)):
            same = same and abs(l.top[i].x - (w - rh.top[i].x - rh.top[i].w)) < 0.01 and l.top[i].w == rh.top[i].w
        for i in range(len(l.strip_buttons)):
            same = same and abs(l.strip_buttons[i].x - (w - rh.strip_buttons[i].x - rh.strip_buttons[i].w)) < 0.01
        same = same and abs(l.panel.x - (w - rh.panel.x - rh.panel.w)) < 0.01 and abs(l.scene.x - (w - rh.scene.x - rh.scene.w)) < 0.01
        c.ok(same and l.rail.x + l.rail.w == w, name + ": every control is the right-hand one reflected, the rail at the right edge")
    if l.scene.w > 0:  # the scene's bottom right corner is no control
        ok_hit = ok_hit and l.hit(l.scene.x + l.scene.w - 2, l.scene.y + l.scene.h - 2) == UiHit.scene
    c.ok(ok_in, name + ": controls inside the safe area")
    c.ok(ok_size, name + ": controls at least 48 dp")
    c.ok(ok_overlap, name + ": no two controls overlap")
    c.ok(ok_hit, name + ": hit tells the controls from the scene")
    c.ok(l.fits == want_fits, name + ": fits " + String(l.fits))
    print("    ", name, "target", l.target, "px, scene", Int(l.scene_share() * 1000) / 10, "%")


def whole(l: A2Layout) -> Bool:
    """Every rail button and 更多 are on screen, at least 48 dp, inside the safe area, over no other control and not the scene's."""
    var cs = controls(l)
    cs.append(l.timeline)
    for i in range(len(cs)):
        if cs[i].w > 0 and not inside(cs[i], l.safe):
            return False
        for j in range(i + 1, len(cs)):
            if overlap(cs[i], cs[j]):
                return False
    for i in range(len(l.rail_buttons)):
        var p = center(l.rail_buttons[i])
        if l.rail_buttons[i].w < MIN_TARGET_DP * l.k - 0.01 or l.rail_buttons[i].h < MIN_TARGET_DP * l.k - 0.01 or l.hit(p[0], p[1]) != UiHit.panel:
            return False
    return len(l.rail_buttons) == RAIL_COUNT and l.top[TOP_MORE].w > 0


def short_windows(mut c: Check):
    """A phone browser keeps its bars in landscape: about 80 dp less height than the screen, so 280 dp on a 360 dp phone,
    where the rail has room for five buttons of 48 dp. The ones it has no room for go to the top row."""
    var none = Insets.none()
    check_layout(c, "800x280, a 360 dp phone in a browser", 800, 280, 1, none, False, True, True)
    check_layout(c, "800x280 panel", 800, 280, 1, none, True, True)
    check_layout(c, "640x280 panel", 640, 280, 1, none, True, True)
    check_layout(c, "2562x912 at 3, a 384 dp phone in a browser, cut-out", 2562, 912, 3, Insets(105, 0, 0, 0), True, True)
    check_layout(c, "mirror 800x280 panel", 800, 280, 1, none, True, True, False, True)
    var l = A2Layout(800, 280, 1, none, False, True)
    var play = l.rail_buttons[RAIL_PLAY]
    c.ok(l.rail_buttons[RAIL_REDO].x == l.rail_buttons[RAIL_SELECT].x and l.rail_buttons[RAIL_REDO].h == MIN_TARGET_DP, "800x280: the rail keeps its first five, 48 dp tall")
    c.ok(play.x == l.rail.w + GAP_DP and play.w == TARGET_DP and play.y == EDGE_DP and l.top[TOP_FILTER].y == 0 and l.top[TOP_FILTER].x > play.x + play.w,
        "800x280: 試玩 comes first in the top row, before the eye")
    var two = A2Layout(800, 230, 1, none, False, True)
    c.ok(two.rail_buttons[RAIL_REDO].w == TARGET_DP and two.rail_buttons[RAIL_REDO].x < two.rail_buttons[RAIL_PLAY].x and two.rail_buttons[RAIL_UNDO].h == MIN_TARGET_DP, "800x230: 重做 then 試玩 in the top row")
    var narrow = A2Layout(480, 230, 1, none, True)
    c.ok(narrow.rail_buttons[RAIL_PLAY].w == 0 and not narrow.fits, "480x230 with the panel: no room beside it, fits is False")
    var bad = 0
    var tried = 0
    var first = String()
    for w in [640, 740, 800, 854, 915, 932]:
        for h in range(212, 421, 2):
            for v in range(16):  # panel, strip, left-hand mode, playing
                var panel = (v & 1) != 0
                var o = A2Layout(Float32(w), Float32(h), 1, none, panel, not panel and (v & 2) != 0, (v & 4) != 0, (v & 8) != 0)
                tried += 1
                if not whole(o) or not o.fits:
                    bad += 1
                    if first == "":
                        first = " first " + String(w) + "x" + String(h) + " variant " + String(v)
    c.ok(bad == 0, "640 .. 932 x 212 .. 420, panel, strip, left hand, playing: every button on screen (" + String(bad) + " of " + String(tried) + " not" + first + ")")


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
    check_layout(c, "844x390 strip", 844, 390, 1, none, False, True, True)
    check_layout(c, "844x390 strip, cut-out 40 right", 844, 390, 1, Insets(0, 0, 40, 0), False, True, True)
    check_layout(c, "568x320 strip", 568, 320, 1, none, False, True, True)
    check_layout(c, "480x280 strip", 480, 280, 1, none, False, True, True)
    check_layout(c, "2400x1080 at 2.625 strip", 2400, 1080, 2.625, Insets(105, 0, 0, 0), False, True, True)
    check_layout(c, "mirror 844x390 strip, cut-out 40", 844, 390, 1, Insets(40, 0, 0, 0), False, True, True, True)
    check_layout(c, "mirror 844x390 panel, cut-out 40", 844, 390, 1, Insets(40, 0, 0, 0), True, True, False, True)
    check_layout(c, "mirror 568x320 panel", 568, 320, 1, none, True, True, False, True)
    check_layout(c, "mirror 2400x1080 at 2.625", 2400, 1080, 2.625, Insets(0, 0, 105, 0), False, True, True, True)
    var st = A2Layout(844, 390, 1, Insets.none(), False, True, False)
    var pl = A2Layout(844, 390, 1, Insets.none(), False, False, False, True)
    c.ok(st.strip.x == 768 and st.strip_buttons[0].x == 768 and st.strip_buttons[0].w == 76 and st.strip_buttons[5].y == 306 and st.scene.x + st.scene.w == 768, "844x390 strip: x 768-844, buttons as wide as it, the sixth at y 306")
    c.ok(st.top[TOP_FILTER].x == 76 and st.top[TOP_MORE].x == 132 and st.top[TOP_STATUS].x == 188 and st.top[TOP_STATUS].w == 128 and st.top[TOP_FREEZE].w == 0,
        "844x390, editing: the eye at the rail's edge (x 76), 更多 at 132, the chip 188-316, nothing after it and no gap")
    c.ok(st.bar.x == 76 and st.bar.y == 0 and st.bar.w == 240 and st.bar.h == 62 and st.hit(200, 2) != UiHit.scene and st.hit(320, 2) == UiHit.scene,
        "the bar behind them: x 76-316 from the window's top edge to y 62, no scene shows or answers in it")
    c.ok(pl.top[TOP_FREEZE].x == 316 and pl.top[TOP_FREEZE].w == TARGET_DP and pl.top[TOP_STATUS].x == st.top[TOP_STATUS].x, "playing: 暫停 comes after the chip, the others stay where they were")
    var small = A2Layout(568, 320, 1, Insets.none(), True)
    var kept = String()
    for i in range(TOP_COUNT):
        if small.top[i].w > 0:
            kept += String(i)
    c.ok(small.top[TOP_MORE].w > 0 and small.top[TOP_STATUS].w == 0 and small.top[TOP_MORE].x + small.top[TOP_MORE].w <= small.panel.x, "568x320 with the panel: 更多 kept, the chip dropped (kept " + kept + ")")
    var tiny = A2Layout(200, 150, 1, Insets.none(), True)
    var any_top = False
    for r in tiny.top:
        any_top = any_top or r.w > 0
    c.ok(not any_top, "200x150 with the panel: no room, no top row")
    var mi = A2Layout(844, 390, 1, Insets(40, 0, 0, 0), False, True, True)
    c.ok(mi.strip.x == 0 and mi.strip.w == 116 and mi.rail.x == 768 and mi.top[TOP_FILTER].x > mi.top[TOP_MORE].x, "mirror, cut-out 40 left: strip x 0-116 (the cut-out stays empty), rail x 768-844, the top row reversed")
    var l = A2Layout(844, 390, 1, Insets.none(), True)
    c.ok(l.panel.x == 844 - PANEL_W_DP and l.panel.w == PANEL_W_DP, "844x390 panel at x 497, as on the boards")
    c.ok(l.target == TARGET_DP and l.rail_buttons[5].y == 306, "844x390: 56 dp buttons, the sixth at y 306")
    var cut = A2Layout(844, 390, 1, Insets(40, 0, 0, 0), False)
    c.ok(cut.rail.w == 116 and cut.rail_buttons[0].x == 40 and cut.rail_buttons[0].w == 76 and cut.rail_buttons[RAIL_PLAY].x == 50 and cut.rail_buttons[RAIL_PLAY].w == TARGET_DP,
        "cut-out 40: rail x 40-116, its buttons as wide as it, 試玩 a square at x 50 (the boards)")
    c.ok(cut.scene_share() > 0.85 and A2Layout(844, 390, 1, Insets.none(), True).scene_share() > 0.49, "scene share: > 85 % closed, > 49 % with the panel")
    short_windows(c)
    var p = A2Layout(390, 844, 3, Insets.none(), True)
    c.ok(p.portrait and p.notice.w > 0 and p.panel.w == 0 and len(p.rail_buttons) == 0, "portrait: only the notice")
    c.ok(p.hit(195, 422) == UiHit.scene and p.hit(20, 20) == UiHit.scene, "portrait: no control takes a finger")
    var z = A2Layout(0, 0, 0, Insets.none(), True)
    c.ok(z.k == 1 and z.scene_share() == 0 and not z.fits and z.hit(0, 0) == UiHit.scene, "0x0 and density 0: nothing, no division by zero")
    var one = A2Layout(1, 1, 1, Insets.none(), True)
    c.ok(not one.portrait and not one.fits, "1x1: laid out, does not fit")
    var huge_ins = A2Layout(844, 390, 1, Insets(500, 300, 500, 300), True)
    c.ok(huge_ins.safe.w == 0 and huge_ins.safe.h == 0 and not huge_ins.fits, "insets larger than the window: empty safe area")
    var pop = l.popup_at(480, 380, 12)
    c.ok(inside(pop, l.scene) and pop.y + pop.h <= 390 and pop.x + pop.w <= l.panel.x + 0.01, "hit list near the bottom right: inside the scene")
    c.ok(pop.x < 480, "hit list flips to the finger's left when the right has no room")
    c.ok(Int((pop.h - 16) / 56) == 6, "12 rows: as many as fit (6)")
    c.ok(l.hit(pop.x + 5, pop.y + 5, pop) == UiHit.popup, "hit: the popup first")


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
    var ctl: Controls
    var w: Float64
    var h: Float64
    var corners: Bool  # a frame with a corner over CORNER_DP is an error (`corners_module` counts them instead)

    def __init__(out self) raises:
        self.corners = True
        self.mode = EditorMode.create()
        self.ctl = Controls.for_game(self.mode.actions_text())
        self.queue = TouchQueue()
        self.w = 844
        self.h = 390

    def frame(mut self) raises:
        self.frame_keys(InputFrame())

    def keys(mut self, held: List[String], pressed: List[String]) raises:
        """One frame with the keys `held` since an earlier frame and the keys `pressed` going down in it (DOM key names)."""
        var f = InputFrame()
        for k in held:
            f.hold(key_code(k))
        for k in pressed:
            f.press(key_code(k))
        self.frame_keys(f)

    def typed(mut self, text: String, preedit: String = "", cursor: Int = 0) raises:
        """What the system keyboard or an IME hands the game (`GameMode.text_input`), then a quiet frame."""
        var cps = List[Int]()
        for cp in text.codepoints():
            cps.append(Int(cp))
        self.mode.text_input(cps, preedit, cursor)
        self.frame()

    def key(mut self, name: String, ctrl: Bool = False, shift: Bool = False, meta: Bool = False) raises:
        """A key pressed with the modifiers held, then a quiet frame."""
        var held = List[String]()
        if ctrl:
            held.append("ControlLeft")
        if shift:
            held.append("ShiftLeft")
        if meta:
            held.append("MetaLeft")
        var pressed = List[String]()
        pressed.append(name)
        self.keys(held, pressed)
        self.frame()

    def frame_keys(mut self, f: InputFrame) raises:
        var ptr = PointerState()
        ptr.width = self.w
        ptr.height = self.h
        ptr.x = 0  # where the shell leaves the mouse until one moves: a phone has none, and the first button is there
        ptr.y = 0
        var input = self.ctl.poll_input(f, ptr)
        input.touches = self.queue.frame(FRAME_MS)
        input.touch_ms = self.queue.now_ms()
        self.mode.step_input(input, FRAME_MS / 1000.0)
        self.ctl.apply(input)
        if self.corners:
            for b in rounded(self):
                if b.w > (CORNER_DP + 0.01) * self.mode.layout.k:
                    raise Error("page " + String(self.mode.page) + ": a corner of " + String(b.w / self.mode.layout.k) + " dp at " + String(b.x) + ", " + String(b.y))

    def frames(mut self, n: Int) raises:
        for _ in range(n):
            self.frame()

    def bar_button(self, x: Float32, y: Float32) raises -> Optional[BarButton]:
        """The button of the page's bars at a window pixel; where two lie over each other, the one the page has on top."""
        var out = Optional[BarButton]()
        for bar in self.mode.bars():
            for b in bar.buttons:
                if b.box.contains(x, y):
                    out = b.copy()
        return out^

    def tap(mut self, x: Float32, y: Float32, id: Int = 1, same_frame: Bool = False) raises:
        """A finger down and up. On a button of the bars the page takes it and sends `press <id>`; the page leaves every
        finger to the module while a menu is open."""
        if self.mode.pop == Popup.closed:
            var b = self.bar_button(x, y)
            if b:
                if b.value().enabled:
                    self.mode.page_line("press " + b.value().id)
                self.frames(20)
                return
        var t = self.queue.now_ms()
        self.queue.record(id, TouchPhase.down, Float64(x), Float64(y), Float64(t) + 2)
        if not same_frame:
            self.frame()
        self.queue.record(id, TouchPhase.up, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 8)
        self.frames(20)  # past the double-tap window

    def press(mut self, x: Float32, y: Float32, ms: Int, id: Int = 1) raises:
        self.queue.record(id, TouchPhase.down, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 2)
        self.frames(ms * 60 // 1000 + 2)
        self.queue.record(id, TouchPhase.up, Float64(x), Float64(y), Float64(self.queue.now_ms()) + 2)
        self.frames(20)

    def screen_of(self, h: Int64) raises -> Tuple[Float32, Float32]:
        var view = View(self.mode.camera(), Real(self.w / self.h))
        var sp = view.screen(body_record(self.mode.ed.world, h).pos, Real(self.w), Real(self.h))
        return (Float32(sp[0]), Float32(sp[1]))


def rounded(r: Run) -> List[Rect]:
    """Every rounded box of the last frame that shows, as its first quarter circle: the width is the radius. A border, the
    fill inside it and a highlight over it count once; under 3 dp it is the end of a slider's track; what a scroll area
    cuts away does not show."""
    var k = r.mode.layout.k
    var out = List[Rect]()
    var clips = List[Rect]()
    for i in range(len(r.mode.drawn.cmds)):
        ref cmd = r.mode.drawn.cmds[i]
        if case .clip_push(clip) = cmd:
            clips.append(clip)
        elif case .clip_pop() = cmd:
            _ = clips.pop()
        guard case .image(box, _, image, src) = cmd else:
            continue
        if image != DISC or src.w != 0.5 or src.x != 0 or src.y != 0 or box.w < 3 * k:
            continue
        var seen = False
        for clip in clips:  # cut away counts as seen
            seen = seen or box.x >= clip.x + clip.w or box.x + box.w <= clip.x or box.y >= clip.y + clip.h or box.y + box.h <= clip.y
        for b in out:
            seen = seen or (abs(b.x - box.x) < 3 * k and abs(b.y - box.y) < 3 * k)
        if not seen:
            out.append(box)
    return out^


def has(s: String, part: String) -> Bool:
    return part in s


def bar_text(r: Run, kind: BarKind) raises -> String:
    """One bar as the page gets it: ` id label icon` for each button, then `*` when it is chosen or open, `-` when it is
    off, `=` and its tone. "" when the bar is not there."""
    var out = String()
    for bar in r.mode.bars():
        if bar.kind != kind:
            continue
        for b in bar.buttons:
            out += " " + b.id + " " + b.label + " " + b.icon + ("*" if b.on.or_else(False) else "") + ("" if b.enabled else "-")
            if b.tone.word() != "":
                out += "=" + b.tone.word()
    return out^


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
    c.ok(r.mode.panel_open and r.mode.tab == Tab.props, "the panel opens on 屬性")
    c.ok(has(r.mode.journal.lines[len(r.mode.journal.lines) - 1], "select " + String(want)), "the tap is a journal line: " + r.mode.journal.lines[len(r.mode.journal.lines) - 1])
    # empty space (sky, above the stack): clears the selection
    var lay2 = r.mode.layout.copy()
    r.tap(lay2.scene.x + 40, 380)
    r.tap(lay2.scene.x + 200, 80)
    c.ok(len(r.mode.ed.selection) == 0, "tap on empty space: selection cleared")
    var tab = center(lay2.tabs[Tab.entities.code()])
    r.tap(tab[0], tab[1])
    c.ok(r.mode.tab == Tab.entities, "a tap on 物件: the tab changes")
    _press(r, "entity " + String(hs[2]))
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == hs[2], "a row of 物件 selects body " + String(hs[2]))
    var quick = r.screen_of(hs[4])
    r.tap(quick[0], quick[1], 2, True)
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == hs[4], "a tap on the scene inside one frame selects body " + String(hs[4]))
    var other = r.screen_of(hs[3])
    r.queue.record(3, TouchPhase.down, Float64(other[0]), Float64(other[1]), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(3, TouchPhase.cancel, Float64(other[0]), Float64(other[1]), Float64(r.queue.now_ms()) + 1)
    r.frames(3)
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == hs[4], "a press on another body that the system takes away: body " + String(hs[4]) + " stays selected")
    # close the panel; the scene widens
    var cl = center(r.mode.layout.close)
    r.tap(cl[0], cl[1])
    c.ok(not r.mode.panel_open and r.mode.layout.panel.w == 0, "close: the panel is gone")
    # the page takes the fingers that go down on the bars; one that comes through (a menu was open) must not work them
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    var yaw = r.mode.cam_yaw
    r.queue.record(4, TouchPhase.down, Float64(play[0]), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(4, TouchPhase.move, Float64(play[0] + 200), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(4, TouchPhase.up, Float64(play[0] + 200), Float64(play[1]), Float64(r.queue.now_ms()) + 1)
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
    c.ok(r.mode.pop == Popup.body and r.mode.menu_body == line_hits[0].handle, "long press over a stack: the nearest body's menu")
    var more_row = r.mode.popup
    r.tap(more_row.x + more_row.w / 2, more_row.y + 8 + 4 * 56 + 27)
    c.ok(len(r.mode.popup_hits) == len(line_hits) and len(line_hits) >= 2 and r.mode.popup.w > 0, "its 同位置物件（" + String(len(line_hits)) + "） row: the hit list")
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
    r.queue.record(5, TouchPhase.down, Float64(100), Float64(400), Float64(r.queue.now_ms()) + 1)
    r.frame()
    r.queue.record(5, TouchPhase.move, Float64(300), Float64(400), Float64(r.queue.now_ms()) + 1)
    r.frame()
    c.ok(r.mode.layout.portrait and len(r.mode.ed.selection) == sel and r.mode.cam_yaw == yaw2, "portrait: no selection change, no camera turn")
    c.ok(r.mode.drawn.count() > 0, "portrait: the notice is drawn")
    # back to landscape, the held finger is forgotten
    r.w = 844
    r.h = 390
    r.queue.record(5, TouchPhase.up, Float64(300), Float64(400), Float64(r.queue.now_ms()) + 1)
    r.frames(3)
    c.ok(not r.mode.layout.portrait and r.mode.gestures.fingers() == 0, "landscape again: no finger held")
    var ui = r.mode.ui_report()
    print("    ui", ui)
    return ui^


def short_module(mut c: Check) raises:
    print("module, a 800x280 window (a phone browser's bars)")
    var r = Run()
    r.w = 800
    r.h = 280
    r.frames(2)
    c.ok(has(bar_text(r, BarKind.tools), " play 試玩 play"), "試玩 is one of the tools")
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    c.ok(r.mode.ed.playing and has(bar_text(r, BarKind.tools), " stop 停止 stop"), "a tap on it: playing, the button reads 停止")
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing, "a second tap at the same place: stopped")
    var hs = r.mode.ed.world.bodies()
    var p = r.screen_of(hs[4])
    r.tap(p[0], p[1])
    play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    c.ok(r.mode.panel_open and r.mode.ed.playing, "with 屬性 open: 試玩 plays")


def ground_pixel(r: Run) raises -> Tuple[Float32, Float32]:
    """A scene pixel whose only pickable body is the ground (hs[0])."""
    var hs = r.mode.ed.world.bodies()
    var sc = r.mode.layout.scene
    var y = Float32(330)
    var x = sc.x + 30
    while x < sc.x + sc.w - 30:
        var hits = r.mode.hits_at(x, y)
        if len(hits) == 1 and hits[0].handle == hs[0]:
            return (x, y)
        x += 10
    raise Error("no ground pixel")


def empty_pixel(r: Run) raises -> Tuple[Float32, Float32]:
    """A scene pixel with no body under it whose ray still meets the ground plane (beyond the ground box)."""
    var sc = r.mode.layout.scene
    var y = Float32(70)
    while y < 200:
        var x = sc.x + 30
        while x < sc.x + sc.w - 30:
            if r.mode.layout.hit(x, y) == UiHit.scene and len(r.mode.hits_at(x, y)) == 0 and r.mode.place_point(x, y)[0]:
                return (x, y)
            x += 10
        y += 2
    raise Error("no empty pixel")


def row_at(r: Run, i: Int) -> Tuple[Float32, Float32]:
    """The middle of row `i` of the open menu."""
    var p = r.mode.popup
    return (p.x + p.w / 2, p.y + 8 + Float32(i) * 56 + 27)


def chrome_module(mut c: Check) raises:
    print("module, step 3b")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    var n0 = len(hs)
    c.ok(r.mode.layout.strip.w > 0, "panel closed: the strip is open")
    # the brush: an asset of the strip, then a tap on the ground
    var a0 = center(r.mode.layout.strip_buttons[0])
    r.tap(a0[0], a0[1])
    c.ok(r.mode.tool == Tool.brush and r.mode.asset == 0, "a tap on 方塊: the brush with it")
    var g = ground_pixel(r)
    r.tap(g[0], g[1])
    var added = r.mode.ed.world.bodies()
    var last = r.mode.journal.lines[len(r.mode.journal.lines) - 1]
    c.ok(len(added) == n0 + 1 and has(last, "add_box ") and has(last, " 0.50 ") and has(last, "0.5 0.5 0.5 1"), "brush on the ground: one box, its base on y = 0 (" + last + ")")
    var box = added[len(added) - 1]
    c.ok(abs(Float64(body_record(r.mode.ed.world, box).pos[1]) - 0.5) < 1e-6, "the box stands on the ground (y 0.5)")
    c.ok(len(r.mode.ed.selection) == 1 and r.mode.ed.selection[0] == box and not r.mode.panel_open, "the placed box is selected; the panel stays closed")
    # on top of a body: the ball asset where the tallest box is drawn
    var a1 = center(r.mode.layout.strip_buttons[1])
    r.tap(a1[0], a1[1])
    c.ok(r.mode.asset == 1 and r.mode.tool == Tool.brush, "a tap on 球: the brush with the ball")
    var top_box = hs[4]
    var tp = r.screen_of(top_box)
    var first = r.mode.hits_at(tp[0], tp[1])[0].handle
    r.tap(tp[0], tp[1])
    var ball = r.mode.ed.world.bodies()[len(r.mode.ed.world.bodies()) - 1]
    c.ok(body_record(r.mode.ed.world, ball).kind != BODY_BOX and Float64(body_record(r.mode.ed.world, ball).pos[1]) > Float64(body_record(r.mode.ed.world, first).pos[1]), "brush on a body: the ball sits above the body under the finger")
    # above the horizon: nothing placed
    var n2 = len(r.mode.ed.world.bodies())
    var sky = View(r.mode.camera(), Real(844.0 / 390.0)).unproject(Real(600), Real(20), 844, 390)
    c.ok(sky.dir[1] > 0, "pixel (600, 20) looks above the horizon")
    r.tap(600, 20)
    c.ok(len(r.mode.ed.world.bodies()) == n2 and has(r.mode.clicks[len(r.mode.clicks) - 1], "place none"), "brush above the horizon: nothing placed")
    # undo takes the ball back in one step
    var undo = center(r.mode.layout.rail_buttons[RAIL_UNDO])
    r.tap(undo[0], undo[1])
    c.ok(len(r.mode.ed.world.bodies()) == n2 - 1, "復原: the ball is gone in one step")
    # a second tap on the asset goes back to select
    a1 = center(r.mode.layout.strip_buttons[1])
    r.tap(a1[0], a1[1])
    c.ok(r.mode.tool == Tool.select, "a second tap on 球: back to select")
    # the rail's brush takes the last asset again
    var rb = center(r.mode.layout.rail_buttons[RAIL_BRUSH])
    r.tap(rb[0], rb[1])
    c.ok(r.mode.tool == Tool.brush and r.mode.asset == 1, "rail 畫筆: the brush with the last asset")
    var rs = center(r.mode.layout.rail_buttons[RAIL_SELECT])
    r.tap(rs[0], rs[1])
    # a body's menu: rotate the placed box, copy it, paste it on the ground
    _ = r.mode.line("rotate_body " + String(box) + " 0 0.3826834 0 0.9238795")
    r.frame()
    var bp = r.screen_of(box)
    r.press(bp[0], bp[1], 700)
    c.ok(r.mode.pop == Popup.body and r.mode.menu_body == box, "long press on a body standing on the ground: its menu (the ground behind it is row 4)")
    c.ok(r.mode.layout.strip.w > 0, "a menu is open: the strip stays")
    var row = row_at(r, 1)
    r.tap(row[0], row[1])
    c.ok(r.mode.clipboard == box and r.mode.pop == Popup.closed, "複製: the clipboard holds the box")
    g = ground_pixel(r)
    r.press(g[0], g[1], 700)
    c.ok(r.mode.pop == Popup.body and r.mode.menu_body == hs[0], "long press on the ground: the ground's menu")
    var n3 = len(r.mode.ed.world.bodies())
    row = row_at(r, 2)
    r.tap(row[0], row[1])
    last = r.mode.journal.lines[len(r.mode.journal.lines) - 1]
    var copy = r.mode.ed.world.bodies()[len(r.mode.ed.world.bodies()) - 1]
    var src = body_record(r.mode.ed.world, box)
    var dst = body_record(r.mode.ed.world, copy)
    c.ok(len(r.mode.ed.world.bodies()) == n3 + 1 and has(last, "duplicate_body " + String(box) + " "), "貼上: one duplicate_body line (" + last + ")")
    c.ok(dst.size[0] == src.size[0] and dst.size[1] == src.size[1] and dst.rot.y == src.rot.y and dst.rot.w == src.rot.w and dst.mass == src.mass, "the copy keeps the shape, rotation and mass")
    c.ok(abs(Float64(dst.pos[1]) - 0.5) < 1e-6, "the copy stands on the ground")
    r.tap(undo[0], undo[1])
    c.ok(len(r.mode.ed.world.bodies()) == n3, "復原: the copy is gone in one step")
    # 放 <asset> from empty space's menu (no body under the finger, the ground plane beyond the ground box)
    var e = empty_pixel(r)
    r.press(e[0], e[1], 700)
    c.ok(r.mode.pop == Popup.space, "long press where no body is: empty space's menu")
    row = row_at(r, 1)
    r.tap(row[0], row[1])
    c.ok(len(r.mode.ed.world.bodies()) == n3 + 1 and has(r.mode.journal.lines[len(r.mode.journal.lines) - 1], "add_sphere"), "放球 from empty space's menu: a ball")
    r.tap(undo[0], undo[1])
    # delete from the menu, undo, then delete again: paste of a deleted body is refused
    bp = r.screen_of(box)
    r.press(bp[0], bp[1], 700)
    row = row_at(r, 3)
    r.tap(row[0], row[1])
    c.ok(not r.mode.ed.world.is_alive(box), "刪除: the box is gone")
    r.tap(undo[0], undo[1])
    c.ok(r.mode.ed.world.is_alive(box), "復原: it is back with the same handle")
    _ = r.mode.line("delete_body " + String(box))
    r.frame()
    var n4 = len(r.mode.ed.world.bodies())
    r.press(g[0], g[1], 700)
    r.frame()
    var lines = len(r.mode.journal.lines)
    row = row_at(r, 2)
    r.tap(row[0], row[1])
    c.ok(len(r.mode.ed.world.bodies()) == n4 and len(r.mode.journal.lines) == lines, "貼上 of a deleted body: disabled, nothing happens")
    c.ok(not r.mode.line("duplicate_body " + String(box) + " 0 1 0"), "duplicate_body of a deleted body is refused")
    # the filter; the menu is still open after a row that is off, and beside it a button of the bars only closes it
    var f = center(r.mode.layout.top[TOP_FILTER])
    r.tap(f[0], f[1])
    c.ok(r.mode.pop == Popup.closed and not r.mode.panel_open, "the eye beside an open menu: the menu closes")
    r.tap(f[0], f[1])
    c.ok(r.mode.panel_open and r.mode.page == Page.filter, "the eye: 顯示與鎖定 in the panel")
    # each kind has two switches, 鎖住 and 隱藏 (`filter_rects`: two per kind); neither is 可選
    # 動態 (row 1) locked: a tap on the tallest box picks what is behind it, never a dynamic body
    var fl = center(r.mode.filter_rects[2])
    r.tap(fl[0], fl[1])
    c.ok(r.mode.filter[1] == Visibility.lock, "動態 → 鎖住")
    var draw_all = len(r.mode.scene())
    tp = r.screen_of(hs[4])
    var cl = center(r.mode.layout.close)
    r.tap(cl[0], cl[1])
    r.tap(tp[0], tp[1])
    var picked_dynamic = False
    for h in r.mode.ed.selection:
        picked_dynamic = picked_dynamic or not body_record(r.mode.ed.world, h).is_static
    c.ok(not picked_dynamic, "動態 locked: a tap on a box does not pick it")
    c.ok(draw_all == len(r.mode.ed.world.bodies()), "locked bodies are still drawn (" + String(draw_all) + ")")
    # 靜態 (row 0) hidden: not drawn; the selected ground is let go
    r.tap(f[0], f[1])
    _ = r.mode.line("select " + String(hs[0]))
    r.frame()
    var fh = center(r.mode.filter_rects[1])
    r.tap(fh[0], fh[1])
    r.frames(2)
    c.ok(r.mode.filter[0] == Visibility.hide and len(r.mode.scene()) == len(r.mode.ed.world.bodies()) - 1, "靜態 → 隱藏: the ground is not drawn")
    c.ok(len(r.mode.ed.selection) == 0, "the selected ground is let go")
    r.tap(fh[0], fh[1])  # a second tap turns a switch off
    r.tap(fl[0], fl[1])
    c.ok(r.mode.filter[0] == Visibility.pick and r.mode.filter[1] == Visibility.pick, "both back to 可選")
    cl = center(r.mode.layout.close)
    r.tap(cl[0], cl[1])
    # 暫停: not there until play; while playing the world stops
    c.ok(r.mode.layout.top[TOP_FREEZE].w == 0, "暫停 before play: not shown")
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    r.frame()
    var fz = center(r.mode.layout.top[TOP_FREEZE])
    r.tap(fz[0], fz[1])
    var t0 = r.mode.ed.world.tick
    r.frames(10)
    c.ok(r.mode.frozen and r.mode.ed.world.tick == t0, "暫停 while playing: no tick for 10 frames")
    r.tap(fz[0], fz[1])
    var t1 = r.mode.ed.world.tick
    r.frames(10)
    c.ok(r.mode.ed.world.tick == t1 + 10, "暫停 again: 10 ticks in 10 frames")
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing and not r.mode.frozen, "停止: not playing, not frozen")
    # 更多: hide the strip, then left-hand mode
    var more = center(r.mode.layout.top[TOP_MORE])
    r.tap(more[0], more[1])
    c.ok(r.mode.pop == Popup.more and r.mode.popup.x + r.mode.popup.w <= 844.01, "更多: the menu, inside the window")
    r.frame()
    menu_tap(r, "隱藏形狀列")
    r.frame()
    c.ok(r.mode.strip_hidden and r.mode.layout.strip.w == 0 and r.mode.layout.scene.x + r.mode.layout.scene.w == 844, "隱藏形狀列: the scene reaches the right edge")
    r.tap(more[0], more[1])
    r.frame()
    menu_tap(r, "工具列放右邊")
    r.frame()
    c.ok(r.mode.mirror and r.mode.layout.rail.x + r.mode.layout.rail.w == 844, "工具列放右邊: the rail at the right edge")
    play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    c.ok(r.mode.ed.playing and play[0] > 700, "the mirrored 試玩 (x " + String(play[0]) + ") plays")
    r.tap(play[0], play[1])
    more = center(r.mode.layout.top[TOP_MORE])
    r.tap(more[0], more[1])
    c.ok(r.mode.popup.x >= 0 and r.mode.popup.x + r.mode.popup.w <= 844.01, "mirrored 更多 menu inside the window")
    r.frame()
    menu_tap(r, "顯示形狀列")
    r.frame()
    c.ok(r.mode.layout.strip.w > 0 and r.mode.layout.strip.x == 0, "顯示形狀列 in left-hand mode: the strip at the left edge")
    # a long press in left-hand mode: the menu stays inside the scene
    g = ground_pixel(r)
    r.press(g[0], g[1], 700)
    var pp = r.mode.popup
    var sc = r.mode.layout.scene
    c.ok(r.mode.pop == Popup.body and pp.x >= sc.x - 0.01 and pp.x + pp.w <= sc.x + sc.w + 0.01, "left-hand mode: a menu inside the scene")
    # portrait closes a menu
    r.w = 390
    r.h = 844
    r.frame()
    c.ok(r.mode.pop == Popup.closed and r.mode.popup.w == 0, "portrait closes the menu")
    r.w = 844
    r.h = 390
    r.frames(2)


def curve_module(mut c: Check) raises:
    print("module, step 10a: the curve page")
    var r = Run()
    r.frames(2)
    more_tap(r, "路徑")
    c.ok(r.mode.page == Page.curve and r.mode.panel_open and r.mode.page != Page.help, "更多 > 路徑 opens the page")
    r.frames(2)
    c.ok(len(r.mode.curve_rects) == 9 and r.mode.curve_rects[2].w == 0 and r.mode.curve_rects[5].w == 0 and r.mode.curve_rects[8].h == r.mode.layout.content.h and drawn_has(r, "沒有點"),
        "no point yet: the plot over the whole page says so, no value and no - / +")
    var k = r.mode.layout.k
    _ = r.mode.line("curve_add 0 0 0")
    r.frames(2)
    var small = 0
    for i in range(8):
        var b = r.mode.curve_rects[i]
        if b.w < 55 * k or b.h < 55 * k:
            small += 1
    c.ok(small == 0 and not drawn_has(r, "沒有點"), "with a point its 8 buttons are at least 55 x 55 dp (" + String(small) + " smaller)")
    _ = r.mode.line("curve_add 4 0 0")
    _ = r.mode.line("curve_add 4 1 4")
    r.frames(2)
    c.ok(len(r.mode.ed.curve) == 3, "three points from the command line show on the page")
    # 新增點: after the chosen point (the first), at the midpoint of it and the next
    var add = center(r.mode.curve_rects[0])
    r.tap(add[0], add[1])
    c.ok(len(r.mode.ed.curve) == 4 and r.mode.curve_sel == 1, "新增點: a point at index 1, chosen")
    c.ok(r.mode.ed.curve[1][0] == Real(2) and r.mode.ed.curve[1][2] == Real(0), "新增點: halfway between its neighbours")
    # a finger on a point drags it: one undo step, the height stays
    var plot = r.mode.curve_rects[8]
    var s = to_plot(r.mode.curve_view, plot, r.mode.ed.curve[2])
    var before = r.mode.ed.curve[2]
    drag(r, s[0], s[1], s[0] + 30, s[1] + 20)
    var after = r.mode.ed.curve[2]
    var ppm = Float32(r.mode.curve_view.px_per_m)
    c.ok(abs(Float32(after[0] - before[0]) - 30 / ppm) < 0.02 and abs(Float32(after[2] - before[2]) - 20 / ppm) < 0.02, "dragging a point moves it by the finger's distance in metres")
    c.ok(after[1] == before[1], "the drag keeps the point's height")
    c.ok(r.mode.curve_sel == 2, "the dragged point is the chosen one")
    var s2 = to_plot(r.mode.curve_view, plot, after)
    drag(r, s2[0], s2[1], s2[0] - 10, s2[1] - 10)
    r.key("KeyZ", ctrl=True)
    c.ok(r.mode.ed.curve[2] == after, "two drags of one point are two undo steps: one Ctrl+Z undoes only the second")
    r.key("KeyZ", ctrl=True)
    c.ok(r.mode.ed.curve[2] == before, "the next Ctrl+Z undoes the first drag")
    # nudging without a drag: axis x, step 0.5 (one button, a tap takes the next step), then +
    var steps_seen = String()
    for _ in range(3):
        steps_seen += String(r.mode.curve_step)
        var sb = center(r.mode.curve_rects[7])
        r.tap(sb[0], sb[1])
        r.frame()
    c.ok(steps_seen == "120" and r.mode.curve_step == 1, "步距: 0.5, 0.1, 1 and 0.5 again (" + steps_seen + ")")
    var plus = center(r.mode.curve_rects[6])
    r.tap(plus[0], plus[1])
    c.ok(r.mode.ed.curve[2][0] == before[0] + Real(0.5), "+ moves the chosen point 0.5 m along x")
    var axis = center(r.mode.curve_rects[4])
    r.tap(axis[0], axis[1])
    var minus = center(r.mode.curve_rects[5])
    r.tap(minus[0], minus[1])
    c.ok(r.mode.ed.curve[2][2] == before[2] - Real(0.5), "the z cell, then -: moves it -0.5 m")
    # a tap on a point chooses it
    var p_first = to_plot(r.mode.curve_view, plot, r.mode.ed.curve[0])
    r.tap(p_first[0], p_first[1])
    c.ok(r.mode.curve_sel == 0, "a tap on the first point chooses it")
    # 刪除
    var rem = center(r.mode.curve_rects[1])
    r.tap(rem[0], rem[1])
    c.ok(len(r.mode.ed.curve) == 3 and r.mode.curve_sel == 0, "刪除: the chosen point is gone")
    # while playing nothing edits
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    r.frames(2)
    c.ok(r.mode.ed.playing, "play")
    add = center(r.mode.curve_rects[0])
    r.tap(add[0], add[1])
    c.ok(len(r.mode.ed.curve) == 3, "while playing, 新增點 does nothing")
    r.tap(play[0], play[1])
    r.frames(2)
    # a point a million kilometres away: the page still draws and the other points stay pickable
    _ = r.mode.line("curve_add 1000000000000 0 5")
    r.frames(2)
    c.ok(len(r.mode.ed.curve) == 4 and r.mode.page == Page.curve, "a point at 1e12 m: the page stays open")
    var v = fit_view(r.mode.ed.curve, plot)
    c.ok(v.px_per_m > 0 and v.px_per_m < 1e9, "the view ignores the far point (" + String(v.px_per_m) + " px/m)")
    var p0 = to_plot(v, plot, r.mode.ed.curve[3])
    c.ok(p0[0] >= plot.x and p0[0] <= plot.x + plot.w and p0[1] >= plot.y and p0[1] <= plot.y + plot.h, "the far point is drawn on the plot's edge")
    # Esc and the 關 button close it; a second open from the menu toggles
    r.key("Escape")
    c.ok(r.mode.page != Page.curve and not r.mode.panel_open, "Esc closes the page")
    # a storm of taps over the page: nothing raises, every undo still works
    var m = Run()
    m.frames(2)
    m.mode.open_curve()
    m.frames(2)
    var seed = 777
    for i in range(300):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var x = Float32(m.mode.layout.panel.x) + Float32(seed % 347)
        var y = Float32(60 + (seed // 400) % 320)
        m.tap(x, y)
    c.ok(len(m.mode.ed.curve) >= 0, "300 random taps over the panel: no error, " + String(len(m.mode.ed.curve)) + " points made")
    for i in range(400):
        m.key("KeyZ", ctrl=True)
    c.ok(len(m.mode.ed.curve) == 0, "400 undos: the curve is empty again (" + String(len(m.mode.ed.curve)) + " points)")


def bring(mut r: Run, i: Int) raises -> Tuple[Float32, Float32]:
    """The middle of graph row `i`, after dragging the list until the whole row is inside the scrolling area."""
    var k = r.mode.layout.k
    var content = r.mode.layout.content
    var bottom = content.y + content.h - 62 * k  # above the bottom button row
    var top = r.mode.layout.close.y + r.mode.layout.close.h - 0.5
    for _ in range(12):
        var row = r.mode.graph_rows[i]
        if row.y + row.h <= bottom and row.y >= top:
            break
        var x = content.x + content.w / 2
        if row.y + row.h > bottom:
            drag(r, x, bottom - 10 * k, x, bottom - 90 * k, steps=8)
        else:
            drag(r, x, top + 10 * k, x, top + 90 * k, steps=8)
    return center(r.mode.graph_rows[i])


def graph_module(mut c: Check) raises:
    print("module, step 10b: the node graph page")
    var r = Run()
    r.frames(2)
    more_tap(r, "節點圖")
    c.ok(r.mode.page == Page.graph and r.mode.panel_open and r.mode.page != Page.curve and r.mode.graph_mode == GraphMode.list, "更多 > 節點圖 opens the graph page on its list")
    r.frames(2)
    var k = r.mode.layout.k
    # no type yet: 節點 is off, 選擇類型 lists the types
    var btn = r.mode.graph_buttons.copy()
    c.ok(len(btn) == 2, "the list has two buttons: 節點 and 選擇類型")
    var ty = center(btn[1])
    r.tap(ty[0], ty[1])
    c.ok(r.mode.graph_mode == GraphMode.types and len(r.mode.graph_rows) >= 1, "選擇類型 lists the registered types")
    var row0 = center(r.mode.graph_rows[0])
    r.tap(row0[0], row0[1])
    c.ok(r.mode.ed.graph.type_name == "animation" and r.mode.graph_mode == GraphMode.list, "the first type, animation, is set (graph_type) and the list is back")
    # add: clip, clip, blend2, output
    var kinds = List[Int]()
    kinds.append(0)
    kinds.append(0)
    kinds.append(1)
    kinds.append(4)
    for ki in kinds:
        btn = r.mode.graph_buttons.copy()
        var add = center(btn[0])
        r.tap(add[0], add[1])
        c.ok(r.mode.graph_mode == GraphMode.kind, "節點 lists the kinds")
        var kr = bring(r, ki)
        r.tap(kr[0], kr[1])
        c.ok(r.mode.graph_mode == GraphMode.node, "a kind adds the node and opens its page")
        var back = center(r.mode.graph_buttons[0])
        r.tap(back[0], back[1])
    c.ok(len(r.mode.ed.graph.nodes) == 4 and r.mode.ed.graph.nodes[2].kind == "blend2" and r.mode.ed.graph.nodes[3].id == 3, "four nodes: 2 clips, a blend, the output (ids 0..3)")
    # wire the blend (node 2): a <- 0.out, b <- 1.out
    var n2 = center(r.mode.graph_rows[2])
    r.tap(n2[0], n2[1])
    c.ok(r.mode.graph_mode == GraphMode.node and r.mode.graph_sel == 2, "a row opens that node")
    var in_a = center(r.mode.graph_rows[0])
    r.tap(in_a[0], in_a[1])
    c.ok(r.mode.graph_mode == GraphMode.source and len(r.mode.graph_rows) == 3, "an input lists 不接 and the two clips (" + String(len(r.mode.graph_rows)) + " rows)")
    var pick = center(r.mode.graph_rows[1])
    r.tap(pick[0], pick[1])
    c.ok(source_text(r.mode.ed.graph, 2, "a") == "0.out" and r.mode.graph_mode == GraphMode.node, "a source row wires it (graph_wire) and returns to the node")
    in_a = center(r.mode.graph_rows[1])
    r.tap(in_a[0], in_a[1])
    pick = center(r.mode.graph_rows[2])
    r.tap(pick[0], pick[1])
    c.ok(source_text(r.mode.ed.graph, 2, "b") == "1.out", "b is fed by 1.out")
    # rewiring a is one undo step
    var steps = len(r.mode.ed.order)
    in_a = center(r.mode.graph_rows[0])
    r.tap(in_a[0], in_a[1])
    pick = center(r.mode.graph_rows[2])
    r.tap(pick[0], pick[1])
    c.ok(source_text(r.mode.ed.graph, 2, "a") == "1.out" and len(r.mode.ed.order) == steps + 1, "rewiring a to 1.out: one step")
    r.key("KeyZ", ctrl=True)
    c.ok(source_text(r.mode.ed.graph, 2, "a") == "0.out", "one Ctrl+Z puts 0.out back")
    # 不接
    in_a = center(r.mode.graph_rows[0])
    r.tap(in_a[0], in_a[1])
    pick = center(r.mode.graph_rows[0])
    r.tap(pick[0], pick[1])
    c.ok(source_text(r.mode.ed.graph, 2, "a") == "—", "不接 disconnects")
    r.key("KeyZ", ctrl=True)
    # a parameter: unset, a tap sets 0, then - and + nudge by 0.1
    var wrow = r.mode.graph_rows[2]
    var wc = center(wrow)
    r.tap(wc[0], wc[1])
    c.ok(param_value(r.mode.ed.graph, 2, "weight") == "0", "an unset parameter: a tap sets 0")
    r.frames(2)
    var plus = center(r.mode.graph_buttons[1])
    r.tap(plus[0], plus[1])
    r.tap(plus[0], plus[1])
    c.ok(param_value(r.mode.ed.graph, 2, "weight") == "0.2", "+ twice: 0.2 without float noise (" + param_value(r.mode.ed.graph, 2, "weight") + ")")
    var minus = center(r.mode.graph_buttons[0])
    r.tap(minus[0], minus[1])
    c.ok(param_value(r.mode.ed.graph, 2, "weight") == "0.1", "- once: 0.1 (" + param_value(r.mode.ed.graph, 2, "weight") + ")")
    # the output, and the graph is valid
    var back = center(r.mode.graph_buttons[2])
    r.tap(back[0], back[1])
    var n3 = center(r.mode.graph_rows[3])
    r.tap(n3[0], n3[1])
    var pose = center(r.mode.graph_rows[0])
    r.tap(pose[0], pose[1])
    var from_blend = r.mode.graph_rows[3]
    c.ok(len(r.mode.graph_rows) == 4, "the output's pose takes 2 clips and the blend, and 不接 (" + String(len(r.mode.graph_rows)) + " rows)")
    pick = center(r.mode.graph_rows[3])
    r.tap(pick[0], pick[1])
    c.ok(len(StandardGraphs.problems(r.mode.ed.graph)) == 0, "the graph built by taps has no problems")
    # every button and row the page drew is at least 55 dp tall
    var small = 0
    for rr in r.mode.graph_buttons:
        if rr.h < 55 * k:
            small += 1
    for rr in r.mode.graph_rows:
        if rr.h < 55 * k:
            small += 1
    c.ok(small == 0, "rows and buttons at least 55 dp tall (" + String(small) + " smaller)")
    # a node deleted from its page
    back = center(r.mode.graph_buttons[0])
    r.tap(back[0], back[1])
    var n0 = center(r.mode.graph_rows[0])
    r.tap(n0[0], n0[1])
    var rm = center(r.mode.graph_buttons[1])
    r.tap(rm[0], rm[1])
    c.ok(r.mode.ed.graph.node_index(0) < 0 and r.mode.graph_mode == GraphMode.list and len(r.mode.ed.graph.nodes) == 3, "刪除節點 removes node 0 and its edges, and the list is back")
    r.key("KeyZ", ctrl=True)
    c.ok(r.mode.ed.graph.node_index(0) >= 0, "one undo brings it back")
    # undo while a node's page is open: the page falls back to the list
    var nn = center(r.mode.graph_rows[3])
    r.tap(nn[0], nn[1])
    c.ok(r.mode.graph_mode == GraphMode.node, "node page open")
    for _ in range(40):
        r.key("KeyZ", ctrl=True)
    r.frames(2)
    c.ok(r.mode.graph_mode == GraphMode.list and len(r.mode.ed.graph.nodes) == 0, "after undoing every step the node is gone and the page shows the list")
    # play blocks edits
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    r.frames(2)
    var before = len(r.mode.ed.graph.nodes)
    var ab = center(r.mode.graph_buttons[0])
    r.tap(ab[0], ab[1])
    c.ok(len(r.mode.ed.graph.nodes) == before and r.mode.graph_mode == GraphMode.list, "while playing, 節點 does nothing")
    r.tap(play[0], play[1])
    r.frames(2)
    # a long graph: 80 nodes in a chain, the list scrolls, a row far down opens that node
    var big = Run()
    big.frames(2)
    _ = big.mode.line("graph_type animation")
    for i in range(80):
        _ = big.mode.line("graph_add " + String(i) + " blend2")
    for i in range(79):
        _ = big.mode.line("graph_wire " + String(i) + ".out " + String(i + 1) + ".a")
    big.mode.open_graph()
    big.frames(3)
    var seen = len(big.mode.graph_rows)
    c.ok(seen == 80, "80 rows are laid out (" + String(seen) + ")")
    var panel = big.mode.layout.content
    var first = big.mode.graph_rows[0]
    drag(big, panel.x + panel.w / 2, panel.y + panel.h * 0.8, panel.x + panel.w / 2, panel.y + 30)
    c.ok(big.mode.graph_rows[0].y < first.y - 20, "a vertical drag scrolls the list (" + String(first.y - big.mode.graph_rows[0].y) + " px)")
    var vis = 0
    for rr in big.mode.graph_rows:
        if rr.y >= panel.y + 30 and rr.y + rr.h <= panel.y + panel.h - 56 * k:
            vis += 1
    c.ok(vis >= 2, "rows are visible after scrolling (" + String(vis) + ")")
    # a storm of taps and drags over the page, then undo everything: no error, an empty graph
    var m = Run()
    m.frames(2)
    m.mode.open_graph()
    _ = m.mode.line("graph_type animation")
    m.frames(2)
    var seed = 4242
    for i in range(1500):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var x = Float32(m.mode.layout.panel.x) + Float32(seed % 347)
        var y = Float32(60 + (seed // 400) % 320)
        var targets = len(m.mode.graph_rows) + len(m.mode.graph_buttons)
        if (seed // 4096) % 4 != 0 and targets > 0:  # three taps in four go to a row or a button the page drew
            var pick = (seed // 65536) % targets
            var rc = m.mode.graph_rows[pick] if pick < len(m.mode.graph_rows) else m.mode.graph_buttons[pick - len(m.mode.graph_rows)]
            x = rc.x + rc.w / 2
            y = rc.y + rc.h / 2
        if i % 11 == 0:
            drag(m, x, y, x, y - Float32(seed % 120))
        else:
            m.tap(x, y)
    var made = len(m.mode.ed.graph.nodes)
    c.ok(made >= 1, "1500 taps on the page's own rows and buttons, some drags: no error, " + String(made) + " nodes, " + String(len(m.mode.ed.graph.edges)) + " edges made")
    for i in range(900):
        m.key("KeyZ", ctrl=True)
    c.ok(len(m.mode.ed.graph.nodes) == 0, "900 undos: the graph is empty again (" + String(len(m.mode.ed.graph.nodes)) + " nodes)")


def big_list(mut c: Check) raises:
    print("10000 bodies")
    var r = Run()
    for i in range(10000):
        _ = r.mode.line("add_box " + String(i % 100) + " " + String(i // 100) + " 30 0.2 0.2 0.2 0")
    r.mode.panel_open = True
    r.mode.tab = Tab.entities
    r.frames(2)
    var t0 = perf_counter_ns()
    r.frames(10)
    var ms = Float64(perf_counter_ns() - t0) / 1e6 / 10
    t0 = perf_counter_ns()
    var page = String()
    for _ in range(10):
        page = r.mode.page_panel()
    print("    a frame with 物件 up over", len(r.mode.ed.world.bodies()), "bodies:", ms, "ms, and what the page gets", Float64(perf_counter_ns() - t0) / 1e6 / 10, "ms")
    c.ok(has(page, '"count":10007,') and page.byte_length() < 10000, "物件: 10007 bodies, only the rows near those in view go to the page (" + String(page.byte_length()) + " bytes)")
    r.mode.panel_open = False
    r.mode.tool = Tool.brush
    r.frames(2)
    var g = ground_pixel(r)
    var n = len(r.mode.ed.world.bodies())
    var t1 = perf_counter_ns()
    r.tap(g[0], g[1])
    var ms2 = Float64(perf_counter_ns() - t1) / 1e6
    print("    a brush tap among", n, "bodies, 21 frames with it:", ms2, "ms")
    c.ok(len(r.mode.ed.world.bodies()) == n + 1, "a brush tap among 10007 bodies places one")
    var t2 = perf_counter_ns()
    var hits = r.mode.hits_at(g[0], g[1])
    print("    one ray against", n + 1, "bodies:", Float64(perf_counter_ns() - t2) / 1e6, "ms,", len(hits), "hits")


def drag(mut r: Run, x0: Float32, y0: Float32, x1: Float32, y1: Float32, steps: Int = 12, id: Int = 1) raises:
    """One finger from (x0, y0) to (x1, y1) over `steps` frames, then lifted."""
    r.queue.record(id, TouchPhase.down, Float64(x0), Float64(y0), Float64(r.queue.now_ms()) + 2)
    r.frame()
    for i in range(1, steps + 1):
        var f = Float32(i) / Float32(steps)
        r.queue.record(id, TouchPhase.move, Float64(x0 + (x1 - x0) * f), Float64(y0 + (y1 - y0) * f), Float64(r.queue.now_ms()) + 2)
        r.frame()
    r.queue.record(id, TouchPhase.up, Float64(x1), Float64(y1), Float64(r.queue.now_ms()) + 2)
    r.frames(20)


def drawn_has(r: Run, part: String) -> Bool:
    for cmd in r.mode.drawn.cmds:
        if part in cmd.text_of():
            return True
    return False


def shown(r: Run, rect: Rect) -> Bool:
    """`rect` is drawn whole on the panel, under its top row and inside the safe area (not scrolled away)."""
    var lay = r.mode.layout.copy()
    var y = lay.close.y + lay.close.h
    return rect.w > 0 and inside(rect, Rect(lay.panel.x, y, lay.panel.w, lay.content.y + lay.content.h - y))


def number_after(text: String, key: String, start: Int = 0) raises -> Float64:
    """The number that follows `key` in JSON text, from byte `start` on."""
    var at = text.find(key, start)
    if not at:
        raise Error("no " + key + " in " + text)
    var i = at.value() + key.byte_length()
    var bytes = text.as_bytes()
    var word = String()
    while i < len(bytes) and chr(Int(bytes[i])) not in ",]}":
        word += chr(Int(bytes[i]))
        i += 1
    return atof(word)


def field_range(mut r: Run, key: String) raises -> Tuple[Float64, Float64]:
    """The smallest and the largest value of one field over the selection, as the page gets them."""
    var text = r.mode.page_panel()
    var at = text.find('"key":"' + key + '"')
    if not at:
        raise Error("no field " + key)
    return (number_after(text, '"lo":', at.value()), number_after(text, '"hi":', at.value()))


def send(mut r: Run, line: String) raises:
    """A line from the page's 屬性 tab: queued, run at the end of the frame."""
    r.mode.ed.request(line)
    r.frame()


def multi_select(mut c: Check) raises:
    print("module, step 4")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    var mq = center(r.mode.layout.rail_buttons[RAIL_MARQUEE])
    r.tap(mq[0], mq[1])
    c.ok(r.mode.tool == Tool.marquee, "框選 on the rail: the marquee tool")
    # a box around the dynamic boxes, from where they are drawn
    var x0 = Float32(1e9)
    var y0 = Float32(1e9)
    var x1 = Float32(-1e9)
    var y1 = Float32(-1e9)
    for i in range(1, len(hs)):
        var p = r.screen_of(hs[i])
        x0 = min(x0, p[0])
        y0 = min(y0, p[1])
        x1 = max(x1, p[0])
        y1 = max(y1, p[1])
    var sc = r.mode.layout.scene
    x0 = max(x0 - 12, sc.x + 2)
    y0 = max(y0 - 12, sc.y + 72)  # below the top row
    x1 = min(x1 + 12, sc.x + sc.w - 2)
    y1 = min(y1 + 12, sc.y + sc.h - 2)
    var want = List[Int64]()
    for h in hs:
        var p = r.screen_of(h)
        if p[0] >= x0 and p[0] <= x1 and p[1] >= y0 and p[1] <= y1:
            want.append(h)
    var yaw = r.mode.cam_yaw
    var n_lines = len(r.mode.journal.lines)
    drag(r, x0, y0, x1, y1)
    var same = len(r.mode.ed.selection) == len(want)
    for h in want:
        same = same and r.mode.ed.is_selected(h)
    c.ok(same and len(want) >= 3, "a box drag selects the " + String(len(want)) + " bodies whose centers it holds (of " + String(len(hs)) + ")")
    c.ok(len(r.mode.journal.lines) == n_lines + 1 and has(r.mode.journal.lines[n_lines], "select_many "), "one select_many line (" + r.mode.journal.lines[len(r.mode.journal.lines) - 1] + ")")
    c.ok(r.mode.cam_yaw == yaw and not r.mode.box_on, "the box drag does not turn the camera; the box is gone after the finger lifts")
    c.ok(r.mode.panel_open and r.mode.tab == Tab.props, "the panel opens at 屬性")
    sc = r.mode.layout.scene
    # a tap takes a selected body out, a second tap puts it back
    var t = Int64(-1)
    var tp = (Float32(0), Float32(0))
    for h in r.mode.ed.selection:
        var p = r.screen_of(h)
        var hits = r.mode.hits_at(p[0], p[1])
        if len(hits) > 0 and hits[0].handle == h and p[0] < sc.x + sc.w - 4:
            t = h
            tp = p
            break
    c.ok(t >= 0, "a selected body is the first hit where it is drawn")
    var n_sel = len(r.mode.ed.selection)
    r.tap(tp[0], tp[1])
    c.ok(len(r.mode.ed.selection) == n_sel - 1 and not r.mode.ed.is_selected(t), "marquee tool, tap on a selected body: it leaves the selection")
    r.tap(tp[0], tp[1])
    c.ok(len(r.mode.ed.selection) == n_sel and r.mode.ed.is_selected(t), "a second tap: it is back")
    # the 屬性 tab over the selection, plus the static ground
    _ = r.mode.line("select " + String(hs[0]) + " add")
    var n = len(r.mode.ed.selection)
    r.mode.panel_open = True
    r.mode.tab = Tab.props
    r.frames(2)
    var page = r.mode.page_panel()
    c.ok(has(page, '"count":' + String(n) + ",") and has(page, '"static":true'), "屬性: " + String(n) + " bodies, one of them static")
    var x = field_range(r, "x")
    c.ok(x[0] < x[1], "x differs across the selection: " + String(x[0]) + " to " + String(x[1]))
    # + on x at step 0.1: each body 0.1 further
    var s0 = scene_hash(r.mode.ed)
    var xs = List[Float64]()
    for h in r.mode.ed.selection:
        xs.append(body_field(body_record(r.mode.ed.world, h), "x"))
    send(r, "nudge_body x 0.10")
    var each = True
    for i in range(len(r.mode.ed.selection)):
        each = each and abs(body_field(body_record(r.mode.ed.world, r.mode.ed.selection[i]), "x") - xs[i] - 0.1) < 1e-5
    c.ok(each and last_line(r) == "nudge_body x 0.10", "+ on x: every selected body 0.1 further, one line")
    var after = field_range(r, "x")
    c.ok(abs(after[0] - x[0] - 0.1) < 1e-5 and abs(after[1] - x[1] - 0.1) < 1e-5, "and the page gets the new range")
    var undo = center(r.mode.layout.rail_buttons[RAIL_UNDO])
    r.tap(undo[0], undo[1])
    c.ok(scene_hash(r.mode.ed) == s0, "復原 once: all of them back")
    # 種類 靜態 on the mixed selection, then back
    var kinds = field_range(r, "static")
    send(r, "set_body static 1")
    var all_static = True
    for h in r.mode.ed.selection:
        all_static = all_static and body_record(r.mode.ed.world, h).is_static
    var now = field_range(r, "static")
    c.ok(kinds[0] == 0 and kinds[1] == 1 and now[0] == 1 and now[1] == 1 and all_static and len(r.mode.ed.selection) == n, "靜態: every selected body static, the same handles")
    r.tap(undo[0], undo[1])
    c.ok(scene_hash(r.mode.ed) == s0, "復原: the kinds as they were")
    var fr = List[Float64]()
    for h in r.mode.ed.selection:
        fr.append(body_value(r.mode.ed.world, h, "friction"))
    send(r, "nudge_body friction 0.05")
    each = True
    for i in range(len(r.mode.ed.selection)):
        each = each and abs(body_value(r.mode.ed.world, r.mode.ed.selection[i], "friction") - fr[i] - 0.05) < 1e-5
    c.ok(each, "+ on 摩擦: every selected body 0.05 more")
    # restitution at 1 on one body: the page sees the end of the range, and turns + off
    send(r, "set_body restitution 1 " + String(r.mode.ed.selection[0]))
    page = r.mode.page_panel()
    var rest = field_range(r, "restitution")
    c.ok(rest[0] < 1 and rest[1] == 1 and number_after(page, '"most":', page.find('"key":"restitution"').value()) == 1, "彈性 with one body at 1: the range reaches the most a body may have")
    # a box over empty sky selects nothing
    r.mode.panel_open = False
    r.frames(2)
    sc = r.mode.layout.scene
    drag(r, sc.x + sc.w - 90, sc.y + 72, sc.x + sc.w - 20, sc.y + 110)
    c.ok(len(r.mode.ed.selection) == 0 and has(r.mode.clicks[len(r.mode.clicks) - 1], "box 0"), "a box with no body center inside: an empty selection")


def play_module(mut c: Check) raises:
    print("module, step 5a")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    var s0 = scene_hash(r.mode.ed)
    var w0 = r.mode.ed.world.hash()
    # T18: play, + on x of the top box (the page pins it first), stop, keep
    var tp = r.screen_of(hs[4])
    r.tap(tp[0], tp[1])
    var picked = r.mode.ed.selection[0]
    c.ok(r.mode.panel_open and len(r.mode.ed.selection) == 1, "a tap on a box: selected, 屬性 open")
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    c.ok(r.mode.ed.playing and r.mode.layout.timeline.w > 0 and has(r.mode.page_panel(), '"playing":true'), "試玩: playing, the timeline along the scene's bottom, 屬性 told")
    var x_before = body_value(r.mode.ed.world, picked, "x")
    send(r, "nudge_body x 0.50")
    var tuned = 0
    for l in r.mode.journal.lines:
        tuned += Int(l == "nudge_body x 0.50")
    c.ok(tuned == 1 and len(r.mode.ed.play_tunes) == 1, "+ on x while playing: one nudge_body x 0.50, kept as a play change")
    c.ok(abs(r.mode.ed.play_tunes[0].value - x_before - 0.5) < 0.05, "the running box moved 0.5 in x (" + String(x_before) + " -> " + String(r.mode.ed.play_tunes[0].value) + ")")
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing and r.mode.pop == Popup.keep and drawn_has(r, "保留 1 個改動"), "停止: the world back, 保留 1 個改動 offered")
    c.ok(r.mode.ed.world.hash() == w0, "停止: the world hash from before play")
    var offered = r.mode.ed.kept[0].value
    var keep = row_at(r, 0)
    r.tap(keep[0], keep[1])
    c.ok(body_value(r.mode.ed.world, picked, "x") == offered and has(r.mode.journal.lines[len(r.mode.journal.lines) - 1], "keep_tuned"), "保留: keep_tuned, the box at the x play gave it")
    var undo = center(r.mode.layout.rail_buttons[RAIL_UNDO])
    r.tap(undo[0], undo[1])
    c.ok(scene_hash(r.mode.ed) == s0, "復原: the scene from before play")
    # 捨棄
    r.tap(play[0], play[1])
    send(r, "nudge_body x 0.50")
    r.tap(play[0], play[1])
    var drop = row_at(r, 1)
    r.tap(drop[0], drop[1])
    c.ok(r.mode.pop == Popup.closed and len(r.mode.ed.kept) == 0 and scene_hash(r.mode.ed) == s0, "捨棄: nothing kept, the scene as before")
    # T19: 從這裡試玩 on a box, orbit and select another while playing, stop: camera and selection back
    r.mode.panel_open = False
    r.frames(2)
    var yaw0 = r.mode.cam_yaw
    var tgt0 = r.mode.cam_target
    var bp = r.screen_of(hs[3])
    r.press(bp[0], bp[1], 700)
    r.frame()
    var sel0 = r.mode.ed.selection.copy()
    c.ok(r.mode.pop == Popup.body and len(sel0) == 1 and sel0[0] == hs[3], "long press on a box: it is selected and its menu opens")
    var rows = 5 if len(r.mode.popup_hits) >= 2 else 4
    var from_here = row_at(r, rows)
    r.tap(from_here[0], from_here[1])
    var at = body_record(r.mode.ed.world, hs[3]).pos
    c.ok(r.mode.ed.playing and abs(Float64(r.mode.cam_target[0] - at[0])) < 1e-6 and abs(Float64(r.mode.cam_target[2] - at[2])) < 1e-6, "從這裡試玩: playing, the camera turned to the box")
    var sc = r.mode.layout.scene
    drag(r, sc.x + 100, sc.y + 150, sc.x + 220, sc.y + 170)
    var other = r.screen_of(hs[1])
    r.tap(other[0], other[1])
    c.ok(r.mode.cam_yaw != yaw0, "orbit while playing")
    r.tap(play[0], play[1])
    var same_sel = len(r.mode.ed.selection) == len(sel0)
    for i in range(len(sel0)):
        same_sel = same_sel and r.mode.ed.selection[i] == sel0[i]
    c.ok(r.mode.cam_yaw == yaw0 and r.mode.cam_target[0] == tgt0[0] and r.mode.cam_target[2] == tgt0[2] and same_sel, "停止: the camera and the selection from before play")
    # long press on open ground: 從這裡試玩 there
    var e = empty_pixel(r)
    r.press(e[0], e[1], 700)
    c.ok(r.mode.pop == Popup.space and drawn_has(r, "從這裡試玩"), "long press on open ground: 從這裡試玩 in the menu")
    var fh = row_at(r, 2)
    r.tap(fh[0], fh[1])
    c.ok(r.mode.ed.playing, "從這裡試玩 on the ground: playing")
    r.tap(play[0], play[1])
    # the timeline: 120 frames, then a drag back to the middle; play holds while the finger is on it
    r.tap(play[0], play[1])
    var f0 = r.mode.ed.play_frame
    var seen = List[UInt64]()  # seen[i]: the world at play frame f0 + i
    seen.append(r.mode.ed.world.hash())
    for _ in range(120):
        r.frame()
        seen.append(r.mode.ed.world.hash())
    var pf = r.mode.ed.play_frame
    var tl = r.mode.layout.timeline
    c.ok(tl.w > 200 and tl.y + tl.h <= 390.01 and tl.x >= r.mode.layout.scene.x, "the timeline is inside the scene (" + String(tl.x) + ", " + String(tl.y) + ", " + String(tl.w) + " x " + String(tl.h) + ")")
    var bar_x = tl.x + 108
    var bar_w = tl.w - 130
    var n_lines = len(r.mode.journal.lines)
    r.queue.record(7, TouchPhase.down, Float64(bar_x + bar_w - 1), Float64(tl.y + tl.h / 2), Float64(r.queue.now_ms()) + 2)
    r.frame()
    for i in range(1, 11):
        r.queue.record(7, TouchPhase.move, Float64(bar_x + bar_w - 1 - Float32(i) * bar_w / 20), Float64(tl.y + tl.h / 2), Float64(r.queue.now_ms()) + 2)
        r.frame()
    var held = r.mode.ed.play_frame
    r.frames(10)
    c.ok(r.mode.ed.play_frame == held and r.mode.scrubbing, "finger on the timeline: play holds (frame " + String(held) + ")")
    r.queue.record(7, TouchPhase.up, Float64(bar_x + bar_w / 2), Float64(tl.y + tl.h / 2), Float64(r.queue.now_ms()) + 2)
    r.frame()
    var after = r.mode.ed.play_frame
    var seeks = 0
    for i in range(n_lines, len(r.mode.journal.lines)):
        if has(r.mode.journal.lines[i], "seek "):
            seeks += 1
    c.ok(seeks == 1 and abs(held - pf // 2) <= 8, "the drag to the middle: one seek line, frame " + String(held) + " of " + String(pf))
    c.ok(after >= f0 and r.mode.ed.world.hash() == seen[after - f0], "after the drag the world is frame " + String(after) + " of the run, bit for bit")
    r.tap(play[0], play[1])
    c.ok(r.mode.ed.world.hash() == w0, "停止: the world from before play")


def big_box(mut c: Check) raises:
    print("10000 bodies, box selection")
    var r = Run()
    for i in range(10000):
        _ = r.mode.line("add_box " + String(i % 100 - 50) + " 0.5 " + String(i // 100 - 50) + " 0.2 0.2 0.2 1")
    r.mode.cam_dist = 160
    r.mode.cam_pitch = 1.2
    r.mode.tool = Tool.marquee
    r.frames(2)
    var sc = r.mode.layout.scene
    var n_lines = len(r.mode.journal.lines)
    var t0 = perf_counter_ns()
    drag(r, sc.x + 4, sc.y + 72, sc.x + sc.w - 4, sc.y + sc.h - 4)
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    var n = len(r.mode.ed.selection)
    var longest = 0
    for i in range(n_lines, len(r.mode.journal.lines)):
        longest = max(longest, r.mode.journal.lines[i].byte_length())
    print("    box over", len(r.mode.ed.world.bodies()), "bodies:", n, "selected,", len(r.mode.journal.lines) - n_lines, "lines, longest", longest, "bytes; 33 frames with it:", ms, "ms")
    c.ok(n >= 5000 and longest <= 4096 and len(r.mode.journal.lines) - n_lines >= 2, "a box over 10000 bodies: lines of at most 4096 bytes")
    r.mode.panel_open = True
    r.mode.tab = Tab.props
    r.frames(2)
    var t1 = perf_counter_ns()
    r.frames(10)
    print("    a frame with the 屬性 tab over", n, "selected bodies:", Float64(perf_counter_ns() - t1) / 1e6 / 10, "ms")
    t1 = perf_counter_ns()
    var page = r.mode.page_panel()
    print("    and what the page gets:", page.byte_length(), "bytes in", Float64(perf_counter_ns() - t1) / 1e6, "ms")
    var t2 = perf_counter_ns()
    _ = r.mode.scene()
    print("    the scene's draw list with", n, "selected:", Float64(perf_counter_ns() - t2) / 1e6, "ms")
    _ = r.mode.line("select " + String(r.mode.ed.selection[0]))
    r.frames(2)
    var one = r.mode.page_panel().byte_length()
    c.ok(has(page, '"count":' + String(n) + ",") and page.byte_length() < one + 200, "the 屬性 tab: " + String(n) + " bodies, a text no longer than for one (" + String(one) + " bytes)")


def page_panel_module(mut c: Check) raises:
    print("module: what the page gets of the panel, as JSON")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    c.ok(r.mode.page_panel().endswith('],"page":null}') and has(r.mode.page_panel(), '"bars":[{"kind":"top",'), "no panel: the bars and no page")
    r.mode.ed.request("select " + String(hs[2]))
    r.mode.panel_open = True
    r.mode.tab = Tab.props
    r.frames(2)
    var one = r.mode.page_panel()
    c.ok(has(one, '"props":{"count":1,') and one.endswith("}}}}") and has(one, '"key":"x"'), "one body: its fields (" + String(one.byte_length()) + " bytes)")
    c.ok(not drawn_has(r, "質量"), "the module draws none of it")
    var lay = r.mode.layout.copy()
    var at = String('"page":{"is":"props","rect":[') + String(lay.panel.x) + "," + String(lay.close.y + lay.close.h) + "," + String(lay.panel.w) + ","
    c.ok(has(one, at), "it goes under the tabs, from the panel's edge: " + at)
    # a menu over the panel: the page gets its rectangle and leaves it free
    c.ok(has(one, '"cover":null'), "no menu: nothing covers it")
    var more = center(lay.top[TOP_MORE])
    r.tap(more[0], more[1])
    var pop = r.mode.popup
    var covered = r.mode.page_panel()
    c.ok(r.mode.pop == Popup.more and has(covered, '"cover":[' + String(pop.x) + "," + String(pop.y) + "," + String(pop.w) + "," + String(pop.h) + "]"), "更多 open: its rectangle")
    r.tap(lay.panel.x + lay.panel.w - 20, lay.panel.y + lay.panel.h - 20)
    c.ok(r.mode.pop == Popup.closed and has(r.mode.page_panel(), '"cover":null') and len(r.mode.ed.selection) == 1, "a tap on the panel beside it: 更多 closed, nothing covers the panel, the body still selected")
    var all = String("select_many")
    for h in hs:
        all += " " + String(h)
    r.mode.ed.request(all)
    r.frames(2)
    var many = r.mode.page_panel()
    c.ok(has(many, '"count":' + String(len(hs)) + ",") and has(many, '"static":'), "every body: count " + String(len(hs)))
    r.mode.tab = Tab.entities
    r.frames(2)
    c.ok(has(r.mode.page_panel(), '"page":{"is":"entities","rect":[') and not has(r.mode.page_panel(), '"props":'), "another tab: 物件, no 屬性")
    r.mode.tab = Tab.props
    r.mode.ed.request("deselect")
    r.frames(2)
    c.ok(r.mode.page_panel().endswith(',"props":null}}'), "屬性 with nothing selected")
    r.mode.ed.request(all)
    r.mode.ed.request("play")
    r.frames(3)
    c.ok(has(r.mode.page_panel(), '"playing":true'), "while playing: the content says so")
    r.mode.ed.request("stop")
    r.frames(2)
    # a tap on the panel comes back as a command line: it runs in the next step, and a refused one changes nothing
    r.mode.ed.request("select " + String(hs[2]))
    r.frames(2)
    var x0 = body_record(r.mode.ed.world, hs[2]).pos[0]
    var lines = len(r.mode.journal.lines)
    r.mode.page_line("nudge_body x 0.50")
    c.ok(body_record(r.mode.ed.world, hs[2]).pos[0] == x0, "a line of the page waits for the step")
    r.frames(1)
    c.ok(abs(body_record(r.mode.ed.world, hs[2]).pos[0] - x0 - 0.5) < 1e-5 and len(r.mode.journal.lines) == lines + 1 and last_line(r) == "nudge_body x 0.50",
        "then it is one line of the journal: " + last_line(r))
    var hash0 = scene_hash(r.mode.ed)
    r.mode.page_line("nudge_body nowhere 0.50")
    r.frames(1)
    c.ok(scene_hash(r.mode.ed) == hash0 and len(r.mode.journal.lines) == lines + 1 and r.mode.journal.refused == 1, "a line that is refused leaves the scene as it was")
    r.mode.page_line("undo")
    r.frames(1)
    c.ok(body_record(r.mode.ed.world, hs[2]).pos[0] == x0, "undo takes the tap back")
    var zero = Float64(0)
    c.ok(json_number(1.5) == "1.5" and json_number(1 / zero) == "null" and json_number(-1 / zero) == "null" and json_number(zero / zero) == "null",
        "infinity and NaN are null: JSON has neither")
    # a scene file opened by ?scenefile=: the scene of the session, no undo step, and "" keeps the demo scene
    var text = scene_text_of(r.mode.ed)
    var fresh = Run()
    fresh.frames(2)
    c.ok(fresh.mode.reset(0, String()) and scene_text_of(fresh.mode.ed) != "", "an empty text keeps the demo scene")
    _ = r.mode.line("move_body " + String(hs[2]) + " 3 9 1")
    text = scene_text_of(r.mode.ed)
    c.ok(fresh.mode.reset(0, text) and scene_text_of(fresh.mode.ed) == text and not fresh.mode.ed.can_undo(), "a scene's text becomes the scene, without an undo step")
    var bad = False
    try:
        _ = fresh.mode.reset(0, "not a scene")
    except:
        bad = True
    c.ok(bad and scene_text_of(fresh.mode.ed) == text, "a text that is no scene is refused and the scene stays")


def _bar(mut c: Check, r: Run, kind: BarKind, name: String, want: String) raises:
    var got = bar_text(r, kind)
    c.ok(got == want, name + ":" + got + ("" if got == want else "   WANTED" + want))


def _press(mut r: Run, id: String) raises:
    """A tap on a button of the bars, as the page sends it."""
    r.mode.page_line("press " + id)
    r.frames(2)


def _bars_lie_well(r: Run, icons: String) raises -> String:
    """What is wrong with where the bars are and what their buttons are called, "" when nothing is."""
    var k = r.mode.layout.k
    var window = Rect(0, 0, Float32(r.w), Float32(r.h))
    var ids = List[String]()
    var boxes = List[Rect]()
    for bar in r.mode.bars():
        if bar.rect.w > 0 and not inside(bar.rect, window):
            return bar.kind.word() + " leaves the window"
        for b in bar.buttons:
            var at = " " + b.id + " (" + bar.kind.word() + ")"
            if b.id in ids:
                return "two buttons with the id" + at
            if " " in b.id or b.label == "" or ('"' + b.icon + '": ') not in icons:
                return "an id with a space, no label or no such icon" + at
            if not inside(b.box, window) or not inside(b.rect, b.box):
                return "outside the window or outside its box" + at
            if b.box.w < MIN_TARGET_DP * k - 0.01 or b.box.h < MIN_TARGET_DP * k - 0.01:
                return "smaller than 48 dp" + at
            var p = center(b.rect)
            if r.mode.layout.hit(p[0], p[1]) != UiHit.panel:
                return "the scene's" + at
            for o in boxes:
                if overlap(o, b.box):
                    return "over another button" + at
            ids.append(b.id)
            boxes.append(b.box)
    return ""


def bars_module(mut c: Check) raises:
    print("module: the bars as data, and `press <id>`")
    var undo_redo = String(" undo 復原 undo- redo 重做 redo-")
    var play = String(" play 試玩 play=primary")
    var r = Run()
    r.frames(2)
    _bar(c, r, BarKind.top, "the top row", " filter 顯示與鎖定 eye more 更多 more checks 已儲存 check")
    _bar(c, r, BarKind.tools, "the tools", " select 選取 select* brush 畫筆 brush marquee 框選 marquee" + undo_redo + play)
    _bar(c, r, BarKind.shapes, "the shapes", " box 方塊 box sphere 球 sphere capsule 膠囊 capsule platform 平台 platform pillar 柱子 pillar import 匯入 import")
    c.ok(bar_text(r, BarKind.tabs) == "" and bar_text(r, BarKind.close) == "", "no panel: no tabs and no close button")
    # what a press changes
    _press(r, "sphere")
    c.ok(has(bar_text(r, BarKind.shapes), " sphere 球 sphere* ") and has(bar_text(r, BarKind.tools), " select 選取 select brush 畫筆 brush* "), "球: the brush with it, both chosen")
    _press(r, "box")
    c.ok(has(bar_text(r, BarKind.shapes), " box 方塊 box* sphere 球 sphere "), "方塊: that one instead")
    _press(r, "box")
    c.ok(r.mode.tool == Tool.select and "*" not in bar_text(r, BarKind.shapes), "方塊 again: no brush")
    _press(r, "marquee")
    c.ok(r.mode.tool == Tool.marquee, "框選")
    _press(r, "marquee")
    c.ok(r.mode.tool == Tool.select, "框選 again: 選取")
    _ = r.mode.line("add_box 6 1 0 0.5 0.5 0.5 1")
    r.frames(2)
    c.ok(has(bar_text(r, BarKind.tools), " undo 復原 undo redo 重做 redo- ") and has(bar_text(r, BarKind.top), " checks 未儲存 save"), "an edit: 復原 is on, 未儲存")
    _ = r.mode.on_suspend(0)
    c.ok(has(bar_text(r, BarKind.top), " checks 已儲存 check"), "saved: 已儲存")
    var n = len(r.mode.ed.world.bodies())
    _press(r, "undo")
    c.ok(len(r.mode.ed.world.bodies()) == n - 1 and has(bar_text(r, BarKind.tools), " undo 復原 undo- redo 重做 redo "), "復原: the box is gone, 重做 is on and 復原 off")
    # a button that is off, gone or never was: nothing
    var lines = len(r.mode.journal.lines)
    var clicks = len(r.mode.clicks)
    for id in ["undo", "pause", "resume", "stop", "heat", "close", "props", "to_scene", "add_event", "", " ", "redo ", "復原", "nothing", "press redo"]:
        _press(r, String(id))
    c.ok(len(r.mode.journal.lines) == lines and len(r.mode.clicks) == clicks and not r.mode.panel_open and not r.mode.frozen, "復原 while it is off, 暫停 before play, 關閉 without a panel, an id that is not there: nothing")
    # beside an open menu a press only closes it
    _press(r, "more")
    c.ok(r.mode.pop == Popup.more and has(bar_text(r, BarKind.top), " more 更多 more* "), "更多: the menu")
    _press(r, "redo")
    c.ok(r.mode.pop == Popup.closed and len(r.mode.ed.world.bodies()) == n - 1, "重做 beside the menu: it closes and nothing is redone")
    _press(r, "redo")
    c.ok(len(r.mode.ed.world.bodies()) == n, "重做 again: redone")
    _press(r, "more")
    _press(r, "more")
    c.ok(r.mode.pop == Popup.closed, "更多 a second time: the menu closes")
    # the panel
    var hs = r.mode.ed.world.bodies()
    var p = r.screen_of(hs[4])
    r.tap(p[0], p[1])
    _bar(c, r, BarKind.tabs, "a body tapped, the tabs", " props 屬性 sliders* entities 物件 list assets 素材 image")
    _bar(c, r, BarKind.close, "and the close button", " close 關閉 close")
    c.ok(bar_text(r, BarKind.shapes) == "", "the shapes make room for the panel")
    _press(r, "entities")
    c.ok(r.mode.tab == Tab.entities and has(bar_text(r, BarKind.tabs), " entities 物件 list*"), "物件")
    _press(r, "assets")
    c.ok(r.mode.tab == Tab.assets and has(bar_text(r, BarKind.tabs), " assets 素材 image*"), "素材")
    _press(r, "filter")
    c.ok(r.mode.page == Page.filter and has(bar_text(r, BarKind.top), " filter 顯示與鎖定 eye* ") and bar_text(r, BarKind.tabs) == "" and bar_text(r, BarKind.close) != "", "顯示與鎖定: a page of its own, no tabs")
    _press(r, "filter")
    c.ok(not r.mode.panel_open, "a second time: closed")
    # play
    _press(r, "play")
    _bar(c, r, BarKind.tools, "playing", " stop 停止 stop=stop")
    var row = bar_text(r, BarKind.top)
    c.ok(row.startswith(" filter 顯示與鎖定 eye more 更多 more heat ") and row.endswith(" ms clock pause 暫停 pause"), "and the top row:" + row)
    _press(r, "pause")
    row = bar_text(r, BarKind.top)
    c.ok(r.mode.frozen and has(row, " heat 暫停 ") and row.endswith(" resume 繼續 play*"), "暫停:" + row)
    _press(r, "heat")
    c.ok(r.mode.page == Page.heat and has(bar_text(r, BarKind.top), " clock* "), "the time: 效能")
    _press(r, "heat")
    _press(r, "close")
    _press(r, "play")
    c.ok(r.mode.ed.playing, "試玩 while it plays, from a page that is late: nothing")
    _press(r, "stop")
    c.ok(not r.mode.ed.playing and not r.mode.frozen, "停止")
    r.mode.page_line("press play")
    r.mode.page_line("press play")
    r.frames(2)
    c.ok(r.mode.ed.playing, "試玩 twice before the next step (a slow phone): it plays")
    _press(r, "stop")
    # what a page puts in the place of the first three tools
    _open_sheet(r)
    _bar(c, r, BarKind.tools, "事件表", " to_scene 場景 chevleft=back add_event 事件 add add_machine 狀態機 add undo 復原 undo redo 重做 redo-" + play)
    _press(r, "add_event")
    var rest = String(" undo 復原 undo redo 重做 redo-") + play
    _bar(c, r, BarKind.tools, "an event", " to_sheet 事件表 chevleft=back add_condition 條件 add add_action 動作 add" + rest)
    _press(r, "add_action")
    _bar(c, r, BarKind.tools, "an action to pick", " to_event 事件 chevleft=back" + rest)
    _press(r, "add_action")
    c.ok(r.mode.sheet_mode == SheetMode.add, "動作 is not there any more: nothing")
    _press(r, "to_event")
    _press(r, "to_event")
    c.ok(r.mode.sheet_mode == SheetMode.event, "back to the event, and once more from a page that is late: still the event")
    _press(r, "to_sheet")
    c.ok(r.mode.sheet_mode == SheetMode.list, "back again: the list")
    # one finger rests on the page while another presses a button that leads to another: the first one's lift is not a tap there
    for i in range(1, 6):
        _ = r.mode.line("sheet_insert " + String(i) + " event " + String(i))
    r.frames(2)
    var opened = 0
    var held = 0
    for i in range(len(r.mode.sheet_rows)):
        var at = center(r.mode.sheet_rows[i])
        r.tap(at[0], at[1])
        if r.mode.sheet_mode == SheetMode.event:
            var y = Float32(70)
            while y < Float32(r.h):
                r.queue.record(1, TouchPhase.down, Float64(at[0]), Float64(y), Float64(r.queue.now_ms()) + 2)
                r.frames(2)
                r.mode.page_line("press to_sheet")
                r.frames(2)
                r.queue.record(1, TouchPhase.up, Float64(at[0]), Float64(y), Float64(r.queue.now_ms()) + 2)
                r.frames(2)
                held += 1
                opened += 1 if r.mode.sheet_mode != SheetMode.list else 0
                r.mode.page_line("press to_sheet")
                r.frames(2)
                r.tap(at[0], at[1])
                y += 12
            _press(r, "to_sheet")
    c.ok(held > 100 and opened == 0, "a finger held on an event while another taps 事件表: lifted, it opens " + String(opened) + " of " + String(held))
    # the same while another taps 復原 or 重做: rows of the event go and come under the first one
    _ = r.mode.line("sheet_insert 1 do set hp 1")
    _ = r.mode.line("sheet_insert 2 do set hp 2")
    r.frames(2)
    var first = center(r.mode.sheet_rows[0])
    r.tap(first[0], first[1])
    c.ok(r.mode.sheet_mode == SheetMode.event, "an event with two actions")
    var acted = List[String]()
    held = 0
    for i in range(54):  # 27 places, 復原 and 重做 at each
        var id = String("undo") if i % 2 == 0 else String("redo")
        var y = Float64(70 + 12 * (i // 2))
        r.queue.record(1, TouchPhase.down, Float64(first[0]), y, Float64(r.queue.now_ms()) + 2)
        r.frames(2)
        var from_line = len(r.mode.journal.lines) + 1
        r.mode.page_line("press " + id)
        r.frames(2)
        r.queue.record(1, TouchPhase.up, Float64(first[0]), y, Float64(r.queue.now_ms()) + 2)
        r.frames(2)
        held += 1
        if r.mode.sheet_mode != SheetMode.event or _ran(r, from_line):
            acted.append(id + " with a finger at y " + String(Int(y)) + ": " + String(r.mode.sheet_mode) + " " + r.mode.journal.lines[len(r.mode.journal.lines) - 1])
            break  # what it did cannot be taken back in the same way
    c.ok(held == 54 and len(acted) == 0, "a finger held on an event while another taps 復原 or 重做, lifted: nothing (" + String(held) + " times)" + (" " + acted[0] if len(acted) > 0 else String()))
    _press(r, "to_sheet")
    # the same while the first one scrolls: the next list scrolls as ever
    for i in range(40):
        _ = r.mode.line("sheet_insert 0 event " + String(100 + i))
        _ = r.mode.line("add_box " + String(i) + " 1 -30")
    r.frames(2)
    var lay = r.mode.layout.copy()
    var x = lay.panel.x + lay.panel.w / 2
    r.queue.record(1, TouchPhase.down, Float64(x), 300, Float64(r.queue.now_ms()) + 2)
    r.frame()
    for y in range(290, 150, -10):
        r.queue.record(1, TouchPhase.move, Float64(x), Float64(y), Float64(r.queue.now_ms()) + 2)
        r.frame()
    c.ok(r.mode.sheet_scroll.pos > 100, "a finger scrolls 事件表")
    _press(r, "to_scene")
    var body = r.screen_of(r.mode.ed.world.bodies()[0])
    r.queue.record(1, TouchPhase.up, Float64(x), 160, Float64(r.queue.now_ms()) + 2)
    r.frames(2)
    r.tap(body[0], body[1])
    _press(r, "close")
    _open_sheet(r)
    var from_pos = r.mode.sheet_scroll.pos
    var down = Float32(-1) if from_pos > 200 else Float32(1)  # away from the end that it is at
    drag(r, x, 220 + 60 * down, x, 220 - 60 * down)
    c.ok(abs(r.mode.sheet_scroll.pos - from_pos) > 40, "it was led away meanwhile and lifted: the page scrolls again (" + String(from_pos) + " to " + String(r.mode.sheet_scroll.pos) + ")")
    _press(r, "add_machine")
    _bar(c, r, BarKind.tools, "a state machine", " to_sheet 事件表 chevleft=back add_state 狀態 add add_transition 轉換 add" + rest)
    _press(r, "play")
    _bar(c, r, BarKind.tools, "playing with a page open", " to_sheet 事件表 chevleft=back page_pause 暫停 pause stop 停止 stop=stop")
    _press(r, "page_pause")
    c.ok(r.mode.frozen and has(bar_text(r, BarKind.tools), " page_resume 繼續 play "), "its 暫停 holds the play")
    _press(r, "stop")
    _press(r, "close")
    c.ok(not r.mode.panel_open and has(bar_text(r, BarKind.tools), " select 選取 select* "), "closed: the three tools are back")
    more_tap(r, "對話")
    _bar(c, r, BarKind.tools, "對話", " to_scene 場景 chevleft=back add_dialogue 對話 add" + rest)
    _press(r, "add_dialogue")
    _bar(c, r, BarKind.tools, "one dialogue", " to_dialogues 對話 chevleft=back add_line 台詞 add add_choice 選項 add" + rest)
    _press(r, "close")
    more_tap(r, "節點圖")
    _bar(c, r, BarKind.tools, "節點圖 without a type", " to_scene 場景 chevleft=back add_node 節點 add-" + rest)
    _press(r, "add_node")
    c.ok(r.mode.graph_mode == GraphMode.list, "節點 is off: nothing")
    _ = r.mode.line("graph_type animation")
    r.frames(2)
    _press(r, "add_node")
    _bar(c, r, BarKind.tools, "a node's kind", " to_graph 節點圖 chevleft=back" + rest)
    _press(r, "close")
    more_tap(r, "資料表")
    _bar(c, r, BarKind.tools, "資料表", " to_scene 場景 chevleft=back" + rest)
    _press(r, "to_scene")
    c.ok(not r.mode.panel_open, "場景: the page closes")
    # 匯入 waits for its file; the scene's problems
    _press(r, "import")
    c.ok(len(r.mode.file_requests()) == 1 and has(bar_text(r, BarKind.shapes), " import 匯入 import-"), "匯入: the host's window, and the button is off until it is answered")
    _press(r, "import")
    c.ok(len(r.mode.file_requests()) == 0, "匯入 while it is off: no second window")
    var last = String(r.mode.ed.world.bodies()[n - 1])
    _ = r.mode.line("sheet_insert 0 event 0")
    _ = r.mode.line("sheet_insert 1 do remove @" + last)
    _ = r.mode.line("delete_body " + last)
    r.frames(2)
    row = bar_text(r, BarKind.top)
    c.ok(has(row, " checks 問題 1 warn=error") or has(row, " checks 問題 1 warn=warn"), "a line on a body that is gone:" + row)
    # where they lie, in every window, with the tools at either side
    var icons = String(unsafe_from_utf8=read_file_bytes("assets/icon/editor_icons.json"))
    var bad = String()
    var tried = 0
    for w in [(844, 390, 1.0, 0), (844, 390, 1.0, 40), (800, 280, 1.0, 0), (800, 230, 1.0, 0), (568, 320, 1.0, 0), (640, 212, 1.0, 0), (1280, 720, 1.0, 0), (2532, 1170, 3.0, 141), (7680, 4320, 1.0, 0)]:
        for side in range(2):
            var q = Run()
            q.w = Float64(w[0])
            q.h = Float64(w[1])
            q.mode.set_ui_env(UiEnv(1.0, Insets(Float32(w[3]), 0, 0, 0), 0, False, px_per_dp=Float32(w[2])))
            q.mode.mirror = side == 1
            for state in range(9):
                q.mode.close_popup()
                q.mode.panel_open = False
                q.mode.page = Page.tabs
                if q.mode.ed.playing:
                    _ = q.mode.line("stop")
                if state == 1 or state == 4:
                    q.mode.panel_open = True
                elif state == 2:
                    q.mode.open_sheet()
                elif state == 3:
                    q.mode.open_table()
                elif state == 5:
                    q.mode.open_graph()
                elif state == 6:
                    q.mode.open_checks()
                elif state == 7:
                    q.mode.open_sheet(LineDoc.dialogue)
                if state == 4 or state == 7 or state == 8:
                    _ = q.mode.line("play")
                q.frames(2)
                tried += 1
                var wrong = _bars_lie_well(q, icons)
                if wrong != "" and bad == "":
                    bad = String(w[0]) + "x" + String(w[1]) + " side " + String(side) + " state " + String(state) + ": " + wrong
    c.ok(bad == "", String(tried) + " screens: ids of their own, icons that exist, 48 dp or more, inside the window, none over another " + bad)


def _page(mut r: Run) raises -> String:
    """The page of the panel that is up, as the page gets it."""
    var panel = r.mode.page_panel()
    return String(panel[byte = panel.find('"page":').or_else(panel.byte_length()) :])


def _page_ids(mut r: Run) raises -> List[String]:
    """What can be pressed on the panel's page of 物件, 素材 or one asset: the rows it has, or the buttons that are on."""
    var out = List[String]()
    var d = json_parse(List[UInt8](r.mode.page_panel().as_bytes()))
    var page = d.get(0, "page")
    var kind = d.str_of(page, "is")
    var rows = d.get(d.get(page, "list"), "rows")
    for i in range(d.length(rows)):
        out.append(("entity " if kind == "entities" else "asset ") + d.nodes[d.at(d.at(rows, i), 0)].text)
    var asset = d.get(page, "asset")
    if asset >= 0:
        var path = d.str_of(asset, "path")
        out.append("asset_back")
        for key in ["remove", "defaults"]:
            var n = d.get(asset, key)
            if n >= 0 and d.nodes[n].num != 0:
                out.append("asset_" + String(key) + " " + path)
        for key in ["tris", "angle"]:
            for way in ["less", "more"]:
                var n = d.get(d.get(asset, key), way)
                if n >= 0 and d.nodes[n].num != 0:
                    out.append("asset_" + String(key) + "_" + String(way) + " " + path)
    return out^


def _screen(mut r: Run) raises -> List[String]:
    """What is on the window beside the scene, one line each: the bars and their buttons with their places, the panel's page,
    then what the module draws. The status chip is there by its place alone: what it says changes with time."""
    def at(q: Rect) -> String:
        return " " + String(Int(q.x * 10)) + "," + String(Int(q.y * 10)) + "," + String(Int(q.w * 10)) + "," + String(Int(q.h * 10))
    var out = List[String]()
    for bar in r.mode.bars():
        out.append(bar.kind.word() + at(bar.rect))
        for b in bar.buttons:
            var says = String() if b.chip else " " + b.label + " " + b.icon + ("" if b.enabled else " off") + (" on" if b.on.or_else(False) else "")
            out.append(bar.kind.word() + " " + b.id + says + at(b.rect) + at(b.box))
    out.append("drawn " + _page(r))
    for cmd in r.mode.drawn.cmds:
        var says = cmd.text_of()
        if " ms" not in says:  # a time: another one in every frame
            out.append("drawn" + at(cmd.rect()) + " " + says)
    return out^


def _ran(r: Run, since: Int) -> Bool:
    """Whether a line other than the clock's ran after the first `since` ones of the journal."""
    for i in range(since, len(r.mode.journal.lines)):
        if not r.mode.journal.lines[i].startswith("tick "):
            return True
    return False


def _where(r: Run) -> String:
    """Which page is open, and which of its views."""
    if not r.mode.panel_open:
        return "scene"
    var out = String(r.mode.page)
    if r.mode.page == Page.tabs:
        out += " " + String(r.mode.tab) + (" one" if r.mode.tab == Tab.assets and r.mode.asset_open != "" else "")
    elif r.mode.page == Page.sheet:
        out += " " + String(r.mode.sheet_doc) + " " + String(r.mode.sheet_mode)
    elif r.mode.page == Page.graph:
        out += " " + String(r.mode.graph_mode)
    elif r.mode.page == Page.table:
        out += " " + String(r.mode.table_mode)
    return out^


def _to_longest_run(r: Run) -> Optional[Rect]:
    """What to press next on the way to the longest run of a simulation, five presses deep: chance alone misses it."""
    if r.mode.table_mode == TableMode.grid and len(r.mode.table_rows) > 7:
        return r.mode.table_rows[7].copy()  # w001's damage
    if r.mode.table_mode == TableMode.cell and r.mode.table_entry == "w001" and r.mode.table_field == 2:
        return r.mode.table_buttons[3].copy()  # 模擬掉落
    if r.mode.table_mode == TableMode.sim and r.mode.table_entry == "w001" and r.mode.table_field == 2:
        return r.mode.table_rows[0].copy() if len(r.mode.table_rows) > 0 else r.mode.table_buttons[3].copy()  # 執行, then 最差 1 %
    return None


def walk_module(mut c: Check) raises:
    """Buttons and rows at random, in four windows and with the tools at either side, on the panel's tabs and every page that
    has tools of its own.
    After each: the bars keep their rules, a button's id says what it does (one name and icon, and for a way back one page),
    nothing is lit without a finger or a mouse, and one frame has shown all of what opened or closed: the next one shows the
    same. Now and then a finger rests on a row meanwhile: where the page changes under it, lifting it does nothing."""
    print("module: 6000 presses at random")
    var icons = String(unsafe_from_utf8=read_file_bytes("assets/icon/editor_icons.json"))
    var r = Run()
    r.frames(2)
    var names = Dict[String, String]()
    var goals = Dict[String, String]()
    var places = Dict[String, Int]()
    var wrong = List[String]()
    var turns = 0
    var rested = 0
    var seed = 99
    var hero = r.mode.ed.shelf.put_blob(read_file_bytes("assets/starter/src/humanoid.glb"))
    for i in range(6000):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var pick = seed // 4096
        var stay = i // 100 % 5  # 0: wherever the presses lead; else one page is opened again when they have left it
        if i % 100 == 0:
            var size = [(844, 390), (568, 320), (800, 280), (1280, 720)][i // 100 % 4]
            r.w = Float64(size[0])
            r.h = Float64(size[1])
            r.mode.mirror = i // 100 % 3 == 1
            _ = r.mode.line("asset_import assets/hero" + String(i // 100 % 3) + ".glb " + hero)  # refused while playing
            r.frames(2)
        if stay > 0 and pick % 4 == 0 and r.mode.pop == Popup.closed and (not r.mode.panel_open or r.mode.page not in [Page.sheet, Page.graph, Page.table]):
            if stay == 1:
                r.mode.open_sheet()
            elif stay == 2:
                r.mode.open_sheet(LineDoc.dialogue)
            elif stay == 3:
                r.mode.open_graph()
            else:
                r.mode.open_table()
            r.frames(2)
        if r.mode.toast_left < 8:
            r.mode.toast_left = 0  # the message goes now, not between the two frames that are compared
        var place = _where(r)
        var was = place + String(r.mode.ed.playing)
        var lines = len(r.mode.journal.lines)
        var covered = r.mode.pop != Popup.closed
        var said = len(r.mode.ed.messages)
        var did = String()
        var spots = List[Rect]()
        if covered:
            spots = r.mode.menu_rects.copy()
        elif r.mode.panel_open:
            for rows in [r.mode.sheet_rows.copy(), r.mode.sheet_buttons.copy(), r.mode.graph_rows.copy(), r.mode.graph_buttons.copy(), r.mode.table_rows.copy(), r.mode.table_buttons.copy(),
                         r.mode.check_rows.copy(), r.mode.check_buttons.copy(), r.mode.filter_rects.copy(), r.mode.line_buttons.copy()]:
                for q in rows:
                    var p = center(q)
                    if q.w > 0 and p[0] > 0 and p[1] > 0 and p[0] < Float32(r.w) and p[1] < Float32(r.h) and not r.bar_button(p[0], p[1]):
                        spots.append(q)
        if place.startswith("Page.table") and not covered and "to_sim" not in goals and r.mode.table_view.bad_cells == 0:
            var next = _to_longest_run(r)
            if r.mode.table_sim.runs == 0:
                r.mode.table_sim_runs = 1000  # not 10 萬: it takes 15 s
            if next:
                spots = [next.value().copy()]
                pick -= pick % 16
        var rests = len(spots) > 0 and pick % 16 == 13
        if rests:
            var p = center(spots[pick // 16 % len(spots)])
            r.queue.record(2, TouchPhase.down, Float64(p[0]), Float64(p[1]), Float64(r.queue.now_ms()) + 2)
            r.frame()
        var ids = List[String]()
        var back = String()  # a way back that was not taken yet comes first: some views are open only now and then
        for bar in r.mode.bars():
            for b in bar.buttons:
                if b.enabled:
                    ids.append(b.id.copy())
                    if b.id.startswith("to_") and b.id not in goals and not covered:
                        back = b.id.copy()
        var rows = _page_ids(r) if back == "" and not covered and pick % 3 > 0 else List[String]()
        if len(rows) > 0:
            ids = rows^
        if back == "" and not rests and len(spots) > 0 and pick % 8 < 5:
            var p = center(spots[pick // 8 % len(spots)])
            did = "tap " + String(Int(p[0])) + " " + String(Int(p[1]))
            r.queue.record(1, TouchPhase.down, Float64(p[0]), Float64(p[1]), Float64(r.queue.now_ms()) + 2)
            r.frame()
            r.queue.record(1, TouchPhase.up, Float64(p[0]), Float64(p[1]), Float64(r.queue.now_ms()) + 8)
        else:
            did = back.copy() if back != "" else ids[pick // 8 % len(ids)].copy()
            r.mode.page_line("press " + did)
        r.frame()
        var now = _where(r)
        places[now] = places.get(now, 0) + 1
        var first = _screen(r)
        r.frame()
        var second = _screen(r)
        var turned = was != now + String(r.mode.ed.playing)
        turns += 1 if turned else 0
        var bad = _bars_lie_well(r, icons)
        if r.mode.ui.hot >= 0 and not rests:
            bad = "something is lit"
        var runs = r.mode.ed.playing or r.mode.table_sim.runs > 0 and not r.mode.table_sim.finished()
        var news = len(r.mode.ed.messages) != said
        for j in range(len(first) if news else max(len(first), len(second))):  # a new message comes a frame later, drawn last
            var a = first[j].copy() if j < len(first) else String()
            var b = second[j].copy() if j < len(second) else String()
            if a.startswith("drawn") and (not turned or runs):
                break  # the time runs, or a simulation; and a list shows what a line changed one frame later
            if a != b:
                bad = "a frame later `" + a + "` is `" + b + "`"
                break
        for bar in r.mode.bars():
            for b in bar.buttons:
                var says = b.label + " " + b.icon
                if not b.chip and names.setdefault(b.id, says) != says:
                    bad = b.id + " is " + says + ", before " + names[b.id]
        if did.startswith("to_") and not covered and goals.setdefault(did, now) != now:
            bad = did + " goes to " + now + ", before to " + goals[did]
        if bad != "":
            wrong.append(String(i) + ", " + did + " in " + was + ": " + bad)
        if rests:  # the finger that was on a row all the time: where the page or the scene changed under it, lifting it does nothing
            var changed = place != now or _ran(r, lines)
            lines = len(r.mode.journal.lines)
            var p = center(spots[pick // 16 % len(spots)])
            r.queue.record(2, TouchPhase.up, Float64(p[0]), Float64(p[1]), Float64(r.queue.now_ms()) + 2)
            r.frames(2)
            rested += 1 if changed else 0
            if changed and (_where(r) != now or _ran(r, lines)):
                wrong.append(String(i) + ", a finger that rested in " + was + " while " + did + " led to " + now + ": lifted there, it did something")
        for _ in range(2000):  # one simulation runs to its end, or its longest run could not be opened
            if "to_sim" in goals or r.mode.table_sim.runs == 0 or r.mode.table_sim.finished() or _where(r) != "Page.table TableMode.sim":
                break
            r.frame()
        for q in r.mode.file_requests():  # the host's file windows: a data table opens, the others are closed again
            r.mode.toast_left = 0  # the table's own message comes in the next step: none may be up that it would replace
            if q.accept == ".table":
                r.mode.file_result(FileResult(q.kind, q.id, FILE_OK, "weapons.table", _bytes(_w_table(3 * (i % 2)))))  # with and without problems
            elif q.accept == ".schema":
                r.mode.file_result(FileResult(q.kind, q.id, FILE_OK, "weapons.schema", _bytes(_w_schema())))
            else:
                r.mode.file_result(FileResult(q.kind, q.id, FILE_CANCELLED, String(), List[UInt8]()))
    var ways = String()
    for e in goals.items():
        ways += " " + e.key
    for e in places.items():
        print("    ", e.key, e.value)
    c.ok(len(wrong) == 0, String(turns) + " of them opened or closed something, " + String(len(names)) + " different buttons, " + String(len(wrong)) + " wrong" + (": " + wrong[0] if len(wrong) > 0 else String()))
    for j in range(1, min(len(wrong), 12)):
        print("    ", wrong[j])
    c.ok(len(goals) == 12, "every way back was taken:" + ways)
    c.ok(rested > 50, String(rested) + " times a finger rested on a row while a button changed the page or the scene")


def heat_module(mut c: Check) raises:
    print("module, step 5b: hotspots")
    var r = Run()
    r.frames(2)
    var st = center(r.mode.layout.status)
    r.tap(st[0], st[1])
    r.frame()
    c.ok(r.mode.panel_open and r.mode.page == Page.check, "while editing the status chip opens 問題")
    var perf = center(r.mode.check_buttons[len(r.mode.check_buttons) - 1])
    r.tap(perf[0], perf[1])
    r.frame()
    c.ok(r.mode.panel_open and r.mode.page == Page.heat and drawn_has(r, "沒有接觸"), "its last button opens 效能; before play: no contacts")
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    r.frames(120)
    c.ok(r.mode.ed.playing and r.mode.page == Page.heat and r.mode.heat_groups >= 1 and len(r.mode.heat_rects) >= 1, "playing 120 frames: " + String(r.mode.heat_groups) + " groups shown")
    c.ok(r.mode.physics_ms() > 0 and r.mode.seg_mean(3) > 0 and drawn_has(r, "物理"), "physics and controls measured (" + String(r.mode.physics_ms()) + " / " + String(r.mode.seg_mean(3)) + " ms)")
    var rep = heat_report(r.mode.ed.world)
    var g0 = rep.groups[0].bodies.copy()
    var h0 = r.mode.ed.world.hash()
    var phys = r.mode.physics_ms()
    r.mode.frozen = True  # hold the world so the row still names the same group
    r.frames(40)
    c.ok(r.mode.physics_ms() == phys and r.mode.seg_mean(1) == 0, "frozen 40 frames: the estimate keeps the last physics time (" + String(phys) + " ms)")
    c.ok(len(r.mode.heat_rects) >= min(3, r.mode.heat_groups), "frozen: " + String(len(r.mode.heat_rects)) + " group rows fit under the times")
    var row0 = center(r.mode.heat_rects[0])
    r.tap(row0[0], row0[1])
    var same = len(r.mode.ed.selection) == len(g0)
    for i in range(min(len(g0), len(r.mode.ed.selection))):
        same = same and r.mode.ed.selection[i] == g0[i]
    c.ok(same, "a tap on group 1: its " + String(len(g0)) + " bodies selected")
    var tg = r.mode.cam_target
    c.ok(abs(tg[0] - rep.groups[0].center[0]) < 1e-6 and abs(tg[1] - rep.groups[0].center[1]) < 1e-6, "the camera turns to the group's center")
    c.ok(r.mode.ed.world.hash() == h0, "picking a group changes nothing in the world")
    r.tap(st[0], st[1])
    c.ok(r.mode.page != Page.heat and r.mode.panel_open, "while playing the chip is 效能's: a tap goes back to the tabs")
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing, "停止")
    _open_sheet(r)
    r.tap(st[0], st[1])
    c.ok(r.mode.page == Page.check and r.mode.panel_open, "the status chip over the 事件表 page shows 問題 (it used to stay on the sheet)")
    r.tap(st[0], st[1])
    c.ok(r.mode.page == Page.tabs and r.mode.panel_open, "and again: the tabs")


def big_heat(mut c: Check) raises:
    print("10000 bodies, hotspots")
    var r = Run()
    for i in range(10000):  # resting on the demo floor (20 m each way), 0.1 m apart
        _ = r.mode.line("add_box " + String(Float64(i % 100) * 0.4 - 19.8) + " 0.15 " + String(Float64(i // 100) * 0.4 - 19.8) + " 0.15 0.15 0.15 1")
    _ = r.mode.line("play")
    _ = r.mode.line("tick 3")
    r.mode.panel_open = True
    r.mode.page = Page.heat
    r.mode.frozen = True
    r.frames(2)
    var t0 = perf_counter_ns()
    r.frames(10)
    var with_heat = Float64(perf_counter_ns() - t0) / 1e6 / 10
    if r.mode.page == Page.heat:
        r.mode.page = Page.tabs
    r.frames(2)
    var t1 = perf_counter_ns()
    r.frames(10)
    var without = Float64(perf_counter_ns() - t1) / 1e6 / 10
    print("    a frame with 效能 open:", with_heat, "ms; with the tabs:", without, "ms;", r.mode.heat_groups, "groups")
    c.ok(r.mode.heat_groups >= 9000, "10000 boxes on the floor: one group each (" + String(r.mode.heat_groups) + ")")
    c.ok(with_heat - without < 20.0, "效能 adds under 20 ms a frame over 10000 bodies")


def report_module(mut c: Check) raises:
    print("module, step 5c: bug reports")
    var r = Run()
    r.frames(2)
    var b = r.mode.ed.world.bodies()
    var s0 = scene_hash(r.mode.ed)
    var more = center(r.mode.layout.top[TOP_MORE])
    # a play with two boxes pushed together at frame 30, saved at frame 60
    _ = r.mode.line("play")
    _ = r.mode.line("tick 30")
    var other = r.mode.ed.world.state(b[1]).pos
    _ = r.mode.line("set_body x " + String(Float64(other[0]) + 0.3) + " " + String(b[2]))
    _ = r.mode.line("set_body y " + String(Float64(other[1])) + " " + String(b[2]))
    _ = r.mode.line("set_body z " + String(Float64(other[2])) + " " + String(b[2]))
    _ = r.mode.line("tick 30")
    r.mode.frozen = True
    var h60 = r.mode.ed.world.hash()
    more_tap(r, "開啟 bug 回報")
    c.ok(len(r.mode.file_requests()) == 0, "playing: 開啟 bug 回報 is off (no dialog asked for)")
    menu_tap(r, "匯出 bug 回報")  # a row that is off leaves the menu open
    var reqs = r.mode.file_requests()
    var name = reqs[0].name if len(reqs) == 1 else String()
    var data = reqs[0].bytes.copy() if len(reqs) == 1 else List[UInt8]()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_SAVE and name == "editor-play-60" + REPORT_SUFFIX and len(data) > 0,
        "更多 > 匯出 bug 回報 while playing: one save dialog, " + name + ", " + String(len(data)) + " bytes")
    c.ok(len(r.mode.file_requests()) == 0, "the request is handed over once")
    r.mode.file_result(FileResult(FILE_SAVE, reqs[0].id, FILE_OK, name, List[UInt8]()))
    c.ok(r.mode.ed.messages[len(r.mode.ed.messages) - 1] == "已匯出 " + name, "the host saved it: 已匯出 in the log")
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing and scene_hash(r.mode.ed) == s0, "停止: the scene as before")
    menu_tap(r, "捨棄")  # what was moved while playing
    # load: cancelled, a damaged file, then the file
    more_tap(r, "開啟 bug 回報")
    reqs = r.mode.file_requests()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_OPEN and reqs[0].accept == REPORT_SUFFIX and r.mode.open_id == reqs[0].id, "更多 > 開啟 bug 回報: one open dialog for " + REPORT_SUFFIX)
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_CANCELLED, String(), List[UInt8]()))
    c.ok(r.mode.open_id == -1 and not r.mode.ed.playing and r.mode.ed.messages[len(r.mode.ed.messages) - 1] == "已匯出 " + name, "cancelled: no new message, nothing plays")
    var cut = List[UInt8]()
    for i in range(len(data) // 2):
        cut.append(data[i])
    more_tap(r, "開啟 bug 回報")
    reqs = r.mode.file_requests()
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "half" + REPORT_SUFFIX, cut^))
    c.ok(not r.mode.ed.playing and scene_hash(r.mode.ed) == s0 and r.mode.ed.messages[len(r.mode.ed.messages) - 1] == "half" + REPORT_SUFFIX + "：不是有效的 bug 回報檔",
        "half a file: refused in words, the scene as before (" + r.mode.ed.messages[len(r.mode.ed.messages) - 1] + ")")
    var stale = FileResult(FILE_OPEN, reqs[0].id, FILE_OK, name, data.copy())
    r.mode.file_result(stale)
    c.ok(not r.mode.ed.playing, "a second answer to a request already answered: ignored")
    more_tap(r, "開啟 bug 回報")
    reqs = r.mode.file_requests()
    var lines0 = len(r.mode.journal.lines)
    var sel_before = r.mode.ed.selection.copy()
    var cam_before = r.mode.cam_target
    var t0 = perf_counter_ns()
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, name, data.copy()))
    var load_ms = Float64(perf_counter_ns() - t0) / 1e6
    r.frames(1)
    var marks = len(r.mode.ed.marks)
    if marks == 0:
        raise Error("report_module: no marks")
    var m0 = r.mode.ed.marks[0].copy()
    c.ok(r.mode.ed.replaying and r.mode.frozen and r.mode.ed.report_same == 1 and marks >= 1,
        "loaded in " + String(load_ms) + " ms: replaying, frozen, hash as saved, " + String(marks) + " error marks")
    var pair = len(r.mode.ed.selection) == 2 and ((r.mode.ed.selection[0] == b[1] and r.mode.ed.selection[1] == b[2]) or (r.mode.ed.selection[0] == b[2] and r.mode.ed.selection[1] == b[1]))
    c.ok(r.mode.mark_at == 0 and r.mode.ed.play_frame == m0.frame and pair, "it goes to the first error: frame " + String(m0.frame) + ", both boxes selected")
    var tg = r.mode.cam_target
    var sel0 = body_record(r.mode.ed.world, r.mode.ed.selection[0]).pos
    c.ok(abs(tg[0] - sel0[0]) < 1e-6 and abs(tg[1] - sel0[1]) < 1e-6 and abs(tg[2] - sel0[2]) < 1e-6, "the camera turns to the first selected box")
    c.ok(r.mode.next_rect.w > 0 and inside(r.mode.next_rect, r.mode.layout.timeline) and drawn_has(r, "下一個錯誤 1/" + String(marks)) and has(bar_text(r, BarKind.top), " heat 重播 "),
        "the timeline: 下一個錯誤 1/" + String(marks) + " at its right end; the status chip says 重播")
    c.ok(r.mode.next_rect.h >= 56, "下一個錯誤 is " + String(r.mode.next_rect.h) + " px tall (56 or more, like every target)")
    var nx = center(r.mode.next_rect)
    r.tap(nx[0], nx[1])
    c.ok(r.mode.mark_at == (1 % marks) and r.mode.ed.play_frame == r.mode.ed.marks[r.mode.mark_at].frame, "下一個錯誤: mark " + String(r.mode.mark_at + 1) + ", frame " + String(r.mode.ed.play_frame))
    c.ok(len(r.mode.journal.lines) == lines0, "loading and going through the errors journal nothing")
    _ = r.mode.line("seek 60")
    c.ok(r.mode.ed.world.hash() == h60, "seek 60: the hash the play had when it was saved")
    r.tap(play[0], play[1])
    c.ok(not r.mode.ed.playing and not r.mode.ed.replaying and r.mode.mark_at == -1 and scene_hash(r.mode.ed) == s0 and r.mode.next_rect.w == 0,
        "停止: the report is gone, the scene as before")
    var back = len(r.mode.ed.selection) == len(sel_before)
    for i in range(min(len(sel_before), len(r.mode.ed.selection))):
        back = back and r.mode.ed.selection[i] == sel_before[i]
    var ct = r.mode.cam_target
    c.ok(back and ct[0] == cam_before[0] and ct[1] == cam_before[1] and ct[2] == cam_before[2],
        "停止: the selection (" + String(len(sel_before)) + ") and the camera from before the load")


def read_file_bytes(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def last_line(r: Run) -> String:
    var j = r.mode.journal.lines.copy()
    return j[len(j) - 1] if len(j) > 0 else String()


def pick_file(mut r: Run, name: String, var data: List[UInt8]) raises -> Bool:
    """Tap 匯入 on the strip (closing the panel first: the strip shows when it is closed) and answer the open dialog with
    this file. False when no dialog was asked for."""
    if r.mode.panel_open:
        var close = center(r.mode.layout.close)
        r.tap(close[0], close[1])
    if r.mode.layout.strip.w <= 0:
        return False
    var imp = center(r.mode.layout.strip_buttons[5])
    r.tap(imp[0], imp[1])
    var reqs = r.mode.file_requests()
    if len(reqs) != 1:
        return False
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, name, data^))
    r.frames(2)
    return True


def assets_module(mut c: Check) raises:
    print("module, step 6a: imported assets")
    var r = Run()
    r.frames(2)
    var s0 = scene_hash(r.mode.ed)
    var imp = center(r.mode.layout.strip_buttons[5])
    r.tap(imp[0], imp[1])
    var reqs = r.mode.file_requests()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_OPEN and reqs[0].accept == ".glb,.gltf,.wav,.mp3,.flac,.cap,.ldpc,.vdb,.abc" and r.mode.import_id == reqs[0].id,
         "匯入 on the strip: one open dialog for what ludens import takes (" + (reqs[0].accept if len(reqs) == 1 else String()) + ")")
    r.tap(imp[0], imp[1])
    c.ok(len(r.mode.file_requests()) == 0, "while the dialog is open 匯入 is off")
    var said = len(r.mode.ed.messages)
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_CANCELLED, String(), List[UInt8]()))
    c.ok(r.mode.import_id == -1 and len(r.mode.ed.messages) == said and scene_hash(r.mode.ed) == s0, "cancelled: no message, nothing imported")
    # a mesh
    var hum = read_file_bytes("assets/starter/src/humanoid.glb")
    var lines0 = len(r.mode.journal.lines)
    c.ok(pick_file(r, "My Hero (1).glb", hum.copy()), "匯入 again: a dialog")
    var l = last_line(r)
    c.ok(len(r.mode.journal.lines) == lines0 + 1 and l.startswith("asset_import assets/My_Hero__1_.glb "), "the picked file is one journal line: " + l)
    c.ok(r.mode.panel_open and r.mode.tab == Tab.assets and r.mode.asset_open == "assets/My_Hero__1_.glb", "the panel opens on 素材 at the new asset")
    var hero = String("assets/My_Hero__1_.glb")
    var page = r.mode.page_panel()
    c.ok(has(page, '"is":"asset"') and has(page, '"name":"My_Hero__1_.glb","loaded":true,"remove":true,') and has(page, '"tris":{"value":180,"less":true,"more":false}')
             and has(page, "碰撞 180 三角形") and has(page, '"dots":{"size":[') and not drawn_has(r, "碰撞"),
         "its page: the two values, the bake report and the points of its views (" + String(page.byte_length()) + " bytes), nothing drawn")
    # the collision budget: - halves it (one asset_settings line, a re-import), 預設 drops it
    _press(r, "asset_tris_less " + hero)
    l = last_line(r)
    var ek = r.mode.ed.shelf.entry(hero)
    var art = r.mode.ed.shelf.db.entries[ek].artifact.copy()
    var col = Int(art[24]) | (Int(art[25]) << 8)
    c.ok(l == "asset_settings " + hero + " simplify_tris=90" and col <= 90, "- on 碰撞面數: " + l + ", collision triangles now " + String(col))
    _press(r, "asset_angle_more " + hero)
    l = last_line(r)
    c.ok(l == "asset_settings " + hero + " simplify_tris=90 active_angle_deg=10", "+ on 平滑角度 keeps the budget: " + l)
    c.ok(has(r.mode.page_panel(), '"tris":{"value":90,') and has(r.mode.page_panel(), '"angle":{"value":10,') and has(r.mode.page_panel(), '"defaults":true'), "the page gets both")
    _press(r, "asset_defaults " + hero)
    l = last_line(r)
    c.ok(l == "asset_settings " + hero and r.mode.ed.shelf.sources[r.mode.ed.shelf.find(hero)].settings == "", "預設: " + l)
    # back to the list; a damaged file and a file no importer takes
    _press(r, "asset_back")
    c.ok(r.mode.asset_open == "" and has(r.mode.page_panel(), '"is":"assets"') and has(r.mode.page_panel(), '"failed":0,"list":{"count":1,'), "返回: the list, one row")
    # the page starts at its top each time it is opened: from the list, and by a file of its name; not after another tab
    var opens = String(r.mode.asset_opens)
    _press(r, "asset " + hero)
    opens += " " + String(r.mode.asset_opens)
    _press(r, "props")
    _press(r, "assets")
    opens += " " + String(r.mode.asset_opens)
    _ = pick_file(r, "My Hero (1).glb", hum.copy())
    c.ok(opens == "1 2 2" and has(r.mode.page_panel(), '"opens":3,"asset":{"path":"' + hero + '"'), "the page is opened anew from the list and by an import, not by a tab: " + opens + " " + String(r.mode.asset_opens))
    _press(r, "asset_back")
    var junk = List[UInt8]()
    for i in range(64):
        junk.append(UInt8(i * 3))
    _ = pick_file(r, "crate.glb", junk^)
    _press(r, "asset_back")
    c.ok(has(r.mode.page_panel(), '"crate","box","失敗",1]') and has(r.mode.page_panel(), '"failed":1,"list":{"count":2,'), "a damaged mesh is listed as failed, and counted")
    var steps = len(r.mode.ed.order)
    var txt = List[UInt8]()
    txt.append(65)
    _ = pick_file(r, "notes.txt", txt^)
    c.ok(len(r.mode.ed.order) == steps and "no importer" in r.mode.ed.messages[len(r.mode.ed.messages) - 1], "a .txt is refused with the reason: " + r.mode.ed.messages[len(r.mode.ed.messages) - 1])
    # the 素材 tab lists them; a row opens the page; 移除 removes; the rail's undo brings it back
    r.mode.panel_open = True
    r.frames(2)
    var tab = center(r.mode.layout.tabs[Tab.assets.code()])
    r.tap(tab[0], tab[1])
    c.ok(r.mode.tab == Tab.assets and has(r.mode.page_panel(), '"count":2,'), "a tap on the 素材 tab: 2 rows")
    _press(r, "asset assets/crate.glb")
    c.ok(r.mode.asset_open == "assets/crate.glb" and has(r.mode.page_panel(), "匯入失敗"), "a row opens its page (the reason shown): " + r.mode.asset_open)
    _press(r, "asset_remove assets/crate.glb")
    c.ok(last_line(r) == "asset_remove assets/crate.glb" and r.mode.ed.shelf.find("assets/crate.glb") < 0 and r.mode.asset_open == "", "移除: " + last_line(r))
    var undo = center(r.mode.layout.rail_buttons[RAIL_UNDO])
    r.tap(undo[0], undo[1])
    c.ok(r.mode.ed.shelf.find("assets/crate.glb") >= 0 and "asset.crate" in r.mode.ed.asset_text, "復原 brings it back")
    # playing: 匯入 is off
    _ = r.mode.line("play")
    r.frames(2)
    if r.mode.layout.strip.w > 0:
        imp = center(r.mode.layout.strip_buttons[5])
        r.tap(imp[0], imp[1])
    c.ok(len(r.mode.file_requests()) == 0, "while playing 匯入 asks for no dialog")
    _ = r.mode.line("stop")
    # 300 sounds: the page gets the rows it asks for, the frame stays short
    var t0 = perf_counter_ns()
    for i in range(300):
        var w = List[UInt8]()
        for ch in "RIFF".as_bytes():
            w.append(ch)
        for v in [44, 0, 0, 0]:
            w.append(UInt8(v))
        for ch in "WAVEfmt ".as_bytes():
            w.append(ch)
        for v in [16, 0, 0, 0, 1, 0, 1, 0, 0x44, 0xAC, 0, 0, 0x88, 0x58, 1, 0, 2, 0, 16, 0]:
            w.append(UInt8(v))
        for ch in "data".as_bytes():
            w.append(ch)
        for v in [8, 0, 0, 0, i % 256, 0, 1, 0, 2, 0, 3, 0]:
            w.append(UInt8(v))
        var sha = r.mode.ed.shelf.put_blob(w^)
        _ = r.mode.line("asset_import sfx/s" + String(i) + ".wav " + sha)
    var import_ms = Float64(perf_counter_ns() - t0) / 1e6
    r.mode.asset_open = String()
    r.frames(2)
    var t1 = perf_counter_ns()
    r.frames(30)
    var frame_ms = Float64(perf_counter_ns() - t1) / 1e6 / 30.0
    var kb = r.mode.page_panel().byte_length()
    r.mode.page_line("view assets 200 40")
    page = r.mode.page_panel()
    c.ok(len(r.mode.ed.shelf.sources) == 302 and has(page, '"count":302,"from":200,') and kb < 10000 and page.byte_length() < 10000,
         "302 assets: " + String(kb) + " bytes for the page, " + String(page.byte_length()) + " with 40 rows from the 200th; 300 imports " + String(import_ms) + " ms, a frame " + String(frame_ms) + " ms")


def item_of(mut r: Run, h: Int64) raises -> Int:
    """Index of body `h`'s item in the scene's draw list (bodies in `world.bodies()` order, none hidden here)."""
    var hs = r.mode.ed.world.bodies()
    for i in range(len(hs)):
        if hs[i] == h:
            return i
    return -1


def material_module(mut c: Check) raises:
    print("module, step 6b")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    var s0 = scene_hash(r.mode.ed)
    var tp = r.screen_of(hs[4])
    r.tap(tp[0], tp[1])
    var a = r.mode.ed.selection[0]
    c.ok(has(r.mode.page_panel(), '"material":{"at":-1,') and has(r.mode.page_panel(), '"names":[]}'), "a body with no material: none, and none to choose from")
    send(r, "material_new mat1 pbr selection")
    var items = r.mode.scene()
    var ia = item_of(r, a)
    var page = r.mode.page_panel()
    c.ok(items[ia].material == MAT_PBR and has(page, '"at":0,') and has(page, '"names":["mat1"],"users":1,') and has(page, '"next_kind":"color"'), "新增: the box is drawn pbr, the page gets mat1")
    send(r, "material_set mat1 kind color")
    c.ok(r.mode.scene()[ia].material == MAT_COLOR and has(r.mode.page_panel(), '"next_kind":"uv"'), "種類 pbr -> color")
    send(r, "material_set mat1 color 0.85 0.80 0.80")
    send(r, "material_set mat1 roughness 0.45")
    send(r, "material_set mat1 layer 2")
    page = r.mode.page_panel()
    var values = page.find('"values":[')
    c.ok(abs(number_after(page, '"values":[') - 0.85) < 1e-6 and has(page, ",2]}") and r.mode.scene()[ia].layer == 2 and values, "紅, 粗糙度 and 貼圖層: " + page[byte=values.or_else(0):])
    # a second box takes mat1 with >
    r.mode.panel_open = False
    r.frames(2)
    var tq = r.screen_of(hs[3])
    r.tap(tq[0], tq[1])
    c.ok(has(r.mode.page_panel(), '"material":{"at":-1,'), "another box: no material yet")
    send(r, "body_material mat1 selection")
    c.ok(r.mode.ed.materials.of_body(r.mode.ed.selection[0]) >= 0 and has(r.mode.page_panel(), '"users":2,'), "> on it: two bodies show mat1")
    send(r, "select " + String(hs[2]) + " add")
    c.ok(has(r.mode.page_panel(), '"material":{"at":-2,'), "with a body that has none: the materials differ")
    send(r, "select " + String(hs[3]))
    send(r, "material_delete mat1")
    c.ok(len(r.mode.ed.materials.defs) == 0 and has(r.mode.page_panel(), '"names":[]}'), "刪除: " + last_line(r))
    var undo = center(r.mode.layout.rail_buttons[RAIL_UNDO])
    r.tap(undo[0], undo[1])
    c.ok(len(r.mode.ed.materials.defs) == 1 and r.mode.ed.materials.of_body(a) >= 0, "復原: mat1 back on both boxes")
    var undone = 0
    while r.mode.ed.undo():
        undone += 1
    c.ok(undone == 6 and scene_hash(r.mode.ed) == s0, String(undone) + " more undos (6 material steps): the scene from before")


def _x_of(r: Run, i: Int) raises -> Float64:
    return Float64(r.mode.ed.world.state(r.mode.ed.world.bodies()[i]).pos[0])


def menu_tap(mut r: Run, label: String) raises:
    """A tap on the open menu's row `label`; an error when the menu has no such row."""
    for i in range(len(r.mode.menu_labels)):
        if r.mode.menu_labels[i] == label:
            var at = center(r.mode.menu_rects[i])
            r.tap(at[0], at[1])
            return
    raise Error("no menu row " + label)


def more_tap(mut r: Run, label: String) raises:
    """更多 > `label`."""
    var more = center(r.mode.layout.top[TOP_MORE])
    r.tap(more[0], more[1])
    r.frame()
    menu_tap(r, label)


def _draft_row(mut r: Run, row: Int) raises:
    """更多 > 匯出草稿 (0) or 合併草稿 (1)."""
    more_tap(r, "匯出草稿" if row == 0 else "合併草稿")


def draft_module(mut c: Check) raises:
    print("module, step 7: drafts, merge, autosave")
    var a = Run()
    var b = Run()
    a.frames(2)
    b.frames(2)
    var s_start = scene_hash(a.mode.ed)
    c.ok(scene_hash(b.mode.ed) == s_start, "two editors start from the same scene")
    # B moves box 1 and saves a draft; A moves box 0
    _ = b.mode.line("set_body x 7.0 " + String(b.mode.ed.world.bodies()[1]))
    _ = a.mode.line("set_body x -7.0 " + String(a.mode.ed.world.bodies()[0]))
    _draft_row(b, 0)
    var reqs = b.mode.file_requests()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_SAVE and reqs[0].name == "ludens-scene" + DRAFT_SUFFIX and len(reqs[0].bytes) > 0,
        "更多 > 匯出草稿: one save dialog, " + (reqs[0].name if len(reqs) == 1 else String()) + ", " + String(len(reqs[0].bytes) if len(reqs) == 1 else 0) + " bytes")
    var name = reqs[0].name if len(reqs) == 1 else String()
    var data = reqs[0].bytes.copy() if len(reqs) == 1 else List[UInt8]()
    b.mode.file_result(FileResult(FILE_SAVE, reqs[0].id, FILE_OK, name, List[UInt8]()))
    c.ok(b.mode.ed.base_text.byte_length() > 0 and b.mode.ed.messages[len(b.mode.ed.messages) - 1] == "已匯出 " + name, "the host saved it: 已匯出 in the log, the base moved")
    # A: cancelled, half a file, a file that is not a draft
    _draft_row(a, 1)
    reqs = a.mode.file_requests()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_OPEN and reqs[0].accept == DRAFT_SUFFIX, "合併草稿: one open dialog for " + DRAFT_SUFFIX)
    a.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_CANCELLED, String(), List[UInt8]()))
    var sa = scene_hash(a.mode.ed)
    _draft_row(a, 1)
    reqs = a.mode.file_requests()
    var cut = List[UInt8]()
    for i in range(len(data) // 2):
        cut.append(data[i])
    a.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "half" + DRAFT_SUFFIX, cut^))
    c.ok(scene_hash(a.mode.ed) == sa and a.mode.ed.messages[len(a.mode.ed.messages) - 1].startswith("half" + DRAFT_SUFFIX + "："), "half a file: refused, the reason in the log, the scene as before")
    _draft_row(a, 1)
    reqs = a.mode.file_requests()
    var junk = List[UInt8]()
    for i in range(300):
        junk.append(UInt8(i % 251))
    a.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "junk" + DRAFT_SUFFIX, junk^))
    c.ok(scene_hash(a.mode.ed) == sa and a.mode.page != Page.merge and a.mode.ed.messages[len(a.mode.ed.messages) - 1] == "junk" + DRAFT_SUFFIX + "：不是有效的草稿檔",
        "not a draft: refused, the scene as before (" + a.mode.ed.messages[len(a.mode.ed.messages) - 1] + ")")
    # A merges B's draft: different boxes, no conflict, both moves in
    _draft_row(a, 1)
    reqs = a.mode.file_requests()
    var t0 = perf_counter_ns()
    a.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, name, data.copy()))
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    a.frames(2)
    c.ok(a.mode.page != Page.merge and abs(_x_of(a, 0) + 7.0) < 1e-6 and abs(_x_of(a, 1) - 7.0) < 1e-6,
        "merged in " + String(ms) + " ms with no conflict: box 0 at " + String(_x_of(a, 0)) + " (A), box 1 at " + String(_x_of(a, 1)) + " (B)")
    c.ok(a.mode.ed.edits >= 2, "the merge counts as an edit: the autosave will take it (edits " + String(a.mode.ed.edits) + ")")
    # the same box moved on both sides: one conflict, the panel, swap, 套用
    var a2 = Run()
    var b2 = Run()
    a2.frames(2)
    b2.frames(2)
    _ = a2.mode.line("set_body x 3.0 " + String(a2.mode.ed.world.bodies()[0]))
    _ = b2.mode.line("set_body x 9.0 " + String(b2.mode.ed.world.bodies()[0]))
    _draft_row(b2, 0)
    reqs = b2.mode.file_requests()
    var d2 = reqs[0].bytes.copy()
    b2.mode.file_result(FileResult(FILE_SAVE, reqs[0].id, FILE_OK, "x" + DRAFT_SUFFIX, List[UInt8]()))
    _draft_row(a2, 1)
    reqs = a2.mode.file_requests()
    a2.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "x" + DRAFT_SUFFIX, d2^))
    a2.frames(2)
    c.ok(a2.mode.page == Page.merge and len(a2.mode.merge.conflicts) == 1 and abs(_x_of(a2, 0) - 3.0) < 1e-6, "same box moved on both sides: the panel lists 1 conflict, the scene is still A's")
    var row = center(a2.mode.merge_rects[0])
    a2.tap(row[0], row[1])
    c.ok(a2.mode.merge_take[0], "tap a conflict: it takes the other side's rows")
    a2.tap(row[0], row[1])
    c.ok(not a2.mode.merge_take[0], "tap again: back to mine")
    var n = len(a2.mode.merge_rects)
    c.ok(n == 5 and a2.mode.merge_rects[n - 3].w == 0 and a2.mode.merge_rects[n - 2].w == 0 and a2.mode.merge_rects[n - 1].w == 0, "one conflict: no 全用目前, no 全用草稿, no 下頁, only 套用")
    a2.tap(row[0], row[1])
    c.ok(a2.mode.merge_take[0], "tap the row: it takes theirs")
    var apply_r = center(a2.mode.merge_rects[n - 4])
    a2.tap(apply_r[0], apply_r[1])
    a2.frames(2)
    c.ok(a2.mode.page != Page.merge and abs(_x_of(a2, 0) - 9.0) < 1e-6, "套用: box 0 at " + String(_x_of(a2, 0)) + " (theirs)")
    # refused while playing
    var pl = center(a2.mode.layout.rail_buttons[RAIL_PLAY])
    a2.tap(pl[0], pl[1])
    c.ok(a2.mode.ed.playing, "play on")
    more_tap(a2, "匯出草稿")
    c.ok(len(a2.mode.file_requests()) == 0, "playing: 匯出草稿 is off (no dialog asked for)")
    a2.tap(pl[0], pl[1])
    # autosave: an edit, the debounce, the bytes, a fresh editor restores them
    var e = Run()
    e.frames(2)
    c.ok(not e.mode.autosave_due(), "no edit: nothing to autosave")
    _ = e.mode.line("set_body x 4.5 " + String(e.mode.ed.world.bodies()[0]))
    var due_at = -1
    for f in range(100):
        e.frame()
        if e.mode.autosave_due():
            due_at = f
            break
    c.ok(due_at >= 29 and due_at < 40, "autosave due after the edit goes quiet: frame " + String(due_at) + " (30 idle frames)")
    var bytes = e.mode.save_state()
    var f2 = Run()
    f2.frames(2)
    var ok = f2.mode.load_state(bytes)
    c.ok(ok and abs(_x_of(f2, 0) - 4.5) < 1e-6 and scene_hash(f2.mode.ed) == scene_hash(e.mode.ed), "reload: the scene is back, " + String(len(bytes)) + " bytes, same hash")
    var g = Run()
    g.frames(2)
    _ = g.mode.line("set_body x 1.0 " + String(g.mode.ed.world.bodies()[0]))
    c.ok(not g.mode.load_state(bytes) and abs(_x_of(g, 0) - 1.0) < 1e-6, "an edit already made: the autosave is not put over it")
    var cutb = List[UInt8]()
    for i in range(len(bytes) // 2):
        cutb.append(bytes[i])
    var h = Run()
    h.frames(2)
    var raised = False
    try:
        _ = h.mode.load_state(cutb)
    except:
        raised = True
    c.ok(raised and scene_hash(h.mode.ed) == s_start, "half an autosave: refused, the scene as before")


def graph_text_module(mut c: Check) raises:
    print("module, step 10c: typed text in a node's text parameter")
    var r = Run()
    r.frames(2)
    more_tap(r, "節點圖")
    r.frames(2)
    var ty = center(r.mode.graph_buttons[1])
    r.tap(ty[0], ty[1])
    var row0 = center(r.mode.graph_rows[0])
    r.tap(row0[0], row0[1])  # animation
    var add = center(r.mode.graph_buttons[0])
    r.tap(add[0], add[1])
    var kr = bring(r, 0)
    r.tap(kr[0], kr[1])  # a clip: its page opens
    c.ok(r.mode.graph_mode == GraphMode.node and len(r.mode.text_rects) == 1, "a clip's page has one text field (its name)")
    c.ok(not r.mode.text_want().wants, "no text field has focus yet: the host's keyboard stays closed")
    var steps = len(r.mode.ed.order)
    var f = center(r.mode.text_rects[0])
    r.tap(f[0], f[1])
    r.frames(2)
    var w = r.mode.text_want()
    c.ok(w.wants and w.w > 0 and w.h > 0, "a tap on the field asks the host for the keyboard at its caret (" + String(w.x) + "," + String(w.y) + " " + String(w.w) + "x" + String(w.h) + ")")
    var tool = r.mode.tool
    r.typed("run")
    r.key("KeyB")  # a letter key while typing: not the brush
    c.ok(r.mode.tool == tool, "a key while a field has focus does not switch the tool")
    c.ok(r.mode.text_draft == "run" and len(r.mode.ed.order) == steps and param_value(r.mode.ed.graph, 0, "name") == "", "typing 'run' is a draft: nothing in the journal yet")
    r.typed("", "ni", 2)  # an IME composition shows at the caret and changes nothing
    c.ok(r.mode.text_draft == "run" and len(r.mode.ed.order) == steps, "a composition alone changes no value")
    r.typed("x y")
    c.ok(r.mode.text_draft == "runx_y", "a space becomes _ (" + r.mode.text_draft + ")")
    r.key("Backspace")
    r.key("Backspace")
    r.key("Backspace")
    c.ok(r.mode.text_draft == "run", "Backspace removes the last letter (" + r.mode.text_draft + ")")
    r.key("Enter")
    c.ok(param_value(r.mode.ed.graph, 0, "name") == "run" and len(r.mode.ed.order) == steps + 1 and r.mode.text_draft == "", "Enter sends one graph_set (" + param_value(r.mode.ed.graph, 0, "name") + ")")
    c.ok(not r.mode.text_want().wants, "Enter ends the edit: the host's keyboard closes")
    f = center(r.mode.text_rects[0])
    r.tap(f[0], f[1])
    r.frames(2)
    r.typed("!")
    r.key("Home")
    r.typed("a")
    c.ok(r.mode.text_draft == "arun!", "Home moves the caret to the start (" + r.mode.text_draft + ")")
    var away = center(r.mode.graph_rows[0])
    r.tap(away[0], away[1] + 130)  # a tap elsewhere than the field ends the edit
    r.frames(2)
    c.ok(param_value(r.mode.ed.graph, 0, "name") == "arun!" and len(r.mode.ed.order) == steps + 2, "leaving the field sends the draft: a second step (" + param_value(r.mode.ed.graph, 0, "name") + ")")
    # leaving the page with a name half typed sends it too
    f = center(r.mode.text_rects[0])
    r.tap(f[0], f[1])
    r.frames(2)
    r.typed("z")
    var back = center(r.mode.graph_buttons[0])
    r.tap(back[0], back[1])
    c.ok(param_value(r.mode.ed.graph, 0, "name") == "arun!z" and r.mode.graph_mode == GraphMode.list and not r.mode.text_want().wants, "返回 with a draft sends it (" + param_value(r.mode.ed.graph, 0, "name") + ")")
    r.key("KeyZ", ctrl=True)
    c.ok(param_value(r.mode.ed.graph, 0, "name") == "arun!", "one Ctrl+Z puts the one before back")
    c.ok(not r.mode.text_want().wants, "no focus: the host's keyboard is closed")
    # and so does a button of the page's bars, which no finger on the canvas goes with
    var again = center(r.mode.graph_rows[0])
    r.tap(again[0], again[1])
    r.frames(2)
    f = center(r.mode.text_rects[0])
    r.tap(f[0], f[1])
    r.frames(2)
    r.typed("w")
    c.ok(r.mode.ui.focus >= 0 and r.mode.text_draft == "arun!w", "a name half typed again (" + r.mode.text_draft + ")")
    _press(r, "to_graph")
    c.ok(param_value(r.mode.ed.graph, 0, "name") == "arun!w" and r.mode.graph_mode == GraphMode.list and r.mode.ui.focus < 0 and not r.mode.text_want().wants,
        "節點圖 in the left bar with a draft sends it, and keys write nowhere (" + param_value(r.mode.ed.graph, 0, "name") + ")")


def _open_sheet(mut r: Run) raises:
    """更多 > 事件表."""
    more_tap(r, "事件表")
    r.frames(2)


def sheet_module(mut c: Check) raises:
    print("module, step 10c: the event sheet page")
    var r = Run()
    r.frames(2)
    _open_sheet(r)
    c.ok(r.mode.page == Page.sheet and r.mode.sheet_mode == SheetMode.list and len(r.mode.sheet_buttons) == 2, "事件表 opens its list page with two buttons (事件, 狀態機)")
    c.ok(r.mode.sheet_buttons[0].h >= 56 * r.mode.layout.k - 0.5, "事件 is at least 56 dp tall")
    var steps = len(r.mode.ed.order)
    var add = center(r.mode.sheet_buttons[0])
    r.tap(add[0], add[1])
    r.frames(2)
    c.ok(r.mode.ed.sheet_text.strip() == "event 0" and r.mode.sheet_mode == SheetMode.event and len(r.mode.ed.order) == steps + 1, "事件 adds `event 0` as one step and opens it (" + r.mode.ed.sheet_text.strip() + ")")
    c.ok(len(r.mode.sheet_buttons) == 4, "an event page has four bottom buttons")
    var cond = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 3])
    r.tap(cond[0], cond[1])
    r.frames(2)
    c.ok(r.mode.sheet_mode == SheetMode.add and len(r.mode.sheet_rows) >= 5, "條件 lists the conditions to pick from (" + String(len(r.mode.sheet_rows)) + " rows)")
    var t0 = center(r.mode.sheet_rows[0])
    r.tap(t0[0], t0[1])  # tick_mod 30
    r.frames(2)
    var act = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 2])
    r.tap(act[0], act[1])
    r.frames(2)
    var a0 = center(r.mode.sheet_rows[0])
    r.tap(a0[0], a0[1])  # add score 1
    r.frames(2)
    c.ok(r.mode.ed.sheet_text.strip() == "event 0\nwhen tick_mod 30\ndo add score 1" and len(r.mode.ed.order) == steps + 3, "a condition and an action: three lines, three steps (" + r.mode.ed.sheet_text.strip() + ")")
    # edit the action's line: the caret is at the end, so typing appends
    open_line(r, 1)
    var f = center(r.mode.field_cells[1])  # the amount
    r.tap(f[0], f[1])
    r.frames(2)
    r.typed("0")
    r.key("Enter")
    c.ok(r.mode.ed.sheet_text.strip().endswith("do add score 10") and len(r.mode.ed.order) == steps + 4, "Enter sends one sheet_replace (" + r.mode.ed.sheet_text.strip() + ")")
    r.frames(2)
    c.ok(r.mode.sheet_edit == 2 and len(r.mode.field_cells) == 2, "the line stays open for its other part")
    # a line that does not parse is refused: text and history stay
    var before = r.mode.ed.sheet_text
    r.frames(2)
    f = center(r.mode.field_cells[1])
    r.tap(f[0], f[1])
    r.frames(2)
    r.key("Home")
    r.typed("zz")
    r.key("Enter")
    r.frames(2)
    c.ok(r.mode.ed.sheet_text == before and len(r.mode.ed.order) == steps + 4, "an unparsable line is refused: the sheet and the history are unchanged")
    # x on the condition deletes that one line
    open_line(r, 0)
    var x = center(r.mode.line_buttons[0])
    r.tap(x[0], x[1])
    r.frames(2)
    c.ok(r.mode.ed.sheet_text.strip() == "event 0\ndo add score 10" and len(r.mode.ed.order) == steps + 5, "x deletes one line as one step (" + r.mode.ed.sheet_text.strip() + ")")
    r.key("KeyZ", ctrl=True)
    c.ok(r.mode.ed.sheet_text.strip() == "event 0\nwhen tick_mod 30\ndo add score 10", "Ctrl+Z puts the line back")
    # 刪除事件 takes the header and its lines
    r.frames(2)
    if r.mode.sheet_edit >= 0:
        open_line(r, r.mode.sheet_edit - r.mode.sheet_at - 1)  # a second tap closes it
    var rm = bring_delete(r)
    r.tap(rm[0], rm[1])
    r.frames(2)
    c.ok(r.mode.ed.sheet_text.strip() == "" and r.mode.sheet_mode == SheetMode.list, "刪除事件 removes the event and its lines, back to the list")
    r.key("KeyZ", ctrl=True)
    c.ok(r.mode.ed.sheet_text.strip() == "event 0\nwhen tick_mod 30\ndo add score 10", "one Ctrl+Z brings the whole event back")


def open_line(mut r: Run, i: Int) raises:
    """A tap on line `i` of the open event, section or machine: its parts and buttons show under it."""
    var at = bring_sheet(r, i + 1)  # row 0 is the heading
    r.tap(at[0], at[1])
    r.frames(2)


def bring_delete(mut r: Run) raises -> Tuple[Float32, Float32]:
    """The middle of 刪除整個…, the page's last row, dragged into view."""
    var c = r.mode.layout.content
    for _ in range(16):
        var b = r.mode.sheet_buttons[0]
        if b.y >= c.y and b.y + b.h <= c.y + c.h:
            break
        drag(r, c.x + c.w / 2, c.y + c.h - 20, c.x + c.w / 2, c.y + 60, steps=8)
        r.frames(60)
    return center(r.mode.sheet_buttons[0])


def bring_sheet(mut r: Run, i: Int) raises -> Tuple[Float32, Float32]:
    """The middle of sheet page row `i`, after dragging the list until the whole row is inside the scrolling area."""
    var k = r.mode.layout.k
    var content = r.mode.layout.content
    var bottom = content.y + content.h + 0.5
    var top = r.mode.layout.close.y + r.mode.layout.close.h - 0.5
    for _ in range(16):
        var row = r.mode.sheet_rows[i]
        if row.y + row.h <= bottom and row.y >= top:
            break
        var x = content.x + content.w / 2
        if row.y + row.h > bottom:
            drag(r, x, bottom - 10 * k, x, bottom - 120 * k, steps=8)
        else:
            drag(r, x, top + 10 * k, x, top + 120 * k, steps=8)
        r.frames(30)
    return center(r.mode.sheet_rows[i])


def machine_module(mut c: Check) raises:
    print("module, step 12a: a state machine of 12 states and 30 transitions from nothing, by taps (T30)")
    var r = Run()
    r.frames(2)
    _open_sheet(r)
    var taps = 0
    var steps = len(r.mode.ed.order)
    var add = center(r.mode.sheet_buttons[1])
    r.tap(add[0], add[1])
    taps += 1
    r.frames(2)
    c.ok(r.mode.ed.sheet_text.strip() == "machine 狀態機1" and r.mode.sheet_mode == SheetMode.event and len(r.mode.sheet_buttons) == 4,
        "狀態機 adds `machine 狀態機1` and opens it, with 刪除 狀態 轉換 返回")
    for _ in range(12):
        var b = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 3])
        r.tap(b[0], b[1])
        taps += 1
        r.frames(2)
    var sheet = Sheet.parse(r.mode.ed.sheet_text)
    c.ok(len(sheet.machines) == 1 and len(sheet.machines[0].states) == 12 and sheet.machines[0].states[11] == "狀態12",
        "12 taps on 狀態: 12 states, 狀態1..狀態12, one undo step each (" + String(len(r.mode.ed.order) - steps) + " steps)")
    var small = 0
    var k = r.mode.layout.k
    for i in range(30):
        if r.mode.sheet_mode != SheetMode.event:
            c.ok(False, "transition " + String(i) + " did not return to the machine's page: view " + String(r.mode.sheet_mode) + ", " + last_line(r))
            break
        var go = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 2])
        r.tap(go[0], go[1])
        taps += 1
        r.frames(2)
        if r.mode.sheet_mode != SheetMode.pick:
            break
        var frm = i % 12
        var p = bring_sheet(r, frm)
        r.tap(p[0], p[1])
        taps += 1
        r.frames(2)
        var to = (i * 7 + 1) % 11  # among the 11 other states
        p = bring_sheet(r, to)
        r.tap(p[0], p[1])
        taps += 1
        r.frames(2)
        if r.mode.sheet_mode != SheetMode.add:
            break
        for row in r.mode.sheet_rows:
            if row.h < 56 * k - 0.5:
                small += 1
        p = bring_sheet(r, 1)  # var score >= 1
        r.tap(p[0], p[1])
        taps += 1
        r.frames(2)
    sheet = Sheet.parse(r.mode.ed.sheet_text)
    c.ok(len(sheet.machines[0].t_from) == 30 and small == 0,
        "30 transitions, each 轉換 + from + to + condition: " + String(taps) + " taps for the whole machine, every row 56 dp or taller")
    c.ok(len(r.mode.ed.order) - steps == 43, "one undo step per line: 1 + 12 + 30 = " + String(len(r.mode.ed.order) - steps))
    var froms = 0
    for t in range(30):
        if sheet.machines[0].t_from[t] == t % 12:
            froms += 1
    c.ok(froms == 30, "each transition leaves the state it was picked from")
    # rename a state in its field: every transition from and to it follows, one step
    var lines = sheet_lines(r.mode.ed.sheet_text)
    var st = -1
    for i in range(len(lines)):
        if lines[i] == "state 狀態2":
            st = i
    var before = len(r.mode.ed.order)
    r.mode.ed.request("sheet_state_rename " + String(st) + " 憤怒")
    r.frames(2)
    sheet = Sheet.parse(r.mode.ed.sheet_text)
    var named = 0
    for l in sheet_lines(r.mode.ed.sheet_text):
        if "憤怒" in l:
            named += 1
    c.ok(sheet.machines[0].states[1] == "憤怒" and "狀態2 " not in r.mode.ed.sheet_text and len(r.mode.ed.order) == before + 1,
        "renaming 狀態2 to 憤怒 rewrites the state and its " + String(named - 1) + " transitions in one step")
    # x on a state line removes it with its transitions
    lines = sheet_lines(r.mode.ed.sheet_text)
    var n_go = len(sheet.machines[0].t_from)
    var touching = 0
    for t in range(n_go):
        if sheet.machines[0].t_from[t] == 1 or sheet.machines[0].t_to[t] == 1:
            touching += 1
    r.mode.ed.request("sheet_state_delete " + String(st))
    r.frames(2)
    sheet = Sheet.parse(r.mode.ed.sheet_text)
    c.ok(len(sheet.machines[0].states) == 11 and len(sheet.machines[0].t_from) == n_go - touching,
        "deleting 憤怒 removes it and its " + String(touching) + " transitions in one step")
    r.key("KeyZ", ctrl=True)
    r.frames(2)
    sheet = Sheet.parse(r.mode.ed.sheet_text)
    c.ok(len(sheet.machines[0].states) == 12 and len(sheet.machines[0].t_from) == 30,
        "Ctrl+Z puts them back (" + String(len(sheet.machines[0].states)) + " states, " + String(len(sheet.machines[0].t_from)) + " transitions, focus " + String(r.mode.ui.focus) + ", last message " + last_line(r) + ")")
    # the list row of the machine says its size
    var back = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 1])
    r.tap(back[0], back[1])
    r.frames(2)
    c.ok(r.mode.sheet_mode == SheetMode.list and drawn_has(r, "12 狀態 30 轉換"), "the list shows `machine 狀態機1 · 12 狀態 30 轉換`")



def _page_corners(mut c: Check, r: Run, name: String, most: Int):
    """The page on screen draws at most `most` rounded boxes, none with a corner over CORNER_DP."""
    var k = r.mode.layout.k
    var boxes = rounded(r)
    var big = Float32(0)
    for b in boxes:
        big = max(big, b.w / k)
    c.ok(len(boxes) <= most and big <= CORNER_DP + 0.01,
        name + ": " + String(len(boxes)) + " rounded boxes (at most " + String(most) + "), the largest corner " + String(big) + " dp")


def _apart(mut c: Check, r: Run, name: String, rects: List[Rect]):
    """Buttons beside each other stand BUTTON_GAP_DP apart: closer than that they read as the cells of one value."""
    var least = Float32(1e9)
    for i in range(1, len(rects)):
        least = min(least, (rects[i].x - rects[i - 1].x - rects[i - 1].w) / r.mode.layout.k)
    c.ok(least >= BUTTON_GAP_DP - 0.01 and least < 1e8, name + ": " + String(least) + " dp apart (" + String(BUTTON_GAP_DP) + ")")


def _from_the_line(mut c: Check, r: Run, name: String, first: Rect):
    """A page's list starts at the line under its title and at the panel's edge, with no strip of panel in between."""
    var lay = r.mode.layout.copy()
    c.ok(abs(first.y - lay.close.y - lay.close.h) < 0.01 and abs(first.x - lay.panel.x) < 0.01,
        name + ": the list starts at the line under the title (" + String(first.y - lay.close.y - lay.close.h) + ", " + String(first.x - lay.panel.x) + ")")


def _shut(mut r: Run) raises:
    var close = center(r.mode.layout.close)
    r.tap(close[0], close[1])
    r.frames(2)


def corners_module(mut c: Check) raises:
    print("module: rounded corners, one small radius and only on a box that stands alone")
    var r = Run()
    r.corners = False
    var hs = r.mode.ed.world.bodies()
    var n = String(hs[len(hs) - 1])
    for line in ["event 1 once", "when tick_mod 30", "do add score 1", "when var score >= 3", "do sound 7", "event 2", "when exists @" + n, "do remove @" + n]:
        _ = r.mode.line("sheet_insert " + String(len(sheet_lines(r.mode.ed.sheet_text))) + " " + line)
    for line in ["machine boss", "state patrol", "state angry", "state down", "go patrol angry when var hp < 200", "go angry down when var hp < 1"]:
        _ = r.mode.line("sheet_insert " + String(len(sheet_lines(r.mode.ed.sheet_text))) + " " + line)
    for line in ["graph_type animation", "graph_add 0 clip", "graph_add 1 clip", "graph_add 2 blend2", "graph_wire 0.out 2.a", "graph_wire 1.out 2.b", "graph_add 3 output", "graph_wire 2.out 3.pose",
            "curve_add 0 0 0", "curve_add 1.5 2.4 1", "curve_add 3 1.1 2", "dialogue_insert 0 === greet", "dialogue_insert 1 a: hello", "dialogue_insert 2 * yes -> END"]:
        _ = r.mode.line(line)
    r.frames(2)
    _page_corners(c, r, "the main screen", 0)
    var brush = center(r.mode.layout.strip_buttons[0])
    r.tap(brush[0], brush[1])
    _page_corners(c, r, "the main screen, a shape chosen", 0)
    r.tap(brush[0], brush[1])
    var fil = center(r.mode.layout.top[TOP_FILTER])
    r.tap(fil[0], fil[1])
    _page_corners(c, r, "顯示與鎖定", 0)
    _shut(r)
    var p = r.screen_of(hs[4])
    r.tap(p[0], p[1])
    _page_corners(c, r, "屬性, the module's part", 0)
    var tab = center(r.mode.layout.tabs[Tab.entities.code()])
    r.tap(tab[0], tab[1])
    _page_corners(c, r, "物件, the module's part", 0)
    tab = center(r.mode.layout.tabs[Tab.assets.code()])
    r.tap(tab[0], tab[1])
    _page_corners(c, r, "素材, the module's part", 0)
    _ = pick_file(r, "hero.glb", read_file_bytes("assets/starter/src/humanoid.glb"))
    _page_corners(c, r, "one asset, the module's part", 0)
    _shut(r)
    _ = r.mode.line("delete_body " + n)
    r.frames(2)
    var chip = center(r.mode.layout.status)
    r.tap(chip[0], chip[1])
    _page_corners(c, r, "問題", len(r.mode.check_buttons))  # one 修正 a row, 效能
    _from_the_line(c, r, "問題", r.mode.check_rows[0])
    _shut(r)
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    r.frames(30)
    _page_corners(c, r, "playing", 1)  # the timeline
    r.tap(chip[0], chip[1])
    _page_corners(c, r, "效能 while playing", 2)
    _shut(r)
    play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    r.frames(2)
    var more = center(r.mode.layout.top[TOP_MORE])
    r.tap(more[0], more[1])
    _page_corners(c, r, "更多", 1)  # the menu
    r.tap(more[0], more[1])
    more_tap(r, "說明")
    _page_corners(c, r, "說明", 0)
    _shut(r)
    more_tap(r, "路徑")
    _page_corners(c, r, "路徑", 0)
    _shut(r)
    more_tap(r, "節點圖")
    _page_corners(c, r, "節點圖, 4 nodes", 4)
    var node = center(r.mode.graph_rows[2])
    r.tap(node[0], node[1])
    _page_corners(c, r, "one node", 0)
    _shut(r)
    _open_sheet(r)
    _page_corners(c, r, "事件表, 2 events and a state machine", 0)
    _from_the_line(c, r, "事件表", r.mode.sheet_rows[0])
    var row = center(r.mode.sheet_rows[0])
    r.tap(row[0], row[1])
    _page_corners(c, r, "one event, 4 lines", 0)
    row = center(r.mode.sheet_rows[1])
    r.tap(row[0], row[1])
    r.frames(2)
    _page_corners(c, r, "one event, a line open", 2)
    _shut(r)
    more_tap(r, "對話")
    r.frames(2)
    _page_corners(c, r, "對話", 0)
    row = center(r.mode.sheet_rows[0])
    r.tap(row[0], row[1])
    _page_corners(c, r, "one dialogue", 0)
    _shut(r)
    more_tap(r, "資料表")
    r.frames(2)
    _page_corners(c, r, "資料表, none open", 2)
    _open_weapons(c, r, 3)
    _page_corners(c, r, "資料表, 600 rows", 0)
    row = center(r.mode.table_rows[3])
    r.tap(row[0], row[1])
    _page_corners(c, r, "one table cell", 5)  # what does something: 顯示 %, 模擬掉落, 重設, 完成 (and 改成 N on a bad value)
    var last = len(r.mode.table_buttons)
    _apart(c, r, "重設 and 完成", [r.mode.table_buttons[last - 2], r.mode.table_buttons[last - 1]])


def machine_play_module(mut c: Check) raises:
    print("module, step 12b: while playing, the machine's page marks its state and flashes the transition it took")
    var r = Run()
    r.frames(2)
    r.mode.ed.request("sheet_insert 0 event 0 once")
    r.frames(1)
    for line in [
        "do set hp 30", "event 1", "do add hp -1", "machine boss", "state patrol", "state angry", "state phase2",
        "go patrol angry when var hp < 20", "go angry phase2 when var hp < 10",
    ]:
        r.mode.ed.request("sheet_insert " + String(len(sheet_lines(r.mode.ed.sheet_text))) + " " + String(line))
        r.frames(1)
    var lines = sheet_lines(r.mode.ed.sheet_text)
    c.ok(len(lines) == 10, "a sheet with a machine, line by line (" + String(len(lines)) + " lines)")
    _open_sheet(r)
    var at = bring_sheet(r, 2)  # machine boss, the third head row
    r.tap(at[0], at[1])
    r.frames(2)
    c.ok(r.mode.sheet_mode == SheetMode.event and r.mode.sheet_at == 4, "its page is open")
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    c.ok(r.mode.ed.playing and r.mode.page == Page.sheet, "試玩 with the page open: the page stays")
    c.ok(r.mode.state_now_row >= 5 and r.mode.state_now_row <= 7, "the row of the state it is in is marked (line " + String(r.mode.state_now_row) + ")")
    var flashed = -1
    var flash_frames = 0
    for _ in range(40):
        r.frames(1)
        if r.mode.state_flash_row >= 0:
            flash_frames += 1
            flashed = r.mode.state_flash_row
    var mi = r.mode.ed.play_sheet.machine("boss").value()
    var now = r.mode.ed.play_sheet.machines[mi].state()
    c.ok(now == "phase2" and r.mode.state_now_row == 7, "after the ticks: phase2, line 7 marked (" + now + ")")
    c.ok(flashed == 9 and flash_frames >= 30, "the transition taken flashed: line " + String(flashed) + " (go angry phase2), for " + String(flash_frames) + " frames")
    r.frames(40)
    c.ok(r.mode.state_flash_row == -1, "and stops flashing " + String(FLASH_FRAMES) + " frames later")
    var stop = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(stop[0], stop[1])
    r.frames(2)
    c.ok(not r.mode.ed.playing and r.mode.state_now_row == -1, "stopped: nothing is marked")



def machine_debug_module(mut c: Check) raises:
    print("module, step 12c: a breakpoint on a transition freezes play there; a variable row watches it")
    var r = Run()
    r.frames(2)
    var k = r.mode.layout.k
    r.mode.ed.request("sheet_insert 0 event 0 once")
    r.frames(1)
    for line in [
        "do set hp 30", "event 1", "do add hp -1", "machine boss", "state patrol", "state angry", "state phase2",
        "go patrol angry when var hp < 20", "go angry phase2 when var hp < 10",
    ]:
        r.mode.ed.request("sheet_insert " + String(len(sheet_lines(r.mode.ed.sheet_text))) + " " + String(line))
        r.frames(1)
    _open_sheet(r)
    var at = bring_sheet(r, 2)  # machine boss
    r.tap(at[0], at[1])
    r.frames(2)
    # a transition's card opens in place: its parts, then 中斷點 and 刪除
    at = bring_sheet(r, len(r.mode.sheet_rows) - 1)  # go angry phase2, line 9
    r.tap(at[0], at[1])
    r.frames(2)
    var area = r.mode.layout.content
    for _ in range(12):
        if len(r.mode.break_buttons) == 0 or r.mode.break_buttons[0].y + r.mode.break_buttons[0].h <= area.y + area.h:
            break
        drag(r, area.x + area.w / 2, area.y + area.h - 20, area.x + area.w / 2, area.y + area.h - 120, steps=8)
        r.frames(30)
    var stops = len(r.mode.break_buttons)
    c.ok(stops == 1 and r.mode.break_buttons[0].w >= 56 * k - 0.5 and r.mode.break_buttons[0].h >= 52 * k - 0.5, "the open transition has one 中斷點 button, 52 dp tall")
    var stop9 = center(r.mode.break_buttons[0])
    r.tap(stop9[0], stop9[1])
    r.frames(2)
    var logged = False
    for l in r.mode.journal.lines:
        logged = logged or l == "sheet_break 9"
    c.ok(logged and len(r.mode.ed.breaks) == 1 and len(r.mode.break_rows) == 1 and r.mode.break_rows[0] == 9,
        "a tap on 中斷點 of `go angry phase2`: one `sheet_break 9`, the row marked")
    var undo_before = r.mode.ed.can_undo()
    var play = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(play[0], play[1])
    var waited = 0
    while not r.mode.frozen and waited < 60:
        r.frames(1)
        waited += 1
    r.frames(1)  # the frame after: the page and the strip drawn with the stop
    c.ok(r.mode.frozen and r.mode.ed.break_line == 9 and r.mode.ed.play_frame == r.mode.ed.break_frame,
        "play freezes on the breakpoint (frame " + String(r.mode.ed.play_frame) + ")")
    var mi = r.mode.ed.play_sheet.machine("boss").value()
    c.ok(r.mode.ed.play_sheet.machines[mi].state() == "phase2" and r.mode.ed.play_sheet.get("hp") == 9, "there: phase2, hp 9")
    c.ok(r.mode.sheet_mode == SheetMode.event and r.mode.sheet_at == 4 and r.mode.state_flash_row == 9, "the machine's page stays open, the transition lit")
    c.ok(has(r.mode.watch_text, "停在 ") and r.mode.watch_text.find("phase2").or_else(-1) > 0 and drawn_has(r, r.mode.watch_text), "the strip above the timeline: " + r.mode.watch_text)
    var f0 = r.mode.ed.play_frame
    r.frames(10)
    c.ok(r.mode.ed.play_frame == f0, "frozen: 10 frames, play does not move")
    # back to the list: while playing, each variable is a row
    var back = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 1])
    r.tap(back[0], back[1])
    r.frames(2)
    c.ok(r.mode.sheet_mode == SheetMode.list and drawn_has(r, "變數 hp"), "返回: the list shows 變數 hp")
    var vr = bring_sheet(r, 3)  # the rows after the 3 heads are the variables
    r.tap(vr[0], vr[1])
    r.frames(2)
    c.ok(len(r.mode.ed.watches) == 1 and r.mode.ed.watches[0] == "hp" and has(r.mode.watch_text, "hp 9"), "a tap on it watches hp: " + r.mode.watch_text)
    c.ok(r.mode.ed.can_undo() == undo_before, "breakpoints and watches are not undo steps")
    var fz = center(r.mode.layout.top[TOP_FREEZE])
    r.tap(fz[0], fz[1])
    r.frames(20)
    c.ok(not r.mode.frozen and r.mode.ed.play_frame > f0 + 15 and has(r.mode.watch_text, "hp -"), "暫停 again runs on: hp keeps falling (" + r.mode.watch_text + ")")
    var stop = center(r.mode.layout.rail_buttons[RAIL_PLAY])
    r.tap(stop[0], stop[1])
    r.frames(2)
    c.ok(not r.mode.ed.playing and r.mode.watch_text.byte_length() == 0, "stopped: no strip")


def dialogue_module(mut c: Check) raises:
    print("module, step 10c-2: the dialogue page")
    var r = Run()
    r.frames(2)
    more_tap(r, "對話")
    r.frames(2)
    c.ok(r.mode.page == Page.sheet and r.mode.sheet_doc == LineDoc.dialogue and r.mode.sheet_mode == SheetMode.list and len(r.mode.sheet_buttons) == 1, "對話 opens the dialogue's list page with one button (對話)")
    var steps = len(r.mode.ed.order)
    var add = center(r.mode.sheet_buttons[0])
    r.tap(add[0], add[1])
    r.frames(2)
    c.ok(r.mode.ed.dialogue_text == "=== s1\n" and r.mode.sheet_mode == SheetMode.event and len(r.mode.ed.order) == steps + 1, "對話 adds `=== s1` as one step and opens it")
    c.ok(len(r.mode.sheet_buttons) == 5, "a section's page has five bottom buttons (" + String(len(r.mode.sheet_buttons)) + ")")
    var k = r.mode.layout.k
    var small = 0
    for b in r.mode.sheet_buttons:
        if b.w < 56 * k - 0.5 or b.h < 56 * k - 0.5:
            small += 1
    c.ok(small == 0, "the five buttons are at least 56 x 56 dp (" + String(r.mode.sheet_buttons[0].w / k) + " dp wide)")
    # a choice first: there is no line above it, so it is refused and the page says why
    var ch = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 3])
    r.tap(ch[0], ch[1])
    r.frames(2)
    var c0 = center(r.mode.sheet_rows[0])
    r.tap(c0[0], c0[1])  # * Yes -> END
    r.frames(2)
    c.ok(r.mode.ed.dialogue_text == "=== s1\n" and len(r.mode.ed.order) == steps + 1, "a choice with no line above it is refused: text and history unchanged")
    c.ok("choice needs a line" in r.mode.ed.messages[len(r.mode.ed.messages) - 1], "the refusal is the page's last message: " + r.mode.ed.messages[len(r.mode.ed.messages) - 1])
    var line = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 4])
    r.tap(line[0], line[1])
    r.frames(2)
    var l1 = center(r.mode.sheet_rows[1])
    r.tap(l1[0], l1[1])  # merchant: Welcome, traveller.
    r.frames(2)
    ch = center(r.mode.sheet_buttons[len(r.mode.sheet_buttons) - 3])
    r.tap(ch[0], ch[1])
    r.frames(2)
    c0 = center(r.mode.sheet_rows[0])
    r.tap(c0[0], c0[1])  # * Yes -> END
    r.frames(2)
    c.ok(r.mode.ed.dialogue_text == "=== s1\nmerchant: Welcome, traveller.\n* Yes -> END\n" and len(r.mode.ed.order) == steps + 3, "a line, then a choice: three lines, three steps (" + r.mode.ed.dialogue_text + ")")
    # type in the choice: the caret is at the end, " -> END" becomes " -> END2" and is refused (no such section)
    open_line(r, 1)
    var f = center(r.mode.field_cells[3])  # 接到
    r.tap(f[0], f[1])
    r.frames(2)
    r.typed("2")
    r.key("Enter")
    r.frames(2)
    c.ok(r.mode.ed.dialogue_text.endswith("* Yes -> END\n") and len(r.mode.ed.order) == steps + 3, "a choice to a section that does not exist is refused")
    # rename the line: Home, then a speaker
    open_line(r, 0)
    f = center(r.mode.field_cells[0])  # 角色
    r.tap(f[0], f[1])
    r.frames(2)
    r.key("Home")
    r.typed("old_")
    r.key("Enter")
    r.frames(2)
    c.ok("old_merchant: Welcome, traveller." in r.mode.ed.dialogue_text and len(r.mode.ed.order) == steps + 4, "Home and typing change the speaker: one dialogue_replace, spaces kept (" + r.mode.ed.dialogue_text + ")")
    # 刪除對話 and one undo
    var rm = bring_delete(r)
    r.tap(rm[0], rm[1])
    r.frames(2)
    c.ok(r.mode.ed.dialogue_text == "" and r.mode.sheet_mode == SheetMode.list, "刪除對話 removes the section and its lines")
    r.key("KeyZ", ctrl=True)
    c.ok(r.mode.ed.dialogue_text == "=== s1\nold_merchant: Welcome, traveller.\n* Yes -> END\n", "one Ctrl+Z brings it back")
    c.ok(r.mode.ed.sheet_text == "", "the event sheet was not touched")
    # 事件表 from the same menu shows the sheet, not the dialogue
    r.mode.open_sheet(LineDoc.sheet)
    r.frames(2)
    c.ok(r.mode.sheet_doc == LineDoc.sheet and len(r.mode.sheet_rows) == 0, "事件表 shows the (empty) event sheet, not the dialogue")


def _w_kind(i: Int) -> String:
    var m = i % 5
    if m == 0:
        return "sword"
    elif m == 1:
        return "bow"
    elif m == 2:
        return "axe"
    elif m == 3:
        return "spear"
    return "staff"


def _w_schema() -> String:
    """The weapons schema of tests/editor_table.mojo (14 fields: every scalar kind, a vector, a list)."""
    var s = String("ludens-schema 1\nweapons.schema.version = 1\n")
    s += "weapons.schema.name.kind = string\nweapons.schema.name.default = \"\"\n"
    s += "weapons.schema.kind.kind = enumeration\nweapons.schema.kind.values = sword bow axe spear staff\nweapons.schema.kind.default = sword\n"
    s += "weapons.schema.damage.kind = integer\nweapons.schema.damage.required = true\nweapons.schema.damage.min = 0\nweapons.schema.damage.max = 100\n"
    s += "weapons.schema.reach.kind = real\nweapons.schema.reach.default = 1\nweapons.schema.reach.min = 0\nweapons.schema.reach.max = 10\n"
    s += "weapons.schema.speed.kind = real\nweapons.schema.speed.default = 1\nweapons.schema.speed.min = 0.1\nweapons.schema.speed.max = 5\n"
    s += "weapons.schema.weight.kind = real\nweapons.schema.weight.default = 2\nweapons.schema.weight.min = 0\nweapons.schema.weight.max = 50\n"
    s += "weapons.schema.price.kind = integer\nweapons.schema.price.default = 10\nweapons.schema.price.min = 0\nweapons.schema.price.max = 100000\n"
    s += "weapons.schema.rarity.kind = enumeration\nweapons.schema.rarity.values = common rare epic\nweapons.schema.rarity.default = common\n"
    s += "weapons.schema.two_handed.kind = boolean\nweapons.schema.two_handed.default = false\n"
    s += "weapons.schema.crit.kind = real\nweapons.schema.crit.default = 0.05\nweapons.schema.crit.min = 0\nweapons.schema.crit.max = 1\n"
    s += "weapons.schema.level.kind = integer\nweapons.schema.level.default = 1\nweapons.schema.level.min = 1\nweapons.schema.level.max = 60\n"
    s += "weapons.schema.tint.kind = vector\nweapons.schema.tint.size = 3\nweapons.schema.tint.min = 0\nweapons.schema.tint.max = 1\nweapons.schema.tint.default = 1 1 1\n"
    s += "weapons.schema.note.kind = string\nweapons.schema.note.optional = true\n"
    s += "weapons.schema.tags.kind = list\nweapons.schema.tags.of = string\n"
    return s^


def _w_table(bad: Int) -> String:
    """600 entries; every 7th name has 劍 (86 of them); the first `bad` have damage 250 (out of range)."""
    var s = String("ludens-table 1 schema 1\n# 600 weapons\n")
    for i in range(600):
        var id = "w" + (String("00") if i < 10 else (String("0") if i < 100 else String())) + String(i)
        var p = "weapons." + id + "."
        var dmg = (i * 37) % 101
        if i < bad:
            dmg = 250
        s += p + "name = \"" + (String("劍 ") if i % 7 == 0 else String("item ")) + String(i) + "\"\n"
        s += p + "kind = " + _w_kind(i) + "\n"
        s += p + "damage = " + String(dmg) + "\n"
        s += p + "reach = " + String(Float64(i % 10) * 0.5) + "\n"
        s += p + "price = " + String(i * 13 % 997) + "\n"
        if i % 3 == 0:
            s += p + "tags.1 = \"sharp\"\n"
    return s^


def _bytes(s: String) -> List[UInt8]:
    return List[UInt8](s.as_bytes())


def _open_weapons(mut c: Check, mut r: Run, bad: Int) raises:
    """開資料表: a .table, then its .schema, through the host's file dialog."""
    var open = center(r.mode.table_buttons[0])
    r.tap(open[0], open[1])
    var reqs = r.mode.file_requests()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_OPEN and reqs[0].accept == ".table", "開資料表 asks the host for one .table file")
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "weapons.table", _bytes(_w_table(bad))))
    r.frames(2)
    c.ok(len(r.mode.file_requests()) == 0, "no second dialog without a tap (a browser would refuse it)")
    r.tap(open[0], open[1])  # now 選 weapons.schema
    reqs = r.mode.file_requests()
    c.ok(len(reqs) == 1 and reqs[0].accept == ".schema", "a second tap asks for its .schema")
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "weapons.schema", _bytes(_w_schema())))
    r.frames(4)  # the page is wider with a table open: its layout follows


def table_module(mut c: Check) raises:
    print("module, step 14a: the data table page")
    var r = Run()
    r.frames(2)
    more_tap(r, "資料表")
    r.frames(2)
    c.ok(r.mode.page == Page.table and r.mode.table_mode == TableMode.list and len(r.mode.table_buttons) == 2, "資料表 opens the list page with two buttons")
    # a cancelled dialog, a wrong file: nothing opens
    var open = center(r.mode.table_buttons[0])
    r.tap(open[0], open[1])
    var reqs = r.mode.file_requests()
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_CANCELLED, String(), List[UInt8]()))
    r.frames(2)
    c.ok(len(r.mode.ed.tables) == 0 and len(r.mode.file_requests()) == 0, "a cancelled pick opens nothing and asks for no schema")
    r.tap(open[0], open[1])
    reqs = r.mode.file_requests()
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "weapons.table", _bytes(_w_table(3))))
    r.frames(2)
    r.tap(open[0], open[1])
    reqs = r.mode.file_requests()
    r.mode.file_result(FileResult(FILE_OPEN, reqs[0].id, FILE_OK, "armour.schema", _bytes(_w_schema())))
    r.frames(2)
    c.ok(len(r.mode.ed.tables) == 0 and "not the same table" in r.mode.ed.messages[len(r.mode.ed.messages) - 1],
        "a schema of another name is refused: " + r.mode.ed.messages[len(r.mode.ed.messages) - 1])
    var steps = len(r.mode.ed.order)
    var t0 = perf_counter_ns()
    _open_weapons(c, r, 3)
    var open_ms = Float64(perf_counter_ns() - t0) / 1e6
    c.ok(len(r.mode.ed.tables) == 1 and r.mode.table_mode == TableMode.grid and len(r.mode.ed.order) == steps + 1, "the pair opens the table as one step and shows it")
    c.ok(len(r.mode.table_order) == 600 and r.mode.table_view.bad_cells == 3, "600 entries, 3 cells with problems (" + String(r.mode.table_view.bad_cells) + "); open and two frames " + String(open_ms) + " ms")
    var k = r.mode.layout.k
    var n = len(r.mode.table_buttons)
    var small = 0
    for i in range(n - 5, n):
        var b = r.mode.table_buttons[i]
        if b.w < 56 * k - 0.5 or b.h < 56 * k - 0.5:
            small += 1
    c.ok(small == 0, "the five bottom buttons are at least 56 x 56 dp (" + String(r.mode.table_buttons[n - 1].w / k) + " dp wide)")
    var drawn = len(r.mode.table_rows) - 1
    var cols = len(r.mode.table_buttons) - 5  # the heads
    var whole = 0
    for i in range(1, len(r.mode.table_rows)):
        var cr = r.mode.table_rows[i]
        if cr.y >= r.mode.table_buttons[0].y + r.mode.table_buttons[0].h and cr.y + cr.h <= r.mode.layout.content.y + r.mode.layout.content.h + 0.5:
            whole += 1
    c.ok(cols == 4 and drawn > 0 and drawn < 40 and whole // cols >= 3, "only the rows near the view are drawn: " + String(drawn) + " cells of 8400, "
        + String(whole // cols) + " whole rows of " + String(cols) + " columns on a 390 dp landscape phone")
    # a frame with the table open, after the parse is cached
    t0 = perf_counter_ns()
    r.frames(10)
    var frame_ms = Float64(perf_counter_ns() - t0) / 1e7
    c.ok(frame_ms < 16, "a frame with 600 x 14 open takes " + String(frame_ms) + " ms (parse cached)")
    # search: 劍
    var sf = center(r.mode.text_rects[0])
    r.tap(sf[0], sf[1])
    r.typed("劍")
    r.frames(2)
    c.ok(len(r.mode.table_order) == 86 and r.mode.table_query == "劍", "searching 劍 lists the 86 whose name has it (" + String(len(r.mode.table_order)) + ")")
    r.key("Backspace")
    r.frames(2)
    c.ok(len(r.mode.table_order) == 600, "Backspace clears the search: 600 again")
    # 後面欄 and back; sort by damage up, then down
    var right = center(r.mode.table_buttons[len(r.mode.table_buttons) - 4])
    r.tap(right[0], right[1])
    r.frames(2)
    c.ok(r.mode.table_col == cols, "後面欄 shows the next fields (from " + String(r.mode.table_col) + ")")
    var left = center(r.mode.table_buttons[len(r.mode.table_buttons) - 5])
    r.tap(left[0], left[1])
    r.frames(2)
    c.ok(r.mode.table_col == 0, "前面欄 goes back")
    var dh = center(r.mode.table_buttons[2])  # damage, the third field
    r.tap(dh[0], dh[1])
    r.frames(2)
    var v = r.mode.table_view.copy()
    c.ok(r.mode.table_sort == 2 and not r.mode.table_desc and v.cell(r.mode.table_order[0], 2).text == "0", "tapping damage sorts up: first is " + v.cell(r.mode.table_order[0], 2).text)
    r.tap(dh[0], dh[1])
    r.frames(2)
    c.ok(r.mode.table_desc and v.cell(r.mode.table_order[0], 2).text == "250", "again sorts down: first is " + v.cell(r.mode.table_order[0], 2).text)
    # only the problems
    var bad = center(r.mode.table_buttons[len(r.mode.table_buttons) - 3])
    r.tap(bad[0], bad[1])
    r.frames(2)
    c.ok(len(r.mode.table_order) == 3, "問題 lists the 3 entries with a refused cell (" + String(len(r.mode.table_order)) + ")")
    # a cell: 250 -> 99
    var cell = center(r.mode.table_rows[3])
    r.tap(cell[0], cell[1])
    r.frames(2)
    c.ok(r.mode.table_mode == TableMode.cell and r.mode.table_field == 2, "tapping a cell opens it (" + r.mode.table_entry + ".damage)")
    var entry = r.mode.table_entry
    var dash = center(r.mode.table_buttons[0])
    r.tap(dash[0], dash[1])
    r.frames(2)
    var e0 = r.mode.table_view.entry(entry).value()
    c.ok(r.mode.table_view.cell(e0, 2).text == "100", "- on 250 (above the max 100) steps back into the range: " + r.mode.table_view.cell(e0, 2).text)
    r.key("KeyZ", ctrl=True)
    r.frames(2)
    var steps2 = len(r.mode.ed.order)
    var ff = center(r.mode.text_rects[0])
    r.tap(ff[0], ff[1])
    r.key("Backspace")
    r.key("Backspace")
    r.key("Backspace")
    r.typed("999")
    r.key("Enter")
    r.frames(2)
    c.ok(len(r.mode.ed.order) == steps2 and len(r.mode.ed.tables[0].keys) == 0, "999 is past the max 100: refused, no step")
    c.ok("table_set" in r.mode.ed.messages[len(r.mode.ed.messages) - 1], "the page shows why: " + r.mode.ed.messages[len(r.mode.ed.messages) - 1])
    r.tap(ff[0], ff[1])
    r.key("Backspace")
    r.key("Backspace")
    r.key("Backspace")
    r.typed("99")
    r.key("Enter")
    r.frames(2)
    c.ok(len(r.mode.ed.order) == steps2 + 1 and len(r.mode.ed.tables[0].keys) == 1 and r.mode.table_view.bad_cells == 2, "99 is one table_set step; 2 problems left (" + String(r.mode.table_view.bad_cells) + ")")
    # -: 98
    var minus = center(r.mode.table_buttons[0])
    r.tap(minus[0], minus[1])
    r.frames(2)
    var e = r.mode.table_view.entry(entry).value()
    c.ok(r.mode.table_view.cell(e, 2).text == "98", "- makes it 98 (" + r.mode.table_view.cell(e, 2).text + ")")
    # 還原: the file says 250, not legal, so it asks for undo instead
    var restore = center(r.mode.table_buttons[len(r.mode.table_buttons) - 2])
    r.tap(restore[0], restore[1])
    r.frames(2)
    c.ok(r.mode.table_view.cell(e, 2).text == "98" and "檔案裡的值不合法" in r.mode.ed.messages[len(r.mode.ed.messages) - 1], "還原 to an illegal file value is not sent: " + r.mode.ed.messages[len(r.mode.ed.messages) - 1])
    var back = center(r.mode.table_buttons[len(r.mode.table_buttons) - 1])
    r.tap(back[0], back[1])
    r.frames(2)
    c.ok(r.mode.table_mode == TableMode.grid and len(r.mode.table_order) == 2, "返回 to the table: 2 problems listed")
    # 匯出: the file with the edit written in
    var ex = center(r.mode.table_buttons[len(r.mode.table_buttons) - 2])
    r.tap(ex[0], ex[1])
    reqs = r.mode.file_requests()
    var out = String(unsafe_from_utf8=reqs[0].bytes) if len(reqs) == 1 else String()
    c.ok(len(reqs) == 1 and reqs[0].kind == FILE_SAVE and reqs[0].name == "weapons.table" and ("weapons." + entry + ".damage = 98\n") in out and "# 600 weapons" in out,
        "匯出 saves weapons.table with the edit written in and the comment kept (" + String(out.byte_length()) + " bytes)")
    # undo all: back to the file
    r.key("KeyZ", ctrl=True)
    r.key("KeyZ", ctrl=True)
    r.frames(2)
    c.ok(len(r.mode.ed.tables[0].keys) == 0 and r.mode.table_view.bad_cells == 3, "two Ctrl+Z take both edits back: 3 problems")
    # 還原 to a legal file value: one table_set back, the edit gone
    var all = center(r.mode.table_buttons[len(r.mode.table_buttons) - 3])
    r.tap(all[0], all[1])
    r.frames(2)
    var reach = center(r.mode.table_rows[4])  # the first row's reach (legal: 0)
    r.tap(reach[0], reach[1])
    r.frames(2)
    var e4 = r.mode.table_view.entry(r.mode.table_entry).value()
    var was = r.mode.table_view.cell(e4, r.mode.table_field).text
    var m4 = center(r.mode.table_buttons[1])  # +
    r.tap(m4[0], m4[1])
    r.frames(2)
    var moved = r.mode.table_view.cell(e4, r.mode.table_field).text
    var rs = center(r.mode.table_buttons[len(r.mode.table_buttons) - 2])
    r.tap(rs[0], rs[1])
    r.frames(2)
    c.ok(moved != was and r.mode.table_view.cell(e4, r.mode.table_field).text == was and len(r.mode.ed.tables[0].keys) == 0,
        "+ then 還原: " + was + " -> " + moved + " -> " + r.mode.table_view.cell(e4, r.mode.table_field).text + ", no edit left")
    # the scene file keeps the table and its edits
    var text = scene_text_of(r.mode.ed)
    c.ok("table.weapons = data/weapons.schema " in text, "the scene file names the table's files")
    # a storm of taps over the page
    var storm = Run()
    storm.frames(2)
    storm.mode.open_table()
    storm.frames(2)
    _open_weapons(c, storm, 40)
    var panel = storm.mode.layout.panel
    var seed = 12345
    var t1 = perf_counter_ns()
    for i in range(1500):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var x = panel.x + Float32(seed % 1000) / 1000 * panel.w
        seed = (seed * 1103515245 + 12345) % 2147483648
        var y = panel.y + Float32(seed % 1000) / 1000 * panel.h
        storm.tap(x, y, same_frame=(i % 3 == 0))
        _ = storm.mode.file_requests()
        if storm.mode.page != Page.table:
            storm.mode.open_table()
            storm.frame()
    var storm_s = Float64(perf_counter_ns() - t1) / 1e9
    var made = len(storm.mode.ed.order)
    for _ in range(made + 5):
        storm.key("KeyZ", ctrl=True)
    c.ok(len(storm.mode.ed.tables) == 0, "1500 taps (" + String(storm_s) + " s), then " + String(made) + " undos: no table left")


def table_sim_module(mut c: Check) raises:
    print("module, step 14b: 顯示 % and 模擬掉落")
    var r = Run()
    r.frames(2)
    r.mode.open_table()
    r.frames(2)
    _open_weapons(c, r, 0)
    var cell = center(r.mode.table_rows[7])  # w001's damage: 37
    r.tap(cell[0], cell[1])
    r.frames(2)
    c.ok(r.mode.table_mode == TableMode.cell and r.mode.table_entry == "w001" and r.mode.table_field == 2, "w001.damage is open (" + r.mode.table_entry + ")")
    var steps = len(r.mode.ed.order)
    var pct = center(r.mode.table_buttons[2])  # -, +, 顯示 %, 模擬掉落
    r.tap(pct[0], pct[1])
    r.frames(2)
    c.ok(r.mode.table_pct_field == 2 and len(r.mode.ed.order) == steps, "顯示 % marks the column and changes no table (no step)")
    var sim = center(r.mode.table_buttons[3])
    r.tap(sim[0], sim[1])
    r.frames(2)
    c.ok(r.mode.table_mode == TableMode.sim, "模擬掉落 opens the simulation page")
    var run = center(r.mode.table_buttons[3])  # 1000, 1 萬, 10 萬, 執行
    r.tap(run[0], run[1])
    var frames = 0
    var worst = 0.0
    while not r.mode.table_sim.finished() and frames < 500:
        var t0 = perf_counter_ns()
        r.frame()
        worst = max(worst, Float64(perf_counter_ns() - t0) / 1e6)
        frames += 1
    var s = r.mode.table_sim.copy()
    var g = geometric_percentile(s.chance, 0.99)
    c.ok(s.finished() and s.runs == 10000 and abs(s.percentile(0.99) - g) <= g // 20,
        "1 萬 runs over " + String(frames) + " frames (slowest " + String(worst) + " ms): worst 1 % " + String(s.percentile(0.99)) + " kills, theory " + String(g))
    c.ok(len(r.mode.ed.order) == steps, "the simulation changes nothing and journals nothing")
    r.frames(2)
    var w = center(r.mode.table_rows[0])  # 最差 1 %
    var bottom = r.mode.table_rows[len(r.mode.table_rows) - 1]
    c.ok(bottom.y + bottom.h <= r.mode.layout.content.y + r.mode.layout.content.h + 0.5 and r.mode.table_rows[0].h >= 56 * r.mode.layout.k - 0.5,
        "the results fit on a 390 dp landscape phone, the worst 1 % a 56 dp button")
    r.tap(w[0], w[1])
    r.frames(2)
    var seq = r.mode.table_seq.copy()
    var ent = r.mode.table_view.entry("w001").value()
    c.ok(r.mode.table_mode == TableMode.seq and len(seq) == s.percentile(0.99) and seq[len(seq) - 1] == ent, "最差 1 % shows that run: " + String(len(seq)) + " drops, w001 last")
    var back = center(r.mode.table_buttons[len(r.mode.table_buttons) - 1])
    r.tap(back[0], back[1])
    r.frames(2)
    back = center(r.mode.table_buttons[len(r.mode.table_buttons) - 1])
    r.tap(back[0], back[1])
    r.frames(2)
    c.ok(r.mode.table_mode == TableMode.cell, "返回 twice: back on the cell")
    # an edit makes the numbers stale
    var plus = center(r.mode.table_buttons[1])
    r.tap(plus[0], plus[1])
    r.frames(2)
    sim = center(r.mode.table_buttons[3])
    r.tap(sim[0], sim[1])
    r.frames(2)
    c.ok(r.mode.table_sim.runs == 0, "after the weight changed (37 -> 38) the old numbers are dropped")
    # a column with an illegal weight cannot be simulated
    var bad = Run()
    bad.frames(2)
    bad.mode.open_table()
    bad.frames(2)
    _open_weapons(c, bad, 2)
    cell = center(bad.mode.table_rows[7])  # w001 (250, refused), the second row's damage
    bad.tap(cell[0], cell[1])
    bad.frames(2)
    c.ok(bad.mode.table_entry == "w001" and drawn_has(bad, "改成 100"), "a refused value offers the nearest legal one")
    sim = center(bad.mode.table_buttons[4])  # -, +, 改成 100, 顯示 %, 模擬掉落
    bad.tap(sim[0], sim[1])
    bad.frames(2)
    run = center(bad.mode.table_buttons[3])
    bad.tap(run[0], run[1])
    bad.frames(3)
    c.ok(bad.mode.table_mode == TableMode.sim and bad.mode.table_sim.runs == 0, "a column with a refused value (250 > 100): 執行 is off, nothing runs")


def checks_module(mut c: Check) raises:
    print("module, step 14c: 檢查 from the status chip (T38)")
    var r = Run()
    r.frames(2)
    var n = len(r.mode.ed.world.bodies())
    c.ok(len(r.mode.check_issues) == 0, "the demo scene has no problem; the chip shows only the body count")
    r.mode.ed.request("sheet_insert 0 event 1 once")
    r.mode.ed.request("sheet_insert 1 when exists @" + String(n - 1))
    r.mode.ed.request("sheet_insert 2 do remove @" + String(n - 1))
    r.frames(2)
    var last = r.mode.ed.world.bodies()[n - 1]
    r.mode.ed.request("delete_body " + String(last))
    r.frames(2)
    c.ok(len(r.mode.check_issues) == 2, "the last body deleted: 2 sheet lines name it (" + String(len(r.mode.check_issues)) + ")")
    var chip = center(r.mode.layout.status)
    r.tap(chip[0], chip[1])
    r.frames(2)
    c.ok(r.mode.page == Page.check and len(r.mode.check_rows) == 2 and len(r.mode.check_buttons) == 3, "a tap on the chip opens 檢查: 2 rows, 2 fixes and 效能")
    var ok56 = True
    for b in r.mode.check_rows:
        ok56 = ok56 and b.h >= 52 * r.mode.layout.k
    for b in r.mode.check_buttons:
        ok56 = ok56 and b.h >= 52 * r.mode.layout.k and b.x + b.w <= 844.5
    c.ok(ok56, "rows and buttons are about 56 dp tall and inside the screen")
    var row = center(r.mode.check_rows[0])
    r.tap(row[0], row[1])
    r.frames(2)
    c.ok(r.mode.page == Page.sheet and r.mode.sheet_mode == SheetMode.event and r.mode.sheet_at == 0, "a row opens the event sheet at the event holding the line")
    r.tap(chip[0], chip[1])  # the chip closes a page it did not open: tap again to reopen
    r.frames(2)
    if r.mode.page != Page.check:
        r.tap(chip[0], chip[1])
        r.frames(2)
    var steps = len(r.mode.ed.order)
    var fix = center(r.mode.check_buttons[0])
    r.tap(fix[0], fix[1])
    r.frames(3)
    c.ok(len(r.mode.check_issues) == 1 and len(r.mode.ed.order) == steps + 1, "刪除 deletes that line as one undo step: 1 left")
    fix = center(r.mode.check_buttons[0])
    r.tap(fix[0], fix[1])
    r.frames(3)
    c.ok(len(r.mode.check_issues) == 0 and len(r.mode.ed.order) == steps + 2, "the second 刪除: none left")
    r.frames(2)
    r.tap(chip[0], chip[1])  # closes the open 問題 page
    r.frames(2)
    r.tap(chip[0], chip[1])
    r.frames(2)
    c.ok(r.mode.page == Page.check and len(r.mode.check_rows) == 0 and drawn_has(r, "沒有問題") and drawn_has(r, "效能"), "with no problem the chip still opens 問題, which says so and offers 效能")
    r.mode.ed.request("undo")
    r.frames(3)
    c.ok(len(r.mode.check_issues) == 1, "undo brings one back")
    # many problems: a table with 300 refused cells scrolls
    var sch = String("ludens-schema 1\nitems.schema.version = 1\nitems.schema.damage.kind = integer\nitems.schema.damage.required = true\nitems.schema.damage.min = 0\nitems.schema.damage.max = 100\n")
    var tab = String("ludens-table 1 schema 1\n")
    for i in range(600):
        tab += "items.i" + String(i) + ".damage = " + String(250 if i % 2 == 0 else 5) + "\n"
    var ssha = r.mode.ed.shelf.put_blob(List[UInt8](sch.as_bytes()))
    var tsha = r.mode.ed.shelf.put_blob(List[UInt8](tab.as_bytes()))
    r.mode.ed.request("table_open data/items.schema " + ssha + " data/items.table " + tsha)
    r.frames(3)
    var grouped = String()
    for q in r.mode.check_issues:
        if has(q.text, "items"):
            grouped = q.text
    c.ok(len(r.mode.check_issues) == 2 and has(grouped, "300 格"), "300 refused cells of one column are one row with their count: " + grouped)
    for i in range(300):
        r.mode.ed.request("sheet_insert " + String(len(sheet_lines(r.mode.ed.sheet_text)) + i) + " do remove @" + String(len(r.mode.ed.world.bodies()) - 1))
    r.frames(3)
    c.ok(len(r.mode.check_issues) == 2, "300 lines on one body: no problem yet")
    r.mode.ed.request("delete_body " + String(r.mode.ed.world.bodies()[len(r.mode.ed.world.bodies()) - 1]))
    r.frames(3)
    c.ok(len(r.mode.check_issues) == 302 and r.mode.check_ms < 50, "that body deleted: " + String(len(r.mode.check_issues)) + " rows, checked in " + String(r.mode.check_ms) + " ms")
    if r.mode.page != Page.check:
        r.tap(chip[0], chip[1])
        r.frames(2)
    if r.mode.page != Page.check:
        r.tap(chip[0], chip[1])
        r.frames(2)
    c.ok(r.mode.page == Page.check and len(r.mode.check_rows) <= 8, "only the rows near the view are drawn (" + String(len(r.mode.check_rows)) + ")")
    var t0 = perf_counter_ns()
    r.frame()
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    c.ok(ms < 20, "a frame of the page with 302 rows: " + String(ms) + " ms")
    var top = center(r.mode.check_rows[0])
    drag(r, top[0], top[1], top[0], top[1] - 2000)
    r.frames(30)
    var row2 = center(r.mode.check_rows[len(r.mode.check_rows) // 2])
    r.tap(row2[0], row2[1])
    r.frames(2)
    c.ok(r.mode.page == Page.sheet and r.mode.sheet_mode == SheetMode.event, "scrolled down, a row opens the event of its line")


def sheet_stress_module(mut c: Check) raises:
    print("module, step 10c: a long event sheet and a storm of taps")
    var big = Run()
    big.frames(2)
    var text = String()
    for i in range(300):
        text += "event " + String(i) + "\nwhen tick_mod " + String(i + 1) + "\ndo add score 1\n"
    big.mode.ed.sheet_text = text
    big.mode.open_sheet()
    big.frames(3)
    var seen = len(big.mode.sheet_rows)
    c.ok(seen == 300, "300 events are laid out (" + String(seen) + ")")
    var panel = big.mode.layout.content
    var first = big.mode.sheet_rows[0]
    drag(big, panel.x + panel.w / 2, panel.y + panel.h * 0.8, panel.x + panel.w / 2, panel.y + 30)
    c.ok(big.mode.sheet_rows[0].y < first.y - 20, "a vertical drag scrolls the list (" + String(first.y - big.mode.sheet_rows[0].y) + " px)")
    var m = Run()
    m.frames(2)
    m.mode.open_sheet()
    m.frames(2)
    var seed = 777
    var steps0 = len(m.mode.ed.order)
    for i in range(1500):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var x = Float32(m.mode.layout.panel.x) + Float32(seed % 347)
        var y = Float32(60 + (seed // 400) % 320)
        var targets = len(m.mode.sheet_rows) + len(m.mode.sheet_buttons)
        if (seed // 4096) % 4 != 0 and targets > 0:
            var pick = (seed // 65536) % targets
            var rc = m.mode.sheet_rows[pick] if pick < len(m.mode.sheet_rows) else m.mode.sheet_buttons[pick - len(m.mode.sheet_rows)]
            x = rc.x + rc.w / 2
            y = rc.y + rc.h / 2
        if i % 11 == 0:
            drag(m, x, y, x, y - Float32(seed % 120))
        else:
            m.tap(x, y)
    var made = len(m.mode.ed.order) - steps0
    c.ok(made >= 1, "1500 taps on the page's own rows and buttons: no error, " + String(made) + " steps, " + String(sheet_event_count(m.mode.ed.sheet_text)) + " events")
    _ = Sheet.parse(sheet_with_handles(m.mode.ed.sheet_text, m.mode.ed.world.bodies()))  # whatever the taps left parses
    for i in range(made + 5):
        m.key("KeyZ", ctrl=True)
    c.ok(m.mode.ed.sheet_text.strip() == "", "every step undone: the sheet is empty again")
    # the same storm on the dialogue page (對話, 台詞 / 選項 / 動作, 刪除, 刪除區段): every text it leaves parses
    var d = Run()
    d.frames(2)
    d.mode.open_sheet(LineDoc.dialogue)
    d.frames(2)
    var dsteps = len(d.mode.ed.order)
    var refused = 0
    for i in range(1500):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var x = Float32(d.mode.layout.panel.x) + Float32(seed % 347)
        var y = Float32(60 + (seed // 400) % 320)
        var targets = len(d.mode.sheet_rows) + len(d.mode.sheet_buttons)
        if (seed // 4096) % 4 != 0 and targets > 0:
            var pick = (seed // 65536) % targets
            var rc = d.mode.sheet_rows[pick] if pick < len(d.mode.sheet_rows) else d.mode.sheet_buttons[pick - len(d.mode.sheet_rows)]
            x = rc.x + rc.w / 2
            y = rc.y + rc.h / 2
        var before = len(d.mode.ed.messages)
        if i % 11 == 0:
            drag(d, x, y, x, y - Float32(seed % 120))
        else:
            d.tap(x, y)
        if len(d.mode.ed.messages) > before and d.mode.ed.messages[len(d.mode.ed.messages) - 1].startswith("dialogue_"):
            refused += 1
    var dmade = len(d.mode.ed.order) - dsteps
    var flags = Flags()
    _ = parse_dialogue(d.mode.ed.dialogue_text, "dlg", flags)  # whatever the taps left parses
    c.ok(dmade >= 1, "1500 taps on the dialogue page: no error, " + String(dmade) + " steps, " + String(refused) + " refused, " + String(len(sheet_lines(d.mode.ed.dialogue_text))) + " lines left, and they parse")
    for i in range(dmade + 5):
        d.key("KeyZ", ctrl=True)
    c.ok(d.mode.ed.dialogue_text == "", "every step undone: the dialogue is empty again")


def key_module(mut c: Check) raises:
    print("module, step 9: desktop shortcuts")
    var r = Run()
    r.frames(2)
    var hs = r.mode.ed.world.bodies()
    var s0 = scene_hash(r.mode.ed)
    # tools
    r.key("KeyB")
    c.ok(r.mode.tool == Tool.brush, "B: the brush")
    r.key("KeyM")
    c.ok(r.mode.tool == Tool.marquee, "M: the marquee")
    r.key("KeyM")
    c.ok(r.mode.tool == Tool.select, "M again: back to select (as the rail's button)")
    r.key("KeyB")
    r.key("KeyV")
    c.ok(r.mode.tool == Tool.select, "V: select")
    # undo and redo: bare keys do nothing, Ctrl / Cmd do, Shift turns Z into a redo
    _ = r.mode.line("move_body " + String(hs[0]) + " 5 5 5")
    r.frames(1)
    var s1 = scene_hash(r.mode.ed)
    c.ok(s1 != s0, "a move changes the scene")
    r.key("KeyZ")
    r.key("KeyY")
    r.key("ControlLeft")
    c.ok(scene_hash(r.mode.ed) == s1, "bare Z, bare Y, Ctrl alone: nothing")
    r.key("KeyZ", ctrl=True)
    c.ok(scene_hash(r.mode.ed) == s0, "Ctrl+Z: undone")
    r.key("KeyZ", ctrl=True, shift=True)
    c.ok(scene_hash(r.mode.ed) == s1, "Ctrl+Shift+Z: redone")
    r.key("KeyZ", meta=True)
    c.ok(scene_hash(r.mode.ed) == s0, "Cmd+Z: undone")
    r.key("KeyY", ctrl=True)
    c.ok(scene_hash(r.mode.ed) == s1, "Ctrl+Y: redone")
    r.key("KeyZ", ctrl=True)
    r.key("KeyZ", ctrl=True)
    c.ok(scene_hash(r.mode.ed) == s0 and not r.mode.ed.can_undo(), "Ctrl+Z with nothing to undo: nothing happens, no error")
    c.ok(r.mode.journal.lines[len(r.mode.journal.lines) - 1] == "undo", "the key's journal line is the button's: " + r.mode.journal.lines[len(r.mode.journal.lines) - 1])
    # F5 plays and stops; no edit key works while it plays
    r.key("F5")
    c.ok(r.mode.ed.playing, "F5: play")
    r.frames(5)
    r.key("KeyZ", ctrl=True)
    var sp = len(r.mode.ed.world.bodies())
    r.key("Delete")
    c.ok(len(r.mode.ed.world.bodies()) == sp and r.mode.ed.playing, "while playing: Ctrl+Z and Delete do nothing")
    r.key("F5")
    c.ok(not r.mode.ed.playing and scene_hash(r.mode.ed) == s0, "F5 again: stop, the scene as before")
    # Delete: a selection of 3 goes in one undo step, and comes back
    var n0 = len(r.mode.ed.world.bodies())
    _ = r.mode.line("select_many " + String(hs[1]) + " " + String(hs[2]) + " " + String(hs[3]))
    r.frames(1)
    r.key("Delete")
    c.ok(len(r.mode.ed.world.bodies()) == n0 - 3 and len(r.mode.ed.selection) == 0, "Delete: 3 selected bodies gone, selection empty")
    r.key("KeyZ", ctrl=True)
    c.ok(len(r.mode.ed.world.bodies()) == n0 and scene_hash(r.mode.ed) == s0, "one Ctrl+Z brings all 3 back (the scene as before)")
    r.key("Backspace")
    c.ok(len(r.mode.ed.world.bodies()) == n0, "Delete with nothing selected: nothing")
    # copy and paste
    r.key("KeyV", ctrl=True)
    c.ok(len(r.mode.ed.world.bodies()) == n0, "Ctrl+V with nothing copied: nothing")
    _ = r.mode.line("select " + String(hs[4]))
    r.frames(1)
    r.key("KeyC", ctrl=True)
    c.ok(r.mode.clipboard == hs[4], "Ctrl+C: the first selected body is copied")
    r.key("KeyV", ctrl=True)
    c.ok(len(r.mode.ed.world.bodies()) == n0 + 1, "Ctrl+V: one copy in the middle of the scene")
    r.key("KeyZ", ctrl=True)
    c.ok(len(r.mode.ed.world.bodies()) == n0, "and one Ctrl+Z takes it away")
    # Escape: popup, then panel, then selection
    _ = r.mode.line("select " + String(hs[4]))
    r.frames(1)
    var more = center(r.mode.layout.top[TOP_MORE])
    r.tap(more[0], more[1])
    c.ok(r.mode.pop == Popup.more, "更多 open")
    r.key("Escape")
    c.ok(r.mode.pop == Popup.closed and len(r.mode.ed.selection) == 1, "Esc: the menu closes, the selection stays")
    r.mode.panel_open = True
    r.key("Escape")
    c.ok(not r.mode.panel_open and len(r.mode.ed.selection) == 1, "Esc: the panel closes, the selection stays")
    r.key("Escape")
    c.ok(len(r.mode.ed.selection) == 0, "Esc: then the selection goes")
    # help: H, again, and 更多 > 說明
    r.key("KeyH")
    c.ok(r.mode.page == Page.help and r.mode.panel_open, "H: the 說明 panel")
    r.frames(2)
    var drawn = r.mode.drawn.count()
    c.ok(drawn > 0, "the 說明 panel draws (" + String(drawn) + " items)")
    r.key("KeyH")
    c.ok(r.mode.page != Page.help and not r.mode.panel_open, "H again: closed")
    more_tap(r, "說明")
    c.ok(r.mode.page == Page.help, "更多 > 說明: the same panel")
    r.key("Escape")
    c.ok(r.mode.page != Page.help, "Esc closes it")
    # a key is ignored in portrait (the screen only asks to turn the phone)
    var q = Run()
    q.w = 390
    q.h = 844
    q.frames(2)
    q.key("KeyB")
    c.ok(q.mode.tool == Tool.select, "portrait: keys do nothing")
    # 10000 selected bodies deleted by one key, one undo step
    var big = Run()
    big.frames(2)
    var nb = 10000
    for i in range(nb):
        _ = big.mode.line("add_box " + String(Float64(i % 100) * 1.5 - 70.0) + " " + String(Float64(i // 100) * 0.2 + 2.0) + " " + String(Float64(i % 7)) + " 0.4 0.1 0.4 1")
    var all = big.mode.ed.world.bodies()
    var total = len(all)
    var head = String("select_many")
    var line = head
    for i in range(total):
        if line.byte_length() > 3900:
            _ = big.mode.line(line)
            head = String("select_many add")
            line = head
        line += " " + String(all[i])
    _ = big.mode.line(line)
    big.frames(1)
    var sel = len(big.mode.ed.selection)
    var t0 = perf_counter_ns()
    big.key("Delete")
    var ms = Float64(perf_counter_ns() - t0) / 1e6
    c.ok(sel == total and len(big.mode.ed.world.bodies()) == 0, "Delete over " + String(total) + " selected bodies: all gone, " + String(ms) + " ms with 2 frames")
    big.key("KeyZ", ctrl=True)
    c.ok(len(big.mode.ed.world.bodies()) == total, "one Ctrl+Z: all " + String(total) + " back")
    # a storm of keys: the scene stays a scene
    var m = Run()
    m.frames(2)
    var names = List[String]()
    for nm in ["KeyV", "KeyB", "KeyM", "KeyZ", "KeyY", "KeyC", "KeyH", "F5", "Delete", "Backspace", "Escape", "Space", "KeyW"]:
        names.append(nm)
    var seed = 12345
    for i in range(2000):
        seed = (seed * 1103515245 + 12345) % 2147483648
        var held = List[String]()
        if (seed // 7) % 3 == 0:
            held.append("ControlLeft")
        if (seed // 21) % 4 == 0:
            held.append("ShiftLeft")
        var pr = List[String]()
        pr.append(names[(seed // 97) % len(names)])
        if (seed // 1013) % 5 == 0:
            pr.append(names[(seed // 331) % len(names)])
        m.keys(held, pr)
    if m.mode.ed.playing:
        _ = m.mode.line("stop")
    m.frames(2)
    var text = scene_text_of(m.mode.ed)
    c.ok(text.byte_length() > 0 and len(m.mode.ed.world.bodies()) >= 0, "2000 random key frames: no error, the scene still writes as text (" + String(text.byte_length()) + " bytes)")


def main() raises:
    var c = Check()
    layouts(c)
    short_module(c)
    picking(c)
    var ui = module(c)
    chrome_module(c)
    multi_select(c)
    play_module(c)
    heat_module(c)
    page_panel_module(c)
    bars_module(c)
    walk_module(c)
    report_module(c)
    draft_module(c)
    key_module(c)
    assets_module(c)
    material_module(c)
    curve_module(c)
    graph_module(c)
    graph_text_module(c)
    sheet_module(c)
    machine_module(c)
    machine_play_module(c)
    machine_debug_module(c)
    sheet_stress_module(c)
    dialogue_module(c)
    table_module(c)
    table_sim_module(c)
    checks_module(c)
    corners_module(c)
    big_list(c)
    big_box(c)
    big_heat(c)
    with open("build/editor_layout_native.json", "w") as f:
        f.write(ui)
    print("editor_layout:", c.passed, "passed,", c.failed, "failed")
    if c.failed > 0:
        raise Error("editor_layout failed")
