"""Draws the videos that play (ludens-engine #142): over the whole screen, and on rectangles in the world.

`VideoTextures` holds one video's decoded picture as three one-channel textures (I420: brightness, and two colour planes at half
the size) and uploads a new one; the fragment shader turns them into RGB, so no picture is converted on the CPU. The host keeps one
per video and every renderer binds the same. `VideoPass` belongs to a renderer: its pipelines and the numbers of this frame's
screens. `SceneRendererOf` makes it on the first frame that shows a video, so a game without one pays nothing.

A screen in the world is drawn with the scene, its depth tested and written, and is as bright as the picture says: no light falls
on it, and the post stages treat it like everything else in the scene. A full-screen video is drawn after the post stages and
before the HUD, so its colours are those of the file.

Buffer (vec4<f32>): [0..3] camera (gpu_mesh.cam_floats); screen i is four elements at 4 + 4 i: [centre, full] [right, shape of
the picture] [up, shape of the screen] [BT.709, full range, 0, 0]. A shape is width / height."""
from std.memory import ArcPointer
from app.bind_entries import buffer_bind, sampler_bind, sampler_entry, storage_entry, view_bind
from app.gpu_blend import BlendMode, CullMode, DepthTest, pulled_pipeline
from app.gpu_mesh import cam_floats
from app.render_pass import DrawCounts
from app.video_player import Picture
from game.camera_view import View
from game.video_out import VideoScreen
from geometry.vec import Vec3, length
from wgpu import (
    WGPUBindGroupEntry, WGPUBindGroupLayoutEntry, WGPUBufferBindingLayout, WGPUBufferUsage, WGPUOrigin3D, WGPUSamplerBindingLayout,
    WGPUShaderStage, WGPUStorageTextureBindingLayout, WGPUTextureAspect, WGPUTextureBindingLayout, WGPUTextureFormat, WGPUTextureUsage,
)
from wgpu.bind_group import BindGroup, BindGroupLayout
from wgpu.buffer import Buffer
from wgpu.device import Device
from wgpu.pipeline import RenderPipeline
from wgpu.render_pass import FrameRenderPass
from wgpu.texture import Texture, TextureView

comptime MAX_SCREENS = 64  # in one frame; the rest are not drawn
comptime SCREEN_FLOATS = 16

comptime VIDEO_WGSL = """
@group(0) @binding(0) var<storage, read> data : array<vec4<f32>>;
@group(1) @binding(0) var y_tex : texture_2d<f32>;
@group(1) @binding(1) var u_tex : texture_2d<f32>;
@group(1) @binding(2) var v_tex : texture_2d<f32>;
@group(1) @binding(3) var samp : sampler;
struct VOut {
  @builtin(position) pos : vec4<f32>,
  @location(0) uv : vec2<f32>,
  @location(1) @interpolate(flat) at : u32,
};
@vertex
fn vs_main(@builtin(vertex_index) vi : u32, @builtin(instance_index) ii : u32) -> VOut {
  var order = array<u32, 6>(0u, 1u, 2u, 2u, 1u, 3u);
  let k = order[vi];
  let c = vec2<f32>(f32(k & 1u), f32(k >> 1u)) * 2.0 - 1.0;
  let b = 4u + ii * 4u;
  // the picture as large as fits: beyond its edges uv leaves 0 .. 1 and the fragment is black
  let picture = data[b + 1u].w;
  let screen = data[b + 2u].w;
  let scale = vec2<f32>(max(screen / picture, 1.0), max(picture / screen, 1.0));
  var out : VOut;
  out.uv = vec2<f32>(c.x * scale.x, -c.y * scale.y) * 0.5 + 0.5;
  out.at = b;
  if data[b].w > 0.5 {
    out.pos = vec4<f32>(c, 0.0, 1.0);
    return out;
  }
  let d = data[b].xyz + data[b + 1u].xyz * c.x + data[b + 2u].xyz * c.y - data[0].xyz;
  let v = vec3<f32>(dot(d, data[1].xyz), dot(d, data[2].xyz), dot(d, data[3].xyz));
  let near = data[2].w;
  let far = data[3].w;
  if data[0].w < 0.0 {
    out.pos = vec4<f32>(-v.x * data[0].w, v.y * data[1].w, (v.z - near) / (far - near), 1.0);
  } else {
    out.pos = vec4<f32>(v.x * data[0].w, v.y * data[1].w, far * (v.z - near) / (far - near), v.z);
  }
  return out;
}
@fragment
fn fs_main(in : VOut) -> @location(0) vec4<f32> {
  let size = vec2<f32>(textureDimensions(y_tex));
  let chroma = vec2<f32>(textureDimensions(u_tex));
  // a colour sample sits level with the left one of its two bright ones, and half way between its two rows
  let c_uv = (in.uv * size * 0.5 + vec2<f32>(0.25, 0.0)) / chroma;
  let y = textureSampleLevel(y_tex, samp, in.uv, 0.0).r;
  let cb = textureSampleLevel(u_tex, samp, c_uv, 0.0).r - 128.0 / 255.0;
  let cr = textureSampleLevel(v_tex, samp, c_uv, 0.0).r - 128.0 / 255.0;
  let how = data[in.at + 3u];
  let wide = how.y > 0.5;
  let l = select((y - 16.0 / 255.0) * (255.0 / 219.0), y, wide);
  let s = select(255.0 / 224.0, 1.0, wide);
  let k = select(vec2<f32>(0.299, 0.114), vec2<f32>(0.2126, 0.0722), how.x > 0.5);  // the shares of red and blue
  let r = l + 2.0 * (1.0 - k.x) * cr * s;
  let b = l + 2.0 * (1.0 - k.y) * cb * s;
  let g = (l - k.x * r - k.y * b) / (1.0 - k.x - k.y);
  let inside = all(in.uv >= vec2<f32>(0.0)) && all(in.uv <= vec2<f32>(1.0));
  return vec4<f32>(select(vec3<f32>(0.0), clamp(vec3<f32>(r, g, b), vec3<f32>(0.0), vec3<f32>(1.0)), inside), 1.0);
}
"""


def _plane_entry(binding: UInt32) -> WGPUBindGroupLayoutEntry:
    return WGPUBindGroupLayoutEntry(
        None, binding, WGPUShaderStage.FRAGMENT.value, UInt32(0),
        WGPUBufferBindingLayout(None, UInt32(0), UInt32(0), UInt64(0)),
        WGPUSamplerBindingLayout(None, UInt32(0)),
        WGPUTextureBindingLayout(None, UInt32(2), UInt32(2), UInt32(0)),  # float, 2D
        WGPUStorageTextureBindingLayout(None, UInt32(0), UInt32(0), UInt32(0)),
    )


def planes_layout(device: Device) raises -> BindGroupLayout:
    var entries: List[WGPUBindGroupLayoutEntry] = [
        _plane_entry(0), _plane_entry(1), _plane_entry(2), sampler_entry(3, WGPUShaderStage.FRAGMENT.value),
    ]
    return device.create_bind_group_layout(entries)


struct VideoTextures(Movable):
    """One video's picture on the GPU."""

    var name: String
    var serial: Int  # the `Playback` it belongs to
    var width: Int
    var height: Int
    var number: Int  # of the picture it holds (`Picture.number`)
    var bt709: Bool
    var full_range: Bool
    var planes: List[Texture]
    var views: List[TextureView]
    var group: Optional[BindGroup]
    var staging: List[UInt8]

    def __init__(out self, name: String, serial: Int):
        self.name = name
        self.serial = serial
        self.width = 0
        self.height = 0
        self.number = 0
        self.bt709 = True
        self.full_range = False
        self.planes = List[Texture]()
        self.views = List[TextureView]()
        self.group = None
        self.staging = List[UInt8]()

    def gpu_bytes(self) -> Int:
        return self.width * self.height + 2 * ((self.width + 1) // 2) * ((self.height + 1) // 2)

    def set(mut self, device: Device, picture: Picture, bt709: Bool, full_range: Bool) raises:
        """Upload `picture`, unless it is here already."""
        if picture.number == self.number or picture.number == 0:
            return
        self.bt709 = bt709
        self.full_range = full_range
        var w = picture.width
        var h = picture.height
        var cw = (w + 1) // 2
        var ch = (h + 1) // 2
        if w != self.width or h != self.height:
            self.planes.clear()
            self.views.clear()
            for i in range(3):
                var t = device.create_texture(
                    UInt32(w if i == 0 else cw), UInt32(h if i == 0 else ch), 1, WGPUTextureFormat.R8Unorm,
                    WGPUTextureUsage.TEXTURE_BINDING | WGPUTextureUsage.COPY_DST, label="video_plane",
                )
                self.views.append(t.create_view_default())
                self.planes.append(t^)
            var samp = device.create_sampler(mag_filter=2, min_filter=2, mipmap_filter=1, label="video")
            var bg: List[WGPUBindGroupEntry] = [
                view_bind(0, self.views[0]), view_bind(1, self.views[1]), view_bind(2, self.views[2]), sampler_bind(3, samp),
            ]
            self.group = device.create_bind_group(planes_layout(device), bg, "video_planes")
            self.width = w
            self.height = h
        var at = 0
        for i in range(3):
            var pw = w if i == 0 else cw
            var ph = h if i == 0 else ch
            self.staging.clear()
            self.staging.extend(Span(picture.bytes)[at : at + pw * ph])
            at += pw * ph
            device.queue_write_texture(
                self.planes[i], UInt32(0), WGPUOrigin3D(UInt32(0), UInt32(0), UInt32(0)), WGPUTextureAspect.All, self.staging,
                UInt32(pw), UInt32(ph), UInt32(pw), UInt32(ph), UInt32(1),
            )
        self.number = picture.number


struct VideoPass(Movable):
    var world: RenderPipeline
    var over: RenderPipeline
    var buffer: Buffer
    var group: BindGroup
    var staging: List[Float32]
    var shown: List[ArcPointer[VideoTextures]]  # per screen: first those in the world, then the full ones
    var worlds: Int

    def __init__(out self, device: Device, color_format: UInt32, depth_format: UInt32, samples: UInt32) raises:
        var entries: List[WGPUBindGroupLayoutEntry] = [
            storage_entry(0, WGPUShaderStage.VERTEX.value | WGPUShaderStage.FRAGMENT.value)
        ]
        var numbers = device.create_bind_group_layout(entries)
        var planes = planes_layout(device)
        var layout = device.create_pipeline_layout([numbers.handle().raw, planes.handle().raw], "video_layout")
        var shader = device.create_shader_module_wgsl(VIDEO_WGSL, "video")
        self.world = pulled_pipeline(
            device, shader, layout, color_format, depth_format, .triangles, BlendMode.replace, CullMode.back, True, DepthTest.less_equal, samples,
        )
        self.over = pulled_pipeline(
            device, shader, layout, color_format, depth_format, .triangles, BlendMode.replace, CullMode.none, False, DepthTest.always, 1,
        )
        self.buffer = device.create_buffer(
            UInt64((16 + SCREEN_FLOATS * MAX_SCREENS) * 4), WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="video_screens",
        )
        var bg: List[WGPUBindGroupEntry] = [buffer_bind(0, self.buffer)]
        self.group = device.create_bind_group(numbers, bg, "video_screens")
        self.staging = List[Float32]()
        self.shown = List[ArcPointer[VideoTextures]]()
        self.worlds = 0
        _ = planes

    def set(mut self, screens: List[VideoScreen], videos: List[ArcPointer[VideoTextures]], aspect: Float32):
        """The screens of the next frames. One whose video has no picture yet is not drawn. `aspect`: the frame's shape."""
        self.shown.clear()
        self.staging.clear()
        self.staging.resize(16, 0.0)
        self.worlds = 0
        for full in [False, True]:
            for s in screens:
                if s.full != full or len(self.shown) == MAX_SCREENS:
                    continue
                for v in videos:
                    if v[].name != s.name or v[].number == 0:
                        continue
                    self._add(s, v[], aspect)
                    self.shown.append(v.copy())
                    if not full:
                        self.worlds += 1
                    break

    def _add(mut self, s: VideoScreen, v: VideoTextures, aspect: Float32):
        var shape = aspect
        if not s.full:
            shape = max(Float32(length(s.right)), 1e-6) / max(Float32(length(s.up)), 1e-6)
        for part in [(s.center, Float32(1 if s.full else 0)), (s.right, Float32(v.width) / Float32(v.height)), (s.up, shape)]:
            for k in range(3):
                self.staging.append(Float32(part[0][k]))
            self.staging.append(part[1])
        self.staging.append(1 if v.bt709 else 0)
        self.staging.append(1 if v.full_range else 0)
        self.staging.append(0)
        self.staging.append(0)

    def prepare(mut self, device: Device, view: View) raises:
        if len(self.shown) == 0:
            return
        var cam = cam_floats(view)
        for i in range(16):
            self.staging[i] = cam[i]
        device.queue_write_data(self.buffer, UInt64(0), self.staging)

    def _draw(self, mut rpass: FrameRenderPass, first: Int, end: Int):
        for i in range(first, end):
            rpass.set_bind_group(UInt32(0), self.group)
            rpass.set_bind_group(UInt32(1), self.shown[i][].group.value())
            rpass.draw(UInt32(6), UInt32(1), UInt32(0), UInt32(i))

    def record_world(self, mut rpass: FrameRenderPass):
        if self.worlds > 0:
            rpass.set_pipeline(self.world)
            self._draw(rpass, 0, self.worlds)

    def record_over(self, mut rpass: FrameRenderPass):
        if len(self.shown) > self.worlds:
            rpass.set_pipeline(self.over)
            self._draw(rpass, self.worlds, len(self.shown))

    def counts(self) -> DrawCounts:
        return DrawCounts(len(self.shown), 2 * len(self.shown))
