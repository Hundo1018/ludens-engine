"""3D line segments with a width in pixels (#314): the `LineList` of `game/lines.mojo`, one quad per segment built in the
vertex shader (vertex pulling, as the trail pass does).

`SceneRendererOf` owns one and makes it on the first frame that has a line (`set_lines`), so it needs no place in a pass
list and a game without lines makes no GPU resource. It is recorded after the passes of the scene, inside the scene's render
pass: the lines are hidden by the scene's depth, multisampled with it, and go through the post stages with it. It writes no
depth.

The vertex shader cuts a segment at the near plane and a little outside the picture, projects both ends to pixels and puts
the four corners half the width plus one pixel around the segment on the screen. The fragment shader takes the distance to
the segment in pixels, so the edges are smooth without multisampling and the ends are round, which closes the corners of a
polyline.

Three pipelines, by `LineDepth`: `tested` compares less-equal, `ghost` draws its hidden part first with the comparison
turned round and a quarter of the alpha and then its visible part like `tested`, `on_top` compares nothing.

The quad faces the camera, so of a line lying on a floor the half nearer the camera would be under the floor. The depth is
therefore taken nearer to the camera: 1/1000 of the distance, plus what a surface rising `SLANT` times as steeply as the
picture plane gains over half the width, at most 5 % of the distance. At 1080 lines and 2 px that is 1 % in all. A floor seen
flatter than that (tan of the angle to the picture plane above `SLANT`) still hides part of the width, and a surface less
than this in front of a line does not hide it. In a parallel view the same shares are of half the picture's height.

Buffer (vec4<f32>): [0..3] camera (gpu_mesh.cam_floats), [4] target width and height; segment i is three elements at
5 + 3 i ([a px] [b 0] [rgba]). It starts with room for `FIRST_LINES` segments and doubles."""
from game.camera_view import View
from game.lines import LineDepth, LineList
from wgpu import WGPUBufferUsage, WGPUShaderStage, WGPUBindGroupLayoutEntry, WGPUBindGroupEntry
from wgpu.bind_group import BindGroup, BindGroupLayout
from wgpu.buffer import Buffer
from wgpu.device import Device
from wgpu.pipeline import RenderPipeline
from wgpu.render_pass import FrameRenderPass
from app.bind_entries import storage_entry, buffer_bind
from app.gpu_blend import pulled_pipeline, BlendMode, CullMode, DepthTest
from app.gpu_mesh import cam_floats
from app.render_pass import DrawCounts

comptime FIRST_LINES = 1024
comptime HEADER_FLOATS = 20
comptime LINE_FLOATS = 12

comptime LINE_WGSL = """
const SLANT : f32 = 10.0;
@group(0) @binding(0) var<storage, read> data : array<vec4<f32>>;
struct LOut {
  @builtin(position) pos : vec4<f32>,
  @location(0) @interpolate(flat) color : vec4<f32>,
  @location(1) @interpolate(linear) at : vec2<f32>,
  @location(2) @interpolate(flat) size : vec2<f32>,
};
fn to_view(p : vec3<f32>) -> vec3<f32> {
  let d = p - data[0].xyz;
  return vec3<f32>(dot(d, data[1].xyz), dot(d, data[2].xyz), dot(d, data[3].xyz));
}
fn to_ndc(v : vec3<f32>) -> vec2<f32> {
  if data[0].w < 0.0 { return vec2<f32>(-v.x * data[0].w, v.y * data[1].w); }
  return vec2<f32>(v.x * data[0].w, v.y * data[1].w) / v.z;
}
fn to_sides(v : vec3<f32>) -> vec4<f32> {
  let w = select(v.z, 1.0, data[0].w < 0.0) * 1.5;
  let x = v.x * abs(data[0].w);
  let y = v.y * data[1].w;
  return vec4<f32>(w - x, w + x, w - y, w + y);
}
@vertex
fn vs_main(@builtin(vertex_index) vi : u32, @builtin(instance_index) ii : u32) -> LOut {
  var order = array<u32, 6>(0u, 1u, 2u, 2u, 1u, 3u);
  let k = order[vi];
  let b = 5u + ii * 3u;
  let near = data[2].w;
  let far = data[3].w;
  var va = to_view(data[b].xyz);
  var vb = to_view(data[b + 1u].xyz);
  var out : LOut;
  // cut to the near plane and to 1.5 times the picture: far-off ends would lose the pixel in the fraction's bits
  let sa = to_sides(va);
  let sb = to_sides(vb);
  var fa = array<f32, 5>(va.z - near, sa.x, sa.y, sa.z, sa.w);
  var fb = array<f32, 5>(vb.z - near, sb.x, sb.y, sb.z, sb.w);
  var t0 = 0.0;
  var t1 = 1.0;
  for (var i = 0u; i < 5u; i++) {
    if fa[i] < 0.0 && fb[i] < 0.0 { t1 = -1.0; }
    else if fa[i] < 0.0 { t0 = max(t0, fa[i] / (fa[i] - fb[i])); }
    else if fb[i] < 0.0 { t1 = min(t1, fa[i] / (fa[i] - fb[i])); }
  }
  if t0 > t1 {
    out.pos = vec4<f32>(2.0, 2.0, 2.0, 1.0);
    return out;
  }
  let whole = vb - va;
  vb = va + whole * t1;
  va = va + whole * t0;
  va.z = max(va.z, near);
  vb.z = max(vb.z, near);
  let half_size = data[4].xy * 0.5;
  let pull = 0.001 + min(0.05, SLANT * (data[b].w * 0.5 + 0.5) / (data[1].w * half_size.y));
  let pa = to_ndc(va) * half_size;
  let pb = to_ndc(vb) * half_size;
  let len = length(pb - pa);
  var dir = vec2<f32>(1.0, 0.0);
  if len > 1e-4 { dir = (pb - pa) / len; }
  let reach = data[b].w * 0.5 + 1.0;
  let end = f32(k & 1u);
  let side = f32(k >> 1u) * 2.0 - 1.0;
  let at = vec2<f32>(mix(-reach, len + reach, end), side * reach);
  let px = pa + dir * at.x + vec2<f32>(-dir.y, dir.x) * at.y;
  let v = select(va, vb, end > 0.5);
  if data[0].w < 0.0 {
    let z = max(v.z - pull, near);
    out.pos = vec4<f32>(px / half_size, (z - near) / (far - near), 1.0);
  } else {
    let z = max(v.z * (1.0 - pull), near);
    out.pos = vec4<f32>(px / half_size * v.z, far * (z - near) / (far - near) * (v.z / z), v.z);
  }
  out.color = data[b + 2u];
  out.at = at;
  out.size = vec2<f32>(len, data[b].w * 0.5);
  return out;
}
@fragment
fn fs_main(in : LOut) -> @location(0) vec4<f32> {
  let d = length(vec2<f32>(in.at.x - clamp(in.at.x, 0.0, in.size.x), in.at.y));
  let a = in.color.a * clamp(in.size.y + 0.5 - d, 0.0, 1.0) * SHARE;
  if a <= 0.0 { discard; }
  return vec4<f32>(in.color.rgb, a);
}
"""


struct LinePass(Movable):
    var tested: RenderPipeline
    var hidden: RenderPipeline
    var on_top: RenderPipeline
    var layout: BindGroupLayout
    var buffer: Buffer
    var group: BindGroup
    var room: Int  # segments `buffer` holds
    var staging: List[Float32]
    var count: Array[Int, 3]  # segments per LineDepth.code(), in the buffer in that order
    var flat: Optional[View]  # the 2D scene's camera, when the lines are a 2D scene's

    def __init__(out self, device: Device, color_format: UInt32, depth_format: UInt32, samples: UInt32) raises:
        var entries: List[WGPUBindGroupLayoutEntry] = [storage_entry(0, WGPUShaderStage.VERTEX.value)]
        self.layout = device.create_bind_group_layout(entries)
        var layout = device.create_pipeline_layout(self.layout, "lines_layout")
        var full = device.create_shader_module_wgsl("const SHARE : f32 = 1.0;\n" + String(LINE_WGSL), "lines")
        var faint = device.create_shader_module_wgsl("const SHARE : f32 = 0.25;\n" + String(LINE_WGSL), "lines_hidden")
        self.tested = pulled_pipeline(
            device, full, layout, color_format, depth_format, .triangles, BlendMode.alpha, CullMode.none, False, DepthTest.less_equal, samples,
        )
        self.hidden = pulled_pipeline(
            device, faint, layout, color_format, depth_format, .triangles, BlendMode.alpha, CullMode.none, False, DepthTest.greater, samples,
        )
        self.on_top = pulled_pipeline(
            device, full, layout, color_format, depth_format, .triangles, BlendMode.alpha, CullMode.none, False, DepthTest.always, samples,
        )
        self.room = FIRST_LINES
        self.buffer = Self._make_buffer(device, FIRST_LINES)
        var bg: List[WGPUBindGroupEntry] = [buffer_bind(0, self.buffer)]
        self.group = device.create_bind_group(self.layout, bg, "lines_group")
        self.staging = List[Float32]()
        self.count = Array[Int, 3](fill=0)
        self.flat = None

    @staticmethod
    def _make_buffer(device: Device, room: Int) raises -> Buffer:
        return device.create_buffer(
            UInt64((HEADER_FLOATS + LINE_FLOATS * room) * 4), WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_DST, label="lines",
        )

    def total(self) -> Int:
        return self.count[0] + self.count[1] + self.count[2]

    def set(mut self, device: Device, list: LineList, var flat: Optional[View] = None) raises:
        """The segments of the next frames. With `flat` they are drawn with that view and over everything."""
        self.flat = flat^
        self.count = Array[Int, 3](fill=0)
        self.staging.clear()
        for _ in range(HEADER_FLOATS):
            self.staging.append(0.0)
        for mode in range(3):
            for l in list.lines:
                var code = LineDepth.on_top.code() if self.flat else l.depth.code()
                if code != mode:
                    continue
                self.count[mode] += 1
                for k in range(3):
                    self.staging.append(Float32(l.a[k]))
                self.staging.append(l.px)
                for k in range(3):
                    self.staging.append(Float32(l.b[k]))
                self.staging.append(0.0)
                for k in range(4):
                    self.staging.append(l.color[k])
        if self.total() > self.room:
            while self.room < self.total():
                self.room *= 2
            self.buffer = Self._make_buffer(device, self.room)
            var bg: List[WGPUBindGroupEntry] = [buffer_bind(0, self.buffer)]
            self.group = device.create_bind_group(self.layout, bg, "lines_group")

    def prepare(mut self, device: Device, view: View, width: UInt32, height: UInt32) raises:
        """Upload for this view and target size (pixels)."""
        if self.total() == 0:
            return
        var cam = cam_floats(self.flat.value()) if self.flat else cam_floats(view)
        for i in range(16):
            self.staging[i] = cam[i]
        self.staging[16] = Float32(width)
        self.staging[17] = Float32(height)
        device.queue_write_data(self.buffer, UInt64(0), self.staging)

    def record(self, mut rpass: FrameRenderPass):
        var n0 = UInt32(self.count[0])
        var n1 = UInt32(self.count[1])
        var n2 = UInt32(self.count[2])
        if n1 > 0:
            rpass.set_pipeline(self.hidden)
            rpass.set_bind_group(UInt32(0), self.group)
            rpass.draw(UInt32(6), n1, UInt32(0), n0)
        if n0 + n1 > 0:
            rpass.set_pipeline(self.tested)
            rpass.set_bind_group(UInt32(0), self.group)
            rpass.draw(UInt32(6), n0 + n1, UInt32(0), UInt32(0))
        if n2 > 0:
            rpass.set_pipeline(self.on_top)
            rpass.set_bind_group(UInt32(0), self.group)
            rpass.draw(UInt32(6), n2, UInt32(0), n0 + n1)

    def counts(self) -> DrawCounts:
        var draws = (1 if self.count[1] > 0 else 0) + (1 if self.count[0] + self.count[1] > 0 else 0) + (1 if self.count[2] > 0 else 0)
        return DrawCounts(draws, 2 * (self.total() + self.count[1]))
