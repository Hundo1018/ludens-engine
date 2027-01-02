"""A small game that uses every hook of `GameMode.look`, `GameMode.sound` and `GameMode.on_asset` (#321): the example of
docs/game-look.md and what scripts/look_check.py runs in a browser through the engine's own shell
(`LUDENS_SHELL_GAME=app/shell_look`). A hall at dusk: a sphere on a round trip between six pillars, lamps, a painted wall.

The scene name leaves things out, for the checks: `all` (the default), `none`, or `-sun,-lut` (all but those two); `+ktx2` takes
the wall from `wall.ktx2`, a compressed texture, instead of `wall.ltexture`. The
console says the same while it runs: `without sun`, `with sun`, and plays: `music tense`, `layer 1 0`, `horn`, `quiet`."""
from std.math import cos, sin
from app.assets import parse_ltexture
from app.audio_event import BUS_AMBIENCE, BUS_MUSIC, BUS_SFX, BUS_UI
from app.audio_space import ReverbZone
from app.lights import AreaLight, DirLight, PointLight, SpotLight, sky_environment
from app.photometry import IesProfile
from app.post_fx import graded_lut
from game.console import CommandSpec, ConsoleLine
from game.draw_item import DrawItem, MAT_PBR, MAT_SKY, MAT_UV
from game.env_map import EnvMap, parse_lenv
from game.intent import Intent
from game.ktx2 import Ktx2, parse_ktx2
from game.look import Atmosphere, ContactShadow, Look
from game.mode import GameMode
from game.particles_table import ParticlesBlend, ParticlesRow, particles_default_table, particles_row
from game.sound_out import SoundOut
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from ui.draw import DrawList

comptime ITEMS = "sun,atmosphere,environment,photo,box,cascades,contact,atlas,point,spot,dir,area,cookie,ies,lut,bloom,fog,user,texture,particles,samples"
comptime WALL = 2  # the texture layer of wall.ltexture
comptime CUBE = 0  # the meshes every renderer starts with: a cube and a ball, 1 across
comptime BALL = 1

comptime LAMP = """IESNA:LM-63-2002
[TEST] a narrow lamp
TILT=NONE
1 1000 1 5 1 1 2 0 0 0
1 1 50
0 10 20 40 90
0
1000 900 200 10 0
"""


def v3(x: Float64, y: Float64, z: Float64) -> Vec3:
    return Vec3(Real(x), Real(y), Real(z), Real(0.0))


def solid(mesh: Int, pos: Vec3, size: Vec3, colour: Vec3, roughness: Float32, metallic: Float32 = 0.0) -> DrawItem:
    return DrawItem(0, pos, 0.0, 0.0, 0.0, 1.0, size, colour, mesh, material=MAT_PBR, roughness=roughness, metallic=metallic)


def stripes() -> List[UInt8]:
    """A cookie: eight dark and eight clear stripes."""
    var out = List[UInt8](capacity=262144)
    for _ in range(256):
        for x in range(256):
            var c = UInt8(255 if (x // 16) % 2 == 0 else 0)
            for _ in range(3):
                out.append(c)
            out.append(255)
    return out^


def embers() raises -> ParticlesRow:
    var r = particles_row(particles_default_table(), "spark")
    r.rate = 120.0
    r.burst_count = 0
    r.blend = ParticlesBlend.add
    r.size_curve = [0.12, 0.1, 0.0]
    r.lifetime_min = 1.0
    r.lifetime_max = 2.0
    r.lod_near = 1000.0
    r.lod_far = 2000.0
    return r^


struct LookMode(GameMode):
    var ticks: Int
    var turn: Float64  # radians along the round trip
    var out_of: List[String]  # the items left out
    var since_look: Float64  # seconds stepped since the last drawn frame
    var wall: List[List[UInt8]]  # wall.ltexture's levels, until `look` has taken them
    var packed: Optional[Ktx2]  # wall.ktx2, likewise
    var use_packed: Bool  # `+ktx2`
    var sky: Optional[EnvMap]  # sky.lenv, a photo of the surroundings
    var sky_new: Bool  # it arrived after the last `look`
    var asks: List[ConsoleLine]  # console lines for `sound`
    var horn_heard: Bool
    var dropped: Int

    @staticmethod
    def create() raises -> Self:
        return Self()

    def __init__(out self):
        self.ticks = 0
        self.turn = 0.0
        self.out_of = List[String]()
        self.since_look = 0.0
        self.wall = List[List[UInt8]]()
        self.packed = None
        self.use_packed = False
        self.sky = None
        self.sky_new = False
        self.asks = List[ConsoleLine]()
        self.horn_heard = False
        self.dropped = 0

    def has(self, item: String) -> Bool:
        for o in self.out_of:
            if o == item or o == "none":
                return False
        return True

    def player(self) -> Vec3:
        return v3(3.0 * cos(self.turn), 0.5, 3.0 * sin(self.turn) - 2.0)

    def step(mut self, intent: Intent, frame_dt: Float64) raises:
        self.ticks += 1
        self.turn += frame_dt * 0.8
        self.since_look += frame_dt

    # ---- what the frame looks like ----------------------------------------------------------------------------------

    def look(mut self, mut out: Look) raises:
        if out.fresh:  # these last until they are changed
            if self.has("samples"):
                out.set_samples(4)
            if self.has("sun"):
                out.set_sun(DirLight(v3(0.5, 0.6, 0.45), v3(1.0, 0.72, 0.5), 1.1))
            if self.has("atmosphere"):
                out.set_atmosphere(Atmosphere(v3(0.3, 0.35, 0.6), v3(0.8, 0.5, 0.4), 0.02, 0.8))
            if self.has("environment"):
                out.set_environment(sky_environment(v3(0.1, 0.14, 0.3), v3(0.35, 0.2, 0.18), v3(0.06, 0.05, 0.05)))
            else:
                out.environment = None  # a restart keeps the photo
                out.env_map = None
            if self.has("lut"):
                out.set_lut(16, graded_lut(16, 0.4, 1.15, 1.2))
            if self.has("atlas"):
                out.set_shadow_atlas(1024)
            if self.has("contact"):
                out.set_contact_shadow(ContactShadow())
            if self.has("cookie"):
                out.set_cookie(0, stripes())
            if self.has("ies"):
                out.set_ies(0, IesProfile.parse(LAMP))
            if self.has("particles"):
                _ = out.particles.add(embers(), -2.5, 0.1, -1.0, 11)
        if self.sky and self.has("photo") and (out.fresh or self.sky_new):
            out.set_env_map(self.sky.value().copy())  # sky, ambient light and reflections in place of `environment`
        self.sky_new = False
        if self.use_packed:
            if self.packed:
                out.set_texture(WALL, self.packed.take())
        elif len(self.wall) > 0 and self.has("texture"):
            var levels = List[List[UInt8]]()
            swap(levels, self.wall)
            out.set_texture(WALL, levels^)
        out.post.bloom_threshold = 0.6
        out.post.bloom_intensity = 1.2 if self.has("bloom") else 0.0
        out.post.vol_density = 0.03 if self.has("fog") else 0.0
        out.post_user = None
        if self.has("user"):
            out.post_user = SIMD[DType.float32, 4](0.9, 1.0, 1.15, 0.8)
        if self.has("box"):
            out.shadow_box(self.player(), 14.0, 30.0)
        elif self.has("cascades"):
            out.shadow_cascades(3, 40.0)
        else:
            out.no_sun_shadow()
        if self.has("point"):  # more than the 16 that fit: the last ones are left out
            for i in range(20):
                var a = Float64(i) * 1.0472
                out.points.append(PointLight(v3(5.0 * cos(a), 1.5, 5.0 * sin(a) - 2.0), 4.0, v3(1.0, 0.5, 0.2), 0.7, shadow=i < 2))
        if self.has("ies"):
            out.points.insert(0, PointLight(v3(-1.5, 3.0, 1.5), 8.0, v3(0.6, 1.0, 0.6), 1.2, ies=0))
        if self.has("spot"):
            var cookie = 0 if self.has("cookie") else -1
            out.spots.append(SpotLight(v3(2.5, 4.0, 2.0), v3(0.0, -1.0, -0.3), 12.0, 0.4, 0.6, v3(0.4, 0.6, 1.0), 2.0, True, cookie=cookie))
        if self.has("dir"):
            out.dirs.append(DirLight(v3(-0.6, 0.5, 0.2), v3(0.2, 0.3, 0.6), 0.5))
        if self.has("area"):
            out.areas.append(AreaLight(v3(0.0, 3.0, -7.5), v3(1.5, 0, 0), v3(0, -0.5, 0), v3(1.0, 0.3, 0.6), 4.0))
        out.particles_dt = self.since_look  # nothing while the game stands still (a pause, photo mode)
        self.since_look = 0.0

    def scene(mut self) raises -> List[DrawItem]:
        """Meshes, not the primitive boxes: only what goes through the mesh pass casts and receives shadows."""
        var out = List[DrawItem]()
        out.append(DrawItem(1, v3(0, 3.6, 6.5), 0.0, 0.0, 0.0, 1.0, v3(150, 150, 150), v3(1, 1, 1), BALL, material=MAT_SKY, layer=0))
        out.append(solid(CUBE, v3(0, -0.25, -2), v3(18, 0.5, 14), v3(0.55, 0.5, 0.45), 0.8))
        out.append(DrawItem(0, v3(0, 2, -9), 0.0, 0.0, 0.0, 1.0, v3(18, 4.5, 0.5), v3(1, 1, 1), CUBE, material=MAT_UV, layer=WALL))
        for i in range(6):
            var a = Float64(i) * 1.0472
            out.append(solid(CUBE, v3(5.5 * cos(a), 1.5, 5.0 * sin(a) - 2.0), v3(0.6, 3.0, 0.6), v3(0.7, 0.68, 0.6), 0.7))
        out.append(solid(BALL, self.player(), v3(1, 1, 1), v3(0.9, 0.85, 0.8), 0.25, 0.6))
        out.append(solid(BALL, v3(0, 0.7, -2), v3(1.4, 1.4, 1.4), v3(1.0, 0.95, 0.8), 0.5))
        return out^

    def camera(self) -> CameraPose:
        var eye = v3(0, 3.6, 6.5)
        return CameraPose(eye, look_rotation(v3(0, 0.8, -2.5) - eye, v3(0, 1, 0)), 1.0, 1.78, 0.1, 200.0)

    def wants_asset(self, name: String) -> Bool:
        return name.endswith(".ltexture") or name.endswith(".ktx2") or name.endswith(".lenv")

    def on_asset(mut self, name: String, data: List[UInt8]) raises:
        if name == "wall.ltexture":
            self.wall = parse_ltexture(data)
        elif name == "wall.ktx2":
            self.packed = parse_ktx2(data)
        elif name == "sky.lenv":
            self.sky = parse_lenv(data)
            self.sky_new = True

    # ---- what it sounds like ----------------------------------------------------------------------------------------

    def sound(mut self, mut out: SoundOut) raises:
        for line in self.asks:
            if line.name == "music":
                if line.args[0] == "off":
                    out.stop_music()
                else:
                    out.play_music(line.args[0])
            elif line.name == "layer":
                out.set_layer(Int(line.args[0]), line.args[1] == "1")
            elif line.name == "horn":
                out.play_stream("horn", BUS_AMBIENCE, 0.8)
            elif line.name == "quiet":
                out.set_bus(BUS_MUSIC, -40.0)
            elif line.name == "duck":
                out.set_ducking(BUS_AMBIENCE, BUS_MUSIC, -30.0, 0.01, 1.0, 50.0)
            elif line.name == "cave":
                out.set_reverb_send(BUS_AMBIENCE, 1.0)
                out.set_reverb_zones([ReverbZone(-50, -50, -50, 50, 50, 50, 1.0, 0.95, 0.1, 0.9)])
            elif line.name == "echo":
                out.set_reverb(0.95, 0.1, 0.9)
        self.asks.clear()
        self.horn_heard = out.playing("horn")

    def cues(mut self) -> List[Int]:
        return List[Int]()

    def sounds(self, rate: Int) -> List[List[Float32]]:
        return List[List[Float32]]()

    # ---- the rest ----------------------------------------------------------------------------------------------------

    def console_commands(self) -> List[CommandSpec]:
        return [
            CommandSpec("without", "without <item>: leave out one thing of the look", 1, 1),
            CommandSpec("with", "with <item>: put it back", 1, 1),
            CommandSpec("music", "music <track | off>", 1, 1),
            CommandSpec("layer", "layer <n> <0 | 1>", 2, 2),
            CommandSpec("horn", "horn: play the stream", 0, 0),
            CommandSpec("quiet", "quiet: the music bus at -40 dB", 0, 0),
            CommandSpec("duck", "duck: music down while the horn plays", 0, 0),
            CommandSpec("cave", "cave: a reverb zone around everything", 0, 0),
            CommandSpec("echo", "echo: the reverb without a zone", 0, 0),
        ]

    def run_command(mut self, line: ConsoleLine) raises -> String:
        if line.name == "without":
            self.out_of.append(line.args[0])
        elif line.name == "with":
            var kept = List[String]()
            for o in self.out_of:
                if o != line.args[0]:
                    kept.append(o)
            self.out_of = kept^
        else:
            self.asks.append(line.copy())
        return "ok"

    def reset(mut self, seed: UInt64, scene: String) raises -> Bool:
        """The scene's name says what is left out (this module's header). `Look.fresh` is True again after it."""
        self.ticks = 0
        self.turn = Float64(seed) * 0.1
        self.out_of.clear()
        self.asks.clear()
        self.use_packed = False
        if scene == "" or scene == "all":
            return True
        if scene == "none":
            self.out_of.append("none")
            return True
        for part in scene.split(","):
            var name = String(part)
            if name == "+ktx2":
                self.use_packed = True
                continue
            var known = False
            for item in ITEMS.split(","):
                known = known or name == "-" + String(item)
            if not known:
                raise Error("look: a scene is all, none or -item,-item or +ktx2, of the items " + ITEMS)
            self.out_of.append(String(name[byte=1:]))
        return True

    def hud(self, width: Float32, height: Float32, frame_ms: Float32) raises -> DrawList:
        return DrawList()

    def hash(self) -> UInt64:
        return UInt64(self.ticks) * 0x9E3779B97F4A7C15 ^ UInt64(self.turn.to_bits())

    def state(self) -> String:
        return String('{"hash":"') + String(self.hash()) + '","ticks":' + String(self.ticks) + ',"horn":' + ("true" if self.horn_heard else "false") + "}"
