"""The shell around the example of docs/game-look.md (app/shell_look/look_mode.mojo): passes and post stages of the game's own.
`LUDENS_SHELL_GAME=app/shell_look bash scripts/build_wasm.sh build/look.wasm`; scripts/look_check.py runs it."""
from app.particle_pass import ParticlePass
from app.post import Stage, Style, ThenPost
from app.post_fx import Bloom, Grade
from app.render3d import DefaultPasses
from app.render_pass import NoAux, Then
from app.shadow_pass import ShadowPass
from app.shell_look.look_mode import LookMode
from app.volumetric import VolumetricFog


struct Tint(Style):
    """The game's own last stage: the picture times `Look.post_user`'s first three numbers, by its fourth."""

    comptime NAME: StaticString = "tint"
    comptime AFTER: StaticString = ""
    comptime WGSL: StaticString = """
fn style(uv : vec2<f32>, px : vec2<f32>) -> vec3<f32> {
  let c = src_texel(uv);
  return mix(c, c * frame.user.xyz, frame.user.w);
}
"""


comptime ShellGame = LookMode
comptime ShellPasses = Then[ShadowPass, Then[DefaultPasses, ParticlePass]]
comptime ShellPost = ThenPost[VolumetricFog, ThenPost[Bloom, ThenPost[Grade, Stage[Tint]]]]
comptime ShellAux = NoAux
