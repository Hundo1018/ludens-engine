# Staging cues and skipping

ludens-engine #165. `game/staging.mojo` stages a dialogue scene: camera shots, animations, sounds, prop movements on
sequences, flags, and waits; and it skips a line or a whole scene so the world ends as if it had played. Tests:
`pixi run -e wasm test-staging` (`tests/staging.mojo`, 9 checks, on `tests/data/staging/gate.ldlg`;
`tests/staging_physics.mojo`, 8 checks, on the physics yard of `app/staging_parity.mojo`) and `staging-same` (the yard,
native against wasm64).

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

## Skipping without physics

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

## Rigid bodies

A sequence can drive bodies of a physics world: pass `bodies` when registering it. Core's `SequencePlayer` makes each body
kinematic when the cue starts and moves it along the tracks; the tick after the tracks end, a body with `release = True`
goes on under physics at the track's last velocity, and the others stop where they are.

```mojo
struct Level(SceneWorld):
    def scene_tick(mut self, mut run: SceneRun, mut stage: Stage, mut flags: Flags) raises:
        run.tick(stage, flags, self.world.scene)      # drives the bodies
        for e in run.take_events(): ...               # what changes the world here; `run.fast`: leave out particles
        self.world.physics_tick()                     # 1/60 s

stage.add_sequence("ram_go", seq^, List[PropBinding](), [BodyBinding(unpack_body(ram), pos_track, -1, True)])
# once per game tick:
if skip_pressed: run.fast_forward()                   # or fast_forward(line=True): the cues running now
if run.play(level, stage, flags, budget=16) == 0: ...  # the scene is over: the game's own tick
```

Where the crates a ram has hit come to rest depends on every tick, so a skip has no end state to jump to. It runs the
same ticks instead, up to `budget` per `play` call, without sounds; sequence events still arrive, because a game may
change the world on them. `skip`, `skip_running` and `tick(stage, flags)` raise on a scene with bodies.

A scene without bodies in a world that has physics uses `play` and `fast_forward` too: `skip` would leave out the
physics time.

Measured on the yard (20 stacked crates, a chain on ball joints, a gate, an arm and a ram; events that kick, add and
remove crates): 136 ticks. 165 skips, before every tick from 0 to the end and with budgets of 1, 7 and 100000, all give
the played-through `EmbedWorld.hash()` on the scene's last tick and 60 ticks later. Native and wasm64 agree.

**Choosing the budget.** A skip costs the physics it runs. Natively, measured in this repo's cloud container: 0.14 ms a tick
for the yard, 0.43 ms for 100 awake boxes, 4.5 ms for 1000. Skipping 10 s (600 ticks) is therefore 0.08 s, 0.26 s and
2.7 s of work; with a budget of 16 it takes 38 game ticks. Cover it with a fade (`docs/transitions.md`), and keep player input out of
`scene_tick` while a scene plays: input during the played part is not there in the skipped one.
