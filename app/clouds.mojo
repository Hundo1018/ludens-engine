"""Volumetric clouds (#141, the issue's "clouds as a separate step"): a layer of clouds between two heights, ray marched
per pixel in one full-screen stage after the scene.

    var r = SceneRendererOf[DefaultPasses, Clouds](device, format, view)
    r.cloud_coverage = 0.5     # 0 .. 1: the share of the sky the clouds cover; 0 returns the input unchanged
    r.cloud_base = 1500.0      # metres: the layer's bottom
    r.cloud_top = 3500.0       # metres: its top
    r.cloud_density = 0.004    # extinction per metre inside a full cloud
    r.cloud_scale = 4000.0     # metres: the size of the largest cloud shapes
    r.cloud_wind = (12.0, 4.0) # metres per second along x and z; the shapes move with post_time
    r.cloud_far = 40000.0      # metres: no cloud past this distance along the ray (they fade over its last 30 %)
    comptime Look = ThenPost[Clouds, Bloom]   # a stage like any other

Per pixel (the camera ray of the view, perspective or orthographic):

1. The ray's part inside the layer, cut at the scene's depth (geometry in front of the clouds hides them; the sky, depth 1,
   does not) and at `cloud_far`. CLOUD_STEPS samples spread evenly over it, each offset by a 4 x 4 ordered dither of the
   pixel (Bayer), which turns the steps' banding into a fixed fine pattern.
2. Density at a sample: four octaves of 3D value noise (cell corners hashed with PCG3D, Jarzynski and Olano 2020, so
   every GPU and the CPU get the same corners), times a height profile that rounds the layer's bottom and top, then the
   coverage remap of Schneider (The Real-time Volumetric Cloudscapes of Horizon Zero Dawn, SIGGRAPH 2015):
   d = clamp((n * profile - (1 - coverage)) / coverage, 0, 1); extinction = `cloud_density` * d.
3. Light at a sample: CLOUD_LIGHT_STEPS samples toward the sun, steps growing by 5 % of the layer's thickness each, give
   the optical depth od to the sun. Several scattering is approximated by three octaves (Wrenninge, Oz: The Great and
   Volumetric, 2013; Hillaire, Physically Based Sky, Atmosphere and Cloud Rendering in Frostbite, 2016):
   sum over i = 0 .. 2 of 0.5^i * exp(-0.5^i * od) * phase(cos, 0.5^i g), with the phase a mix of Henyey-Greenstein
   lobes g = 0.8 (forward, the bright rim toward the sun) and g = -0.3, weights 0.7 / 0.3, times 4 pi so that an even
   (isotropic) phase gives the sun's own colour: the scene is display colour, as for the fog. The sun is the renderer's
   (`set_sun`), the ambient the environment's mean radiance (or 0.4 grey) times 0.3 + 0.7 h, h the height in the layer.
4. Integration front to back, Hillaire's energy-conserving step as in `app/volumetric.mojo`; out = colour * T + S.

`cloud_pixel` below is the same arithmetic on the CPU in Float32 for the tests. Not handled: temporal reprojection and
quarter-resolution marching (each pixel is marched in full every frame), the atmosphere's own scattering between the
eye and the clouds, cloud shadows on the ground (a cookie on the sun, `set_sun_light` with a `DirLight` cookie, does those).
"""
from std.math import exp
from wgpu import (
    WGPUBufferUsage, WGPUShaderStage, WGPUBufferBindingType, WGPUBindGroupLayoutEntry, WGPUBufferBindingLayout,
    WGPUSamplerBindingLayout, WGPUTextureBindingLayout, WGPUStorageTextureBindingLayout, WGPUBindGroupEntry, WGPUColor,
)
from wgpu import null_opaque
from wgpu import BufferHandle
from wgpu.buffer import Buffer
from wgpu.device import Device
from wgpu.command import CommandEncoder
from wgpu.pipeline import RenderPipeline
from wgpu.bind_group import BindGroup, BindGroupLayout
from wgpu.texture import TextureView
from app.post import PostEffect, PostInputs, FRAME_WGSL, FRAME_BYTES, POST_MAIN_WGSL
from app.lights import LIGHTS_BYTES

comptime CLOUD_STEPS = 48
comptime CLOUD_LIGHT_STEPS = 6

comptime CLOUD_LIGHTS_WGSL = """
struct Lights {
  n : vec4<f32>,
  l : array<vec4<f32>, 32>,  // 16 point lights of two vec4 (app/wgsl.mojo PointLight)
  sun_dir : vec4<f32>,
  sun_color : vec4<f32>,
  amb : vec4<f32>,
  sh : array<vec4<f32>, 9>,
};
"""

comptime CLOUD_WGSL = """
@group(0) @binding(0) var<uniform> frame : Frame;
@group(0) @binding(1) var<uniform> lights : Lights;
@group(0) @binding(2) var src : texture_2d<f32>;
@group(0) @binding(3) var zbuf : texture_depth_2d;

const STEPS = 48u;
const LSTEPS = 6u;
const PI = 3.14159265;

fn pcg3d(v0 : vec3<u32>) -> vec3<u32> {
  var v = v0 * 1664525u + 1013904223u;
  v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
  v = v ^ (v >> vec3<u32>(16u));
  v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
  return v;
}
fn corner(c : vec3<i32>) -> f32 {
  return f32(pcg3d(bitcast<vec3<u32>>(c)).x >> 8u) * (1.0 / 16777216.0);
}
fn fade(t : f32) -> f32 { return t * t * (3.0 - 2.0 * t); }
fn vnoise(q : vec3<f32>) -> f32 {
  let f = floor(q);
  let c = vec3<i32>(f);
  let t = q - f;
  let u = vec3<f32>(fade(t.x), fade(t.y), fade(t.z));
  let x00 = mix(corner(c), corner(c + vec3<i32>(1, 0, 0)), u.x);
  let x10 = mix(corner(c + vec3<i32>(0, 1, 0)), corner(c + vec3<i32>(1, 1, 0)), u.x);
  let x01 = mix(corner(c + vec3<i32>(0, 0, 1)), corner(c + vec3<i32>(1, 0, 1)), u.x);
  let x11 = mix(corner(c + vec3<i32>(0, 1, 1)), corner(c + vec3<i32>(1, 1, 1)), u.x);
  return mix(mix(x00, x10, u.y), mix(x01, x11, u.y), u.z);
}
fn ramp(x : f32) -> f32 { return clamp(x, 0.0, 1.0); }
fn cloud_sigma(p : vec3<f32>, dist : f32) -> f32 {
  let base = frame.cloud.y;
  let top = frame.cloud.z;
  let h = (p.y - base) / (top - base);
  if h <= 0.0 || h >= 1.0 { return 0.0; }
  let profile = fade(ramp(h / 0.15)) * fade(ramp((1.0 - h) / 0.4));
  let q = (p + vec3<f32>(frame.cloud2.y, 0.0, frame.cloud2.z) * frame.t.x) / frame.cloud2.x;
  let cov = frame.cloud.x;
  // the first octave alone, with the other three at their largest (sum 0.4375), cannot reach the coverage: empty air
  // without the other three octaves (the same 0 the full sum would give)
  let n1 = 0.5 * vnoise(q);
  if (n1 + 0.4375) / 0.9375 * profile <= 1.0 - cov { return 0.0; }
  let n = (n1 + 0.25 * vnoise(q * 2.0) + 0.125 * vnoise(q * 4.0) + 0.0625 * vnoise(q * 8.0)) / 0.9375;
  let d = ramp((n * profile - (1.0 - cov)) / cov);
  let far = frame.cloud2.w;
  let edge = 1.0 - fade(ramp((dist - 0.7 * far) / (0.3 * far)));
  return frame.cloud.w * d * edge;
}
fn hg(c : f32, g : f32) -> f32 {
  let d = 1.0 + g * g - 2.0 * g * c;
  return (1.0 - g * g) / (4.0 * PI * d * sqrt(d));
}
fn phase(c : f32, s : f32) -> f32 { return 0.7 * hg(c, 0.8 * s) + 0.3 * hg(c, -0.3 * s); }
fn sun_dir() -> vec3<f32> {
  if lights.sun_dir.w > 0.5 { return lights.sun_dir.xyz; }
  return normalize(vec3<f32>(0.4, 1.0, 0.6));
}
fn view_z(px : vec2<f32>) -> f32 {
  let d0 = vec2<i32>(textureDimensions(zbuf));
  let d = textureLoad(zbuf, clamp(vec2<i32>(px), vec2<i32>(0), d0 - vec2<i32>(1)), 0);
  if d >= 1.0 { return -1.0; }  // the sky
  let n = frame.up.w;
  let f = frame.fwd.w;
  if frame.eye.w < 0.0 { return n + d * (f - n); }
  return f * n / (f - d * (f - n));
}
const BAYER = array<f32, 16>(0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0);

fn style(uv : vec2<f32>, px : vec2<f32>) -> vec3<f32> {
  let sd = vec2<i32>(textureDimensions(src));
  let c = textureLoad(src, clamp(vec2<i32>(uv * vec2<f32>(sd)), vec2<i32>(0), sd - vec2<i32>(1)), 0).rgb;
  if frame.cloud.x <= 0.0 || frame.cloud.w <= 0.0 || frame.cloud.z <= frame.cloud.y { return c; }
  // the ray: o + d t, t the view depth (perspective) or the distance along fwd (orthographic)
  let sx = (uv.x * 2.0 - 1.0);
  let sy = (1.0 - uv.y * 2.0);
  var o = frame.eye.xyz;
  var d = frame.fwd.xyz;
  if frame.eye.w < 0.0 {
    o = o + frame.right.xyz * (sx / -frame.eye.w) + frame.up.xyz * (sy / frame.right.w);
  } else {
    d = d + frame.right.xyz * (sx / frame.eye.w) + frame.up.xyz * (sy / frame.right.w);
  }
  let dl = length(d);
  var tcap = frame.cloud2.w / dl;
  let z = view_z(px);
  if z >= 0.0 { tcap = min(tcap, z); }
  var t0 = 0.0;
  var t1 = tcap;
  let base = frame.cloud.y;
  let top = frame.cloud.z;
  if abs(d.y) < 1e-6 {
    if o.y <= base || o.y >= top { return c; }
  } else {
    let ta = (base - o.y) / d.y;
    let tb = (top - o.y) / d.y;
    t0 = max(min(ta, tb), 0.0);
    t1 = min(max(ta, tb), tcap);
  }
  if t1 <= t0 { return c; }
  let dt = (t1 - t0) / f32(STEPS);
  let ix = u32(px.x) & 3u;
  let iy = u32(px.y) & 3u;
  let jit = (BAYER[iy * 4u + ix] + 0.5) / 16.0;
  let sun = sun_dir();
  let rd = d / dl;
  let cs = dot(rd, sun);
  var amb = vec3<f32>(0.4);
  if lights.amb.w > 0.5 { amb = lights.sh[0].rgb * 0.2820948; }
  let lstep = 0.05 * (top - base);
  var T = 1.0;
  var S = vec3<f32>(0.0);
  for (var i = 0u; i < STEPS; i++) {
    let t = t0 + (f32(i) + jit) * dt;
    let p = o + d * t;
    let sigma = cloud_sigma(p, t * dl);
    if sigma <= 0.0 { continue; }
    var od = 0.0;
    var s = 0.0;
    for (var k = 0u; k < LSTEPS; k++) {
      let ls = lstep * f32(k + 1u);
      s += ls;
      od += cloud_sigma(p + sun * (s - 0.5 * ls), t * dl) * ls;
    }
    var light = 0.0;
    var a = 1.0;
    for (var m = 0u; m < 3u; m++) {
      light += a * exp(-a * od) * phase(cs, a);
      a *= 0.5;
    }
    let h = (p.y - base) / (top - base);
    let lin = lights.sun_color.rgb * (4.0 * PI * light) + amb * (0.3 + 0.7 * h);
    let step_len = dt * dl;
    let tr = exp(-sigma * step_len);
    S += T * lin * (1.0 - tr);
    T *= tr;
    if T < 0.003 { break; }
  }
  return c * T + S;
}
"""


def _entry(binding: UInt32, buffer: Bool, sample_type: UInt32 = 0) -> WGPUBindGroupLayoutEntry:
    var fs = WGPUShaderStage.FRAGMENT.value
    if buffer:
        return WGPUBindGroupLayoutEntry(
            null_opaque(), binding, fs, UInt32(0),
            WGPUBufferBindingLayout(null_opaque(), WGPUBufferBindingType.Uniform, UInt32(0), UInt64(0)),
            WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
            WGPUTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
            WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
        )
    return WGPUBindGroupLayoutEntry(
        null_opaque(), binding, fs, UInt32(0),
        WGPUBufferBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt64(0)),
        WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
        WGPUTextureBindingLayout(null_opaque(), sample_type, UInt32(2), UInt32(0)),
        WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
    )


struct Clouds(PostEffect):
    """The cloud layer of the file's header: one full-screen stage."""

    comptime NAME: StaticString = "clouds"
    comptime AFTER: StaticString = "ray-marched cloud layer (Schneider 2015; Hillaire 2016; Wrenninge 2013), written from their descriptions"
    comptime STAGES: Int = 1
    comptime ON: Bool = True

    @staticmethod
    def sig() -> String:
        return "clouds"

    var pipeline: RenderPipeline
    var layout: BindGroupLayout
    var ubo: Buffer
    var spare_lights: Buffer  # bound when the renderer gave no lights: the default sun and the 0.4 grey ambient
    var group: Optional[BindGroup]

    def __init__(out self, device: Device, color_format: UInt32) raises:
        var e: List[WGPUBindGroupLayoutEntry] = [
            _entry(UInt32(0), True), _entry(UInt32(1), True),
            _entry(UInt32(2), False, UInt32(2)),  # float
            _entry(UInt32(3), False, UInt32(4)),  # depth
        ]
        self.layout = device.create_bind_group_layout(e)
        var sm = device.create_shader_module_wgsl(String(FRAME_WGSL) + String(CLOUD_LIGHTS_WGSL) + String(CLOUD_WGSL) + String(POST_MAIN_WGSL), "clouds")
        self.pipeline = device.create_render_pipeline(sm, "vs_main", "fs_main", color_format, device.create_pipeline_layout(self.layout, "clouds"))
        self.ubo = device.create_buffer(UInt64(FRAME_BYTES), WGPUBufferUsage.UNIFORM | WGPUBufferUsage.COPY_DST, label="cloud_frame")
        self.spare_lights = device.create_buffer(UInt64(LIGHTS_BYTES), WGPUBufferUsage.UNIFORM | WGPUBufferUsage.COPY_DST, label="cloud_lights")
        device.queue_write_data(self.spare_lights, UInt64(0), List[Float32](length=LIGHTS_BYTES // 4, fill=Float32(0)))
        self.group = None

    @staticmethod
    def create(device: Device, color_format: UInt32) raises -> Self:
        return Self(device, color_format)

    def bind(mut self, device: Device, color_format: UInt32, width: UInt32, height: UInt32, inp: PostInputs) raises:
        var lights = inp.lights if Int(inp.lights.raw) != 0 else self.spare_lights.handle()
        var g: List[WGPUBindGroupEntry] = [
            WGPUBindGroupEntry(null_opaque(), 0, self.ubo.handle().raw, 0, UInt64(FRAME_BYTES), null_opaque(), null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 1, lights.raw, 0, UInt64(LIGHTS_BYTES), null_opaque(), null_opaque()),
            WGPUBindGroupEntry(null_opaque(), 2, null_opaque(), 0, UInt64(0), null_opaque(), inp.src.handle().raw),
            WGPUBindGroupEntry(null_opaque(), 3, null_opaque(), 0, UInt64(0), null_opaque(), inp.depth.handle().raw),
        ]
        self.group = device.create_bind_group(self.layout, g, "clouds")

    def update(self, device: Device, frame: List[Float32]) raises:
        device.queue_write_data(self.ubo, UInt64(0), frame)

    def record(self, enc: CommandEncoder, var dst: TextureView):
        var rp = enc.begin_render_pass_clear(dst^, WGPUColor(0.0, 0.0, 0.0, 1.0), "clouds")
        rp.set_pipeline(self.pipeline)
        rp.set_bind_group(UInt32(0), self.group.value())
        rp.draw(UInt32(3))
        rp^.end()


# ---------------------------------------------------------------------------------------------------------------------
# the same arithmetic on the CPU (Float32), for the tests


@fieldwise_init
struct CloudParams(Copyable, Movable):
    var coverage: Float32
    var base: Float32
    var top: Float32
    var density: Float32
    var scale: Float32
    var wind_x: Float32
    var wind_z: Float32
    var far: Float32
    var time: Float32


def _pcg_x(x0: UInt32, y0: UInt32, z0: UInt32) -> UInt32:
    var x = x0 * 1664525 + 1013904223
    var y = y0 * 1664525 + 1013904223
    var z = z0 * 1664525 + 1013904223
    x += y * z
    y += z * x
    z += x * y
    x ^= x >> 16
    y ^= y >> 16
    z ^= z >> 16
    x += y * z
    return x


def _corner(cx: Int, cy: Int, cz: Int) -> Float32:
    var h = _pcg_x(UInt32(Int32(cx).cast[DType.uint32]()), UInt32(Int32(cy).cast[DType.uint32]()), UInt32(Int32(cz).cast[DType.uint32]()))
    return Float32(Int(h >> 8)) * Float32(1.0 / 16777216.0)


def _fade(t: Float32) -> Float32:
    return t * t * (3.0 - 2.0 * t)


def _mix(a: Float32, b: Float32, t: Float32) -> Float32:
    return a * (1.0 - t) + b * t


def _floor(x: Float32) -> Float32:
    var i = Float32(Int(x))
    return i - 1.0 if i > x else i


def value_noise(qx: Float32, qy: Float32, qz: Float32) -> Float32:
    """3D value noise in [0, 1): the shader's vnoise."""
    var fx = _floor(qx)
    var fy = _floor(qy)
    var fz = _floor(qz)
    var cx = Int(fx)
    var cy = Int(fy)
    var cz = Int(fz)
    var ux = _fade(qx - fx)
    var uy = _fade(qy - fy)
    var uz = _fade(qz - fz)
    var x00 = _mix(_corner(cx, cy, cz), _corner(cx + 1, cy, cz), ux)
    var x10 = _mix(_corner(cx, cy + 1, cz), _corner(cx + 1, cy + 1, cz), ux)
    var x01 = _mix(_corner(cx, cy, cz + 1), _corner(cx + 1, cy, cz + 1), ux)
    var x11 = _mix(_corner(cx, cy + 1, cz + 1), _corner(cx + 1, cy + 1, cz + 1), ux)
    return _mix(_mix(x00, x10, uy), _mix(x01, x11, uy), uz)


def _ramp(x: Float32) -> Float32:
    return min(max(x, Float32(0.0)), Float32(1.0))


def cloud_sigma(p: SIMD[DType.float32, 4], dist: Float32, c: CloudParams) -> Float32:
    """Extinction per metre at world point p (xyz), `dist` metres along the ray: the shader's cloud_sigma."""
    var h = (p[1] - c.base) / (c.top - c.base)
    if h <= 0.0 or h >= 1.0:
        return 0.0
    var profile = _fade(_ramp(h / 0.15)) * _fade(_ramp((1.0 - h) / 0.4))
    var qx = (p[0] + c.wind_x * c.time) / c.scale
    var qy = p[1] / c.scale
    var qz = (p[2] + c.wind_z * c.time) / c.scale
    var n1 = Float32(0.5) * value_noise(qx, qy, qz)
    if (n1 + 0.4375) / 0.9375 * profile <= 1.0 - c.coverage:
        return 0.0
    var n = (n1 + Float32(0.25) * value_noise(qx * 2.0, qy * 2.0, qz * 2.0)
             + Float32(0.125) * value_noise(qx * 4.0, qy * 4.0, qz * 4.0)
             + Float32(0.0625) * value_noise(qx * 8.0, qy * 8.0, qz * 8.0)) / 0.9375
    var d = _ramp((n * profile - (1.0 - c.coverage)) / c.coverage)
    var edge = 1.0 - _fade(_ramp((dist - 0.7 * c.far) / (0.3 * c.far)))
    return c.density * d * edge


def coverage_share(c: CloudParams, y: Float32, n: Int) -> Float64:
    """The share of an n x n grid of points over 10 cloud scales at height y whose density is above 0."""
    var hits = 0
    for i in range(n):
        for j in range(n):
            var p = SIMD[DType.float32, 4](Float32(i) * c.scale * 10.0 / Float32(n), y, Float32(j) * c.scale * 10.0 / Float32(n), 0.0)
            if cloud_sigma(p, 0.0, c) > 0.0:
                hits += 1
    return Float64(hits) / Float64(n * n)


def _hg(c: Float32, g: Float32) -> Float32:
    var d = 1.0 + g * g - 2.0 * g * c
    return (1.0 - g * g) / (Float32(4.0 * 3.14159265) * d * d ** 0.5)


def _phase(c: Float32, s: Float32) -> Float32:
    return 0.7 * _hg(c, 0.8 * s) + 0.3 * _hg(c, -0.3 * s)


def _bayer(i: Int) -> Float32:
    var b: List[Float32] = [0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0]
    return b[i]


def cloud_pixel(
    c: CloudParams, cam: List[Float32], u: Float32, v: Float32, px: Int, py: Int, scene_z: Float32,
    sun: SIMD[DType.float32, 4], sun_color: SIMD[DType.float32, 4], amb: SIMD[DType.float32, 4],
    colour: SIMD[DType.float32, 4],
) -> SIMD[DType.float32, 4]:
    """The shader's `style` on the CPU for one pixel: `cam` is app/gpu_mesh.mojo `cam_floats` (eye + sx, right + sy, up +
    near, fwd + far), (u, v) the pixel's centre in 0 .. 1 (v down), (px, py) its integer position (the dither), scene_z
    the view depth of the scene there (below 0 for the sky), `colour` the input. Returns rgb in 0 .. 1 (unclamped)."""
    if c.coverage <= 0.0 or c.density <= 0.0 or c.top <= c.base:
        return colour
    var eye = SIMD[DType.float32, 4](cam[0], cam[1], cam[2], 0.0)
    var right = SIMD[DType.float32, 4](cam[4], cam[5], cam[6], 0.0)
    var up = SIMD[DType.float32, 4](cam[8], cam[9], cam[10], 0.0)
    var fwd = SIMD[DType.float32, 4](cam[12], cam[13], cam[14], 0.0)
    var sx = u * 2.0 - 1.0
    var sy = 1.0 - v * 2.0
    var o = eye
    var d = fwd
    if cam[3] < 0.0:
        o = o + right * (sx / -cam[3]) + up * (sy / cam[7])
    else:
        d = d + right * (sx / cam[3]) + up * (sy / cam[7])
    var dl = (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]) ** 0.5
    var tcap = c.far / dl
    if scene_z >= 0.0:
        tcap = min(tcap, scene_z)
    var t0: Float32 = 0.0
    var t1 = tcap
    if abs(d[1]) < 1e-6:
        if o[1] <= c.base or o[1] >= c.top:
            return colour
    else:
        var ta = (c.base - o[1]) / d[1]
        var tb = (c.top - o[1]) / d[1]
        t0 = max(min(ta, tb), Float32(0.0))
        t1 = min(max(ta, tb), tcap)
    if t1 <= t0:
        return colour
    var dt = (t1 - t0) / Float32(CLOUD_STEPS)
    var jit = (_bayer((py & 3) * 4 + (px & 3)) + 0.5) / 16.0
    var rd = d / dl
    var cs = rd[0] * sun[0] + rd[1] * sun[1] + rd[2] * sun[2]
    var lstep = Float32(0.05) * (c.top - c.base)
    var T: Float32 = 1.0
    var S = SIMD[DType.float32, 4](0.0)
    for i in range(CLOUD_STEPS):
        var t = t0 + (Float32(i) + jit) * dt
        var p = o + d * t
        var sigma = cloud_sigma(p, t * dl, c)
        if sigma <= 0.0:
            continue
        var od: Float32 = 0.0
        var s: Float32 = 0.0
        for k in range(CLOUD_LIGHT_STEPS):
            var ls = lstep * Float32(k + 1)
            s += ls
            od += cloud_sigma(p + sun * (s - 0.5 * ls), t * dl, c) * ls
        var light: Float32 = 0.0
        var a: Float32 = 1.0
        for _ in range(3):
            light += a * Float32(exp(Float64(-a * od))) * _phase(cs, a)
            a *= 0.5
        var h = (p[1] - c.base) / (c.top - c.base)
        var lin = sun_color * (Float32(4.0 * 3.14159265) * light) + amb * (0.3 + 0.7 * h)
        var tr = Float32(exp(Float64(-sigma * dt * dl)))
        S += lin * (T * (1.0 - tr))
        T *= tr
        if T < 0.003:
            break
    return colour * T + S
