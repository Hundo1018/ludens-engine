"""The panel rendering measurement of #7: a 200-field inspector and a game HUD drawn with `ui/` in the module.

`build/panel-spike.wasm` (`LUDENS_SHELL_GAME=editor/spike`) runs this `GameMode` in the web shell; the same content as
page elements is `scripts/panel_spike/dom.html`, and `scripts/panel_spike.py` measures both (docs/panel-spike.md).

The inspector is 200 editable fields in a scroll area, 50 of each kind: numbers and strings (`Ui.text_field`), booleans
(`Ui.checkbox`) and vectors (three number fields in a row). Only the rows inside the area are built each frame. The HUD
is a health bar, a score and a five-item menu whose highlight slides to the chosen item; ArrowUp / ArrowDown or the pad's
d-pad move it, Enter or the pad's A button chooses.

`?scene=` picks what changes every frame, the four columns of the measurement:

    static   nothing: the host keeps the last HUD (`hud_key` stays the same)
    scroll   the inspector scrolls 7 px a frame, wrapping at the end
    typing   a click on the first string field, then one letter typed a frame (the field is emptied at 30 letters)
    menu     the menu moves down every 20 frames and its highlight slides over 10; the health bar and the score move"""
from game.draw_item import DrawItem
from game.game_input import GameInput
from game.mode import GameMode
from procedural.camera_math import CameraPose, look_rotation
from geometry.vec import Vec3
from std.math import sin
from ui.draw import Color, DrawList
from ui.geom import Rect
from ui.immediate import KEY_DOWN, KEY_ENTER, KEY_NONE, KEY_UP, Theme, Ui
from ui.scroll import ScrollState
from ui.sdf_font import FontMetrics

comptime FIELDS = 200
comptime ROW_H: Float32 = 28.0
comptime MENU = 5
comptime SPIKE_ACTIONS = """ludens-actions 1
# The panel spike's menu keys (#7): the keyboard, and a pad's d-pad (b12, b13) and A button (b0).
action menu_up button
action menu_down button
action menu_ok button
bind menu_up key:ArrowUp pad:b12
bind menu_down key:ArrowDown pad:b13
bind menu_ok key:Enter pad:b0
"""
comptime SCENE_STATIC = 0
comptime SCENE_SCROLL = 1
comptime SCENE_TYPING = 2
comptime SCENE_MENU = 3


def scene_index(name: String) raises -> Int:
    if name == "" or name == "static":
        return SCENE_STATIC
    if name == "scroll":
        return SCENE_SCROLL
    if name == "typing":
        return SCENE_TYPING
    if name == "menu":
        return SCENE_MENU
    raise Error("panel spike: unknown scene `" + name + "` (static, scroll, typing, menu)")


struct PanelSpikeMode(GameMode):
    var ui: Ui
    var scene_kind: Int
    var frame: Int
    var revision: Int64  # bumped whenever what `hud` draws may have changed
    var texts: List[String]  # one per field: a number's or a string's text, a vector's three numbers as "x y z"
    var flags: List[Bool]
    var scroll: ScrollState
    var menu_sel: Int
    var menu_from: Int
    var menu_t: Int  # frames since the highlight started moving
    var chosen: Int
    var health: Float32
    var score: Int
    var last: DrawList
    var mx: Float32
    var my: Float32
    var down: Bool

    def __init__(out self):
        self.ui = Ui(Theme.dark())
        self.scene_kind = SCENE_STATIC
        self.frame = 0
        self.revision = 0
        self.texts = List[String]()
        self.flags = List[Bool]()
        for i in range(FIELDS):
            var kind = i % 4
            if kind == 0:
                self.texts.append(String(Float64(i) * 0.25))
            elif kind == 1:
                self.texts.append("name " + String(i))
            elif kind == 3:
                self.texts.append(String(i) + " 0.5 -1")
            else:
                self.texts.append(String())
            self.flags.append(i % 8 == 2)
        self.scroll = ScrollState()
        self.menu_sel = 0
        self.menu_from = 0
        self.menu_t = 10
        self.chosen = -1
        self.health = 0.8
        self.score = 0
        self.last = DrawList()
        self.mx = -1
        self.my = -1
        self.down = False

    @staticmethod
    def create() raises -> Self:
        return Self()

    def actions_text(self) -> String:
        return String(SPIKE_ACTIONS)

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        var kind = scene_index(scene)
        self = Self()
        self.scene_kind = kind
        return True

    def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
        var p = input.pointer
        var w = Float32(p.width) if p.width > 0 else Float32(1280)
        var h = Float32(p.height) if p.height > 0 else Float32(720)
        var mx = Float32(p.x)
        var my = Float32(p.y)
        var down = p.down
        var key = KEY_NONE
        var typed = List[Int]()
        var changed = mx != self.mx or my != self.my or down != self.down
        if input.pressed("menu_up"):
            key = KEY_UP
        elif input.pressed("menu_down"):
            key = KEY_DOWN
        elif input.pressed("menu_ok"):
            key = KEY_ENTER
        var list_area = Rect(16, 48, w * 0.6 - 24, h - 64)
        if self.scene_kind == SCENE_SCROLL:
            var span = Float32(FIELDS) * ROW_H - list_area.h
            self.scroll.pos = Float32((self.frame * 7) % Int(span))
            changed = True
        elif self.scene_kind == SCENE_TYPING:
            # the first string field is row 1; press and release on it, then type
            var fx = list_area.x + list_area.w * 0.6
            var fy = list_area.y + ROW_H * 1.5
            if self.frame == 1 or self.frame == 2:
                mx = fx
                my = fy
                down = self.frame == 1
            elif self.frame > 2:
                if self.texts[1].byte_length() >= 30:
                    self.texts[1] = String()
                typed.append(97 + self.frame % 26)
            changed = True
        elif self.scene_kind == SCENE_MENU:
            if self.frame % 20 == 19:
                key = KEY_DOWN
            changed = True
        if key == KEY_DOWN or key == KEY_UP:
            self.menu_from = self.menu_sel
            self.menu_sel = (self.menu_sel + (1 if key == KEY_DOWN else MENU - 1)) % MENU
            self.menu_t = 0
            changed = True
        elif key == KEY_ENTER:
            self.chosen = self.menu_sel
            changed = True
        if self.scene_kind == SCENE_MENU:
            self.health = Float32(0.55 + 0.4 * sin(Float64(self.frame) * 0.05))
            self.score += 10
        self.mx = mx
        self.my = my
        self.down = down
        if changed or self.frame < 2:
            self.revision += 1
            self.last = self._draw(mx, my, down, typed, w, h, list_area)
        self.frame += 1
        if self.menu_t < 10:
            self.menu_t += 1

    def _draw(mut self, mx: Float32, my: Float32, down: Bool, typed: List[Int], w: Float32, h: Float32, area: Rect) raises -> DrawList:
        ref ui = self.ui
        ui.begin_frame_typed(mx, my, down, KEY_NONE, typed)
        ui.list.fill(Rect(0, 0, w, h), Color.rgb(0.10, 0.11, 0.13))
        ui.label(Rect(16, 12, 400, 28), "Inspector: " + String(FIELDS) + " fields")
        var top = ui.begin_scroll(area, self.scroll, Float32(FIELDS) * ROW_H)
        var first = Int((area.y - top) / ROW_H)
        if first < 0:
            first = 0
        var last = Int((area.y + area.h - top) / ROW_H) + 1
        if last > FIELDS:
            last = FIELDS
        var lw = area.w * 0.4
        for i in range(first, last):
            ui.push_id(UInt64(i))
            var y = top + Float32(i) * ROW_H
            var kind = i % 4
            ui.label(Rect(area.x, y, lw - 8, ROW_H), ("number " if kind == 0 else ("text " if kind == 1 else ("flag " if kind == 2 else "vector "))) + String(i))
            var r = Rect(area.x + lw, y + 2, area.w - lw, ROW_H - 4)
            if kind == 2:
                self.flags[i] = ui.checkbox(r, "on" if self.flags[i] else "off", self.flags[i])
            elif kind == 3:
                var parts = self.texts[i].split(" ")
                var out = String()
                var cw = (r.w - 8) / 3
                for k in range(3):
                    var v = String(parts[k]) if k < len(parts) else String("0")
                    ui.push_id(UInt64(k))
                    v = ui.text_field(Rect(r.x + Float32(k) * (cw + 4), r.y, cw, r.h), v)
                    ui.pop_id()
                    out += (" " if k > 0 else "") + v
                self.texts[i] = out
            else:
                self.texts[i] = ui.text_field(r, self.texts[i])
            ui.pop_id()
        ui.end_scroll()
        # the HUD: health, score, the menu with a sliding highlight
        var hx = w * 0.6 + 16
        var hw = w * 0.4 - 32
        ui.label(Rect(hx, 12, hw, 28), "Score " + String(self.score))
        ui.progress_bar(Rect(hx, 48, hw, 18), self.health, 0, 1)
        var t = Float32(self.menu_t) / 10.0
        var ease = t * t * (3 - 2 * t)
        var y0 = Float32(96) + Float32(self.menu_from) * 44
        var y1 = Float32(96) + Float32(self.menu_sel) * 44
        ui.list.fill(Rect(hx - 6, y0 + (y1 - y0) * ease - 4, hw + 12, 44), Color.rgb(0.95, 0.75, 0.2))
        var items: List[String] = ["Continue", "New game", "Options", "Credits", "Quit"]
        for k in range(MENU):
            if ui.button(Rect(hx, 96 + Float32(k) * 44, hw, 36), items[k]):
                self.chosen = k
                self.menu_from = self.menu_sel
                self.menu_sel = k
                self.menu_t = 0
        if self.chosen >= 0:
            ui.label(Rect(hx, 96 + Float32(MENU) * 44 + 8, hw, 28), "chose " + items[self.chosen])
        ui.end_frame()
        var out = DrawList()
        out.extend(ui.list)
        return out^

    def scene(mut self) raises -> List[DrawItem]:
        return List[DrawItem]()

    def camera(self) -> CameraPose:
        return CameraPose(Vec3(0.0, 2.0, 8.0, 0.0), look_rotation(Vec3(0.0, 0.0, -1.0, 0.0), Vec3(0.0, 1.0, 0.0, 0.0)), 0.9, 16.0 / 9.0, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        var out = DrawList()
        out.extend(self.last)
        return out^

    def hud_key(self, width: Float32, height: Float32) -> Int64:
        return self.revision * 65536 + Int64(width) * 4 + Int64(height)

    def set_font_metrics(mut self, metrics: FontMetrics):
        self.ui.set_metrics(metrics)
        self.revision += 1

    def hash(self) -> UInt64:
        var hsh = UInt64(14695981039346656037)
        for t in self.texts:
            for b in t.as_bytes():
                hsh = (hsh ^ UInt64(b)) * 1099511628211
        for f in self.flags:
            hsh = (hsh ^ UInt64(1 if f else 0)) * 1099511628211
        hsh = (hsh ^ UInt64(self.menu_sel)) * 1099511628211
        return hsh

    def state(self) -> String:
        return (
            String('{"hash":"') + String(self.hash()) + '","frame":' + String(self.frame) + ',"scene":' + String(self.scene_kind)
            + ',"menu":' + String(self.menu_sel) + ',"chosen":' + String(self.chosen) + ',"text1":"' + self.texts[1] + '"'
            + ',"scroll":' + String(self.scroll.pos) + ',"revision":' + String(self.revision) + "}"
        )
