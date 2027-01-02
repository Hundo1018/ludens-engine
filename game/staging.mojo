"""Staging cues for dialogue scenes: camera shots, animations, sounds, sequences, flags, waits, and skipping that
leaves the world as if the scene had played (ludens-engine #165).

A scene is an ordered list of cues, written in a dialogue script (`.ldlg`, docs/dialogue-format.md) as comment lines
the dialogue parser skips, so a section and its staging sit together:

    #@ scene gate                    the cues below belong to scene `gate` (the game starts it with the section)
    #@ shot gate_wide                camera to a shot (instant)
    #@ anim guard wave 90            actor `guard` plays clip `wave` for 90 ticks
    #@ sound creak                   a sound (instant; nothing left behind)
    #@ sequence gate_open            play a registered sequence: props follow its tracks, its events are reported
    #@ wait                          the next cue starts when every cue started so far has ended
    #@ set gate_open 1               a world flag
    #@ end

`Stage` is what cues change: the shot, each actor's clip and frame, each prop's pose (position and rotation), and the
sequences the game registered (`add_sequence(name, Sequence, bindings)`, core `procedural/sequence.mojo`; the props
follow tracks through the same `SeqCursor` that core's `SequencePlayer` uses). `SceneRun(scene)` plays a scene a tick
at a time (`tick(stage, flags)`): a cue starts as soon as the cue before it has started, unless a `wait` holds it, and
everything happens in cue order, so a replay is the same. Events of sequences and sounds come out of `take_events`.

Physics: a sequence registered with `bodies` drives rigid bodies through core's `SequencePlayer`. The game gives its whole
tick as a `SceneWorld.scene_tick` (which calls `run.tick(stage, flags, scene)`, applies the sequence events that change
the world, and steps the world by 1/60 s), and calls `run.play(world, stage, flags, budget)` once per game tick.

Skipping with physics: where the bodies end up depends on every tick between, so there is no end state to jump to.
`fast_forward()` (the scene) or `fast_forward(line=True)` (the cues now running) makes `play` run up to `budget` of the same
whole ticks per call until the target is reached, without sounds. The world then has the hash of the scene played through,
at any skip tick and any budget (tests/staging_physics.mojo).

Skipping without physics: `skip_running(stage, flags)` ends the cues now running (skip a line); `skip(stage, flags)` ends the scene.
Each skipped cue applies its end state: the shot is set, the actor is on the last frame of its clip, the props are
at their tracks' end, the flag is set; sounds and sequence events are not played. So `Stage.hash()` and the flags after
a skip equal those after playing the scene through (tests/staging.mojo checks every skip tick of a scene). A run whose
scene drives bodies refuses both.

Standard library, ludens-core's `procedural/sequence.mojo`, `gameplay/flow.mojo`, `gameplay/sequence_player.mojo`."""
from geometry.quat import Quat
from geometry.vec import Real, Vec3
from collision.broadphase import BroadPhase
from gameplay.flow import FlagKind, Flags
from gameplay.sequence_player import BodyBinding, SeqEvent, SequencePlayer
from physics.rigid6 import Body6
from physics.solver6 import ContactScene6
from scheduler.events import Channel
from procedural.sequence import SeqCursor, Sequence


enum CueKind(Equatable, ImplicitlyCopyable, Writable):
    """What a cue of a scene does."""

    case shot
    case anim
    case sound
    case sequence
    case wait
    case set_flag


comptime TICK_DT = Real(1.0 / 60.0)


@fieldwise_init
struct Cue(Copyable, Movable):
    var kind: CueKind
    var target: String  # shot, actor, sound, sequence or flag name
    var arg: String  # anim: the clip
    var value: Int  # anim: ticks; set: the value
    var line: Int  # in the script, for messages


struct Scene(Copyable, Movable):
    var name: String
    var cues: List[Cue]

    def __init__(out self, name: String):
        self.name = name
        self.cues = List[Cue]()


def parse_scenes(text: String) raises -> List[Scene]:
    """Every `#@ scene` .. `#@ end` block of a script."""
    var out = List[Scene]()
    var open = False
    var line_no = 0
    for raw in text.split("\n"):
        line_no += 1
        var l = String(String(raw).strip())
        if not l.startswith("#@"):
            continue
        var w = List(String(l[byte=2:]).split())
        if len(w) == 0:
            raise Error("staging:" + String(line_no) + ": empty cue")
        var k = String(w[0])
        if k == "scene":
            if open or len(w) != 2:
                raise Error("staging:" + String(line_no) + ": `scene NAME`, after the previous scene's `end`")
            for s in out:
                if s.name == String(w[1]):
                    raise Error("staging:" + String(line_no) + ": scene " + String(w[1]) + " twice")
            out.append(Scene(String(w[1])))
            open = True
            continue
        if not open:
            raise Error("staging:" + String(line_no) + ": `" + k + "` outside a scene")
        ref cues = out[len(out) - 1].cues
        if k == "end":
            open = False
        elif k == "shot" and len(w) == 2:
            cues.append(Cue(.shot, String(w[1]), String(), 0, line_no))
        elif k == "sound" and len(w) == 2:
            cues.append(Cue(.sound, String(w[1]), String(), 0, line_no))
        elif k == "sequence" and len(w) == 2:
            cues.append(Cue(.sequence, String(w[1]), String(), 0, line_no))
        elif k == "wait" and len(w) == 1:
            cues.append(Cue(.wait, String(), String(), 0, line_no))
        elif k == "anim" and len(w) == 4:
            var n: Int
            try:
                n = Int(String(w[3]))
            except:
                raise Error("staging:" + String(line_no) + ": anim ticks `" + String(w[3]) + "` is not a number")
            if n <= 0:
                raise Error("staging:" + String(line_no) + ": anim needs ticks > 0")
            cues.append(Cue(.anim, String(w[1]), String(w[2]), n, line_no))
        elif k == "set" and len(w) == 3:
            var v: Int
            try:
                v = Int(String(w[2]))
            except:
                raise Error("staging:" + String(line_no) + ": `" + String(w[2]) + "` is not a number")
            cues.append(Cue(.set_flag, String(w[1]), String(), v, line_no))
        else:
            raise Error("staging:" + String(line_no) + ": unknown cue `" + l + "`")
    if open:
        raise Error("staging: scene " + out[len(out) - 1].name + " has no `end`")
    return out^


@fieldwise_init
struct PropBinding(Copyable, ImplicitlyCopyable, Movable):
    var prop: Int
    var pos_track: Int
    var rot_track: Int  # -1 keeps the rotation


struct _Seq(Copyable, Movable):
    var name: String
    var seq: Sequence
    var bindings: List[PropBinding]
    var bodies: List[BodyBinding]  # rigid bodies core's SequencePlayer drives; empty: props only
    var ticks: Int  # ticks to play it through: ceil(length / TICK_DT)

    def __init__(out self, name: String, var seq: Sequence, var bindings: List[PropBinding], var bodies: List[BodyBinding]):
        self.name = name
        self.ticks = max(1, Int((seq.length / TICK_DT).__ceil__()))
        self.seq = seq^
        self.bindings = bindings^
        self.bodies = bodies^


@fieldwise_init
struct StageEvent(Copyable, ImplicitlyCopyable, Movable):
    var cue: Int
    var kind: CueKind  # sound or sequence
    var event: Int  # the sequence's event id; 0 for a sound
    var tick: Int  # ticks since the scene started


struct Stage(Movable):
    var shot: String
    var actors: List[String]
    var clips: List[String]  # per actor
    var frames: List[Int]  # per actor
    var props: List[String]
    var pos: List[Vec3]
    var rot: List[Quat]
    var seqs: List[_Seq]

    def __init__(out self):
        self.shot = String()
        self.actors = List[String]()
        self.clips = List[String]()
        self.frames = List[Int]()
        self.props = List[String]()
        self.pos = List[Vec3]()
        self.rot = List[Quat]()
        self.seqs = List[_Seq]()

    def actor(mut self, name: String) -> Int:
        for i in range(len(self.actors)):
            if self.actors[i] == name:
                return i
        self.actors.append(name)
        self.clips.append(String())
        self.frames.append(0)
        return len(self.actors) - 1

    def add_prop(mut self, name: String, pos: Vec3, rot: Quat) -> Int:
        self.props.append(name)
        self.pos.append(pos)
        self.rot.append(rot)
        return len(self.props) - 1

    def add_sequence(
        mut self, name: String, var seq: Sequence, var bindings: List[PropBinding], var bodies: List[BodyBinding] = List[BodyBinding]()
    ) raises:
        """`bindings`: props that follow the tracks. `bodies`: rigid bodies driven along the tracks from the tick the cue
        starts (kinematic); at the end each is released with the track's velocity (`release`) or stands still."""
        for b in bindings:
            if b.prop < 0 or b.prop >= len(self.props):
                raise Error("Stage.add_sequence " + name + ": no prop " + String(b.prop))
            if b.pos_track < 0 or b.pos_track >= len(seq.vec3s) or b.rot_track >= len(seq.quats):
                raise Error("Stage.add_sequence " + name + ": a track out of range")
        for b in bodies:
            if b.pos_track < 0 or b.pos_track >= len(seq.vec3s) or b.rot_track < -1 or b.rot_track >= len(seq.quats):
                raise Error("Stage.add_sequence " + name + ": a body's track out of range")
        self.seqs.append(_Seq(name, seq^, bindings^, bodies^))

    def find_sequence(self, name: String) -> Optional[Int]:
        for i in range(len(self.seqs)):
            if self.seqs[i].name == name:
                return i
        return None

    def _pose_at_cursor(mut self, s: Int, cur: SeqCursor):
        for b in self.seqs[s].bindings:
            self.pos[b.prop] = cur.vec3(self.seqs[s].seq, b.pos_track)
            if b.rot_track >= 0:
                self.rot[b.prop] = cur.quat(self.seqs[s].seq, b.rot_track)

    def hash(self) -> UInt64:
        var h = UInt64(0xCBF29CE484222325)
        for c in self.shot.as_bytes():
            h = (h ^ UInt64(c)) * 0x100000001B3
        for i in range(len(self.actors)):
            for c in self.clips[i].as_bytes():
                h = (h ^ UInt64(c)) * 0x100000001B3
            h = (h ^ UInt64(self.frames[i])) * 0x100000001B3
        for i in range(len(self.props)):
            for v in [self.pos[i][0], self.pos[i][1], self.pos[i][2], self.rot[i].x, self.rot[i].y, self.rot[i].z, self.rot[i].w]:
                var f = Float64(v)
                h = (h ^ Pointer(to=f).unsafe_bitcast[UInt64]()[]) * 0x100000001B3
        return h


trait SceneWorld:
    """A game's world as a staged scene sees it: one whole tick of it."""

    def scene_tick(mut self, mut run: SceneRun, mut stage: Stage, mut flags: Flags) raises:
        """One tick of 1/60 s, the same whether the scene plays or fast-forwards: call `run.tick(stage, flags, scene)` once,
        apply the events of `run.take_events()` that change the world, step the world. `run.fast` is True while
        fast-forwarding, for what only the picture needs (particles, camera shake)."""
        ...


struct SceneRun(Movable):
    var scene: Scene
    var next: Int  # the next cue to start
    var started: List[Bool]
    var ended: List[Bool]
    var left: List[Int]  # ticks left per cue
    var cursors: List[SeqCursor]  # per cue (only sequence cues use theirs)
    var seq_of: List[Int]  # per cue: the stage sequence, -1
    var actor_of: List[Int]
    var tick_no: Int
    var events: List[StageEvent]
    var players: List[Optional[SequencePlayer]]  # per cue: a sequence with bodies, from the tick it starts
    var has_bodies: Bool  # some cue drives rigid bodies
    var fast: Bool  # fast-forwarding: `play` runs up to its budget of ticks and sounds are dropped
    var until: List[Int]  # fast-forwarding a line: the cues that must end; empty: the whole scene

    def __init__(out self, var scene: Scene, mut stage: Stage) raises:
        """Resolve the scene's names against `stage` (a sequence that is not registered raises)."""
        var n = len(scene.cues)
        self.started = List[Bool](length=n, fill=False)
        self.ended = List[Bool](length=n, fill=False)
        self.left = List[Int](length=n, fill=0)
        self.cursors = List[SeqCursor]()
        self.seq_of = List[Int](length=n, fill=-1)
        self.actor_of = List[Int](length=n, fill=-1)
        self.players = List[Optional[SequencePlayer]]()
        self.has_bodies = False
        self.fast = False
        self.until = List[Int]()
        for i in range(n):
            self.players.append(None)
            ref c = scene.cues[i]
            if c.kind == .sequence:
                guard case .some(s) = stage.find_sequence(c.target) else:
                    raise Error("SceneRun " + scene.name + ": line " + String(c.line) + ": no sequence " + c.target)
                self.seq_of[i] = s
                if len(stage.seqs[s].bodies) > 0:
                    self.has_bodies = True
                self.cursors.append(SeqCursor(stage.seqs[s].seq))
            else:
                self.cursors.append(SeqCursor(Sequence(Real(0))))
            if c.kind == .anim:
                self.actor_of[i] = stage.actor(c.target)
        self.scene = scene^
        self.next = 0
        self.tick_no = 0
        self.events = List[StageEvent]()

    def done(self) -> Bool:
        if self.next < len(self.scene.cues):
            return False
        for e in self.ended:
            if not e:
                return False
        return True

    def _end_state(mut self, i: Int, mut stage: Stage, mut flags: Flags) raises:
        """Cue i's lasting effect, without its sounds or events."""
        ref c = self.scene.cues[i]
        if c.kind == .shot:
            stage.shot = c.target
        elif c.kind == .anim:
            stage.clips[self.actor_of[i]] = c.arg
            stage.frames[self.actor_of[i]] = c.value
        elif c.kind == .sequence:
            var s = self.seq_of[i]
            var fired = List[Int]()
            self.cursors[i].advance(stage.seqs[s].seq, stage.seqs[s].seq.length, fired)  # to the end
            stage._pose_at_cursor(s, self.cursors[i])
        elif c.kind == .set_flag:
            var f: Int
            if case .some(i) = flags.find(c.target):
                f = i
            else:
                f = flags.declare(c.target, FlagKind.int)
            flags.set(f, c.value)
        self.started[i] = True
        self.ended[i] = True
        self.left[i] = 0

    def _start(mut self, i: Int, mut stage: Stage, mut flags: Flags) raises:
        ref c = self.scene.cues[i]
        self.started[i] = True
        if c.kind == .anim:
            stage.clips[self.actor_of[i]] = c.arg
            stage.frames[self.actor_of[i]] = 0
            self.left[i] = c.value
        elif c.kind == .sequence:
            self.left[i] = stage.seqs[self.seq_of[i]].ticks
        elif c.kind == .sound:
            if not self.fast:
                self.events.append(StageEvent(i, .sound, 0, self.tick_no))
            self.ended[i] = True
        elif c.kind == .wait:
            self.ended[i] = True
        else:
            self._end_state(i, stage, flags)

    def _start_ready(mut self, mut stage: Stage, mut flags: Flags) raises:
        """Start the cues that may start this tick."""
        while self.next < len(self.scene.cues):
            var i = self.next
            if self.scene.cues[i].kind == .wait:
                var busy = False
                for j in range(i):
                    if self.started[j] and not self.ended[j]:
                        busy = True
                if busy:
                    break
            self._start(i, stage, flags)
            self.next += 1

    def _advance(mut self, i: Int, mut stage: Stage) raises:
        """One tick of a running cue that drives no bodies."""
        ref c = self.scene.cues[i]
        if c.kind == .anim:
            stage.frames[self.actor_of[i]] += 1
        elif c.kind == .sequence:
            var s = self.seq_of[i]
            var fired = List[Int]()
            var step = TICK_DT if self.left[i] > 1 else stage.seqs[s].seq.length  # the last tick lands on the end
            self.cursors[i].advance(stage.seqs[s].seq, step, fired)
            stage._pose_at_cursor(s, self.cursors[i])
            for e in fired:
                self.events.append(StageEvent(i, .sequence, e, self.tick_no))
        self.left[i] -= 1
        if self.left[i] <= 0:
            self.ended[i] = True

    def _drive[B: Body6, BP: BroadPhase](mut self, i: Int, mut stage: Stage, mut sc: ContactScene6[B, BP]) raises:
        """One tick of a running cue that drives bodies: core's SequencePlayer sets their velocities for the step that
        follows. The cue ends the tick after its tracks do, when each body is released or stopped."""
        var s = self.seq_of[i]
        if not self.players[i]:
            var p = SequencePlayer(i, stage.seqs[s].seq.copy())
            for b in stage.seqs[s].bodies:
                p.bind(sc, b.body, b.pos_track, b.rot_track, b.release)
            self.players[i] = p^
        ref p = self.players[i].value()
        var at_end = p.finished
        var ch = Channel[SeqEvent]()
        var reader = ch.register_reader()
        p.tick(sc, TICK_DT, ch)
        stage._pose_at_cursor(s, p.cursor)
        var fired = List[SeqEvent]()
        ch.read(reader, fired)
        for e in fired:
            self.events.append(StageEvent(i, .sequence, e.event, self.tick_no))
        if at_end:
            for b in stage.seqs[s].bodies:
                if not b.release:  # a kinematic body keeps the last tick's velocity until told otherwise
                    sc.set_velocity(b.body, Vec3(0, 0, 0, 0), Vec3(0, 0, 0, 0))
            self.left[i] = 0
            self.ended[i] = True

    def tick(mut self, mut stage: Stage, mut flags: Flags) raises:
        """One tick of a scene without bodies: start the cues that may start, then advance the running ones."""
        self._no_bodies("tick(stage, flags)", "tick(stage, flags, scene)")
        self._start_ready(stage, flags)
        for i in range(len(self.scene.cues)):
            if self.started[i] and not self.ended[i]:
                self._advance(i, stage)
        self.tick_no += 1

    def tick[B: Body6, BP: BroadPhase](mut self, mut stage: Stage, mut flags: Flags, mut sc: ContactScene6[B, BP]) raises:
        """One tick of a scene in a physics world, before the world's step of 1/60 s."""
        self._start_ready(stage, flags)
        for i in range(len(self.scene.cues)):
            if not self.started[i] or self.ended[i]:
                continue
            if self.seq_of[i] >= 0 and len(stage.seqs[self.seq_of[i]].bodies) > 0:
                self._drive(i, stage, sc)
            else:
                self._advance(i, stage)
        self.tick_no += 1

    def _no_bodies(self, call: String, instead: String) raises:
        if self.has_bodies:
            raise Error("SceneRun " + self.scene.name + ": " + call + " on a scene that drives rigid bodies; use " + instead)

    def fast_forward(mut self, line: Bool = False):
        """From the next `play`: run ticks up to its budget until the scene ends, or (`line`) until the cues running now
        have ended. Asking for the scene while a line is skipped extends it; asking for a line then changes nothing."""
        if self.done() or (line and self.fast and len(self.until) == 0):
            return
        var u = List[Int]()
        if line:
            for i in range(len(self.scene.cues)):
                if self.started[i] and not self.ended[i]:
                    u.append(i)
            if len(u) == 0:
                return
        self.until = u^
        self.fast = True

    def _reached(self) -> Bool:
        if len(self.until) == 0:
            return self.done()
        for i in self.until:
            if not self.ended[i]:
                return False
        return True

    def play[W: SceneWorld](mut self, mut world: W, mut stage: Stage, mut flags: Flags, budget: Int) raises -> Int:
        """Call once per game tick: one `world.scene_tick`, or while fast-forwarding up to `budget` of them. Returns how many
        ran; 0 once the scene is over, when the game runs its own tick. The budget changes how many frames a skip takes,
        not where it ends."""
        if budget < 1:
            raise Error("SceneRun.play: budget must be >= 1")
        var n = 0
        while not self.done() and n < (budget if self.fast else 1):
            var t = self.tick_no
            world.scene_tick(self, stage, flags)
            if self.tick_no != t + 1:
                raise Error("SceneRun " + self.scene.name + ": scene_tick must call run.tick once, it did " + String(self.tick_no - t) + " times")
            n += 1
            if self.fast and self._reached():
                self.fast = False
                self.until.clear()
        return n

    def skip_running(mut self, mut stage: Stage, mut flags: Flags) raises:
        """End the cues now running with their end states (skip a line); later cues still play."""
        self._no_bodies("skip_running", "fast_forward(line=True) and play")
        for i in range(len(self.scene.cues)):
            if self.started[i] and not self.ended[i]:
                self._end_state(i, stage, flags)

    def skip(mut self, mut stage: Stage, mut flags: Flags) raises:
        """End the scene: every cue not yet ended applies its end state, in cue order."""
        self._no_bodies("skip", "fast_forward() and play")
        for i in range(len(self.scene.cues)):
            if not self.ended[i]:
                if self.scene.cues[i].kind == .sound or self.scene.cues[i].kind == .wait:
                    self.started[i] = True
                    self.ended[i] = True
                else:
                    self._end_state(i, stage, flags)
        self.next = len(self.scene.cues)

    def take_events(mut self) -> List[StageEvent]:
        var out = self.events^
        self.events = List[StageEvent]()
        return out^
