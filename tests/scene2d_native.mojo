# tier: integration
# The GameMode 2D hook (#191, game/scene2d.mojo) on native wgpu (lavapipe in CI), 480 x 270, read back. A small game
# object does what a GameMode does (sprite_atlases once, scene2d every frame) and the host steps of app/main.mojo run
# against it: add_atlases after the renderer is built, then begin_frame, scene2d, take_scene2d before each draw.
#   - the hook's frame is the same bytes as the same sprites set on SpritePass's fields directly
#   - sprites are per frame: a frame that appends none draws only the clear colour; the camera and layers persist
#   - maps go to the pass once (set_maps), not every frame, and stay drawn
#   - Then[DefaultPasses, SpritePass] forwards the hook: same sprite pixels over an empty 3D scene
#   - a pass list without SpritePass ignores it (DefaultPasses only: the clear frame)
from harness.runner import Suite
from wgpu import Instance
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu.capture import FrameCapture, padded_row_pitch
from wgpu.texture import Texture
from wgpu.device import Device
from game.camera_view import View
from game.scene2d import Scene2D
from game.sprite_atlas import AtlasFrame, SpriteAtlas
from game.sprites import DrawLayers, Sprite
from game.tilemap import Tile, TileLayer, TileMap, TileSet
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose
from geometry.quat import Quat
from hud import Hud
from ui.draw import DrawList
from app.render3d import DefaultPasses, SceneRendererOf
from app.render_pass import RenderPass, Then
from app.sprite_pass import SpritePass

comptime W: UInt32 = 480
comptime H: UInt32 = 270
comptime PPU = 16.0


def view() -> View:
    var aspect = Real(Float32(W) / Float32(H))
    return View(CameraPose(Vec3(0.0, 0.0, 10.0, 0.0), Quat(0.0, 0.0, 0.0, 1.0), 0.9, aspect, 0.1, 100.0), aspect)


def atlas() -> SpriteAtlas:
    """A 16 x 8 page: frame 0 solid red, frame 1 solid blue, 8 x 8 each, pivot at the centre."""
    var a = SpriteAtlas(16, 8)
    _ = a.add_frame("red", AtlasFrame(0, 0, 8, 8, 4, 4, 100))
    _ = a.add_frame("blue", AtlasFrame(8, 0, 8, 8, 4, 4, 100))
    for y in range(8):
        for x in range(16):
            var o = (y * 16 + x) * 4
            a.pixels[o] = 255 if x < 8 else 0
            a.pixels[o + 1] = 0
            a.pixels[o + 2] = 0 if x < 8 else 255
            a.pixels[o + 3] = 255
    return a^


struct Game2D:
    """The two GameMode methods of a 2D game, the rest left out: one red sprite at (x, 0), a blue tile row once."""

    var x: Float64
    var show: Bool
    var with_map: Bool

    def __init__(out self):
        self.x = 0.0
        self.show = True
        self.with_map = False

    def sprite_atlases(self) raises -> List[SpriteAtlas]:
        return [atlas()]

    def scene2d(mut self, mut s: Scene2D) raises:
        s.half_height = Float64(H) / (2.0 * PPU)
        s.ppu = PPU
        if self.with_map and not s.has_maps():
            var ts = TileSet(8, 8)
            _ = ts.add(Tile("blue"))
            ts.bind(0, atlas())
            var m = TileMap(ts^)
            var l = TileLayer("ground", 4, 1, s.layers.index("background"))
            l.origin_x = -1.0
            l.origin_y = -2.0
            for c in range(4):
                l.set(c, 0, 0)
            m.layers.append(l^)
            var maps = List[TileMap]()
            maps.append(m^)
            s.set_maps(maps^)
        if self.show:
            s.sprites.append(Sprite(1, self.x, 0.0, s.layers.index("world"), 0, 0))


def read_back(device: Device, mut cap: FrameCapture, target: Texture) raises -> List[UInt8]:
    var req = cap.capture(device, target.handle().raw)
    req.wait()
    var px = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(req.take()))
    var pitch = Int(padded_row_pitch(W))
    var out = List[UInt8]()
    for y in range(Int(H)):
        for x in range(Int(W) * 4):
            out.append(px.unsafe_offset(y * pitch + x)[])
    cap.unmap()
    return out^


def hooked[P: RenderPass](device: Device, mut cap: FrameCapture, target: Texture, hud: Hud, mut r: SceneRendererOf[P], mut g: Game2D, mut s: Scene2D) raises -> List[UInt8]:
    """What app/main.mojo does each frame."""
    r.begin(view())
    s.begin_frame()
    g.scene2d(s)
    r.passes.take_scene2d(s)
    r.draw(device, target.handle().raw, W, H, hud)
    return read_back(device, cap, target)


def px(a: List[UInt8], x: Int, y: Int) -> Int:
    var o = (y * Int(W) + x) * 4
    return (Int(a[o]) << 16) | (Int(a[o + 1]) << 8) | Int(a[o + 2])


def equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def main() raises:
    var s = Suite("scene2d_native")
    var device = Instance().request_adapter().request_device()
    var format = WGPUTextureFormat.RGBA8Unorm
    var target = device.create_texture(W, H, 1, format, WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.COPY_SRC, label="scene2d")
    var hud = Hud(device, format)
    hud.set(DrawList(), Float32(W), Float32(H))
    var cap = FrameCapture(device, W, H)

    # direct: the sprite set on the pass's fields, as tests/sprites_native.mojo does
    var direct = SceneRendererOf[SpritePass](device, format, view())
    _ = direct.passes.add_atlas(device, atlas())
    direct.passes.half_height = Float64(H) / (2.0 * PPU)
    direct.passes.ppu = PPU
    direct.passes.sprites.append(Sprite(1, 0.0, 0.0, direct.passes.layers.index("world"), 0, 0))
    direct.begin(view())
    direct.draw(device, target.handle().raw, W, H, hud)
    var want = read_back(device, cap, target)
    var clear = px(want, 10, 10)
    s.check(px(want, 240, 134) == 0xFF0000 and clear != 0xFF0000, "direct: a red 8 x 8 sprite at the centre")

    # through the hook
    var game = Game2D()
    var scene = Scene2D()
    var r = SceneRendererOf[SpritePass](device, format, view())
    r.passes.add_atlases(device, game.sprite_atlases())
    s.eqi(len(r.passes.atlases), 1, "add_atlases uploads the game's one atlas")
    var f1 = hooked(device, cap, target, hud, r, game, scene)
    s.check(equal(f1, want), "the hook's frame is the same bytes as the sprite set on the pass directly")
    var f1b = hooked(device, cap, target, hud, r, game, scene)
    s.check(equal(f1b, want) and len(scene.sprites) == 1 and len(r.passes.sprites) == 1, "second frame: same bytes; the lists were swapped, not grown (the scene holds last frame's 1 sprite until begin_frame, the pass 1)")
    game.x = 2.0
    var f2 = hooked(device, cap, target, hud, r, game, scene)
    s.check(px(f2, 240, 134) == clear and px(f2, 272, 134) == 0xFF0000, "the sprite moved 2 units = 32 px to the right")
    game.show = False
    var f3 = hooked(device, cap, target, hud, r, game, scene)
    s.check(px(f3, 272, 134) == clear and len(r.passes.sprites) == 0, "a frame that appends no sprite draws none (sprites are per frame)")
    scene.cam_x = 1.0
    game.show = True
    game.x = 1.0
    var f4 = hooked(device, cap, target, hud, r, game, scene)
    s.check(px(f4, 240, 134) == 0xFF0000, "the camera set on the scene stays: camera at x = 1 shows the sprite at x = 1 in the centre")
    scene.cam_x = 0.0
    game.x = 0.0
    game.with_map = True
    var f5 = hooked(device, cap, target, hud, r, game, scene)
    s.check(len(r.passes.maps) == 1 and not scene.maps_changed and px(f5, 224, 167) == 0x0000FF, "set_maps: the pass took the map once; its tile row is drawn blue")
    r.passes.maps[0].layers[0].set(0, 0, -1)  # a change made on the pass side shows the map is not copied again
    var f6 = hooked(device, cap, target, hud, r, game, scene)
    s.check(px(f6, 224, 167) == clear and px(f6, 232, 167) == 0x0000FF, "next frame: the map was not handed over again (the edit on the pass's copy stays)")

    # Then[DefaultPasses, SpritePass] over an empty 3D scene, and DefaultPasses alone
    var both = SceneRendererOf[Then[DefaultPasses, SpritePass]](device, format, view())
    both.passes.add_atlases(device, game.sprite_atlases())
    var g2 = Game2D()
    var sc2 = Scene2D()
    var fb = hooked(device, cap, target, hud, both, g2, sc2)
    s.check(px(fb, 240, 134) == 0xFF0000 and px(fb, 235, 134) != 0xFF0000 and px(fb, 236, 134) == 0xFF0000, "Then[DefaultPasses, SpritePass]: the sprite drawn at the same pixels")
    var only3d = SceneRendererOf[DefaultPasses](device, format, view())
    only3d.passes.add_atlases(device, game.sprite_atlases())
    var g3 = Game2D()
    var sc3 = Scene2D()
    var f3d = hooked(device, cap, target, hud, only3d, g3, sc3)
    s.check(px(f3d, 240, 134) != 0xFF0000 and len(sc3.sprites) == 1, "DefaultPasses alone ignores the hook: no sprite, the scene keeps its list")
    s.finish()
