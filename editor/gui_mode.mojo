"""The editor GUI as a `GameMode` (#10), so the engine's own shell runs it: `build/editor.wasm` is `AppOf[EditorMode, ...]`
(app/main.mojo with `-I editor/shell`, scripts/build_wasm.sh `LUDENS_SHELL_GAME=editor/shell`), drawn by the same
renderer, fed by the same input, in any shell that runs the game.

The world is drawn as the game draws its own (`scene`: one box or sphere per body, the selection in orange; a body with a material (#16,
editor/materials.mojo) is drawn with its shading model, colour, roughness, metallic and texture layer, the selection tinted) from the
orbit camera (`Editor.orbit_camera`); the panels are the HUD (editor/gui.mojo, editor/builtin_panels.mojo). The right
mouse button orbits, E / Q zoom in and out; Z undoes, Y redoes, P plays and stops, Space pauses and resumes, X deletes
the selection. A clicked inspector field takes digits, `-`, `.`, Backspace, Enter and Escape; the other keys wait.

`state()` (`window.game.state()` in the page) carries the world hash and the GUI's journal, the command lines it ran:
the browser check replays that journal with `ludens script` and compares the hash (scripts/editor_web_check.mjs)."""
from editor.command import Standard, StandardPanels
from editor.demo_scene import demo, material_grid
from editor.gui import EditorGui
from editor.state import Editor, TileDoc
from editor.tiles import builtin_atlas
from game.sprite_atlas import SpriteAtlas
from embed.scene_io import BODY_SPHERE, body_record
from game.draw_item import DrawItem
from game.game_input import GameInput
from game.mode import GameMode
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from ui.draw import DrawList
from ui.immediate import KEY_BACKSPACE, KEY_ENTER, KEY_ESCAPE, KEY_NONE
from ui.sdf_font import FontMetrics

comptime EDITOR_ACTIONS = """ludens-actions 1
# The editor GUI's keys and its orbit drag (docs/input.md). The panels read the pointer itself.
action orbit look
action undo button
action redo button
action play button
action delete button
action zoom_in button
action zoom_out button
bind orbit mouse:drag1
bind undo key:KeyZ
bind redo key:KeyY
bind play key:KeyP
bind delete key:KeyX
bind zoom_in key:KeyE
bind zoom_out key:KeyQ
action pause button
bind pause key:Space
action type_minus button
action type_dot button
action type_back button
action type_enter button
action type_esc button
bind type_minus key:Minus
bind type_dot key:Period
bind type_back key:Backspace
bind type_enter key:Enter
bind type_esc key:Escape
"""


def _digit_actions() -> String:
    """The actions type_0 .. type_9 on Digit0 .. Digit9: what a clicked inspector field takes as typed text."""
    var out = String()
    for d in range(10):
        out += "action type_" + String(d) + " button\nbind type_" + String(d) + " key:Digit" + String(d) + "\n"
    return out^

comptime STATIC_COLOR = Vec3(0.42, 0.44, 0.48, 0.0)
comptime BODY_COLOR = Vec3(0.30, 0.55, 0.85, 0.0)
comptime SELECTED_COLOR = Vec3(1.0, 0.58, 0.12, 0.0)


def _json(s: String) -> String:
    var out = String('"')
    for i in range(s.byte_length()):
        var c = String(s[byte=i])
        if c == '"' or c == "\\":
            out += "\\" + c
        elif c == "\n":
            out += "\\n"
        else:
            out += c
    return out + '"'


struct EditorMode(GameMode):
    var ed: Editor
    var gui: EditorGui
    var panels: DrawList  # the last frame's panels, handed to the host as the HUD

    def __init__(out self, var ed: Editor):
        self.ed = ed^
        self.gui = EditorGui()
        self.panels = DrawList()

    @staticmethod
    def create() raises -> Self:
        return Self(demo())

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        """`?scene=`: "" the demo scene, `materials-<n>` (1..100) `n` boxes with a material each (#16), `tiles` the demo with an empty 20 x 12 tile map and
        the tile painter open (#150). (Not `demo`: the
        web shell reads a `demo` anywhere in the URL as its own demo mode.)"""
        if scene.byte_length() == 0:
            self.ed = demo()
        elif scene.startswith("materials-"):
            self.ed = material_grid(Int(String(scene[byte=10:])))
        elif scene == "tiles":
            self.ed = demo()
            self.ed.tiles = TileDoc.blank(20, 12)
            self.ed.gui.set_flag("tiles", True)
        else:
            raise Error("editor: no scene `" + scene + "` (\"\", materials-<n> or tiles)")
        self.gui = EditorGui()
        return True

    def actions_text(self) -> String:
        return String(EDITOR_ACTIONS) + _digit_actions()

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        var g = self.ed.gui.copy()
        if input.down("orbit"):
            var pitch = g.get("cam.pitch", 0.35) + input.y("orbit") * 0.005
            g.set("cam.yaw", g.get("cam.yaw", 0.6) - input.x("orbit") * 0.005)
            g.set("cam.pitch", 1.45 if pitch > 1.45 else (-0.2 if pitch < -0.2 else pitch))
        if input.pressed("zoom_in"):
            g.set("cam.dist", max(2.0, g.get("cam.dist", 22.0) * 0.85))
        if input.pressed("zoom_out"):
            g.set("cam.dist", min(200.0, g.get("cam.dist", 22.0) / 0.85))
        self.ed.gui = g^
        # a field being typed into takes the digit keys and the edit keys; the shortcuts wait until it is done
        var typed = List[Int]()
        var key = KEY_NONE
        var typing = self.ed.gui.text("edit").byte_length() > 0
        for d in range(10):
            if input.pressed("type_" + String(d)):
                typed.append(48 + d)
        if input.pressed("type_minus"):
            typed.append(45)
        if input.pressed("type_dot"):
            typed.append(46)
        if input.pressed("type_back"):
            key = KEY_BACKSPACE
        elif input.pressed("type_enter"):
            key = KEY_ENTER
        elif input.pressed("type_esc"):
            key = KEY_ESCAPE
        var p = input.pointer
        var w = Float32(p.width) if p.width > 0 else Float32(1280)
        var h = Float32(p.height) if p.height > 0 else Float32(720)
        if typing:
            self.panels = self.gui.frame[Standard, StandardPanels](self.ed, Float32(p.x), Float32(p.y), p.down, key, w, h, typed)
            return
        if input.pressed("pause") and self.ed.playing:
            self.ed.gui.set_flag("paused", not self.ed.gui.flag("paused"))
        if input.pressed("undo") and not self.ed.playing:
            self.ed.request("undo")
        if input.pressed("redo") and not self.ed.playing:
            self.ed.request("redo")
        if input.pressed("delete") and not self.ed.playing:
            for s in self.ed.selection:
                self.ed.request("delete_body " + String(s))
        if input.pressed("play"):
            self.ed.request("stop" if self.ed.playing else "play")
        self.panels = self.gui.frame[Standard, StandardPanels](self.ed, Float32(p.x), Float32(p.y), p.down, key, w, h, typed)

    def scene(mut self) raises -> List[DrawItem]:
        var out = List[DrawItem]()
        for hb in self.ed.world.bodies():
            var rec = body_record(self.ed.world, hb)
            var kind = 1 if rec.kind == BODY_SPHERE else 0
            var m = self.ed.materials.of_body(hb)
            if m < 0:
                var color = SELECTED_COLOR if self.ed.is_selected(hb) else (STATIC_COLOR if rec.is_static else BODY_COLOR)
                out.append(DrawItem(kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), rec.size, color))
                continue
            ref d = self.ed.materials.defs[m]
            var color = Vec3(Real(d.r), Real(d.g), Real(d.b), 0.0)
            if self.ed.is_selected(hb):  # the selection keeps its material, tinted toward the selection colour
                color = color * 0.5 + SELECTED_COLOR * 0.5
            out.append(DrawItem(
                kind, rec.pos, Float64(rec.rot.x), Float64(rec.rot.y), Float64(rec.rot.z), Float64(rec.rot.w), rec.size, color,
                material=d.kind, layer=d.layer, roughness=Float32(d.roughness), metallic=Float32(d.metallic),
            ))
        return out^

    def camera(self) -> CameraPose:
        var w = self.ed.gui.get("canvas.w", 1280.0)
        var h = self.ed.gui.get("canvas.h", 720.0)
        return self.ed.orbit_camera(Real(w / h))

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud_images(self) raises -> SpriteAtlas:
        """The tile painter's tiles (#150): image id i is built-in tile i."""
        return builtin_atlas()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        var out = DrawList()
        out.extend(self.panels)
        return out^

    def take_export(mut self) -> String:
        """The scene Save made, as `world.scene` (the shell offers it as a download)."""
        if self.gui.export.byte_length() == 0:
            return String()
        var out = String("world.scene\n") + self.gui.export
        self.gui.export = String()
        return out^

    def set_font_metrics(mut self, metrics: FontMetrics):
        self.gui.ui.set_metrics(metrics)

    def hash(self) -> UInt64:
        return self.ed.world.hash()

    def state(self) -> String:
        """JSON: the world hash (decimal), its body handles, the selection, play and undo state, the journal and the log."""
        var out = String('{"hash":"') + String(self.ed.world.hash()) + String('","tick":') + String(self.ed.world.tick)
        out += String(',"playing":') + ("true" if self.ed.playing else "false")
        out += String(',"can_undo":') + ("true" if self.ed.can_undo() else "false")
        out += String(',"bodies":[')
        var hs = self.ed.world.bodies()
        for i in range(len(hs)):
            out += ("," if i > 0 else "") + String(hs[i])
        out += String('],"selection":[')
        for i in range(len(self.ed.selection)):
            out += ("," if i > 0 else "") + String(self.ed.selection[i])
        out += String('],"journal":[')
        for i in range(len(self.gui.journal)):
            out += ("," if i > 0 else "") + _json(self.gui.journal[i])
        out += String('],"messages":[')
        for i in range(len(self.ed.messages)):
            out += ("," if i > 0 else "") + _json(self.ed.messages[i])
        out += String('],"refused":') + String(self.gui.refused)
        out += String(',"play_frame":') + String(self.ed.play_frame) + String(',"play_len":') + String(self.ed.play_len)
        out += String(',"paused":') + ("true" if self.ed.gui.flag("paused") else "false") + String("}")
        return out^
