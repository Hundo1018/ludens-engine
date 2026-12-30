"""The renderer's passes as a compile-time list (plan 2.4, issue #90).

A RenderPass is made once per device by `create`, then each frame `prepare` does everything that can fail (uploads,
grouping, capacity checks, buffer writes) before the render pass opens, and `record_color` only sets state and draws
into the frame's colour pass. `Then[P, Q]` is itself a RenderPass that runs P, then Q, so any list of passes is a nested
`Then`, chosen at compile time:

    comptime MyPasses = Then[PrimitivePass, Then[MeshPass, Then[SkinnedPass, MyOutlinePass]]]
    var r = SceneRendererOf[MyPasses](device, format, view)

The renderer (app/render3d.mojo) owns what the passes share and hands it to them: the draw items, the mesh registry and
its GPU copies (GpuMeshCache), the skinning palette, the view, the textures and RenderResources (camera, shadow map and
uniform, atmosphere, AO). The camera header is written by the renderer before `prepare`.

Why a binary composite and not `Pipeline[*Ps]`: the renderer must build its passes itself (`SceneRenderer(device,
format, view)`), and Mojo 1.2.0 has no safe way to build the elements of a `Tuple[*Ps]` one by one inside a
`comptime for`; `Then.create` builds both halves with ordinary calls.
"""
from wgpu.device import Device
from wgpu.render_pass import FrameRenderPass, RenderPassEncoder
from game.draw_item import DrawItem
from game.camera_view import View
from game.particles import ParticleSystem
from game.scene2d import Scene2D
from game.sprite_atlas import SpriteAtlas
from app.mesh_data import MeshRegistry
from app.gpu_mesh import GpuMeshCache
from app.render_res import RenderResources, RenderCaps
from app.textures import TextureArray


@fieldwise_init
struct DrawCounts(Copyable, ImplicitlyCopyable, Movable):
    """What a pass draws into the colour pass in a frame: draw calls, and triangles (index count / 3 times instances)."""
    var draws: Int
    var triangles: Int

    def __init__(out self):
        self.draws = 0
        self.triangles = 0

    def __add__(self, o: Self) -> Self:
        return Self(self.draws + o.draws, self.triangles + o.triangles)


trait RenderPass(Movable, Deinitable):
    comptime SHADOW: Bool
    """True if the pass records into the shadow map (record_shadow); the renderer opens the depth pass only then."""
    comptime SKIN_DRAW: Int = 0
    """The SkinBlend.ID the pass draws skinned items with (app/skin_blend.mojo); 0 if it draws none."""
    comptime SKIN_CAST: Int = 0
    """The SkinBlend.ID the pass casts skinned items' shadows and depth with; 0 if it casts none. In one list a
    caster's blend must be the drawing pass's (#90): otherwise a character casts another outline than it shows, e.g.
    the collapsed LBS twist under a motor-skinned body. `Then.create` refuses such a list at compile time."""
    comptime PARTICLES: Bool = False
    """True if the pass draws a particle system (swap_particles)."""

    @staticmethod
    def create(
        device: Device, color_format: UInt32, depth_format: UInt32, ref textures: TextureArray,
        ref res: RenderResources, caps: RenderCaps,
    ) raises -> Self:
        """Build the pass's pipelines and buffers for this device and these formats."""
        ...

    def prepare(
        mut self, device: Device, items: List[DrawItem], meshes: MeshRegistry, mut gpu: GpuMeshCache,
        palette: List[Float32], view: View, res: RenderResources,
    ) raises:
        """Everything that can fail this frame, before the colour pass opens."""
        ...

    def record_color(self, mut rpass: FrameRenderPass, meshes: MeshRegistry, gpu: GpuMeshCache):
        """Set state and draw into the frame's colour pass. Nothing here can fail."""
        pass

    def counts(self, meshes: MeshRegistry) -> DrawCounts:
        """The draw calls and triangles `record_color` issues for what `prepare` was given (counted from the same batches
        it draws, so a skipped draw is not counted). The default, a pass that does not report, is zero."""
        return DrawCounts()

    def record_shadow(self, mut rpass: RenderPassEncoder, meshes: MeshRegistry, gpu: GpuMeshCache):
        """Draw into the shadow map's depth pass, opened before the colour pass while the renderer's shadow is on."""
        pass

    def record_local_shadow(self, mut rpass: RenderPassEncoder, tile: Int, meshes: MeshRegistry, gpu: GpuMeshCache):
        """Draw into tile `tile` of the shadow atlas (the spot and point lights' shadows; the viewport is set)."""
        pass

    def record_view_depth(self, mut rpass: RenderPassEncoder, meshes: MeshRegistry, gpu: GpuMeshCache):
        """Draw the meshes from the camera into the scene depth prepass (contact shadows, app/contact_shadows.mojo): a depth
        pass the size of the scene, opened only while the renderer's contact shadows are on."""
        pass

    def add_atlases(mut self, device: Device, atlases: List[SpriteAtlas]) raises:
        """Upload a game's 2D atlases (`GameMode.sprite_atlases`), once per renderer. Only the sprite pass keeps them."""
        pass

    def texture_bytes(self) raises -> Int:
        """Bytes of the textures the pass itself uploaded (a sprite atlas page: width x height x 4, and as much again for
        its normal map), for the memory report's GPU texture row (app/memory_report.mojo). The default, a pass that
        holds none, is 0."""
        return 0

    def take_scene2d(mut self, mut s: Scene2D) raises:
        """Take the frame's 2D scene (`GameMode.scene2d`) before `prepare`. Only the sprite pass reads it; it swaps the
        per-frame lists with its own, so `s` gets last frame's lists back (the host clears them)."""
        pass

    def swap_particles(mut self, mut system: ParticleSystem):
        """Exchange the pass's particle system with the game's (`Look.particles`, game/look.mojo). The host calls it before the
        draw and again after it, so nothing is copied and the game's system is back in its place. Only the particle pass
        has one; with two in a pass list, the first draws the game's."""
        pass

    @staticmethod
    def sig() -> String:
        """A short name of the pass (and of what configures it), for listing a pipeline's structure."""
        return "pass"


struct Then[P: RenderPass, Q: RenderPass](RenderPass):
    """P, then Q: prepared and recorded in that order."""

    comptime SHADOW: Bool = Self.P.SHADOW or Self.Q.SHADOW
    comptime PARTICLES: Bool = Self.P.PARTICLES or Self.Q.PARTICLES
    comptime SKIN_DRAW: Int = Self.P.SKIN_DRAW if Self.P.SKIN_DRAW != 0 else Self.Q.SKIN_DRAW
    comptime SKIN_CAST: Int = Self.P.SKIN_CAST if Self.P.SKIN_CAST != 0 else Self.Q.SKIN_CAST

    var first: Self.P
    var second: Self.Q

    def __init__(out self, var first: Self.P, var second: Self.Q):
        self.first = first^
        self.second = second^

    @staticmethod
    def create(
        device: Device, color_format: UInt32, depth_format: UInt32, ref textures: TextureArray,
        ref res: RenderResources, caps: RenderCaps,
    ) raises -> Self:
        comptime assert (
            Self.P.SKIN_DRAW == 0 or Self.Q.SKIN_DRAW == 0 or Self.P.SKIN_DRAW == Self.Q.SKIN_DRAW
        ), "two skinned passes with different blends in one pass list"
        comptime assert (
            Self.P.SKIN_CAST == 0 or Self.Q.SKIN_CAST == 0 or Self.P.SKIN_CAST == Self.Q.SKIN_CAST
        ), "two shadow casters with different skin blends in one pass list"
        comptime assert (
            Self.SKIN_CAST == 0 or Self.SKIN_DRAW == 0 or Self.SKIN_CAST == Self.SKIN_DRAW
        ), "the shadow pass casts skinned items with another blend than the skinned pass draws them: use MotorShadowPass with MotorSkinnedPass (#90)"
        var p = Self.P.create(device, color_format, depth_format, textures, res, caps)
        var q = Self.Q.create(device, color_format, depth_format, textures, res, caps)
        return Self(p^, q^)

    def prepare(
        mut self, device: Device, items: List[DrawItem], meshes: MeshRegistry, mut gpu: GpuMeshCache,
        palette: List[Float32], view: View, res: RenderResources,
    ) raises:
        self.first.prepare(device, items, meshes, gpu, palette, view, res)
        self.second.prepare(device, items, meshes, gpu, palette, view, res)

    def record_color(self, mut rpass: FrameRenderPass, meshes: MeshRegistry, gpu: GpuMeshCache):
        self.first.record_color(rpass, meshes, gpu)
        self.second.record_color(rpass, meshes, gpu)

    def counts(self, meshes: MeshRegistry) -> DrawCounts:
        return self.first.counts(meshes) + self.second.counts(meshes)

    @staticmethod
    def sig() -> String:
        return Self.P.sig() + " + " + Self.Q.sig()

    def add_atlases(mut self, device: Device, atlases: List[SpriteAtlas]) raises:
        self.first.add_atlases(device, atlases)
        self.second.add_atlases(device, atlases)

    def texture_bytes(self) raises -> Int:
        return self.first.texture_bytes() + self.second.texture_bytes()

    def take_scene2d(mut self, mut s: Scene2D) raises:
        self.first.take_scene2d(s)
        self.second.take_scene2d(s)

    def swap_particles(mut self, mut system: ParticleSystem):
        comptime if Self.P.PARTICLES:
            self.first.swap_particles(system)
        else:
            self.second.swap_particles(system)

    def record_shadow(self, mut rpass: RenderPassEncoder, meshes: MeshRegistry, gpu: GpuMeshCache):
        self.first.record_shadow(rpass, meshes, gpu)
        self.second.record_shadow(rpass, meshes, gpu)

    def record_local_shadow(self, mut rpass: RenderPassEncoder, tile: Int, meshes: MeshRegistry, gpu: GpuMeshCache):
        self.first.record_local_shadow(rpass, tile, meshes, gpu)
        self.second.record_local_shadow(rpass, tile, meshes, gpu)

    def record_view_depth(self, mut rpass: RenderPassEncoder, meshes: MeshRegistry, gpu: GpuMeshCache):
        self.first.record_view_depth(rpass, meshes, gpu)
        self.second.record_view_depth(rpass, meshes, gpu)


trait AuxTarget(Movable, Deinitable):
    """A second picture of the frame's items for the post stages to read (app/post.mojo `aux`), drawn by a pass list
    of its own into an RGBA8 target the size of the frame, with its own depth buffer."""

    comptime ON: Bool

    @staticmethod
    def create(
        device: Device, color_format: UInt32, depth_format: UInt32, ref textures: TextureArray,
        ref res: RenderResources, caps: RenderCaps,
    ) raises -> Self:
        ...

    def prepare(
        mut self, device: Device, items: List[DrawItem], meshes: MeshRegistry, mut gpu: GpuMeshCache,
        palette: List[Float32], view: View, res: RenderResources,
    ) raises:
        ...

    def record(self, mut rpass: FrameRenderPass, meshes: MeshRegistry, gpu: GpuMeshCache):
        ...

    @staticmethod
    def sig() -> String:
        return ""


struct NoAux(AuxTarget):
    comptime ON: Bool = False

    def __init__(out self):
        pass

    @staticmethod
    def create(
        device: Device, color_format: UInt32, depth_format: UInt32, ref textures: TextureArray,
        ref res: RenderResources, caps: RenderCaps,
    ) raises -> Self:
        return Self()

    def prepare(
        mut self, device: Device, items: List[DrawItem], meshes: MeshRegistry, mut gpu: GpuMeshCache,
        palette: List[Float32], view: View, res: RenderResources,
    ) raises:
        pass

    def record(self, mut rpass: FrameRenderPass, meshes: MeshRegistry, gpu: GpuMeshCache):
        pass


struct Aux[G: RenderPass](AuxTarget):
    """The pass list G drawn into the aux target. What it holds is G's choice; the convention the post prelude's
    `gnormal` and `gedge` read is rgb = 0.5 + 0.5 world normal, a = 1 on a surface (the target is cleared to a = 0):
    `Aux[NormalPasses]` (app/gbuffer.mojo)."""

    comptime ON: Bool = True
    var passes: Self.G

    def __init__(out self, var passes: Self.G):
        self.passes = passes^

    @staticmethod
    def create(
        device: Device, color_format: UInt32, depth_format: UInt32, ref textures: TextureArray,
        ref res: RenderResources, caps: RenderCaps,
    ) raises -> Self:
        return Self(Self.G.create(device, color_format, depth_format, textures, res, caps))

    def prepare(
        mut self, device: Device, items: List[DrawItem], meshes: MeshRegistry, mut gpu: GpuMeshCache,
        palette: List[Float32], view: View, res: RenderResources,
    ) raises:
        self.passes.prepare(device, items, meshes, gpu, palette, view, res)

    def record(self, mut rpass: FrameRenderPass, meshes: MeshRegistry, gpu: GpuMeshCache):
        self.passes.record_color(rpass, meshes, gpu)

    @staticmethod
    def sig() -> String:
        return "Aux[" + Self.G.sig() + "]"
