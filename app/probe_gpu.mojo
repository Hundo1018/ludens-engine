"""Irradiance probes captured and projected on the GPU (#141): the six faces of a probe are drawn by the renderer into six
BAKE_FACE x BAKE_FACE textures, and one compute dispatch projects them onto the nine harmonics and writes the probe's
9 vec4 into a probe buffer. Nothing is read back, so the same code bakes in a browser (where a frame cannot wait for a
read-back) and natively, and it is the update step of the dynamic probes (`DynamicProbes`).

    var proj = ProbeProjector(device, format)
    proj.bake(device, r, grid, items)                       # every probe; then the grid is the renderer's ambient

The projection is `cube_environment` (app/env_probe.mojo) on the GPU: each texel weighted by its solid angle
(2 / size)^2 / (1 + sx^2 + sy^2)^(3/2), the sum scaled by 4 pi over the summed solid angles, the texel raised to 2.2
first when the renderer uses the linear workflow. One workgroup of 256 threads per probe; each thread sums 6 * size^2 /
256 texels in f32, then the workgroup adds the 256 partial sums in a tree (f32 against the CPU's f64: the test compares
them, `tests/probes_native.mojo`).

`bake` writes into the projector's own buffer and copies it to the renderer's probes at the end, so every face is lit by
the ambient the renderer had before the bake, as `bake_probes` does on the CPU. `update` writes straight into the
renderer's probes, mixed with what the probe held: `new = projected * (1 - keep) + old * keep`.
"""
from std.math import pi
from wgpu import (
    WGPUBufferUsage, WGPUShaderStage, WGPUBufferBindingType, WGPUBindGroupLayoutEntry, WGPUBufferBindingLayout,
    WGPUSamplerBindingLayout, WGPUTextureBindingLayout, WGPUStorageTextureBindingLayout, WGPUBindGroupEntry,
    WGPUTextureUsage,
)
from wgpu import null_opaque
from wgpu.buffer import Buffer
from wgpu.device import Device
from wgpu.pipeline import ComputePipeline
from wgpu.bind_group import BindGroup, BindGroupLayout
from wgpu.texture import Texture, TextureView
from game.draw_item import DrawItem
from hud import Hud
from ui.draw import DrawList
from app.render3d import SceneRendererOf
from app.render_pass import RenderPass, AuxTarget
from app.post import PostEffect
from app.render_res import MAX_PROBES, PROBE_BYTES
from app.irradiance import ProbeGrid, BAKE_FACE, face_view

comptime PROJECT_WGSL = """
struct Job { probe : u32, linear : u32, size : u32, pad : u32, keep : vec4<f32> };
@group(0) @binding(0) var<uniform> job : Job;
@group(0) @binding(1) var f0 : texture_2d<f32>;
@group(0) @binding(2) var f1 : texture_2d<f32>;
@group(0) @binding(3) var f2 : texture_2d<f32>;
@group(0) @binding(4) var f3 : texture_2d<f32>;
@group(0) @binding(5) var f4 : texture_2d<f32>;
@group(0) @binding(6) var f5 : texture_2d<f32>;
@group(0) @binding(7) var<storage, read_write> probes : array<vec4<f32>>;
var<workgroup> part : array<vec3<f32>, 256>;

fn load(f : u32, p : vec2<i32>) -> vec3<f32> {
  switch f {
    case 0u: { return textureLoad(f0, p, 0).rgb; }
    case 1u: { return textureLoad(f1, p, 0).rgb; }
    case 2u: { return textureLoad(f2, p, 0).rgb; }
    case 3u: { return textureLoad(f3, p, 0).rgb; }
    case 4u: { return textureLoad(f4, p, 0).rgb; }
    default: { return textureLoad(f5, p, 0).rgb; }
  }
}
// app/env_probe.mojo face_axes: forward, right (increasing u), up (the image's top row)
fn axes(f : u32) -> mat3x3<f32> {
  switch f {
    case 0u: { return mat3x3<f32>(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, -1.0), vec3<f32>(0.0, 1.0, 0.0)); }
    case 1u: { return mat3x3<f32>(vec3<f32>(-1.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, 1.0), vec3<f32>(0.0, 1.0, 0.0)); }
    case 2u: { return mat3x3<f32>(vec3<f32>(0.0, 1.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, -1.0)); }
    case 3u: { return mat3x3<f32>(vec3<f32>(0.0, -1.0, 0.0), vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, 1.0)); }
    case 4u: { return mat3x3<f32>(vec3<f32>(0.0, 0.0, 1.0), vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(0.0, 1.0, 0.0)); }
    default: { return mat3x3<f32>(vec3<f32>(0.0, 0.0, -1.0), vec3<f32>(-1.0, 0.0, 0.0), vec3<f32>(0.0, 1.0, 0.0)); }
  }
}
fn reduce(li : u32) {
  for (var s = 128u; s > 0u; s = s >> 1u) {
    if li < s { part[li] += part[li + s]; }
    workgroupBarrier();
  }
}

@compute @workgroup_size(256)
fn project(@builtin(local_invocation_index) li : u32) {
  let size = job.size;
  let n = 6u * size * size;
  var c : array<vec3<f32>, 9>;
  for (var k = 0u; k < 9u; k++) { c[k] = vec3<f32>(0.0); }
  var tw = 0.0;
  for (var t = li; t < n; t += 256u) {
    let f = t / (size * size);
    let r = t % (size * size);
    let x = r % size;
    let y = r / size;
    let sx = 2.0 * (f32(x) + 0.5) / f32(size) - 1.0;
    let sy = 1.0 - 2.0 * (f32(y) + 0.5) / f32(size);
    let l2 = 1.0 + sx * sx + sy * sy;
    let l = sqrt(l2);
    let dw = (2.0 / f32(size)) * (2.0 / f32(size)) / (l2 * l);
    tw += dw;
    let a = axes(f);
    let d = (a[0] + a[1] * sx + a[2] * sy) / l;
    var v = load(f, vec2<i32>(i32(x), i32(y)));
    if job.linear == 1u { v = select(vec3<f32>(0.0), pow(v, vec3<f32>(2.2)), v > vec3<f32>(0.0)); }
    let b = array<f32, 9>(0.282095, 0.488603 * d.y, 0.488603 * d.z, 0.488603 * d.x, 1.092548 * d.x * d.y,
                          1.092548 * d.y * d.z, 0.315392 * (3.0 * d.z * d.z - 1.0), 1.092548 * d.x * d.z,
                          0.546274 * (d.x * d.x - d.y * d.y));
    for (var k = 0u; k < 9u; k++) { c[k] += v * (b[k] * dw); }
  }
  part[li] = vec3<f32>(tw, 0.0, 0.0);
  workgroupBarrier();
  reduce(li);
  let total = part[0].x;
  workgroupBarrier();
  let base = job.probe * 9u;
  for (var k = 0u; k < 9u; k++) {
    part[li] = c[k];
    workgroupBarrier();
    reduce(li);
    if li == 0u {
      let projected = part[0] * (4.0 * 3.14159265358979 / total);
      let old = probes[base + k].rgb;
      probes[base + k] = vec4<f32>(projected * (1.0 - job.keep.x) + old * job.keep.x, 0.0);
    }
    workgroupBarrier();
  }
}
"""

comptime JOB_BYTES = 32


def _entry(binding: UInt32, buf_type: UInt32, sample_type: UInt32) -> WGPUBindGroupLayoutEntry:
    return WGPUBindGroupLayoutEntry(
        null_opaque(), binding, WGPUShaderStage.COMPUTE.value, UInt32(0),
        WGPUBufferBindingLayout(null_opaque(), buf_type, UInt32(0), UInt64(0)),
        WGPUSamplerBindingLayout(null_opaque(), UInt32(0)),
        WGPUTextureBindingLayout(null_opaque(), sample_type, UInt32(2) if sample_type != 0 else UInt32(0), UInt32(0)),
        WGPUStorageTextureBindingLayout(null_opaque(), UInt32(0), UInt32(0), UInt32(0)),
    )


struct ProbeProjector(Movable):
    """Six face targets, the projection pipeline, a job uniform per probe slot, and a scratch probe buffer."""

    var faces: List[Texture]
    var views: List[TextureView]
    var pipeline: ComputePipeline
    var layout: BindGroupLayout
    var jobs: Buffer  # one JOB_BYTES record per probe (256-byte stride), so a frame can project many probes
    var scratch: Buffer  # bake's output (PROBE_BYTES), copied to the renderer's probes at the end
    var hud: Hud
    var linear: Bool
    var groups: List[BindGroup]  # per probe slot: [scratch, live] bind groups, made on first use
    var group_live: Int  # the renderer probes buffer the live groups were made for (its handle)

    def __init__(out self, device: Device, color_format: UInt32, linear: Bool = False) raises:
        """`linear`: the renderer's atmosphere uses the linear workflow (its frames hold display values)."""
        self.faces = List[Texture]()
        self.views = List[TextureView]()
        for f in range(6):
            var t = device.create_texture(
                UInt32(BAKE_FACE), UInt32(BAKE_FACE), 1, color_format,
                WGPUTextureUsage.RENDER_ATTACHMENT | WGPUTextureUsage.TEXTURE_BINDING | WGPUTextureUsage.COPY_SRC,
                label="probe_face_" + String(f),
            )
            self.views.append(t.create_view_default())
            self.faces.append(t^)
        var e: List[WGPUBindGroupLayoutEntry] = [_entry(UInt32(0), WGPUBufferBindingType.Uniform, UInt32(0))]
        for f in range(6):
            e.append(_entry(UInt32(1 + f), UInt32(0), UInt32(3)))  # unfilterable float, 2D
        e.append(_entry(UInt32(7), WGPUBufferBindingType.Storage, UInt32(0)))
        self.layout = device.create_bind_group_layout(e)
        var s = device.create_shader_module_wgsl(String(PROJECT_WGSL), "probe_project")
        self.pipeline = device.create_compute_pipeline(s, "project", device.create_pipeline_layout(self.layout, "probe_project"), "probe_project")
        self.jobs = device.create_buffer(UInt64(256 * MAX_PROBES), WGPUBufferUsage.UNIFORM | WGPUBufferUsage.COPY_DST, label="probe_jobs")
        self.scratch = device.create_buffer(
            UInt64(PROBE_BYTES), WGPUBufferUsage.STORAGE | WGPUBufferUsage.COPY_SRC | WGPUBufferUsage.COPY_DST, label="probe_scratch",
        )
        self.hud = Hud(device, color_format)
        var dl = DrawList()
        self.hud.set(dl, Float32(BAKE_FACE), Float32(BAKE_FACE))
        self.linear = linear
        self.groups = List[BindGroup]()
        self.group_live = -1

    def __init__(out self, *, deinit move: Self):
        self.faces = move.faces^
        self.views = move.views^
        self.pipeline = move.pipeline^
        self.layout = move.layout^
        self.jobs = move.jobs^
        self.scratch = move.scratch^
        self.hud = move.hud^
        self.linear = move.linear
        self.groups = move.groups^
        self.group_live = move.group_live

    def _group(mut self, device: Device, slot: Int, live: Buffer) raises -> Int:
        """The index in `groups` of slot `slot`'s group writing into `live` (or into scratch when live is scratch).
        Groups for both buffers of a slot are made together, the first time the slot is used."""
        var lh = Int(live.handle().raw)
        if lh != self.group_live:
            self.groups = List[BindGroup]()
            self.group_live = lh
        while len(self.groups) <= 2 * slot + 1:
            var k = len(self.groups) // 2
            for which in range(2):
                var target = self.scratch.handle().raw if which == 0 else live.handle().raw
                var g: List[WGPUBindGroupEntry] = [
                    WGPUBindGroupEntry(null_opaque(), UInt32(0), self.jobs.handle().raw, UInt64(256 * k), UInt64(JOB_BYTES), null_opaque(), null_opaque()),
                ]
                for f in range(6):
                    g.append(WGPUBindGroupEntry(null_opaque(), UInt32(1 + f), null_opaque(), 0, UInt64(0), null_opaque(), self.views[f].handle().raw))
                g.append(WGPUBindGroupEntry(null_opaque(), UInt32(7), target, UInt64(0), UInt64(PROBE_BYTES), null_opaque(), null_opaque()))
                self.groups.append(device.create_bind_group(self.layout, g, "probe_project"))
        return 2 * slot

    def capture[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, device: Device, mut r: SceneRendererOf[P, F, A], grid: ProbeGrid, items: List[DrawItem],
        probe: Int, slot: Int, keep: Float32, into_scratch: Bool,
    ) raises:
        """Draw probe `probe`'s six faces and project them into the scratch buffer or the renderer's probes, mixed with
        what the probe held by `keep`. `slot` picks the job record (distinct per probe within one frame)."""
        if probe < 0 or probe >= grid.count():
            raise Error("probe projector: probe " + String(probe) + " outside the grid of " + String(grid.count()))
        if slot < 0 or slot >= MAX_PROBES:
            raise Error("probe projector: slot out of range")
        if not (keep >= 0.0 and keep < 1.0):
            raise Error("probe projector: keep is in [0, 1)")
        var p = grid.position(probe)
        for f in range(6):
            r.begin(face_view(p, f))
            for it in items:
                r.push(it.copy())
            r.draw(device, self.faces[f].handle().raw, UInt32(BAKE_FACE), UInt32(BAKE_FACE), self.hud)
        var job = List[UInt32]()
        job.append(UInt32(probe))
        job.append(UInt32(1) if self.linear else UInt32(0))
        job.append(UInt32(BAKE_FACE))
        job.append(UInt32(0))
        var kv = List[Float32]()
        kv.append(keep)
        for _ in range(3):
            kv.append(0.0)
        device.queue_write_data(self.jobs, UInt64(256 * slot), job)
        device.queue_write_data(self.jobs, UInt64(256 * slot + 16), kv)
        var gi = self._group(device, slot, r.res.probes)
        if not into_scratch:
            gi += 1
        var enc = device.create_command_encoder("probe_project")
        var cp = enc.begin_compute_pass("probe_project")
        cp.set_pipeline(self.pipeline)
        cp.set_bind_group(UInt32(0), self.groups[gi])
        cp.dispatch_workgroups(UInt32(1))
        cp^.end()
        var cmd = enc^.finish("probe_project")
        device.queue_submit(cmd)

    def bake[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, device: Device, mut r: SceneRendererOf[P, F, A], grid: ProbeGrid, items: List[DrawItem],
    ) raises:
        """Every probe of the grid from the renderer's current ambient, then the grid becomes the renderer's ambient
        (as set_probes with the harmonics bake_probes returns). The renderer's view is restored."""
        var keep = r.view.copy()
        for i in range(grid.count()):
            self.capture(device, r, grid, items, i, i, 0.0, True)
        var enc = device.create_command_encoder("probe_bake_copy")
        enc.copy_buffer_to_buffer(self.scratch.handle().raw, UInt64(0), r.res.probes.handle().raw, UInt64(0), UInt64(grid.count() * 9 * 16))
        var cmd = enc^.finish("probe_bake_copy")
        device.queue_submit(cmd)
        r.res.set_probe_grid(device, grid.origin, grid.cell, grid.nx, grid.ny, grid.nz)
        r.view = keep^


struct DynamicProbes(Movable):
    """Probes kept current while the scene changes (#141 dynamic GI): each frame `step` recaptures `per_frame` probes,
    round robin, straight into the renderer's probes, mixed with what they held by `keep`. Each recapture is lit by the
    probes as they are, so light bounces once more every time a probe comes round again (the multi-bounce of DDGI,
    Majercik et al. 2019, with rasterised faces in place of ray-traced texels)."""

    var proj: ProbeProjector
    var grid: ProbeGrid
    var next: Int  # the next probe to recapture
    var per_frame: Int
    var keep: Float32

    def __init__(out self, device: Device, color_format: UInt32, grid: ProbeGrid, per_frame: Int = 4, keep: Float32 = 0.5, linear: Bool = False) raises:
        if per_frame < 1:
            raise Error("dynamic probes: at least one probe a frame")
        if not (keep >= 0.0 and keep < 1.0):
            raise Error("dynamic probes: keep is in [0, 1)")
        self.proj = ProbeProjector(device, color_format, linear)
        self.grid = grid.copy()
        self.next = 0
        self.per_frame = per_frame
        self.keep = keep

    def __init__(out self, *, deinit move: Self):
        self.proj = move.proj^
        self.grid = move.grid^
        self.next = move.next
        self.per_frame = move.per_frame
        self.keep = move.keep

    def start[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, device: Device, mut r: SceneRendererOf[P, F, A], items: List[DrawItem],
    ) raises:
        """Bake the whole grid once (from the renderer's ambient) and make it the renderer's ambient."""
        self.proj.bake(device, r, self.grid, items)
        self.next = 0

    def step[P: RenderPass, F: PostEffect, A: AuxTarget](
        mut self, device: Device, mut r: SceneRendererOf[P, F, A], items: List[DrawItem],
    ) raises -> Int:
        """Recapture this frame's probes (before the frame is drawn). Returns how many were recaptured."""
        var keep_view = r.view.copy()
        var n = min(self.per_frame, self.grid.count())
        for k in range(n):
            self.proj.capture(device, r, self.grid, items, self.next, k, self.keep, False)
            self.next = (self.next + 1) % self.grid.count()
        r.view = keep_view^
        return n
