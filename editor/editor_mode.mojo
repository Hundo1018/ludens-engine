"""The editor as a `GameMode` (#10), so the engine's own shell runs it: `build/editor.wasm` is `AppOf[EditorMode, ...]`
(app/main.mojo with `-I editor/shell`, scripts/build_wasm.sh `LUDENS_SHELL_GAME=editor/shell`), drawn by the same
renderer, fed by the same input, in any shell that runs a game.

This module holds the parts every interface of the editor shares; the screens on top of it (the A2 layout, touch,
desktop keys) come in later steps and only call `ed.request(line)`:

- The world is drawn as a game draws its own (`scene`: one box or sphere per body, the selection in orange) from an
  orbit camera (`cam_yaw`, `cam_pitch`, `cam_dist` around `cam_target`).
- Every editor command, `undo`, `redo` and `save` is a console command (`window.game.console("move_body 3 0 2 0")`),
  run through the journal (editor/journal.mojo) like a line the interface asked for. That is how scripts and the
  browser check drive the module before the screens exist.
- While playing, every frame runs `tick 1` (journaled, summed).
- `state()` (`window.game.state()`) carries the world hash, the selection, play and undo state and the journal; the
  journal replayed by `ludens script` on the same scene gives the same hash (scripts/editor_web_check.mjs).
- `save` makes the scene text; `take_export` hands it to the shell as `world.scene`.
- Touch (step 2): the module asks the shells for raw fingers (`touch_input`) and recognizes gestures itself
  (ui/gesture.mojo): one finger dragged turns the orbit camera, two fingers pinch to zoom and move together to pan.
  The last `GESTURE_LOG` gestures are in `state()` as `gestures`, so a check can compare what each shell made of the
  same fingers.
- The A2 screen (step 3, editor/a2_layout.mojo): the module asks to fill the window (`fills_window`) and lays out the
  rail (選取, 畫筆, 框選, 復原, 重做, 試玩), the status chip and the panel (屬性, 實體 and three tabs of later steps) for the
  window's size, pixel density and safe area. A finger that goes down on a control drives the controls (ui/immediate.mojo,
  one `Ui` frame per press or release, so a tap inside one frame still clicks); any other finger drives the camera.
  A tap in the scene selects the nearest body under it (editor/pick.mojo) with `select <h>` and opens the panel on 屬性,
  or clears the selection on empty space; a long press with two or more bodies under it lists them near to far, and a
  row selects that one. In portrait the editor shows only "請轉成橫向". Every edit is still a command line through the
  journal."""
from editor.a2_layout import (
    A2Layout, HIT_NONE, RAIL_COUNT, RAIL_MARQUEE, RAIL_BRUSH, RAIL_PLAY, RAIL_REDO, RAIL_SELECT, RAIL_UNDO, ROW_DP, TAB_COUNT,
    TAB_ENTITIES, TAB_PROPS, TARGET_DP,
)
from editor.command import Standard
from editor.pick import Hit, pixel_hits
from editor.demo_scene import demo
from editor.journal import Journal
from editor.state import Editor
from embed.scene_io import BODY_CAPSULE, BODY_SPHERE, body_record
from game.console import CommandSpec, ConsoleLine
from game.camera_view import View
from game.draw_item import DrawItem
from game.game_input import GameInput
from game.mode import GameMode
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.gesture import (
    DOUBLE_TAP, DRAG, DRAG_END, DRAG_START, GestureEvent, GestureRecognizer, LONG_PRESS, PINCH, PINCH_END, PINCH_START, TAP,
    TOUCH_CANCEL, TOUCH_DOWN, TOUCH_MOVE, TOUCH_UP,
)
from ui.immediate import KEY_NONE, Theme, Ui
from ui.scale import UiEnv

comptime STATIC_COLOR = Vec3(0.42, 0.44, 0.48, 0.0)
comptime BODY_COLOR = Vec3(0.30, 0.55, 0.85, 0.0)
comptime SELECTED_COLOR = Vec3(1.0, 0.58, 0.12, 0.0)
comptime MAX_ARGS = 64  # the most arguments a console line may carry (a graph node's settings)
comptime GESTURE_LOG = 256  # gestures kept for `state()`
comptime TURN_PER_PX = 0.008  # radians of orbit per pixel of one-finger drag
comptime PAN_PER_PX = 0.0015  # world units per pixel of two-finger movement, per unit of camera distance
comptime PITCH_LIMIT = 1.45
comptime DIST_MIN = 1.0
comptime DIST_MAX = 400.0
comptime TEXT_DP = Float32(15)  # the controls' text size, dp, before the player's text scale
comptime PANEL_COLOR = Color.rgb(0.11, 0.12, 0.14)
comptime RAIL_COLOR = Color.rgb(0.07, 0.08, 0.10)


@fieldwise_init
struct PointerSample(Copyable, ImplicitlyCopyable, Movable):
    """One state of the finger that drives the controls: a `Ui` frame is built for each (editor_mode `_controls`)."""
    var x: Float32
    var y: Float32
    var down: Bool
    var cancel: Bool


def rail_label(i: Int) -> String:
    if i == RAIL_SELECT:
        return "選取"
    if i == RAIL_BRUSH:
        return "畫筆"
    if i == RAIL_MARQUEE:
        return "框選"
    if i == RAIL_UNDO:
        return "復原"
    if i == RAIL_REDO:
        return "重做"
    return "試玩"


def tab_label(i: Int) -> String:
    if i == TAB_PROPS:
        return "屬性"
    if i == TAB_ENTITIES:
        return "實體"
    if i == 2:
        return "素材"
    if i == 3:
        return "變更"
    return "圖層"


def body_name(kind: Int, h: Int64) -> String:
    """The name a list shows for a body until entities have names (step 4): its kind and handle."""
    if kind == BODY_SPHERE:
        return "球 " + String(h)
    if kind == BODY_CAPSULE:
        return "膠囊 " + String(h)
    return "方塊 " + String(h)


def _gesture_name(kind: Int) -> String:
    if kind == TAP:
        return "tap"
    if kind == LONG_PRESS:
        return "long_press"
    if kind == DRAG_START:
        return "drag_start"
    if kind == DRAG:
        return "drag"
    if kind == DRAG_END:
        return "drag_end"
    if kind == PINCH_START:
        return "pinch_start"
    if kind == PINCH:
        return "pinch"
    if kind == PINCH_END:
        return "pinch_end"
    if kind == DOUBLE_TAP:
        return "double_tap"
    return "?"


def _fixed(v: Float64) -> String:
    """`v` with two decimals (the panel's numbers)."""
    var n = Int(abs(v) * 100.0 + 0.5)
    var out = ("-" if v < 0 and n > 0 else "") + String(n // 100) + "."
    var f = n % 100
    return out + ("0" if f < 10 else "") + String(f)


def _json(s: String) -> String:
    """`s` as a JSON string. Byte by byte, so text that is not ASCII (the controls' Chinese labels) passes unchanged."""
    var out = List[UInt8]()
    out.append(34)
    for b in s.as_bytes():
        if b == 34 or b == 92:  # " and \
            out.append(92)
            out.append(b)
        elif b == 10:
            out.append(92)
            out.append(110)
        elif b < 32:
            out.append(32)
        else:
            out.append(b)
    out.append(34)
    return String(StringSlice(unsafe_from_utf8=Span(out)))


struct EditorMode(GameMode):
    var ed: Editor
    var journal: Journal
    var cam_yaw: Float64
    var cam_pitch: Float64
    var cam_dist: Float64
    var cam_target: Vec3
    var aspect: Float64
    var gestures: GestureRecognizer
    var gesture_log: List[String]
    var gesture_total: Int
    var pinch_dist: Float64  # cam_dist when the pinch started
    var env: UiEnv
    var ui: Ui
    var layout: A2Layout
    var view_w: Float32  # the window, pixels (from the last frame's input)
    var view_h: Float32
    var panel_open: Bool
    var tab: Int
    var tool: Int  # RAIL_SELECT (the only tool of this step)
    var ui_finger: Int  # the finger driving the controls, -1 = none
    var ui_x: Float32
    var ui_y: Float32
    var popup: Rect  # the hit list, w = 0: closed
    var popup_hits: List[Hit]
    var list_top: Int  # the entity list's first visible row
    var drawn: DrawList  # the controls as the last `Ui` frame drew them
    var clicks: List[String]  # what the controls did, for state() (the last GESTURE_LOG)

    def __init__(out self, var ed: Editor):
        self.ed = ed^
        self.journal = Journal()
        self.cam_yaw = 0.6
        self.cam_pitch = 0.35
        self.cam_dist = 22.0
        self.cam_target = Vec3(0.0, 3.0, 0.0, 0.0)
        self.aspect = 844.0 / 390.0  # the phone in landscape (the layout's target)
        self.gestures = GestureRecognizer()
        self.gesture_log = List[String]()
        self.gesture_total = 0
        self.pinch_dist = self.cam_dist
        self.env = UiEnv.default()
        self.ui = Ui(Theme.dark())
        self.view_w = 844
        self.view_h = 390
        self.layout = A2Layout(self.view_w, self.view_h, 1, self.env.insets, False)
        self.panel_open = False
        self.tab = TAB_PROPS
        self.tool = RAIL_SELECT
        self.ui_finger = -1
        self.ui_x = -1
        self.ui_y = -1
        self.popup = Rect(0, 0, 0, 0)
        self.popup_hits = List[Hit]()
        self.list_top = 0
        self.drawn = DrawList()
        self.clicks = List[String]()

    @staticmethod
    def create() raises -> Self:
        return Self(demo())

    def line(mut self, line: String, drag: Int = 0) raises -> Bool:
        """Run one line through the journal now (what a queued request does at the end of the frame)."""
        return self.journal.run[Standard](self.ed, line, drag)

    def touch_input(self) -> Bool:
        return True

    def fills_window(self) -> Bool:
        return True

    def set_ui_env(mut self, env: UiEnv):
        self.env = env

    def _log_click(mut self, text: String):
        if len(self.clicks) >= GESTURE_LOG:
            _ = self.clicks.pop(0)
        self.clicks.append(text)

    def view(self) -> View:
        return View(self.camera(), Real(self.aspect))

    def tap_scene(mut self, x: Float32, y: Float32, long: Bool) raises:
        """A tap (or a long press) on the scene at window pixel (x, y): select the nearest body under it and open the
        panel on 屬性, clear the selection on empty space; a long press over two or more lists them (the hit list)."""
        if self.view_w <= 0 or self.view_h <= 0:
            return
        var hits = pixel_hits(self.ed.world, self.view(), Real(x), Real(y), Real(self.view_w), Real(self.view_h))
        if long and len(hits) >= 2:
            self.popup_hits = hits^
            self.popup = self.layout.popup_at(x, y, len(self.popup_hits))
            self._log_click("hit_list " + String(len(self.popup_hits)))
            return
        if len(hits) == 0:
            if not long and len(self.ed.selection) > 0:
                self.ed.request("deselect")
            return
        self.ed.request("select " + String(hits[0].handle))
        self.panel_open = True
        self.tab = TAB_PROPS

    def gesture(mut self, g: GestureEvent) raises:
        """What a recognized gesture does now: orbit, zoom and pan the camera, select with a tap, list with a long press;
        every gesture is logged."""
        if g.kind == TAP:
            self.tap_scene(g.x, g.y, False)
        elif g.kind == LONG_PRESS:
            self.tap_scene(g.x, g.y, True)
        elif g.kind == DRAG:
            self.cam_yaw -= Float64(g.dx) * TURN_PER_PX
            self.cam_pitch = min(max(self.cam_pitch + Float64(g.dy) * TURN_PER_PX, -PITCH_LIMIT), PITCH_LIMIT)
        elif g.kind == PINCH_START:
            self.pinch_dist = self.cam_dist
        elif g.kind == PINCH:
            if g.scale > 0:
                self.cam_dist = min(max(self.pinch_dist / Float64(g.scale), DIST_MIN), DIST_MAX)
            var yaw = Real(self.cam_yaw)
            var right = Vec3(cos(yaw), 0.0, -sin(yaw), 0.0)
            var k = Real(self.cam_dist * PAN_PER_PX)
            self.cam_target = self.cam_target - right * (Real(g.dx) * k) + Vec3(0.0, 1.0, 0.0, 0.0) * (Real(g.dy) * k)
        var text = _gesture_name(g.kind) + " " + String(g.x) + " " + String(g.y)
        if g.kind == DRAG or g.kind == PINCH:
            text += " " + String(g.dx) + " " + String(g.dy)
        if g.kind == PINCH:
            text += " " + String(g.scale)
        self.gesture_total += 1
        if len(self.gesture_log) >= GESTURE_LOG:
            _ = self.gesture_log.pop(0)
        self.gesture_log.append(text^)

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        var p = input.pointer
        if p.width > 0 and p.height > 0:
            self.aspect = Float64(p.width) / Float64(p.height)
            self.view_w = Float32(p.width)
            self.view_h = Float32(p.height)
        self.layout = A2Layout(self.view_w, self.view_h, self.env.px_per_dp, self.env.insets, self.panel_open)
        var samples = List[PointerSample]()
        if self.layout.portrait:  # only "請轉成橫向": fingers do nothing, and none is held when the phone turns back
            self.gestures = GestureRecognizer()
            self.ui_finger = -1
            self.popup = Rect(0, 0, 0, 0)
            self._controls(PointerSample(-1, -1, False, False))
            return
        for e in input.touches:
            if e.id == self.ui_finger:
                var up = e.phase == TOUCH_UP or e.phase == TOUCH_CANCEL
                samples.append(PointerSample(e.x, e.y, not up, e.phase == TOUCH_CANCEL))
                self.ui_x = e.x
                self.ui_y = e.y
                if up:
                    self.ui_finger = -1
                continue
            if e.phase == TOUCH_DOWN:
                if self.popup.w > 0 and not self.popup.contains(e.x, e.y):
                    self.popup = Rect(0, 0, 0, 0)  # a finger anywhere else closes the hit list
                if self.ui_finger < 0 and self.layout.hit(e.x, e.y, self.popup) != HIT_NONE:
                    self.ui_finger = e.id
                    self.ui_x = e.x
                    self.ui_y = e.y
                    samples.append(PointerSample(e.x, e.y, True, False))
                    continue
            for g in self.gestures.touch(e):
                self.gesture(g)
        for g in self.gestures.tick(input.touch_ms):
            self.gesture(g)
        if len(samples) == 0:  # no finger on the controls changed: the held finger, or the mouse
            if self.ui_finger >= 0:
                samples.append(PointerSample(self.ui_x, self.ui_y, True, False))
            else:
                samples.append(PointerSample(Float32(p.x), Float32(p.y), p.down, False))
        for s in samples:
            self._controls(s)
        self.journal.run_requests[Standard](self.ed)
        if self.ed.playing:
            _ = self.line("tick 1")

    def _controls(mut self, s: PointerSample) raises:
        """One `Ui` frame of the controls with the pointer at `s`; what they do goes through `ed.request` like any line."""
        var lay = self.layout.copy()
        var k = lay.k
        self.ui.theme.font_size = TEXT_DP * k * max(self.env.text_scale, Float32(0.5))
        self.ui.begin_frame(s.x, s.y, s.down, KEY_NONE)
        if s.cancel:
            self.ui.cancel_pointer()
        if lay.portrait or lay.width <= 0:
            self.ui.list.fill(Rect(0, 0, lay.width, lay.height), RAIL_COLOR)
            self.ui.label(lay.notice, "請轉成橫向")
            self.ui.end_frame()
            self._keep_overlay()
            return
        self.ui.list.fill(lay.rail, RAIL_COLOR)
        for i in range(RAIL_COUNT):
            var r = lay.rail_buttons[i]
            if r.w <= 0:
                continue
            var label = rail_label(i)
            var enabled = True
            if i == RAIL_BRUSH or i == RAIL_MARQUEE:
                enabled = False  # tiles and box selection come in steps 6 and 4
            elif i == RAIL_UNDO:
                enabled = self.ed.can_undo() and not self.ed.playing
            elif i == RAIL_REDO:
                enabled = self.ed.can_redo() and not self.ed.playing
            elif i == RAIL_PLAY and self.ed.playing:
                label = "停止"
            if i == self.tool:
                self.ui.list.fill(Rect(r.x - 2 * k, r.y - 2 * k, r.w + 4 * k, r.h + 4 * k), self.ui.theme.accent)
            if self.ui.button(r, label, enabled):
                self._rail(i)
        var status = String(len(self.ed.world.bodies())) + " 個 · 選 " + String(len(self.ed.selection))
        if self.ed.playing:
            status += " · 試玩中"
        if lay.status.w > 0:
            self.ui.list.fill(lay.status, Color(0.0, 0.0, 0.0, 0.55))
            self.ui.label(Rect(lay.status.x + 8 * k, lay.status.y, lay.status.w - 8 * k, lay.status.h), status)
        if lay.panel.w > 0:
            self._panel(lay)
        if self.popup.w > 0:
            self._hit_list(k)
        self.ui.end_frame()
        self._keep_overlay()

    def _keep_overlay(mut self):
        self.drawn = DrawList()
        self.drawn.extend(self.ui.list)

    def _rail(mut self, i: Int):
        if i == RAIL_UNDO:
            self.ed.request("undo")
        elif i == RAIL_REDO:
            self.ed.request("redo")
        elif i == RAIL_PLAY:
            self.ed.request("stop" if self.ed.playing else "play")
        elif i == RAIL_SELECT:
            self.tool = RAIL_SELECT
        self._log_click("rail " + rail_label(i))

    def _panel(mut self, lay: A2Layout) raises:
        var k = lay.k
        self.ui.list.fill(lay.panel, PANEL_COLOR)
        for i in range(TAB_COUNT):
            var on = i == self.tab
            if on:
                self.ui.list.fill(Rect(lay.tabs[i].x, lay.tabs[i].y + lay.tabs[i].h - 3 * k, lay.tabs[i].w, 3 * k), self.ui.theme.accent)
            if self.ui.button(lay.tabs[i], tab_label(i), i == TAB_PROPS or i == TAB_ENTITIES):
                self.tab = i
                self._log_click("tab " + tab_label(i))
        if self.ui.button(lay.close, "關"):
            self.panel_open = False
            self._log_click("close")
        var c = lay.content
        var row = ROW_DP * k
        if self.tab == TAB_PROPS:
            if len(self.ed.selection) == 0:
                self.ui.label(Rect(c.x, c.y, c.w, row), "點場景裡的物體來選取")
                return
            var h = self.ed.selection[len(self.ed.selection) - 1]
            var rec = body_record(self.ed.world, h)
            self.ui.label(Rect(c.x, c.y, c.w, row), body_name(rec.kind, h) + (" · 靜態" if rec.is_static else " · 動態"))
            var pos = String("位置 ") + _fixed(Float64(rec.pos[0])) + ", " + _fixed(Float64(rec.pos[1])) + ", " + _fixed(Float64(rec.pos[2]))
            self.ui.label(Rect(c.x, c.y + row, c.w, row), pos)
            if len(self.ed.selection) > 1:
                self.ui.label(Rect(c.x, c.y + 2 * row, c.w, row), "共選 " + String(len(self.ed.selection)) + " 個")
        elif self.tab == TAB_ENTITIES:
            var hs = self.ed.world.bodies()
            var items = List[String]()
            var sel = -1
            var last = self.ed.selection[len(self.ed.selection) - 1] if len(self.ed.selection) > 0 else Int64(-1)
            for j in range(len(hs)):
                items.append(body_name(body_record(self.ed.world, hs[j]).kind, hs[j]))
                if hs[j] == last:
                    sel = j
            var picked = self.ui.list_box(c, items, sel, self.list_top, row)
            if picked >= 0 and picked != sel and picked < len(hs):
                self.ed.request("select " + String(hs[picked]))
                self._log_click("list " + String(hs[picked]))

    def _hit_list(mut self, k: Float32) raises:
        var r = self.popup
        self.ui.list.fill(r, PANEL_COLOR)
        self.ui.list.stroke(r, self.ui.theme.border, 1)
        var row = ROW_DP * k
        var n = min(len(self.popup_hits), Int((r.h - 16 * k) / row))
        for i in range(n):
            var hit = self.popup_hits[i]
            var rec = body_record(self.ed.world, hit.handle)
            var rr = Rect(r.x + 8 * k, r.y + 8 * k + Float32(i) * row, r.w - 16 * k, row - 2 * k)
            if self.ui.button(rr, body_name(rec.kind, hit.handle) + " · " + _fixed(Float64(hit.t)) + " m"):
                self.ed.request("select " + String(hit.handle))
                self.panel_open = True
                self.tab = TAB_PROPS
                self.popup = Rect(0, 0, 0, 0)
                self._log_click("hit_list_pick " + String(hit.handle))
                return

    def console_commands(self) -> List[CommandSpec]:
        var out = List[CommandSpec]()
        for n in Standard.names():
            out.append(CommandSpec(n, "<args>", 0, MAX_ARGS))
        out.append(CommandSpec("undo", "", 0, 0))
        out.append(CommandSpec("redo", "", 0, 0))
        out.append(CommandSpec("save", "", 0, 0))
        return out^

    def run_command(mut self, line: ConsoleLine) raises -> String:
        var text = line.name
        for a in line.args:
            text += " " + a
        if not self.line(text):
            raise Error(self.ed.messages[len(self.ed.messages) - 1])
        return String()

    def scene(mut self) raises -> List[DrawItem]:
        var out = List[DrawItem]()
        for hb in self.ed.world.bodies():
            var rec = body_record(self.ed.world, hb)
            var color = SELECTED_COLOR if self.ed.is_selected(hb) else (STATIC_COLOR if rec.is_static else BODY_COLOR)
            var kind = 1 if rec.kind == BODY_SPHERE else 0
            var size = rec.size
            if rec.kind == BODY_CAPSULE:  # drawn as its bounding box until the renderer has capsules
                size = Vec3(rec.size[0], rec.size[1] + rec.size[0], rec.size[0], 0.0)
            out.append(DrawItem(kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), size, color))
        return out^

    def camera(self) -> CameraPose:
        var yaw = Real(self.cam_yaw)
        var pitch = Real(self.cam_pitch)
        var back = Vec3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch), 0.0)
        var eye = self.cam_target + back * Real(self.cam_dist)
        return CameraPose(eye, look_rotation(self.cam_target - eye, Vec3(0.0, 1.0, 0.0, 0.0)), 0.9, Real(self.aspect), 0.1, 400.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        var out = DrawList()  # the controls as the last frame's `Ui` drew them (`_controls`)
        out.extend(self.drawn)
        return out^

    def take_export(mut self) -> String:
        """The scene `save` made, as `world.scene` (the shell offers it as a download)."""
        if self.journal.export.byte_length() == 0:
            return String()
        var out = String("world.scene\n") + self.journal.export
        self.journal.export = String()
        return out^

    def touch_report(self) -> String:
        """JSON: the gestures kept (`GESTURE_LOG`), their total, the camera they moved (yaw, pitch, distance, target), the
        fingers down and the touch events the recognizer refused. scripts/touch_check.py compares it across shells."""
        var t = self.cam_target
        var out = String('{"total":') + String(self.gesture_total) + String(',"fingers":') + String(self.gestures.fingers())
        out += String(',"refused":') + String(self.gestures.refused)
        out += String(',"cam":[') + String(self.cam_yaw) + "," + String(self.cam_pitch) + "," + String(self.cam_dist)
        out += "," + String(t[0]) + "," + String(t[1]) + "," + String(t[2]) + String('],"gestures":[')
        for i in range(len(self.gesture_log)):
            out += ("," if i > 0 else "") + _json(self.gesture_log[i])
        return out + "]}"

    def hash(self) -> UInt64:
        return self.ed.world.hash()

    def state(self) -> String:
        """JSON: the world hash (decimal), its body handles, the selection, play and undo state, the journal and the log."""
        var out = String('{"hash":"') + String(self.ed.world.hash()) + String('","tick":') + String(self.ed.world.tick)
        out += String(',"playing":') + ("true" if self.ed.playing else "false")
        out += String(',"can_undo":') + ("true" if self.ed.can_undo() else "false")
        out += String(',"can_redo":') + ("true" if self.ed.can_redo() else "false")
        out += String(',"bodies":[')
        var hs = self.ed.world.bodies()
        for i in range(len(hs)):
            out += ("," if i > 0 else "") + String(hs[i])
        out += String('],"selection":[')
        for i in range(len(self.ed.selection)):
            out += ("," if i > 0 else "") + String(self.ed.selection[i])
        out += String('],"journal":[')
        for i in range(len(self.journal.lines)):
            out += ("," if i > 0 else "") + _json(self.journal.lines[i])
        out += String('],"messages":[')
        for i in range(len(self.ed.messages)):
            out += ("," if i > 0 else "") + _json(self.ed.messages[i])
        out += String('],"refused":') + String(self.journal.refused)
        out += String(',"play_frame":') + String(self.ed.play_frame) + String(',"play_len":') + String(self.ed.play_len)
        out += String(',"touch":') + self.touch_report()
        out += String(',"ui":') + self.ui_report() + String("}")
        return out^

    def ui_report(self) -> String:
        """JSON: the window and its density, whether it is portrait, the panel and its tab, the rail button side and
        whether all six fit, the scene's share of the window, the hit list and what the controls did."""
        var lay = self.layout.copy()
        var out = String('{"w":') + String(lay.width) + String(',"h":') + String(lay.height) + String(',"k":') + String(lay.k)
        var ins = self.env.insets
        out += String(',"insets":[') + String(ins.left) + "," + String(ins.top) + "," + String(ins.right) + "," + String(ins.bottom) + "]"
        out += String(',"portrait":') + ("true" if lay.portrait else "false")
        out += String(',"panel":') + ("true" if self.panel_open else "false") + String(',"tab":') + String(self.tab)
        out += String(',"target":') + String(lay.target) + String(',"fits":') + ("true" if lay.fits else "false")
        out += String(',"scene_share":') + String(lay.scene_share())
        out += String(',"popup":[')
        if self.popup.w > 0:
            for i in range(len(self.popup_hits)):
                out += ("," if i > 0 else "") + String(self.popup_hits[i].handle)
        out += String('],"clicks":[')
        for i in range(len(self.clicks)):
            out += ("," if i > 0 else "") + _json(self.clicks[i])
        return out + "]}"
