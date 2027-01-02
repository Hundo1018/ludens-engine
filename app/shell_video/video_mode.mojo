"""A game that shows videos (ludens-engine #142): the example of docs/video.md, and what scripts/video_scene.py measures.

Scenes: `film` (the default) plays the pack's `film` over the whole screen once, Space skips it, then the room; `room` has
two screens that play `news` and `film` in loops, with a column and a ball in front of them and a camera that swings; `dark` is the
same room with the screens off. `hash` covers the ticks and the ball: what the videos do is not part of the game."""
from std.math import sin
from app.lights import DirLight
from game.draw_item import DrawItem, MAT_COLOR
from game.intent import Intent
from game.look import Look
from game.mode import GameMode
from game.video_out import VideoOut
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from ui.draw import Color, DrawList, Rect

comptime CUBE = 0
comptime SPHERE = 1


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


struct VideoMode(GameMode):
    var ticks: Int
    var opening: Bool  # the film is on
    var dark: Bool
    var skip: Bool
    var said: String

    @staticmethod
    def create() raises -> Self:
        return Self()

    def __init__(out self):
        self.ticks = 0
        self.opening = True
        self.dark = False
        self.skip = False
        self.said = String()

    def begin_frame(mut self, intent: Intent, frame_dt: Float64) raises -> Bool:
        if intent.jump:  # Space, a tap on the jump button, a pad's A
            self.skip = True
        return True

    def fixed_tick(mut self, intent: Intent) raises:
        self.ticks += 1

    def video(mut self, mut out: VideoOut) raises:
        if self.dark:
            return
        if self.opening:
            if out.state("film") == .none:
                out.play("film")
            out.fill_screen("film")
            self.said = out.error("film")
            if self.skip or out.over("film"):
                out.stop("film")
                self.opening = False
            return
        if out.state("film") == .none:
            out.play("film", loop=True, gain=0.4)
        if out.state("news") == .none:
            out.play("news", loop=True, gain=0.4)
        out.show("film", v3(-2.1, 1.7, -2.9), v3(1.6, 0, 0), v3(0, 0.9, 0))
        out.show("news", v3(2.2, 1.6, -2.4), v3(1.3, 0, 0.75), v3(0, 1.2, 0))

    def _ball(self) -> Vec3:
        return v3(2.5 * sin(Float64(self.ticks) * 0.02), 0.5, 0.6)

    def look(mut self, mut out: Look) raises:
        if out.fresh:
            out.set_sun(DirLight(v3(0.3, 0.9, 0.5), v3(1, 1, 1), 1.0))

    def scene(mut self) raises -> List[DrawItem]:
        var out = List[DrawItem]()

        def box(at: Vec3, size: Vec3, color: Vec3, mesh: Int = CUBE) {mut out}:
            out.append(DrawItem(0, at, 0.0, 0.0, 0.0, 1.0, size, color, mesh, material=MAT_COLOR))

        box(v3(0, -0.1, 0), v3(9, 0.2, 7), v3(0.45, 0.42, 0.40))
        box(v3(0, 2, -3.2), v3(9, 4.2, 0.2), v3(0.55, 0.58, 0.62))
        box(v3(-2.1, 1.7, -3.0), v3(3.4, 2.0, 0.1), v3(0.08, 0.08, 0.09))
        box(v3(-0.9, 1.1, -1.6), v3(0.3, 2.2, 0.3), v3(0.75, 0.7, 0.6))
        box(self._ball(), v3(1, 1, 1), v3(0.85, 0.3, 0.2), SPHERE)
        return out^

    def camera(self) -> CameraPose:
        var eye = v3(1.2 * sin(Float64(self.ticks) * 0.013), 1.9, 5.2)
        return CameraPose(eye, look_rotation(v3(0, 1.4, -2.5) - eye, v3(0, 1, 0)), 0.9, 1.34, 0.1, 100.0)

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        if scene != "" and scene != "film" and scene != "room" and scene != "dark":
            raise Error("video: a scene is film, room or dark")
        self = Self()
        self.opening = scene == "" or scene == "film"
        self.dark = scene == "dark"
        return True

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        var dl = DrawList()
        if self.opening:
            dl.fill(Rect(width - 84, height - 34, 72, 22), Color(0, 0, 0, 0.6))
            dl.text(Rect(width - 76, height - 31, 64, 16), "Skip >", Color(1, 1, 1, 1), 14)
        return dl^

    def hash(self) -> UInt64:
        return (UInt64(self.ticks) * 0x9E3779B97F4A7C15 ^ UInt64(self._ball()[0].to_bits())) * 0x100000001B3

    def state(self) -> String:
        return String('{"ticks":') + String(self.ticks) + ',"opening":' + ("true" if self.opening else "false") + ',"said":"' + self.said + '"}'
