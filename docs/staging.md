# Staging cues and skipping

ludens-engine #165. `game/staging.mojo` stages a dialogue scene: camera shots, animations, sounds, prop movements on
sequences, flags, and waits; and it skips a line or a whole scene so the world ends as if it had played. Test:
`pixi run -e wasm test-staging` (`tests/staging.mojo`, 9 checks, on `tests/data/staging/gate.ldlg`).

## Writing a scene

Cues go in the dialogue script as comment lines that the dialogue parser skips (`docs/dialogue-format.md`):

```
#@ scene gate
#@ shot gate_wide            camera to a shot; instant
#@ anim guard wave 90        actor `guard` plays clip `wave` for 90 ticks
#@ sound creak              a sound; instant, leaves nothing behind
#@ sequence gate_open       props follow the registered sequence's tracks; its events are reported
#@ wait                     the next cue starts once every cue started so far has ended
#@ shot gate_close
#@ set gate_open 1          a world flag
#@ end
```

A cue starts on the same tick as the one before it unless a `wait` holds it. `parse_scenes(text)` refuses a cue
outside a scene, an unknown cue, a scene with no `end`, and a bad number, naming the line.

## Playing

```mojo
var stage = Stage()
var gate = stage.add_prop("gate", pos, rot)
stage.add_sequence("gate_open", seq^, bindings^)     # core procedural/sequence.mojo, PropBinding(prop, pos_track, rot_track)
var run = SceneRun(parse_scenes(text)[0].copy(), stage)
while not run.done():
    run.tick(stage, flags)                           # once per game tick
    for e in run.take_events(): ...                  # sounds and sequence events, with the cue and the tick
# the renderer reads stage.shot, stage.clips / stage.frames per actor, stage.pos / stage.rot per prop
```

Props follow their tracks through core's `SeqCursor`, the cursor `SequencePlayer` uses, one tick (1/60 s) at a time;
the last tick of a sequence lands exactly on its end.

## Skipping

| call | effect |
|---|---|
| `skip_running(stage, flags)` | the cues running now end (skip a line); later cues still play |
| `skip(stage, flags)` | the scene ends |

A skipped cue applies its end state: shot set, actor on the last frame of its clip, props at their tracks' end, flag
set. Sounds and sequence events of skipped time are not played.

Measured on the gate scene (11 cues, 2 waits): the full play takes 211 ticks (the gate's 2 s sequence, the cart's
1.5 s, one tick for the last cues), fires 4 events in order, and ends at stage hash 1659713967060471295 with
`gate_open = 1`. Skipping the whole scene at each of the 212 ticks from 0 to the end gives that hash and flag every
time; skipping the running cues at tick 40 and playing on gives it too, in fewer ticks.

Not covered: bodies driven by core `SequencePlayer` inside a physics scene. Their end pose can be reached the same way,
but a skip there also skips physics time, so their world hash is not the played-through one.
