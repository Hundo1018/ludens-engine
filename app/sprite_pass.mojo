"""2D sprites (#191) as a RenderPass: one instanced draw per run of sprites with the same atlas and blend mode, vertex
pulling from a storage buffer, each atlas page its own texture.

The pass owns the sprites, the sort layers and the atlases (game/sprites.mojo, game/sprite_atlas.mojo). The host or the
game fills them and sets the 2D camera; `prepare` orders and packs them (`SpriteBatch.build`) and uploads the records,
`record_color` draws them:

    comptime My2D = Then[DefaultPasses, SpritePass]          # or SceneRendererOf[SpritePass] for a 2D-only frame
    var r = SceneRendererOf[My2D](device, format, view)
    var hero = r.passes.second.add_atlas(device, parse_latlas(bytes))
    r.passes.second.sprites.append(Sprite(1, 0.0, 0.0, world, hero, 0))
    r.passes.second.cam_x = 4.0
    r.passes.second.maps.append(level^)                      # a TileMap whose tileset was bound to an atlas

Only the cells inside the view are written each frame. The 2D camera is its own: a centre (`cam_x`, `cam_y`) and `half_height` world units from the centre to the top edge
(the width follows the frame's aspect). The pass ignores the 3D view except for its aspect. Sprites draw over what the
passes before it drew: no depth test, no depth write, in the order `draw_order` gives. `nearest` (the default) samples
texels without filtering, for pixel art; with `snap` the camera and every pivot are rounded to whole atlas pixels. A
frame at `half_height = frame height / (2 * ppu)` shows one atlas texel per frame pixel.

2D lights (#218): `lights` (game/lights2d.mojo) shade the layers marked with `layers.set_lit`. Lit draws use their own
pipelines (`SPRITE_LIT_WGSL`, `MESH_LIT_WGSL`, binding 3 = the lights buffer); with `lights.enabled` False or on an
unlit layer the draw uses the unlit pipelines, whose shader did not change, so the frame is the same bytes as without
lights. Mesh parts on a lit layer are lit too. An atlas with a normal map page (`SpriteAtlas.normals`) is uploaded as a
second texture (binding 4) and its lit draws use the pipelines that shade by n . l (game/lights2d.mojo).

Buffer layout (vec4<f32> elements): [0] camera x, camera y, 1 / half width, 1 / half height; then `SPRITE_FLOATS / 4`
elements per sprite (the record layout in game/sprites.mojo); from element `MESH_BASE`, two per mesh vertex (x, y, u, v;
tint). `SPRITE_RECORDS` records and `MESH_VERTS` mesh vertices fit; a frame with more draws the first that many in draw
order and counts the rest (sprites, mesh triangles) in `dropped_render`.

Meshes (#218): `meshes` holds triangles for sprites with `mesh >= 0` (skinned skeleton parts); they draw at their
sprite's place in the draw order, a non-instanced draw per run of the same atlas, blend mode and lighting."""
from game.camera_view import View
from game.draw_item import DrawItem
from game.lights2d import LIGHTS2D_MAX, LIGHTS2D_VEC4S, Lights2D, SHADOW_BASE
from game.scene2d import Scene2D
from game.sprite_atlas import SpriteAtlas
from game.sprites import BLEND_ADD, DrawLayers, MESH_FLOATS, Sprite, SpriteBatch, SpriteDraw, SpriteMeshes, SPRITE_FLOATS, snap
from game.tilemap import TileMap, build_scene
from wgpu import (
    WGPUBufferUsage, WGPUShaderStage, WGPU_WHOLE_SIZE, WGPUBufferBindingType, WGPUTextureFormat, WGPUTextureUsage,
    WGPUTextureAspect, WGPUOrigin3D, WGPUBindGroupLayoutEntry, WGPUBufferBindingLayout, WGPUSamplerBindingLayout,
    WGPUTextureBindingLayout, WGPUStorageTextureBindingLayout, WGPUBindGroupEntry,
)
from wgpu import null_opaque
from app.gpu_bytes import texture_bytes
from wgpu.buffer import Buffer
from wgpu.device import Device
from wgpu.pipeline import RenderPipeline
from wgpu.bind_group import BindGroup, BindGroupLayout
from wgpu.render_pass import FrameRenderPass
from wgpu.sampler import Sampler
from wgpu.texture import Texture, TextureView
from app.mesh_data import MeshRegistry
from app.gpu_mesh import GpuMeshCache
from app.gpu_blend import pulled_pipeline, BLEND_ALPHA as GPU_BLEND_ALPHA, BLEND_ADD as GPU_BLEND_ADD, DEPTH_ALWAYS
from app.render_res import RenderResources, RenderCaps
from app.render_pass import RenderPass, DrawCounts
from app.textures import TextureArray

comptime SPRITE_RECORDS = 65536  # per frame: 65536 x 64 B = 4 MB
comptime MESH_VERTS = 131070  # mesh vertices per frame (a multiple of 3): 131070 x 32 B = 4 MB
comptime MESH_BASE = 1 + SPRITE_RECORDS * SPRITE_FLOATS // 4  # first vec4 of the mesh vertices in the buffer

comptime MESH_WGSL = """
@group(0) @binding(0) var<storage, read> data : array<vec4<f32>>;
@group(0) @binding(1) var tex : texture_2d<f32>;
@group(0) @binding(2) var samp : sampler;
struct SOut {
  @builtin(position) pos : vec4<f32>,
  @location(0) uv : vec2<f32>,
  @location(1) tint : vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vi : u32) -> SOut {
  let b = MESH_BASE + vi * 2u;
  let p = data[b];
  let cam = data[0];
  var out : SOut;
  out.pos = vec4<f32>((p.xy - cam.xy) * cam.zw, 0.5, 1.0);
  out.uv = p.zw;
  out.tint = data[b + 1u];
  return out;
}
@fragment
fn fs_main(in : SOut) -> @location(0) vec4<f32> {
  let t = textureSampleLevel(tex, samp, in.uv, 0.0) * in.tint;
  if ADDITIVE {
    return vec4<f32>(t.rgb * t.a, t.a);
  }
  return t;
}
"""

comptime SPRITE_WGSL = """
@group(0) @binding(0) var<storage, read> data : array<vec4<f32>>;
@group(0) @binding(1) var tex : texture_2d<f32>;
@group(0) @binding(2) var samp : sampler;
struct SOut {
  @builtin(position) pos : vec4<f32>,
  @location(0) uv : vec2<f32>,
  @location(1) tint : vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vi : u32, @builtin(instance_index) ii : u32) -> SOut {
  var order = array<u32, 6>(0u, 1u, 2u, 2u, 1u, 3u);
  let k = order[vi];
  let c = vec2<f32>(f32(k & 1u) * 2.0 - 1.0, f32(k >> 1u) * 2.0 - 1.0);
  let b = 1u + ii * 4u;
  let p = data[b];
  let uvr = data[b + 1u];
  let e = data[b + 3u];
  let l = vec2<f32>(e.x + c.x * p.z, e.y + c.y * p.w);
  let cs = cos(e.z);
  let sn = sin(e.z);
  let w = p.xy + vec2<f32>(cs * l.x - sn * l.y, sn * l.x + cs * l.y);
  let cam = data[0];
  var out : SOut;
  out.pos = vec4<f32>((w - cam.xy) * cam.zw, 0.5, 1.0);
  out.uv = vec2<f32>(mix(uvr.x, uvr.z, c.x * 0.5 + 0.5), mix(uvr.y, uvr.w, 0.5 - c.y * 0.5));
  out.tint = data[b + 2u];
  return out;
}
@fragment
fn fs_main(in : SOut) -> @location(0) vec4<f32> {
  let t = textureSampleLevel(tex, samp, in.uv, 0.0) * in.tint;
  if ADDITIVE {
    return vec4<f32>(t.rgb * t.a, t.a);
  }
  return t;
}
"""


comptime LIT_FS_WGSL = """
@group(0) @binding(3) var<storage, read> lights : array<vec4<f32>>;
@group(0) @binding(4) var ntex : texture_2d<f32>;
fn blocked(p : vec2<f32>, l : vec2<f32>, nocc : u32) -> bool {
  let d1 = l - p;
  for (var k = 0u; k < nocc; k = k + 1u) {
    let sg = lights[SEG_BASE + k];
    let d2 = sg.zw - sg.xy;
    let den = d1.x * d2.y - d1.y * d2.x;
    if den == 0.0 {
      continue;
    }
    let ap = sg.xy - p;
    let t = (ap.x * d2.y - ap.y * d2.x) / den;
    let u = (ap.x * d1.y - ap.y * d1.x) / den;
    if t > 0.0 && t < 1.0 && u >= 0.0 && u <= 1.0 {
      return true;
    }
  }
  return false;
}
fn light_at(wpos : vec2<f32>, n : vec3<f32>) -> vec3<f32> {
  let head = lights[0];
  var light = head.xyz;
  let count = u32(head.w);
  let nocc = u32(lights[SHADOW_BASE].x);
  for (var i = 0u; i < count; i = i + 1u) {
    let a = lights[1u + i * 3u];
    let col = lights[2u + i * 3u];
    let dir = lights[3u + i * 3u];
    let dv = wpos - a.xy;
    let d = sqrt(dv.x * dv.x + dv.y * dv.y);
    var f = clamp(1.0 - d * a.z, 0.0, 1.0);
    f = f * f;
    var cone = 1.0;
    if d > 0.0 {
      let t = clamp(((dir.x * dv.x + dir.y * dv.y) / d - col.w) / (dir.z - col.w), 0.0, 1.0);
      cone = t * t * (3.0 - 2.0 * t);
    }
    if f * cone > 0.0 && nocc > 0u && lights[SHADOW_BASE + 1u + i / 4u][i % 4u] > 0.5 && blocked(wpos, a.xy, nocc) {
      continue;
    }
    if NORMALS {
      let lv = vec3<f32>(-dv.x, -dv.y, dir.w);
      let ll = sqrt(dot(lv, lv));
      var nl = 0.0;
      if ll > 0.0 {
        nl = dot(n, lv) / ll;
      }
      light = light + col.rgb * (a.w * f * cone * max(nl, 0.0));
    } else {
      light = light + col.rgb * (a.w * f * cone);
    }
  }
  return light;
}
@fragment
fn fs_main(in : SOut) -> @location(0) vec4<f32> {
  var n = vec3<f32>(0.0, 0.0, 1.0);
  if NORMALS {
    let tn = textureSampleLevel(ntex, samp, in.uv, 0.0).xyz * 2.0 - vec3<f32>(1.0, 1.0, 1.0);
    let tx = tn.x * in.nrot.z;
    let ty = tn.y * in.nrot.w;
    n = normalize(vec3<f32>(in.nrot.x * tx - in.nrot.y * ty, in.nrot.y * tx + in.nrot.x * ty, tn.z));
  }
  let light = light_at(in.wpos, n);
  let t = textureSampleLevel(tex, samp, in.uv, 0.0) * in.tint;
  let lit = vec4<f32>(t.rgb * light, t.a);
  if ADDITIVE {
    return vec4<f32>(lit.rgb * lit.a, lit.a);
  }
  return lit;
}
"""

comptime LIT_OUT_WGSL = """
@group(0) @binding(0) var<storage, read> data : array<vec4<f32>>;
@group(0) @binding(1) var tex : texture_2d<f32>;
@group(0) @binding(2) var samp : sampler;
struct SOut {
  @builtin(position) pos : vec4<f32>,
  @location(0) uv : vec2<f32>,
  @location(1) tint : vec4<f32>,
  @location(2) wpos : vec2<f32>,
  @location(3) nrot : vec4<f32>,
};
"""

comptime SPRITE_LIT_WGSL = LIT_OUT_WGSL + """
@vertex
fn vs_main(@builtin(vertex_index) vi : u32, @builtin(instance_index) ii : u32) -> SOut {
  var order = array<u32, 6>(0u, 1u, 2u, 2u, 1u, 3u);
  let k = order[vi];
  let c = vec2<f32>(f32(k & 1u) * 2.0 - 1.0, f32(k >> 1u) * 2.0 - 1.0);
  let b = 1u + ii * 4u;
  let p = data[b];
  let uvr = data[b + 1u];
  let e = data[b + 3u];
  let l = vec2<f32>(e.x + c.x * p.z, e.y + c.y * p.w);
  let cs = cos(e.z);
  let sn = sin(e.z);
  let w = p.xy + vec2<f32>(cs * l.x - sn * l.y, sn * l.x + cs * l.y);
  let cam = data[0];
  var out : SOut;
  out.pos = vec4<f32>((w - cam.xy) * cam.zw, 0.5, 1.0);
  out.uv = vec2<f32>(mix(uvr.x, uvr.z, c.x * 0.5 + 0.5), mix(uvr.y, uvr.w, 0.5 - c.y * 0.5));
  out.tint = data[b + 2u];
  out.wpos = w;
  out.nrot = vec4<f32>(cs, sn, select(1.0, -1.0, uvr.z < uvr.x), select(1.0, -1.0, uvr.w < uvr.y));
  return out;
}
""" + LIT_FS_WGSL

comptime MESH_LIT_WGSL = LIT_OUT_WGSL + """
@vertex
fn vs_main(@builtin(vertex_index) vi : u32) -> SOut {
  let b = MESH_BASE + vi * 2u;
  let p = data[b];
  let cam = data[0];
  var out : SOut;
  out.pos = vec4<f32>((p.xy - cam.xy) * cam.zw, 0.5, 1.0);
  out.uv = p.zw;
  out.tint = data[b + 1u];
  out.wpos = p.xy;
  out.nrot = vec4<f32>(1.0, 0.0, 1.0, 1.0);
  return out;
}
""" + LIT_FS_WGSL


struct SpritePass(RenderPass):
    comptime SHADOW: Bool = False

    @staticmethod
    def sig() -> String:
        return "Sprites"

    var sprites: List[Sprite]
    var meshes: SpriteMeshes  # what a sprite with mesh >= 0 draws (game/skeleton2d.mojo push_skeleton fills it)
    var maps: List[TileMap]  # tile layers join the draw order (game/tilemap.mojo); bind each tile set to an atlas first
    var layers: DrawLayers
    var atlases: List[SpriteAtlas]
    var cam_x: Float64
    var cam_y: Float64
    var half_height: Float64  # world units from the camera centre to the top edge
    var ppu: Float64  # atlas pixels per world unit
    var snap: Bool
    var lights: Lights2D  # off until `lights.enabled`; reaches only the layers marked lit
    var batch: SpriteBatch
    var dropped_render: Int  # sprites this frame past SPRITE_RECORDS, not drawn
    var alpha_pipeline: RenderPipeline
    var add_pipeline: RenderPipeline
    var lit_pipelines: List[RenderPipeline]  # [mesh * 4 + normals * 2 + additive]
    var has_normals: List[Bool]  # per atlas: a normal map page was uploaded
    var atlas_bytes: Int  # the atlas pages and normal maps uploaded, RGBA8 (`texture_bytes`)
    var mesh_alpha_pipeline: RenderPipeline
    var mesh_add_pipeline: RenderPipeline
    var bgl: BindGroupLayout
    var buffer: Buffer
    var light_buffer: Buffer
    var light_staging: List[Float32]
    var nearest_sampler: Sampler
    var linear_sampler: Sampler
    var textures: List[Texture]
    var views: List[TextureView]
    var groups: List[BindGroup]
    var draws: List[SpriteDraw]  # what record_color draws this frame (batch.draws clipped to SPRITE_RECORDS)
    var staging: List[Float32]

    def __init__(out self, device: Device, color_format: UInt32, depth_format: UInt32, samples: UInt32 = 1) raises:
        var alpha_shader = device.create_shader_module_wgsl("const ADDITIVE : bool = false;\n" + String(SPRITE_WGSL), "sprites_alpha")
        var add_shader = device.create_shader_module_wgsl("const ADDITIVE : bool = true;\n" + String(SPRITE_WGSL), "sprites_add")
        var mesh_consts = "const MESH_BASE : u32 = " + String(MESH_BASE) + "u;\n"
        var mesh_alpha = device.create_shader_module_wgsl(mesh_consts + "const ADDITIVE : bool = false;\n" + String(MESH_WGSL), "sprite_mesh_alpha")
        var mesh_add = device.create_shader_module_wgsl(mesh_consts + "const ADDITIVE : bool = true;\n" + String(MESH_WGSL), "sprite_mesh_add")
        var entries: List[WGPUBindGroupLayoutEntry] = [
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(0), WGPUShaderStage.VERTEX.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), WGPUBufferBindingType.ReadOnlyStorage, UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(1), WGPUShaderStage.FRAGMENT.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(2), UInt32(2), UInt32(0)),  # float, 2D
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(2), WGPUShaderStage.FRAGMENT.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(2)),  # filtering
                WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(3), WGPUShaderStage.FRAGMENT.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), WGPUBufferBindingType.ReadOnlyStorage, UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(4), WGPUShaderStage.FRAGMENT.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(2), UInt32(2), UInt32(0)),  # normal map: float, 2D
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
        ]
        self.bgl = device.create_bind_group_layout(entries)
        var layout = device.create_pipeline_layout(self.bgl, "sprites_layout")
        self.alpha_pipeline = pulled_pipeline(
            device, alpha_shader, layout, color_format, depth_format, 4, GPU_BLEND_ALPHA, 0, False, DEPTH_ALWAYS, samples,
        )
        self.add_pipeline = pulled_pipeline(
            device, add_shader, layout, color_format, depth_format, 4, GPU_BLEND_ADD, 0, False, DEPTH_ALWAYS, samples,
        )
        self.lit_pipelines = List[RenderPipeline]()
        for i in range(8):
            var consts = mesh_consts + "const SHADOW_BASE : u32 = " + String(SHADOW_BASE) + "u;\nconst SEG_BASE : u32 = " + String(
                SHADOW_BASE + 1 + LIGHTS2D_MAX // 4
            ) + "u;\nconst ADDITIVE : bool = " + ("true" if i & 1 else "false") + ";\nconst NORMALS : bool = " + (
                "true" if i & 2 else "false"
            ) + ";\n"
            var src = consts + (String(MESH_LIT_WGSL) if i & 4 else String(SPRITE_LIT_WGSL))
            var sh = device.create_shader_module_wgsl(src, "sprites_lit_" + String(i))
            self.lit_pipelines.append(pulled_pipeline(
                device, sh, layout, color_format, depth_format, 4, GPU_BLEND_ADD if i & 1 else GPU_BLEND_ALPHA, 0, False, DEPTH_ALWAYS, samples,
            ))
        self.has_normals = List[Bool]()
        self.atlas_bytes = 0
        self.light_buffer = device.create_buffer(
            UInt64(LIGHTS2D_VEC4S * 16), WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="sprite_lights",
        )
        self.light_staging = List[Float32]()
        self.lights = Lights2D()
        self.mesh_alpha_pipeline = pulled_pipeline(
            device, mesh_alpha, layout, color_format, depth_format, 4, GPU_BLEND_ALPHA, 0, False, DEPTH_ALWAYS, samples,
        )
        self.mesh_add_pipeline = pulled_pipeline(
            device, mesh_add, layout, color_format, depth_format, 4, GPU_BLEND_ADD, 0, False, DEPTH_ALWAYS, samples,
        )
        self.buffer = device.create_buffer(
            UInt64((MESH_BASE + MESH_VERTS * MESH_FLOATS // 4) * 16), WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="sprites",
        )
        self.nearest_sampler = device.create_sampler(mag_filter=1, min_filter=1, mipmap_filter=1, label="sprites_nearest")
        self.linear_sampler = device.create_sampler(mag_filter=2, min_filter=2, mipmap_filter=1, label="sprites_linear")
        self.sprites = List[Sprite]()
        self.meshes = SpriteMeshes()
        self.maps = List[TileMap]()
        self.layers = DrawLayers.standard()
        self.atlases = List[SpriteAtlas]()
        self.cam_x = 0.0
        self.cam_y = 0.0
        self.half_height = 5.0
        self.ppu = 16.0
        self.snap = True
        self.batch = SpriteBatch()
        self.dropped_render = 0
        self.textures = List[Texture]()
        self.views = List[TextureView]()
        self.groups = List[BindGroup]()
        self.draws = List[SpriteDraw]()
        self.staging = List[Float32]()

    @staticmethod
    def create(
        device: Device, color_format: UInt32, depth_format: UInt32, ref textures: TextureArray,
        ref res: RenderResources, caps: RenderCaps,
    ) raises -> Self:
        return Self(device, color_format, depth_format, UInt32(caps.samples))

    def add_atlases(mut self, device: Device, atlases: List[SpriteAtlas]) raises:
        """A game's atlases (`GameMode.sprite_atlases`), uploaded in order with nearest sampling."""
        for a in atlases:
            _ = self.add_atlas(device, a.copy())

    def texture_bytes(self) raises -> Int:
        return self.atlas_bytes

    def take_scene2d(mut self, mut s: Scene2D) raises:
        """The frame's 2D scene (game/scene2d.mojo): the sprite and mesh lists are swapped with the pass's own, so no
        sprite is copied; layers, lights and camera are copied (small); maps only when `s.maps_changed`."""
        var sp = self.sprites^
        self.sprites = s.sprites^
        s.sprites = sp^
        var me = self.meshes^
        self.meshes = s.meshes^
        s.meshes = me^
        if s.maps_changed:
            self.maps = s.maps.copy()
            s.maps_changed = False
        self.layers = s.layers.copy()
        self.lights = s.lights.copy()
        self.cam_x = s.cam_x
        self.cam_y = s.cam_y
        self.half_height = s.half_height
        self.ppu = s.ppu
        self.snap = s.snap

    def add_atlas(mut self, device: Device, var atlas: SpriteAtlas, nearest: Bool = True) raises -> Int:
        """Uploads the atlas page as a texture and keeps the atlas; returns its index (what `Sprite.atlas` holds).
        `nearest` False samples with linear filtering (smooth art drawn at non-integer scales)."""
        if atlas.width <= 0 or atlas.height <= 0 or len(atlas.pixels) != atlas.width * atlas.height * 4:
            raise Error("SpritePass.add_atlas: the page is " + String(atlas.width) + " x " + String(atlas.height) + " with " + String(len(atlas.pixels)) + " bytes")
        var w = UInt32(atlas.width)
        var h = UInt32(atlas.height)
        var tex = device.create_texture(
            w, h, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.TEXTURE_BINDING | WGPUTextureUsage.COPY_DST,
            dimension=2, mip_level_count=1, label="sprite_atlas",
        )
        device.queue_write_texture(
            tex, UInt32(0), WGPUOrigin3D(UInt32(0), UInt32(0), UInt32(0)), WGPUTextureAspect.All,
            atlas.pixels.copy(), w * 4, h, w, h, UInt32(1),
        )
        var view = tex.create_view_default()
        var samp = self.nearest_sampler.handle().raw if nearest else self.linear_sampler.handle().raw
        var normals = atlas.has_normals()
        var nview_raw = view.handle().raw  # no normal map: binding 4 shows the colour page, which no pipeline samples
        if normals:
            var ntex = device.create_texture(
                w, h, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.TEXTURE_BINDING | WGPUTextureUsage.COPY_DST,
                dimension=2, mip_level_count=1, label="sprite_normals",
            )
            device.queue_write_texture(
                ntex, UInt32(0), WGPUOrigin3D(UInt32(0), UInt32(0), UInt32(0)), WGPUTextureAspect.All,
                atlas.normals.copy(), w * 4, h, w, h, UInt32(1),
            )
            var nview = ntex.create_view_default()
            nview_raw = nview.handle().raw
            self.textures.append(ntex^)
            self.views.append(nview^)
        var bg: List[WGPUBindGroupEntry] = [
            WGPUBindGroupEntry(null_opaque(), 0, self.buffer.handle().raw, 0, WGPU_WHOLE_SIZE, null_opaque(), null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 1, null_opaque(), 0, UInt64(0), null_opaque(), view.handle().raw),
            WGPUBindGroupEntry(null_opaque(), 2, null_opaque(), 0, UInt64(0), samp, null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 3, self.light_buffer.handle().raw, 0, WGPU_WHOLE_SIZE, null_opaque(), null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 4, null_opaque(), 0, UInt64(0), null_opaque(), nview_raw),
        ]
        self.groups.append(device.create_bind_group(self.bgl, bg, "sprite_group"))
        self.has_normals.append(normals)
        self.atlas_bytes += texture_bytes(atlas.width, atlas.height, 1, 1, WGPUTextureFormat.RGBA8Unorm) * (2 if normals else 1)
        self.textures.append(tex^)
        self.views.append(view^)
        self.atlases.append(atlas^)
        return len(self.atlases) - 1

    def prepare(
        mut self, device: Device, items: List[DrawItem], meshes: MeshRegistry, mut gpu: GpuMeshCache,
        palette: List[Float32], view: View, res: RenderResources,
    ) raises:
        var aspect = Float64(view.sy) / Float64(view.sx)  # width / height of the frame
        build_scene(
            self.batch, self.sprites, self.maps, self.layers, self.atlases, self.cam_x, self.cam_y, self.ppu, self.snap,
            self.half_height * aspect, self.half_height, self.meshes,
        )
        var n = min(self.batch.record_count(), SPRITE_RECORDS)
        var nv = min(self.batch.mesh_vertex_count(), MESH_VERTS)
        self.dropped_render = (self.batch.record_count() - n) + (self.batch.mesh_vertex_count() - nv) // 3
        self.draws.clear()
        for d in self.batch.draws:
            if d.mesh:
                if d.first < nv:
                    self.draws.append(SpriteDraw(d.atlas, d.blend, d.first, min(d.count, nv - d.first), d.lit and self.lights.enabled, True))
            elif d.first < n:
                self.draws.append(SpriteDraw(d.atlas, d.blend, d.first, min(d.count, n - d.first), d.lit and self.lights.enabled))
        var cx = snap(self.cam_x, self.ppu) if self.snap else self.cam_x
        var cy = snap(self.cam_y, self.ppu) if self.snap else self.cam_y
        self.staging.clear()
        self.staging.append(Float32(cx))
        self.staging.append(Float32(cy))
        self.staging.append(Float32(1.0 / (self.half_height * aspect)))
        self.staging.append(Float32(1.0 / self.half_height))
        for i in range(n * SPRITE_FLOATS):
            self.staging.append(self.batch.records[i])
        device.queue_write_data(self.buffer, UInt64(0), self.staging)
        if nv > 0:
            self.staging.clear()
            for i in range(nv * MESH_FLOATS):
                self.staging.append(self.batch.mesh_verts[i])
            device.queue_write_data(self.buffer, UInt64(MESH_BASE * 16), self.staging)
        if self.lights.enabled:
            self.lights.pack(self.light_staging)
            device.queue_write_data(self.light_buffer, UInt64(0), self.light_staging)

    def record_color(self, mut rpass: FrameRenderPass, meshes: MeshRegistry, gpu: GpuMeshCache):
        for d in self.draws:
            var add = d.blend == BLEND_ADD
            if d.lit:
                var li = (4 if d.mesh else 0) + (2 if self.has_normals[d.atlas] else 0) + (1 if add else 0)
                rpass.set_pipeline(self.lit_pipelines[li])
            elif d.mesh:
                rpass.set_pipeline(self.mesh_add_pipeline if add else self.mesh_alpha_pipeline)
            else:
                rpass.set_pipeline(self.add_pipeline if add else self.alpha_pipeline)
            rpass.set_bind_group(UInt32(0), self.groups[d.atlas])
            if d.mesh:
                rpass.draw(UInt32(d.count), UInt32(1), UInt32(d.first), UInt32(0))
            else:
                rpass.draw(UInt32(6), UInt32(d.count), UInt32(0), UInt32(d.first))

    def counts(self, meshes: MeshRegistry) -> DrawCounts:
        var tris = 0
        for d in self.draws:
            tris += d.count // 3 if d.mesh else 2 * d.count
        return DrawCounts(len(self.draws), tris)
