"""The heads-up display: a `ui.draw.DrawList` of filled rectangles (panels and `ui.font` text), drawn as 2D quads on top
of the 3D scene in the same render pass. Positions are in pixels, origin top-left. Rectangles are alpha blended in draw
order (#320): alpha 1 is solid, `Color(0, 0, 0, 0.4)` over the whole screen darkens the picture by 40 %.

Buffer (f32): 4 header floats (width, height, 0, 0), then 6 per vertex: x y r g b a. Vertices come from `ui.batch.build_batch`.

Text (#116): once `set_font` has been given an `.lfont` file, every `DrawList.text` run is drawn from its SDF atlas by a second
pass after the rectangles (alpha blended, so text is always on top of the panels): a storage buffer of glyph vertices
(8 header floats: width, height, atlas width, atlas height, spread, 0 0 0; then 9 per vertex: x y u v r g b a bias, the
bias moving the edge outwards for an outline, #198) and the atlas
as a storage buffer of packed bytes, bilinear-filtered in the fragment shader (`GLYPH_WGSL`). Without a font, text runs draw nothing.

Images (#210): once `set_images` has been given an `ImageAtlas` and its RGBA8 page, `DrawList.image` and `nine_slice`
draw from it (alpha blended, `IMAGE_WGSL`; nearest or linear sampling as the atlas says). The rectangles and the images are
then drawn as the batch's ranges in painter order, so a fill after an image covers it; text stays last. A HUD without
image commands draws exactly as before: one draw of all rectangles. A list with layers (`DrawList.layer`) is drawn layer by
layer, each one its ranges and then its text, so a menu covers the text under it. `app/ui_images.mojo` makes the atlas from a sprite atlas."""
from ui.batch import FLOATS_PER_VERTEX, RANGE_IMAGE, RANGE_SOLID, DrawRange, LayerStart, build_batch, build_batch_font
from ui.image import IMAGE_VERT_FLOATS, ImageAtlas
from ui.sdf_font import GLYPH_VERT_FLOATS, SdfFont
from ui.draw import DrawList
from game.mode import GameMode
from app.gpu_blend import pulled_pipeline, BLEND_ALPHA, DEPTH_ALWAYS
from wgpu import (
    WGPUBufferUsage, WGPUShaderStage, WGPU_WHOLE_SIZE, WGPUBufferBindingType,
    WGPUBindGroupLayoutEntry, WGPUBufferBindingLayout, WGPUSamplerBindingLayout,
    WGPUTextureBindingLayout, WGPUStorageTextureBindingLayout, WGPUBindGroupEntry,
)
from wgpu import null_opaque
from wgpu.buffer import Buffer
from wgpu.device import Device
from wgpu.pipeline import RenderPipeline
from wgpu.bind_group import BindGroup
from wgpu import WGPUTextureFormat, WGPUTextureUsage, WGPUTextureAspect, WGPUOrigin3D
from wgpu.render_pass import FrameRenderPass
from wgpu.sampler import Sampler
from wgpu.texture import Texture, TextureView

comptime MAX_VERTS = 65536
comptime MAX_GLYPH_VERTS = 49152  # 8192 glyphs
comptime GLYPH_HEADER = 8
comptime MAX_IMAGE_VERTS = 49152  # 8192 image quads

comptime IMAGE_WGSL = """
@group(0) @binding(0) var<storage, read> data : array<f32>;
@group(0) @binding(1) var page : texture_2d<f32>;
@group(0) @binding(2) var samp : sampler;

struct VOut { @builtin(position) pos : vec4<f32>, @location(0) uv : vec2<f32>, @location(1) color : vec4<f32> };

@vertex
fn vs_main(@builtin(vertex_index) vi : u32) -> VOut {
  let b = 4u + vi * 8u;
  var out : VOut;
  out.pos = vec4<f32>(data[b] / data[0] * 2.0 - 1.0, 1.0 - data[b + 1u] / data[1] * 2.0, 0.0, 1.0);
  out.uv = vec2<f32>(data[b + 2u], data[b + 3u]);
  out.color = vec4<f32>(data[b + 4u], data[b + 5u], data[b + 6u], data[b + 7u]);
  return out;
}

@fragment
fn fs_main(in : VOut) -> @location(0) vec4<f32> {
  return textureSampleLevel(page, samp, in.uv, 0.0) * in.color;
}
"""

comptime WGSL = """
@group(0) @binding(0) var<storage, read> data : array<f32>;

struct VOut { @builtin(position) pos : vec4<f32>, @location(0) color : vec4<f32> };

@vertex
fn vs_main(@builtin(vertex_index) vi : u32) -> VOut {
  let b = 4u + vi * 6u;
  var out : VOut;
  out.pos = vec4<f32>(data[b] / data[0] * 2.0 - 1.0, 1.0 - data[b + 1u] / data[1] * 2.0, 0.0, 1.0);
  out.color = vec4<f32>(data[b + 2u], data[b + 3u], data[b + 4u], data[b + 5u]);
  return out;
}

@fragment
fn fs_main(in : VOut) -> @location(0) vec4<f32> {
  return in.color;
}
"""

comptime GLYPH_WGSL = """
@group(0) @binding(0) var<storage, read> data : array<f32>;
@group(0) @binding(1) var<storage, read> atlas : array<u32>;

struct VOut { @builtin(position) pos : vec4<f32>, @location(0) uv : vec2<f32>, @location(1) color : vec4<f32>, @location(2) bias : f32 };

@vertex
fn vs_main(@builtin(vertex_index) vi : u32) -> VOut {
  let b = 8u + vi * 9u;
  var out : VOut;
  out.pos = vec4<f32>(data[b] / data[0] * 2.0 - 1.0, 1.0 - data[b + 1u] / data[1] * 2.0, 0.0, 1.0);
  out.uv = vec2<f32>(data[b + 2u], data[b + 3u]);
  out.color = vec4<f32>(data[b + 4u], data[b + 5u], data[b + 6u], data[b + 7u]);
  out.bias = data[b + 8u];
  return out;
}

fn texel(x : i32, y : i32) -> f32 {
  let aw = i32(data[2]);
  let ah = i32(data[3]);
  let i = u32(clamp(y, 0, ah - 1) * aw + clamp(x, 0, aw - 1));
  return f32((atlas[i >> 2u] >> ((i & 3u) * 8u)) & 255u);
}

@fragment
fn fs_main(in : VOut) -> @location(0) vec4<f32> {
  let fu = in.uv.x - 0.5;
  let fv = in.uv.y - 0.5;
  let ix = floor(fu);
  let iy = floor(fv);
  let tx = fu - ix;
  let ty = fv - iy;
  let x0 = i32(ix);
  let y0 = i32(iy);
  let s = (texel(x0, y0) * (1.0 - tx) + texel(x0 + 1, y0) * tx) * (1.0 - ty)
        + (texel(x0, y0 + 1) * (1.0 - tx) + texel(x0 + 1, y0 + 1) * tx) * ty;
  let dist = (s - 128.0) * data[4] / 128.0;
  let tpp = max(fwidth(in.uv.x), 0.0001);
  let cov = clamp(dist / tpp + 0.5 + in.bias, 0.0, 1.0);
  return vec4<f32>(in.color.rgb, in.color.a * cov);
}
"""


struct Hud(Movable):
    var pipeline: RenderPipeline
    var buffer: Buffer
    var group: BindGroup
    var staging: List[Float32]
    var verts: Int
    var key: Int64  # the game's hud_key for the vertices held (-2 = none yet)
    var width: Float32
    var height: Float32
    var dirty: Bool  # staging changed since the last upload
    var color_format: UInt32
    var font: Optional[SdfFont]
    var glyph_pipeline: Optional[RenderPipeline]
    var glyph_buffer: Optional[Buffer]
    var atlas_buffer: Optional[Buffer]
    var glyph_group: Optional[BindGroup]
    var glyph_staging: List[Float32]
    var glyph_verts: Int
    var images: ImageAtlas
    var image_pipeline: Optional[RenderPipeline]
    var image_buffer: Optional[Buffer]
    var image_texture: Optional[Texture]
    var image_view: Optional[TextureView]
    var image_sampler: Optional[Sampler]
    var image_group: Optional[BindGroup]
    var image_staging: List[Float32]
    var image_verts: Int
    var image_bytes: Int  # the image page `set_images` uploaded, RGBA8 (the memory report's GPU texture row)
    var layers: List[LayerStart]  # where each `DrawList.layer()` starts
    var ranges: List[DrawRange]  # painter order of the rectangles and images, when there are images

    def __init__(out self, device: Device, color_format: UInt32) raises:
        var shader = device.create_shader_module_wgsl(WGSL, "hud")
        var entries: List[WGPUBindGroupLayoutEntry] = [
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(0), WGPUShaderStage.VERTEX.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), WGPUBufferBindingType.ReadOnlyStorage, UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
        ]
        var bgl = device.create_bind_group_layout(entries)
        var layout = device.create_pipeline_layout(bgl, "hud_layout")
        # Drawn in the scene pass, which has a depth attachment: same depth format, always passes, writes nothing.
        # Alpha blended (#320): a fill with alpha 1 writes its colour unchanged, a translucent one dims what is behind it.
        self.pipeline = pulled_pipeline(
            device, shader, layout, color_format, UInt32(WGPUTextureFormat.Depth32Float), blend=BLEND_ALPHA,
            depth_write=False, depth_compare=DEPTH_ALWAYS,
        )
        var bytes = UInt64((4 + MAX_VERTS * FLOATS_PER_VERTEX) * 4)
        self.buffer = device.create_buffer(bytes, WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="hud")
        var bg_entries: List[WGPUBindGroupEntry] = [
            WGPUBindGroupEntry(null_opaque(), 0, self.buffer.handle().raw, 0, WGPU_WHOLE_SIZE, null_opaque(), null_opaque()),
        ]
        self.group = device.create_bind_group(bgl, bg_entries, "hud_group")
        self.staging = List[Float32]()
        self.verts = 0
        self.key = -2
        self.width = 0
        self.height = 0
        self.dirty = False
        self.color_format = color_format
        self.font = None
        self.glyph_pipeline = None
        self.glyph_buffer = None
        self.atlas_buffer = None
        self.glyph_group = None
        self.glyph_staging = List[Float32]()
        self.glyph_verts = 0
        self.images = ImageAtlas()
        self.image_pipeline = None
        self.image_buffer = None
        self.image_texture = None
        self.image_view = None
        self.image_sampler = None
        self.image_group = None
        self.image_staging = List[Float32]()
        self.image_verts = 0
        self.image_bytes = 0
        self.ranges = List[DrawRange]()
        self.layers = List[LayerStart]()

    def __init__(out self, *, deinit move: Self):
        self.pipeline = move.pipeline^
        self.buffer = move.buffer^
        self.group = move.group^
        self.staging = move.staging^
        self.verts = move.verts
        self.key = move.key
        self.width = move.width
        self.height = move.height
        self.dirty = move.dirty
        self.color_format = move.color_format
        self.font = move.font^
        self.glyph_pipeline = move.glyph_pipeline^
        self.glyph_buffer = move.glyph_buffer^
        self.atlas_buffer = move.atlas_buffer^
        self.glyph_group = move.glyph_group^
        self.glyph_staging = move.glyph_staging^
        self.glyph_verts = move.glyph_verts
        self.images = move.images^
        self.image_pipeline = move.image_pipeline^
        self.image_buffer = move.image_buffer^
        self.image_texture = move.image_texture^
        self.image_view = move.image_view^
        self.image_sampler = move.image_sampler^
        self.image_group = move.image_group^
        self.image_staging = move.image_staging^
        self.image_verts = move.image_verts
        self.image_bytes = move.image_bytes
        self.ranges = move.ranges^
        self.layers = move.layers^

    def set_images(mut self, device: Device, var atlas: ImageAtlas, pixels: List[UInt8]) raises:
        """The images `DrawList.image` / `nine_slice` refer to: the table and its RGBA8 page (page_w * page_h * 4 bytes),
        uploaded once. Image commands draw from the next `set`."""
        if atlas.page_w <= 0 or atlas.page_h <= 0 or len(pixels) != atlas.page_w * atlas.page_h * 4:
            raise Error("Hud.set_images: a " + String(atlas.page_w) + " x " + String(atlas.page_h) + " page with " + String(len(pixels)) + " bytes")
        var w = UInt32(atlas.page_w)
        var h = UInt32(atlas.page_h)
        self.image_bytes = atlas.page_w * atlas.page_h * 4
        var tex = device.create_texture(
            w, h, 1, WGPUTextureFormat.RGBA8Unorm, WGPUTextureUsage.TEXTURE_BINDING | WGPUTextureUsage.COPY_DST,
            dimension=2, mip_level_count=1, label="hud_images",
        )
        device.queue_write_texture(
            tex, UInt32(0), WGPUOrigin3D(UInt32(0), UInt32(0), UInt32(0)), WGPUTextureAspect.All, pixels.copy(), w * 4, h, w, h, UInt32(1),
        )
        var view = tex.create_view_default()
        var f = UInt32(2) if atlas.linear else UInt32(1)
        var samp = device.create_sampler(mag_filter=f, min_filter=f, mipmap_filter=1, label="hud_images")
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
        ]
        var bgl = device.create_bind_group_layout(entries)
        var layout = device.create_pipeline_layout(bgl, "hud_image_layout")
        var shader = device.create_shader_module_wgsl(IMAGE_WGSL, "hud_image")
        self.image_pipeline = pulled_pipeline(
            device, shader, layout, self.color_format, UInt32(WGPUTextureFormat.Depth32Float), blend=BLEND_ALPHA,
            depth_write=False, depth_compare=DEPTH_ALWAYS,
        )
        var bytes = UInt64((4 + MAX_IMAGE_VERTS * IMAGE_VERT_FLOATS) * 4)
        self.image_buffer = device.create_buffer(bytes, WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="hud_image_verts")
        var bg_entries: List[WGPUBindGroupEntry] = [
            WGPUBindGroupEntry(null_opaque(), 0, self.image_buffer.value().handle().raw, 0, WGPU_WHOLE_SIZE, null_opaque(), null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 1, null_opaque(), 0, UInt64(0), null_opaque(), view.handle().raw),
            WGPUBindGroupEntry(null_opaque(), 2, null_opaque(), 0, UInt64(0), samp.handle().raw, null_opaque()),
        ]
        self.image_group = device.create_bind_group(bgl, bg_entries, "hud_image_group")
        self.image_texture = tex^
        self.image_view = view^  # kept: the bind group refers to it
        self.image_sampler = samp^
        self.images = atlas^
        self.key = -2  # rebuild the next frame

    def set_font(mut self, device: Device, var bytes: List[UInt8]) raises:
        """Load an `.lfont` file (scripts/assets/convert_font.py): the atlas goes to the GPU once, text runs are drawn from it
        from the next `set`. Raises if the file does not parse."""
        var font = SdfFont(bytes^)
        var n = font.atlas_w * font.atlas_h
        var atlas = List[UInt8](length=(n + 3) // 4 * 4, fill=0)
        for i in range(n):
            atlas[i] = font.data[font.atlas_off + i]
        var entries: List[WGPUBindGroupLayoutEntry] = [
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(0), WGPUShaderStage.VERTEX.value | WGPUShaderStage.FRAGMENT.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), WGPUBufferBindingType.ReadOnlyStorage, UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
            WGPUBindGroupLayoutEntry(
                null_opaque(), UInt32(1), WGPUShaderStage.FRAGMENT.value, UInt32(0),
                WGPUBufferBindingLayout(null_opaque(), WGPUBufferBindingType.ReadOnlyStorage, UInt32(0), UInt64(0)),
                WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
                WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
                WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            ),
        ]
        var bgl = device.create_bind_group_layout(entries)
        var layout = device.create_pipeline_layout(bgl, "hud_glyph_layout")
        var shader = device.create_shader_module_wgsl(GLYPH_WGSL, "hud_glyph")
        self.glyph_pipeline = pulled_pipeline(
            device, shader, layout, self.color_format, UInt32(WGPUTextureFormat.Depth32Float), blend=BLEND_ALPHA,
            depth_write=False, depth_compare=DEPTH_ALWAYS,
        )
        var gbytes = UInt64((GLYPH_HEADER + MAX_GLYPH_VERTS * GLYPH_VERT_FLOATS) * 4)
        self.glyph_buffer = device.create_buffer(gbytes, WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="hud_glyphs")
        self.atlas_buffer = device.create_buffer(UInt64(len(atlas)), WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="hud_atlas")
        device.queue_write_data(self.atlas_buffer.value(), UInt64(0), atlas)
        var bg_entries: List[WGPUBindGroupEntry] = [
            WGPUBindGroupEntry(null_opaque(), 0, self.glyph_buffer.value().handle().raw, 0, WGPU_WHOLE_SIZE, null_opaque(), null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 1, self.atlas_buffer.value().handle().raw, 0, WGPU_WHOLE_SIZE, null_opaque(), null_opaque()),
        ]
        self.glyph_group = device.create_bind_group(bgl, bg_entries, "hud_glyph_group")
        self.font = font^
        self.key = -2  # rebuild the next frame: text runs now have glyphs

    def set(mut self, list: DrawList, width: Float32, height: Float32):
        """Take this frame's draw list; the vertices are uploaded by `upload`."""
        self.key = -1
        self.width = width
        self.height = height
        self.dirty = True
        var b = build_batch_font(list, self.font.value(), self.images) if self.font else build_batch(list, self.images)
        self.staging.clear()
        self.staging.append(width)
        self.staging.append(height)
        self.staging.append(0.0)
        self.staging.append(0.0)
        self.verts = min(b.vertex_count(), MAX_VERTS)
        for i in range(self.verts * FLOATS_PER_VERTEX):
            self.staging.append(b.verts[i])
        self.image_staging.clear()
        self.ranges.clear()
        self.image_verts = 0
        self.layers = b.layers.copy()
        if self.image_pipeline and b.image_vertex_count() > 0:
            self.image_verts = min(b.image_vertex_count(), MAX_IMAGE_VERTS)
            self.image_staging.append(width)
            self.image_staging.append(height)
            self.image_staging.append(0.0)
            self.image_staging.append(0.0)
            for i in range(self.image_verts * IMAGE_VERT_FLOATS):
                self.image_staging.append(b.image_verts[i])
            for r in b.ranges:  # clipped to what was uploaded
                var cap = self.image_verts if r.kind == RANGE_IMAGE else self.verts
                if r.first < cap or len(self.layers) > 0:  # with layers an empty range stays: the layers count ranges
                    self.ranges.append(DrawRange(r.kind, r.first, max(min(r.count, cap - r.first), 0)))
        elif len(self.layers) > 0:  # no image was drawn: the solid ranges alone, for the layers
            for r in b.ranges:
                var solid = r.kind == RANGE_SOLID
                self.ranges.append(DrawRange(RANGE_SOLID, r.first if solid else 0, max(min(r.count, self.verts - r.first), 0) if solid else 0))
        self.glyph_staging.clear()
        self.glyph_verts = 0
        if self.font:
            ref f = self.font.value()
            self.glyph_verts = min(len(b.glyph_verts) // GLYPH_VERT_FLOATS, MAX_GLYPH_VERTS)
            self.glyph_staging.append(width)
            self.glyph_staging.append(height)
            self.glyph_staging.append(Float32(f.atlas_w))
            self.glyph_staging.append(Float32(f.atlas_h))
            self.glyph_staging.append(f.m.spread)
            self.glyph_staging.append(0.0)
            self.glyph_staging.append(0.0)
            self.glyph_staging.append(0.0)
            for i in range(self.glyph_verts * GLYPH_VERT_FLOATS):
                self.glyph_staging.append(b.glyph_verts[i])

    def upload(self, device: Device) raises:
        """Write the vertices to the GPU buffer when they changed since the last `uploaded` (the buffer keeps them)."""
        if self.dirty and len(self.staging) > 0:
            device.queue_write_data(self.buffer, UInt64(0), self.staging)
        if self.dirty and self.image_buffer and len(self.image_staging) > 0:
            device.queue_write_data(self.image_buffer.value(), UInt64(0), self.image_staging)
        if self.dirty and self.glyph_buffer and len(self.glyph_staging) > 0:
            device.queue_write_data(self.glyph_buffer.value(), UInt64(0), self.glyph_staging)

    def draws(self) -> Int:
        """Draw calls `record` issues."""
        var shapes = len(self.ranges) if len(self.ranges) > 0 else (1 if self.verts > 0 else 0)
        var text = self.glyph_verts > 0 and Bool(self.glyph_pipeline)
        if len(self.layers) == 0:
            return shapes + (1 if text else 0)
        shapes = 0
        for r in self.ranges:
            shapes += 1 if r.count > 0 else 0
        for i in range(len(self.layers) + 1):
            var span = self._layer(i)
            shapes += 1 if text and span[3] > span[2] else 0
        return shapes

    def triangles(self) -> Int:
        return self.verts // 3 + self.image_verts // 3 + (self.glyph_verts // 3 if self.glyph_pipeline else 0)

    def uploaded(mut self):
        """The host calls this after the frame that uploaded the vertices was drawn."""
        self.dirty = False

    def _layer(self, i: Int) -> Tuple[Int, Int, Int, Int]:
        """Layer `i`'s first and end range, and its first and end glyph vertex (layer 0 is what comes before the first `layer()`)."""
        var n = len(self.layers)
        return (
            self.layers[i - 1].ranges if i > 0 else 0, self.layers[i].ranges if i < n else len(self.ranges),
            min(self.layers[i - 1].glyphs, self.glyph_verts) if i > 0 else 0, min(self.layers[i].glyphs, self.glyph_verts) if i < n else self.glyph_verts,
        )

    def _record_layers(self, rpass: FrameRenderPass):
        for i in range(len(self.layers) + 1):
            var span = self._layer(i)
            for j in range(span[0], span[1]):
                var r = self.ranges[j]
                if r.count <= 0:
                    continue
                if r.kind == RANGE_IMAGE:
                    rpass.set_pipeline(self.image_pipeline.value())
                    rpass.set_bind_group(UInt32(0), self.image_group.value())
                else:
                    rpass.set_pipeline(self.pipeline)
                    rpass.set_bind_group(UInt32(0), self.group)
                rpass.draw(UInt32(r.count), UInt32(1), UInt32(r.first), UInt32(0))
            if span[3] > span[2] and self.glyph_pipeline:
                rpass.set_pipeline(self.glyph_pipeline.value())
                rpass.set_bind_group(UInt32(0), self.glyph_group.value())
                rpass.draw(UInt32(span[3] - span[2]), UInt32(1), UInt32(span[2]), UInt32(0))

    def record(self, rpass: FrameRenderPass):
        if len(self.layers) > 0:
            self._record_layers(rpass)
            return
        if len(self.ranges) > 0:
            for r in self.ranges:
                if r.kind == RANGE_IMAGE:
                    rpass.set_pipeline(self.image_pipeline.value())
                    rpass.set_bind_group(UInt32(0), self.image_group.value())
                else:
                    rpass.set_pipeline(self.pipeline)
                    rpass.set_bind_group(UInt32(0), self.group)
                rpass.draw(UInt32(r.count), UInt32(1), UInt32(r.first), UInt32(0))
        elif self.verts > 0:
            rpass.set_pipeline(self.pipeline)
            rpass.set_bind_group(UInt32(0), self.group)
            rpass.draw(UInt32(self.verts), UInt32(1), UInt32(0), UInt32(0))
        if self.glyph_verts > 0 and self.glyph_pipeline:
            rpass.set_pipeline(self.glyph_pipeline.value())
            rpass.set_bind_group(UInt32(0), self.glyph_group.value())
            rpass.draw(UInt32(self.glyph_verts), UInt32(1), UInt32(0), UInt32(0))


def refresh_hud[M: GameMode](mut hud: Hud, m: M, width: Float32, height: Float32, frame_ms: Float32) raises:
    """Rebuild the HUD only when the game's `hud_key` or the size changed (a key < 0 always rebuilds). The HUD was the
    largest CPU segment of the default frame (about 0.18 ms of 0.32 ms, `pixi run frame-budget`) while drawing the
    same thing frame after frame."""
    var key = m.hud_key(width, height)
    if key >= 0 and key == hud.key and width == hud.width and height == hud.height:
        return
    hud.set(m.hud(width, height, frame_ms), width, height)
    hud.key = key
