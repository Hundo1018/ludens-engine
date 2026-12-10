"""What a game hands the host to draw in 2D each frame (#191): sprites, skinned meshes, tilemaps, sort layers, 2D
lights and the 2D camera. The host owns one `Scene2D` and keeps it across frames.

    # GameMode (game/mode.mojo)
    def sprite_atlases(self) raises -> List[SpriteAtlas]:   # once, when the renderer is built; index = Sprite.atlas
        return [self.hero_atlas.copy(), self.tiles_atlas.copy()]

    def scene2d(mut self, mut s: Scene2D) raises:           # every drawn frame, after the ticks
        if not s.has_maps():
            s.set_maps(self.level_maps())                    # handed to the renderer once, not every frame
        s.cam_x = self.cam.view_x(0.0)
        s.cam_y = self.cam.view_y(0.0)
        for e in self.enemies:
            s.sprites.append(Sprite(e.id, e.x, e.y, s.layers.index("world"), 0, e.frame))

The host clears `sprites` and `meshes` before each call (`begin_frame`), so a game appends what is visible this frame.
`layers`, `lights` and the camera stay as the game last set them. Maps go to the renderer only when `set_maps` (or
`maps_changed = True` after editing `maps` in place) says they changed, so a large map is not copied each frame.

The renderer's pass list must contain `SpritePass` (app/sprite_pass.mojo) for any of this to be drawn, e.g.
`AppOf[MyMode, Then[DefaultPasses, SpritePass]]` over a 3D scene or `AppOf[MyMode, SpritePass]` for a 2D game; other pass
lists ignore it. Interpolating between fixed ticks is the game's (game/game_loop.mojo `History2D`, `tick_alpha`)."""
from game.lights2d import Lights2D
from game.sprites import DrawLayers, Sprite, SpriteMeshes
from game.tilemap import TileMap


struct Scene2D(Movable):
    var sprites: List[Sprite]
    var meshes: SpriteMeshes
    var maps: List[TileMap]
    var maps_changed: Bool  # maps differ from what the renderer last took
    var layers: DrawLayers
    var lights: Lights2D
    var cam_x: Float64
    var cam_y: Float64
    var half_height: Float64  # world units from the camera centre to the top edge
    var ppu: Float64  # atlas pixels per world unit
    var snap: Bool  # camera and pivots on whole atlas pixels

    def __init__(out self):
        self.sprites = List[Sprite]()
        self.meshes = SpriteMeshes()
        self.maps = List[TileMap]()
        self.maps_changed = False
        self.layers = DrawLayers.standard()
        self.lights = Lights2D()
        self.cam_x = 0.0
        self.cam_y = 0.0
        self.half_height = 5.0
        self.ppu = 16.0
        self.snap = True

    def begin_frame(mut self):
        """Empty the per-frame lists (capacity kept); the host calls this before `GameMode.scene2d`."""
        self.sprites.clear()
        self.meshes.clear()

    def set_maps(mut self, var maps: List[TileMap]):
        self.maps = maps^
        self.maps_changed = True

    def has_maps(self) -> Bool:
        return len(self.maps) > 0
