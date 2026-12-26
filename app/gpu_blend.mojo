"""Blend and cull modes for the passes that build their own pipeline descriptor (mesh, wire, strokes)."""
from wgpu import CPtr
from wgpu import (
    WGPUBlendState, WGPUBlendComponent, WGPURenderPipelineDescriptor, WGPUVertexState, WGPUVertexBufferLayout,
    WGPUFragmentState, WGPUColorTargetState, WGPUPrimitiveState, WGPUMultisampleState, WGPUDepthStencilState,
    WGPUStencilFaceState, WGPUConstantEntry,
)
from wgpu import str_to_sv
from wgpu import raw_alloc
from wgpu.device import Device
from wgpu.pipeline import RenderPipeline
from wgpu.pipeline_layout import PipelineLayout
from wgpu.shader import ShaderModule


enum Topology(Equatable, ImplicitlyCopyable, Writable):
    """What the vertices of a draw make."""

    case lines  # WGPUPrimitiveTopology.LineList
    case triangles

    def wgpu(self) -> UInt32:
        """WGPUPrimitiveTopology: LineList 2, TriangleList 4."""
        match self:
            case .lines:
                return 2
            case .triangles:
                return 4



enum DepthTest(Equatable, ImplicitlyCopyable, Writable):
    """When a fragment passes against the depth already there."""

    case less_equal  # WGPUCompareFunction
    case greater
    case always

    def wgpu(self) -> UInt32:
        """WGPUCompareFunction: LessEqual 4, Greater 5, Always 8."""
        match self:
            case .less_equal:
                return 4
            case .greater:
                return 5
            case .always:
                return 8




enum BlendMode(Equatable, ImplicitlyCopyable, Writable):
    """How a pass's fragments meet what is already in the target."""

    case replace  # replace
    case alpha  # src * a + dst * (1 - a)
    case add  # src + dst: light adding up, order-independent
    case multiply  # src * dst: ink over ink, a filter in front of a light



enum CullMode(Equatable, ImplicitlyCopyable, Writable):
    """The side of a triangle that is not drawn."""

    case none
    case front
    case back

    def wgpu(self) -> UInt32:
        """WGPUCullMode, 0 (undefined, the same as None 1) for no culling, Front 2, Back 3."""
        match self:
            case .none:
                return 0
            case .front:
                return 2
            case .back:
                return 3




def blend_state(mode: BlendMode) -> WGPUBlendState:
    """The colour and alpha blend of a mode (WGPUBlendFactor: Zero 1, One 2, SrcAlpha 5, OneMinusSrcAlpha 6, Dst 7;
    operation Add 1)."""
    if mode == .add:
        return WGPUBlendState(WGPUBlendComponent(1, 2, 2), WGPUBlendComponent(1, 2, 2))
    if mode == .multiply:
        return WGPUBlendState(WGPUBlendComponent(1, 7, 1), WGPUBlendComponent(1, 7, 1))
    return WGPUBlendState(WGPUBlendComponent(1, 5, 6), WGPUBlendComponent(1, 2, 6))


def pulled_pipeline(
    device: Device, shader: ShaderModule, layout: PipelineLayout, color_format: UInt32, depth_format: UInt32 = 0,
    topology: Topology = .triangles, blend: BlendMode = .replace, cull: CullMode = .none, depth_write: Bool = True,
    depth_compare: DepthTest = .less_equal, samples: UInt32 = 1,
) raises -> RenderPipeline:
    """A pipeline with no vertex buffers (the vertex stage builds its geometry from the vertex and instance index),
    entry points vs_main and fs_main, one colour target. depth_format 0 is a pass without a depth attachment."""
    var vs_name = String("vs_main")
    var fs_name = String("fs_main")
    var label_name = String("pulled_pipeline")
    var vertex_state = WGPUVertexState(
        None, shader.handle().raw, str_to_sv(vs_name), UInt(0), None,
        UInt(0), None,
    )
    var blend_p = raw_alloc[WGPUBlendState](1)
    blend_p.unsafe_offset(0)[] = blend_state(blend)
    var target_p = raw_alloc[WGPUColorTargetState](1)
    target_p.unsafe_offset(0)[] = WGPUColorTargetState(
        None, color_format, blend_p if blend != .replace else CPtr[WGPUBlendState](None), UInt64(0xF),
    )
    var fragment_p = raw_alloc[WGPUFragmentState](1)
    fragment_p.unsafe_offset(0)[] = WGPUFragmentState(
        None, shader.handle().raw, str_to_sv(fs_name), UInt(0), None, UInt(1), target_p,
    )
    var primitive = WGPUPrimitiveState(
        None, topology.wgpu(), UInt32(0), UInt32(1), cull.wgpu(), UInt32(0),
    )
    var multisample = WGPUMultisampleState(None, samples, UInt32(0xFFFFFFFF), UInt32(0))
    var face = WGPUStencilFaceState(UInt32(8), UInt32(1), UInt32(1), UInt32(1))
    var dp = raw_alloc[WGPUDepthStencilState](1)
    dp.unsafe_offset(0)[] = WGPUDepthStencilState(
        None, depth_format, UInt32(1) if depth_write else UInt32(0), depth_compare.wgpu(), face, face,
        UInt32(0xFFFFFFFF), UInt32(0xFFFFFFFF), Int32(0), Float32(0.0), Float32(0.0),
    )
    var desc = WGPURenderPipelineDescriptor(
        None, str_to_sv(label_name), layout.handle().raw, vertex_state, primitive,
        dp if depth_format != 0 else CPtr[WGPUDepthStencilState](None), multisample, fragment_p,
    )
    var result = device.create_render_pipeline(desc^)
    _ = vs_name.byte_length() + fs_name.byte_length() + label_name.byte_length()
    blend_p.unsafe_free()
    target_p.unsafe_free()
    fragment_p.unsafe_free()
    dp.unsafe_free()
    return result^
