# Screen transitions (#212)

A full-screen post stage for scene changes: fade out to a colour, fade in from it, cross-fade, a straight wipe at any angle and
a circle wipe. The game keeps the progress (`game/transition.mojo` `Transition`), the stage draws it
(`app/transition_post.mojo` `TransitionPost`), and the host passes one to the other every frame through
`GameMode.transition(reduce_motion)`.

```mojo
# in the game
var tr: Transition
def transition(mut self, reduce_motion: Bool) -> SIMD[DType.float32, 8]:
    return self.tr.uniforms(reduce_motion)
def step_input(mut self, mut input: GameInput, frame_dt: Float64) raises:
    self.tr.step(Float32(frame_dt * 1000))
    if leaving and not self.tr.active():
        self.tr.begin(TransitionKind.fade_out, 400)        # black by default
    if self.tr.done() and self.tr.kind == TransitionKind.fade_out:
        load_next_level()                             # e.g. core gameplay/level_flow.mojo's load request
        self.tr.begin(TransitionKind.fade_in, 400)
# in the app: the stage must be in the pipeline, last so that `prev` is the frame that was shown
comptime App = AppOf[MyGame, DefaultPasses, TransitionPost]
```

| kind | what a pixel becomes at progress p |
|---|---|
| `TransitionKind.fade_out` | mix(frame, colour, p); a finished fade-out stays on the colour until `end()` or the next `begin` |
| `TransitionKind.fade_in` | mix(colour, frame, p) |
| `TransitionKind.cross` | mix(prev, frame, a) with `a = (p - p_last) / (1 - p_last)`: the old frame's share is exactly 1 - p (checked to 6e-8 over 20 frames) |
| `TransitionKind.wipe` | the new frame on the side of the line (angle in radians, 0 = left to right) that p has passed, the held old frame beyond it |
| `TransitionKind.circle` | the new frame inside a circle of p times the half-diagonal, the held old frame outside |

`prev` is the stage's own output a frame ago (`History`), so the old frame needs no extra target. Progress is linear in time;
`eased(p)` or ludens-core's tweens shape it.

Reduced motion: `Transition.uniforms(reduce_motion)` sends a wipe or a circle as a cross-fade of the same progress. The host also
passes the uniforms through `for_access`, so a game that ignores the flag shows no moving edge: the old frame is held and the new
one cut in at the end.

Cost: one full-screen pass and History's copy of the frame every frame, whether or not a transition runs. A game without
transitions leaves the stage out of its pipeline, and the frame is then what it was before this stage existed (the uniform
gained eight floats at its end; no stage reads them but this one).

Checks: `test-game` runs `tests/game_transition.mojo` (progress, the cross-fade's share, the CPU model, reduced motion; 16
checks). `test-transition-gpu` runs `tests/transition_native.mojo` on lavapipe: kind 0 against the renderer without the stage,
pixel for pixel; fades at 0.25 and 0.75, four cross-fade frames, two wipes and a circle at 0.5, each against `transition_pixel`.
Measured: the largest channel difference is 1 of 255, and no pixel of the wipes or the circle falls on the other side of its edge.
