"""The full-screen transition stage (ludens-engine #212): fade out to a colour, fade in, cross-fade, straight wipe and circle
wipe, reading `Frame.xfade` / `Frame.xcol` (`SceneRendererOf.post_transition`, from `GameMode.transition`). The arithmetic is
game/transition.mojo's `transition_pixel`; tests/transition_native.mojo compares the two pixel by pixel on lavapipe.

    comptime Pipeline = TransitionPost              # or ThenPost[AccessPost, TransitionPost]: last, so `prev` is the shown frame
    var r = SceneRendererOf[DefaultPasses, Pipeline](device, format, view)
    r.post_transition = tr.uniforms(access.reduce_motion)

The cross-fade and the wipes read `prev`, this stage's own output a frame ago (History), so the old frame does not need to
be kept anywhere else. Kind 0 returns the frame unchanged. A game without transitions leaves the stage out of its pipeline:
it costs a full-screen pass and History's copy of the frame."""
from app.post import History, Stage, Style


struct TransitionStyle(Style):
    comptime NAME: StaticString = "transition"
    comptime AFTER: StaticString = ""
    comptime WGSL: StaticString = """
fn style(uv : vec2<f32>, px : vec2<f32>) -> vec3<f32> {
  let c = src_at(uv);
  let k = i32(frame.xfade.x + 0.5);
  let p = frame.xfade.y;
  let col = frame.xcol.rgb;
  if k == 1 { return c + (col - c) * p; }
  if k == 2 { return col + (c - col) * p; }
  if k == 3 {
    let o = prev_at(uv);
    return o + (c - o) * frame.xfade.z;
  }
  if k == 4 {
    let d = vec2<f32>(cos(frame.xcol.w), sin(frame.xcol.w));
    let span = abs(d.x) + abs(d.y);
    let s = ((uv.x - 0.5) * d.x + (uv.y - 0.5) * d.y) / span + 0.5;
    if s < p { return c; }
    return prev_at(uv);
  }
  if k == 5 {
    let w = frame.res.x;
    let h = frame.res.y;
    let dx = px.x - w * 0.5;
    let dy = px.y - h * 0.5;
    let r = p * 0.5 * sqrt(w * w + h * h);
    if dx * dx + dy * dy < r * r { return c; }
    return prev_at(uv);
  }
  return c;
}
"""


comptime TransitionPost = History[Stage[TransitionStyle]]
