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
  Taps and long presses are only logged until the A2 screens give them a meaning (step 3). The last `GESTURE_LOG`
  gestures are in `state()` as `gestures`, so a check can compare what each shell made of the same fingers."""
from editor.command import Standard
from editor.demo_scene import demo
from editor.journal import Journal
from editor.state import Editor
from embed.scene_io import BODY_CAPSULE, BODY_SPHERE, body_record
from game.console import CommandSpec, ConsoleLine
from game.draw_item import DrawItem
from game.game_input import GameInput
from game.mode import GameMode
from geometry.trig import cos, sin
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from ui.draw import DrawList
from ui.gesture import (
    DOUBLE_TAP, DRAG, DRAG_END, DRAG_START, GestureEvent, GestureRecognizer, LONG_PRESS, PINCH, PINCH_END, PINCH_START, TAP,
)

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


def _json(s: String) -> String:
    var out = String('"')
    for i in range(s.byte_length()):
        var c = String(s[byte=i])
        if c == '"' or c == "\\":
            out += "\\" + c
        elif c == "\n":
            out += "\\n"
        elif ord(c) < 32:
            out += " "
        else:
            out += c
    return out + '"'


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

    @staticmethod
    def create() raises -> Self:
        return Self(demo())

    def line(mut self, line: String, drag: Int = 0) raises -> Bool:
        """Run one line through the journal now (what a queued request does at the end of the frame)."""
        return self.journal.run[Standard](self.ed, line, drag)

    def touch_input(self) -> Bool:
        return True

    def gesture(mut self, g: GestureEvent):
        """What a recognized gesture does now: orbit, zoom and pan the camera; every gesture is logged."""
        if g.kind == DRAG:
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
        for e in input.touches:
            for g in self.gestures.touch(e):
                self.gesture(g)
        for g in self.gestures.tick(input.touch_ms):
            self.gesture(g)
        self.journal.run_requests[Standard](self.ed)
        if self.ed.playing:
            _ = self.line("tick 1")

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
        return DrawList()  # the A2 screens draw here (later steps)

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
        out += String(',"touch":') + self.touch_report() + String("}")
        return out^
