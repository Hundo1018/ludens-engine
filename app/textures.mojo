"""Textures for the scene (step 5 PR C): a texture_2d_array, rgba8unorm (not sRGB in step 5), 256x256, 9 mip levels.

Layer 0 is white and generated here. A layer is loaded one mip level at a time with queue.writeTexture, which has no
256-byte row rule (copyBufferToTexture does). An array of a compressed format (`TextureFormat`, game/ktx2.mojo) takes the
same levels as blocks of 4 x 4 pixels and needs a quarter of the memory; every layer of an array has the one format. The main sampler is linear with repeat; the test sampler is nearest with
no mip filtering.

Materials, read in the fragment shader (see MATERIAL_WGSL):
  0  colour only (the old look)
  1  mesh uv, with a layer
  3  the sky (ATMO_WGSL): a gradient by view direction, no light
  2  triplanar with a layer: the per-axis uv is world.zy, world.xz, world.xy times 0.25 per metre, blended by |n|^4
     (normalised). Triplanar lives in TRI_WGSL and uses explicit lod 0 (textureSampleLevel: textureSample needs
     uniform control flow, and the blend branches on the material)."""
from wgpu import WGPUBindGroupEntry
from wgpu import WGPUTextureFormat, WGPUTextureUsage
from wgpu import WGPUTextureAspect
from wgpu import WGPUOrigin3D
from wgpu.device import Device
from wgpu.texture import Texture, TextureView
from wgpu.sampler import Sampler
from app.gpu_bytes import texture_bytes
from game.ktx2 import TextureFormat, blocks, flat_blocks

comptime TEX_SIZE: UInt32 = 256
comptime TEX_LEVELS: UInt32 = 9
comptime TEX_LAYER_WHITE: UInt32 = 0

# triplanar() alone, for a shader that declares `tex` and `samp` at its own bindings (the skinned pass)
comptime TRIPLANAR_FN_WGSL = """
fn triplanar(world : vec3<f32>, n : vec3<f32>, layer : u32, lod : f32) -> vec4<f32> {
  let w = pow(abs(n), vec3<f32>(4.0));
  let ws = w / (w.x + w.y + w.z);
  let cx = textureSampleLevel(tex, samp, world.zy * 0.25, layer, lod);
  let cy = textureSampleLevel(tex, samp, world.xz * 0.25, layer, lod);
  let cz = textureSampleLevel(tex, samp, world.xy * 0.25, layer, lod);
  return cx * ws.x + cy * ws.y + cz * ws.z;
}
"""
comptime TRI_WGSL = """
@group(0) @binding(1) var tex : texture_2d_array<f32>;
@group(0) @binding(2) var samp : sampler;
""" + TRIPLANAR_FN_WGSL


# The atmosphere (sky, fog, linear lighting and tone mapping), shared by the mesh and skinned passes. It reads the passes'
# `shadow` uniform (three vec4 after vp and params) and `cam`. Every function returns its input unchanged while the
# switches are 0, so the output is bit for bit the same as before the atmosphere existed:
#   shadow.atmo.x    1 turns fog on; atmo.y the fog density per metre (fog = 1 - exp(-distance * density))
#   shadow.sky_top.w 1 turns the linear workflow on: colours and texels are decoded from sRGB (2.2), lit, tone mapped
#                    (ACES, Narkowicz's fit) at exposure atmo.z, and encoded again
#   material 3       the sky: a gradient from sky_hor (at and below the horizon) to sky_top (straight up) by view direction,
#                    pow(up, atmo.w); atmo.w 0 means 0.5
comptime ATMO_WGSL = """
fn atmo_lin(c : vec3<f32>) -> vec3<f32> {
  return select(c, pow(max(c, vec3<f32>(0.0)), vec3<f32>(2.2)), shadow.sky_top.w > 0.5);
}
fn atmo_aces(x : vec3<f32>) -> vec3<f32> {
  return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), vec3<f32>(0.0), vec3<f32>(1.0));
}
fn atmo_out(c_in : vec3<f32>) -> vec4<f32> {
  var c = c_in;
  if shadow.sky_top.w > 0.5 {
    c = pow(atmo_aces(c * shadow.atmo.z), vec3<f32>(1.0 / 2.2));
  }
  return vec4<f32>(c, 1.0);
}
fn atmo_fog(c : vec3<f32>, wpos : vec3<f32>) -> vec3<f32> {
  if shadow.atmo.x < 0.5 {
    return c;
  }
  let f = 1.0 - exp(-length(wpos - cam.eye.xyz) * shadow.atmo.y);
  return mix(c, atmo_lin(shadow.sky_hor.rgb), f);
}
fn atmo_sky(wpos : vec3<f32>) -> vec3<f32> {
  let dir = normalize(wpos - cam.eye.xyz);
  let t = pow(clamp(dir.y, 0.0, 1.0), select(0.5, shadow.atmo.w, shadow.atmo.w > 0.0));
  return mix(atmo_lin(shadow.sky_hor.rgb), atmo_lin(shadow.sky_top.rgb), t);
}
"""


def checker_base() -> List[UInt8]:
    """8-texel cells, red and blue, alternating: a 256x256 rgba8 pattern whose every texel is known."""
    var out = List[UInt8](length=Int(TEX_SIZE) * Int(TEX_SIZE) * 4, fill=0)
    for y in range(Int(TEX_SIZE)):
        for x in range(Int(TEX_SIZE)):
            var red = ((x // 8) + (y // 8)) % 2 == 0
            var o = (y * Int(TEX_SIZE) + x) * 4
            out[o] = 200 if red else 30
            out[o + 1] = 30
            out[o + 2] = 30 if red else 200
            out[o + 3] = 255
    return out^


def level_size(level: Int) -> Int:
    return Int(TEX_SIZE) >> level


def box_levels(base: List[UInt8]) raises -> List[List[UInt8]]:
    """The mip chain of a 256x256 rgba8 image, each level the 2x2 box average of the one above (rounded). Level 0 is the
    input. The playground's convert_texture.py uses the same box filter, so the two agree."""
    if len(base) != 256 * 256 * 4:
        raise Error("box_levels: the base level is 256x256 rgba8")
    var out = List[List[UInt8]]()
    out.append(base.copy())
    for level in range(1, Int(TEX_LEVELS)):
        var s = level_size(level)
        var prev = out[level - 1].copy()
        var ps = level_size(level - 1)
        var cur = List[UInt8](length=s * s * 4, fill=0)
        for y in range(s):
            for x in range(s):
                for c in range(4):
                    var sum = 0
                    for dy in range(2):
                        for dx in range(2):
                            sum += Int(prev[((2 * y + dy) * ps + (2 * x + dx)) * 4 + c])
                    cur[(y * s + x) * 4 + c] = UInt8((sum + 2) // 4)
        out.append(cur^)
    return out^


def gpu_format(format: TextureFormat) -> UInt32:
    """Not the sRGB ones: the shaders decode the colours themselves (ATMO_WGSL), as they do for RGBA8."""
    match format:
        case .rgba8:
            return WGPUTextureFormat.RGBA8Unorm
        case .astc:
            return WGPUTextureFormat.ASTC4x4Unorm
        case .bc7:
            return WGPUTextureFormat.BC7RGBAUnorm
        case .etc2:
            return WGPUTextureFormat.ETC2RGBA8Unorm


struct TextureArray(Movable):
    """The scene's texture_2d_array. Built once per device; load_layer fills a layer's nine levels."""

    var texture: Texture
    var view: TextureView
    var main_sampler: Sampler  # linear, linear mips, repeat
    var test_sampler: Sampler  # nearest, no mip filtering: the test's exact texel reads
    var layers: UInt32
    var format: TextureFormat  # of every layer
    var loaded: List[Bool]  # per layer: filled by load_layer (layer 0, white, from the start)

    def bytes(self) raises -> Int:
        """The array's size: TEX_SIZE squared, all TEX_LEVELS levels, every layer, in its format."""
        return texture_bytes(Int(TEX_SIZE), Int(TEX_SIZE), Int(self.layers), Int(TEX_LEVELS), gpu_format(self.format))

    def __init__(out self, device: Device, layers: UInt32, format: TextureFormat = TextureFormat.rgba8) raises:
        if layers == 0:
            raise Error("TextureArray: at least one layer")
        self.layers = layers
        self.format = format
        self.loaded = List[Bool](length=Int(layers), fill=False)
        # COPY_SRC: the playground's C2 check reads the levels back to compare them with the converted files.
        self.texture = device.create_texture(
            TEX_SIZE, TEX_SIZE, layers, gpu_format(format),
            WGPUTextureUsage.TEXTURE_BINDING | WGPUTextureUsage.COPY_DST | WGPUTextureUsage.COPY_SRC,
            dimension=2, mip_level_count=TEX_LEVELS, label="scene_textures",
        )
        self.view = self.texture.create_view_default()
        self.main_sampler = device.create_sampler(
            address_mode_u=2, address_mode_v=2, address_mode_w=2,
            mag_filter=2, min_filter=2, mipmap_filter=2, lod_max_clamp=32.0, label="scene_main",
        )
        # nearest texels, repeat addressing, and no interpolation between mips (mipmap_filter nearest). The level is still
        # chosen by the lod the shader passes, so the clamp stays at 32.
        self.test_sampler = device.create_sampler(
            address_mode_u=2, address_mode_v=2, address_mode_w=2,
            mag_filter=1, min_filter=1, mipmap_filter=1, lod_max_clamp=32.0, label="scene_test",
        )
        # layer 0 is white, every level
        var white = List[UInt8](length=Int(TEX_SIZE) * Int(TEX_SIZE) * 4, fill=255)
        var levels = box_levels(white)
        self.load_flat(device, TEX_LAYER_WHITE, levels)

    def load_flat(mut self, device: Device, layer: UInt32, levels: List[List[UInt8]]) raises:
        """An RGBA8 picture of one colour per 4 x 4 block, in whatever format the array has (`flat_blocks`)."""
        var own = List[List[UInt8]]()
        for level in range(len(levels)):
            own.append(flat_blocks(levels[level], level_size(level), self.format))
        self.load_layer(device, layer, own)

    def load_layer(mut self, device: Device, layer: UInt32, levels: List[List[UInt8]]) raises:
        """One writeTexture per level. levels[L] is the level's bytes in the array's format, size 256 >> L."""
        if layer >= self.layers:
            raise Error("TextureArray.load_layer: layer out of range")
        if len(levels) != Int(TEX_LEVELS):
            raise Error("TextureArray.load_layer: nine levels")
        for level in range(Int(TEX_LEVELS)):
            var s = level_size(level)
            if len(levels[level]) != self.format.level_bytes(s, s):
                raise Error("TextureArray.load_layer: a level has the wrong size for " + self.format.word())
            var row = s * 4
            var rows = s
            if self.format != TextureFormat.rgba8:  # the levels of 2 x 2 and 1 x 1 are written as the whole block they are stored in
                row = blocks(s) * 16
                rows = blocks(s)
                s = blocks(s) * 4
            device.queue_write_texture(
                self.texture, UInt32(level), WGPUOrigin3D(UInt32(0), UInt32(0), layer), WGPUTextureAspect.All,
                levels[level].copy(), UInt32(row), UInt32(rows), UInt32(s), UInt32(s), UInt32(1),
            )
        self.loaded[Int(layer)] = True

    def is_loaded(self, layer: Int) -> Bool:
        """Whether `layer` holds a texture (load_layer has run for it). Layer 0 is white from the start."""
        return layer >= 0 and layer < len(self.loaded) and self.loaded[layer]
