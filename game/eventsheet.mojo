"""Event sheets: deterministic, data-driven game logic (ludens-engine #24, first slice).

A sheet is text, one block per event:

    event 1 once
      when tick_mod 30            every 30th tick
      when var score >= 3         compare a variable (== != < <= > >=)
      when exists 4               body handle 4 is alive
      when below 4 -2.0           the y of body 4 is below -2.0
      when on go                  the signal `go` was emitted earlier in this tick
      when key fire               the host reports input `fire` held (`Sheet.set_input`)
      when pressed fire           `fire` went down since the previous tick
      when touching 4 7           bodies 4 and 7 were in contact after the latest physics tick (either order)
      do add score 1              score += 1
      do set lives 3              lives = 3
      do velocity 4 0 5 0         set the linear velocity of body 4
      do impulse 4 0 5 0          apply a velocity change to body 4
      do remove 4                 remove body 4
      do emit go                  raise the signal `go`
      do spawn_box b 0 5 0 .4 .4 .4 1   add a box, its handle goes into variable b
      do spawn_sphere b 0 5 0 .3 1      add a sphere (at most 1000 per sheet, the rest counted in `spawn_cut`)
      do sound 3                  ask the host to play its sound cue 3 (`Sheet.take_sounds`)
      do scene level2             ask the host to change to the scene `level2` (`Sheet.take_scene`)
    event 2 parent 1              runs only in a tick where event 1's conditions held

An event runs when all its `when` lines hold (none = always). The tables of conditions and actions are fixed: each
action is one call on `EmbedWorld` or on the sheet's own variables, and a sheet has no other way out (no host calls, no
files, no network), which is what lets it ship in a game that must not download code. `sound` is no exception: it only
appends a number to a list the host reads; which sound that number means, and whether one plays, is the host's.
`scene` likewise only records a name (letters, digits, `_` and `-`: it cannot be a path); loading is the host's.

Bounded: every event runs at most once per tick, signals are seen in the same tick by events later in the sheet, and an
`emit` for an event that already ran this tick is dropped and counted in `cut` (a chain A -> B -> A stops at once and
is reported, it cannot loop). The worst case per tick is one evaluation of every event. Variables are integers (no
float drift); positions and velocities are the world's.

An action on a body that is gone does nothing (a sheet may outlive the objects it names).

Errors in a sheet name the event or the line: unknown condition or action, wrong argument count, a number that is not
one, a parent that does not exist or comes later, a duplicate event id."""
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3

from game.narrative_cond import Cmp

comptime MAX_SPAWNS = 1000  # per sheet; further spawns are dropped and counted in `spawn_cut`
comptime MAX_PENDING_SOUNDS = 64  # cues not yet taken by the host; further ones are dropped and counted in `sound_cut`


union Cond(Copyable, Movable):
    """One `when` line with the data its kind needs. Variables are indices into `Sheet.var_values`, bodies are handles."""

    case tick_mod(Int)  # divisor
    case compare(Int, Cmp, Int)  # variable, comparison, value
    case exists(Int64)  # body
    case below(Int64, Real)  # body, y
    case on(String)  # signal
    case key(String, Bool)  # input, True: only on the tick it went down
    case touching(Int64, Int64)  # two bodies


union Act(Copyable, Movable):
    """One `do` line with the data its kind needs."""

    case add(Int, Int)  # variable, amount
    case assign(Int, Int)  # variable, value
    case velocity(Int64, Vec3)  # body, linear velocity
    case impulse(Int64, Vec3)  # body, impulse
    case remove(Int64)  # body
    case emit(String)  # signal
    case spawn_box(Int, Vec3, Vec3, Real)  # variable that gets the handle, position, half extents, mass
    case spawn_sphere(Int, Vec3, Real, Real)  # variable that gets the handle, position, radius, mass
    case sound(Int)  # the host's cue number
    case scene(String)  # the scene asked for


@fieldwise_init
struct Event(Copyable, Movable):
    var id: Int
    var parent: Int  # index into Sheet.events, -1 = none
    var once: Bool
    var conds: List[Cond]
    var acts: List[Act]


def _num(t: String, what: String) raises -> Real:
    try:
        return Real(Float64(t))
    except:
        raise Error(what + " must be a number, got `" + t + "`")


def _int(t: String, what: String) raises -> Int:
    try:
        return Int(t)
    except:
        raise Error(what + " must be a whole number, got `" + t + "`")


def _words(line: String) -> List[String]:
    var out = List[String]()
    for w in line.split(" "):
        var s = String(w.strip())
        if s.byte_length() > 0:
            out.append(s)
    return out^


struct Sheet(Movable):
    var events: List[Event]
    var var_names: List[String]
    var var_values: List[Int]
    var ran: List[Bool]  # per event, this tick
    var held: List[Bool]  # per event, conditions held this tick
    var fired_once: List[Bool]
    var signals: List[String]  # emitted this tick
    var cut: Int  # emits dropped because their target had already run this tick
    var tick: Int
    var input_names: List[String]
    var input_down: List[Bool]
    var input_prev: List[Bool]  # state at the previous step, for `pressed`
    var spawned: Int
    var spawn_cut: Int
    var sounds: List[Int]  # cues asked for and not yet taken, oldest first
    var sound_cut: Int
    var next_scene: String  # the scene asked for and not yet taken; the latest request wins

    def __init__(out self):
        self.events = List[Event]()
        self.var_names = List[String]()
        self.var_values = List[Int]()
        self.ran = List[Bool]()
        self.held = List[Bool]()
        self.fired_once = List[Bool]()
        self.signals = List[String]()
        self.cut = 0
        self.tick = 0
        self.input_names = List[String]()
        self.input_down = List[Bool]()
        self.input_prev = List[Bool]()
        self.spawned = 0
        self.spawn_cut = 0
        self.sounds = List[Int]()
        self.sound_cut = 0
        self.next_scene = String()

    @staticmethod
    def parse(text: String) raises -> Sheet:
        var s = Sheet()
        var cur = -1
        var lines = text.split("\n")
        for ln in range(len(lines)):
            var raw = String(lines[ln])
            var hash_at = raw.find("#").or_else(-1)
            var w: List[String]
            if hash_at >= 0:
                var head = String(raw[byte=0:hash_at])
                w = _words(head)
            else:
                w = _words(raw)
            if len(w) == 0:
                continue
            var at = "line " + String(ln + 1) + ": "
            try:
                if w[0] == "event":
                    if len(w) < 2:
                        raise Error("`event` needs an id")
                    var id = _int(w[1], "event id")
                    for e in s.events:
                        if e.id == id:
                            raise Error("event " + String(id) + " is defined twice")
                    var parent = -1
                    var once = False
                    var k = 2
                    while k < len(w):
                        if w[k] == "once":
                            once = True
                            k += 1
                        elif w[k] == "parent" and k + 1 < len(w):
                            var pid = _int(w[k + 1], "parent id")
                            for pi in range(len(s.events)):
                                if s.events[pi].id == pid:
                                    parent = pi
                            if parent < 0:
                                raise Error("parent " + String(pid) + " does not exist (a parent must be defined before its child)")
                            k += 2
                        else:
                            raise Error("unexpected `" + w[k] + "` after the event id")
                    s.events.append(Event(id, parent, once, List[Cond](), List[Act]()))
                    cur = len(s.events) - 1
                elif w[0] == "when" or w[0] == "do":
                    if cur < 0:
                        raise Error("`" + w[0] + "` before any `event`")
                    if len(w) < 2:
                        raise Error("`" + w[0] + "` needs a name")
                    if w[0] == "when":
                        var cond = s._cond(w)
                        s.events[cur].conds.append(cond^)
                    else:
                        var act = s._act(w)
                        s.events[cur].acts.append(act^)
                else:
                    raise Error("unknown line start `" + w[0] + "` (event, when, do)")
            except e:
                var who = ""
                if cur >= 0 and w[0] != "event":
                    who = "event " + String(s.events[cur].id) + ", "
                raise Error(at + who + String(e))
        for _ in range(len(s.events)):
            s.ran.append(False)
            s.held.append(False)
            s.fired_once.append(False)
        return s^

    def _cond(mut self, w: List[String]) raises -> Cond:
        var k = w[1]
        if k == "tick_mod":
            if len(w) != 3:
                raise Error("tick_mod needs one number")
            var n = _int(w[2], "divisor")
            if n < 1:
                raise Error("tick_mod divisor must be >= 1")
            return Cond.tick_mod(n)
        if k == "var":
            if len(w) != 5:
                raise Error("var needs <name> <op> <number>")
            guard case .some(op) = Cmp.parse(w[3]) else:
                raise Error("unknown comparison `" + w[3] + "`")
            var value = _int(w[4], "value")
            return Cond.compare(self._slot(w[2]), op, value)
        if k == "exists":
            if len(w) != 3:
                raise Error("exists needs a body handle")
            return Cond.exists(Int64(_int(w[2], "handle")))
        if k == "below":
            if len(w) != 4:
                raise Error("below needs <handle> <y>")
            return Cond.below(Int64(_int(w[2], "handle")), _num(w[3], "y"))
        if k == "on":
            if len(w) != 3:
                raise Error("on needs a signal name")
            return Cond.on(w[2])
        if k == "key" or k == "pressed":
            if len(w) != 3:
                raise Error(k + " needs an input name")
            return Cond.key(w[2], k == "pressed")
        if k == "touching":
            if len(w) != 4:
                raise Error("touching needs two body handles")
            var a = _int(w[2], "handle")
            var b = _int(w[3], "handle")
            if a == b:
                raise Error("touching needs two different bodies")
            return Cond.touching(Int64(a), Int64(b))
        raise Error("unknown condition `" + k + "` (tick_mod, var, exists, below, on, key, pressed, touching)")

    def _act(mut self, w: List[String]) raises -> Act:
        var k = w[1]
        if k == "add" or k == "set":
            if len(w) != 4:
                raise Error(k + " needs <name> <number>")
            var value = _int(w[3], "value")
            var slot = self._slot(w[2])
            return Act.add(slot, value) if k == "add" else Act.assign(slot, value)
        if k == "velocity" or k == "impulse":
            if len(w) != 6:
                raise Error(k + " needs <handle> <x> <y> <z>")
            var body = Int64(_int(w[2], "handle"))
            var v = Vec3(_num(w[3], "x"), _num(w[4], "y"), _num(w[5], "z"), 0)
            return Act.velocity(body, v) if k == "velocity" else Act.impulse(body, v)
        if k == "remove":
            if len(w) != 3:
                raise Error("remove needs a body handle")
            return Act.remove(Int64(_int(w[2], "handle")))
        if k == "emit":
            if len(w) != 3:
                raise Error("emit needs a signal name")
            return Act.emit(w[2])
        if k == "spawn_box":
            if len(w) != 10:
                raise Error("spawn_box needs <var> <x> <y> <z> <hx> <hy> <hz> <mass>")
            var hx = _num(w[6], "hx")
            var hy = _num(w[7], "hy")
            var hz = _num(w[8], "hz")
            var m = _num(w[9], "mass")
            if not (hx > 0 and hy > 0 and hz > 0) or not (m > 0):
                raise Error("spawn_box: half extents and mass must be > 0")
            var at = Vec3(_num(w[3], "x"), _num(w[4], "y"), _num(w[5], "z"), 0)
            return Act.spawn_box(self._slot(w[2]), at, Vec3(hx, hy, hz, 0), m)
        if k == "spawn_sphere":
            if len(w) != 8:
                raise Error("spawn_sphere needs <var> <x> <y> <z> <radius> <mass>")
            var r = _num(w[6], "radius")
            var m = _num(w[7], "mass")
            if not (r > 0) or not (m > 0):
                raise Error("spawn_sphere: radius and mass must be > 0")
            var at = Vec3(_num(w[3], "x"), _num(w[4], "y"), _num(w[5], "z"), 0)
            return Act.spawn_sphere(self._slot(w[2]), at, r, m)
        if k == "sound":
            if len(w) != 3:
                raise Error("sound needs a cue number")
            var cue = _int(w[2], "cue")
            if cue < 0:
                raise Error("sound: the cue number must be >= 0")
            return Act.sound(cue)
        if k == "scene":
            if len(w) != 3:
                raise Error("scene needs a scene name")
            for b in w[2].as_bytes():
                var ok = (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 45
                if not ok:
                    raise Error("scene: the name `" + w[2] + "` may only have letters, digits, `_` and `-`")
            return Act.scene(w[2])
        raise Error("unknown action `" + k + "` (add, set, velocity, impulse, remove, emit, spawn_box, spawn_sphere, sound, scene)")

    # ------------------------------------------------------------ running

    def take_sounds(mut self) -> List[Int]:
        """The cues `sound` actions asked for since the last call, in the order they ran; the list is then empty."""
        var out = self.sounds.copy()
        self.sounds.clear()
        return out^

    def _slot(mut self, name: String) -> Int:
        """The index of a variable, registered at 0 if new. Parsing puts it in the condition or action, so a tick does no
        name lookups (they made a sheet with one variable per event quadratic)."""
        for i in range(len(self.var_names)):
            if self.var_names[i] == name:
                return i
        self.var_names.append(name)
        self.var_values.append(0)
        return len(self.var_names) - 1

    def take_scene(mut self) -> String:
        """The scene a `scene` action asked for since the last call, or an empty string."""
        var out = self.next_scene.copy()
        self.next_scene = String()
        return out^

    def get(self, name: String) -> Int:
        for i in range(len(self.var_names)):
            if self.var_names[i] == name:
                return self.var_values[i]
        return 0

    def set_input(mut self, name: String, down: Bool):
        """The host reports an input (key, button, touch zone) before `step`. The sheet only reads this table."""
        for i in range(len(self.input_names)):
            if self.input_names[i] == name:
                self.input_down[i] = down
                return
        self.input_names.append(name)
        self.input_down.append(down)
        self.input_prev.append(False)

    def _input(self, name: String, edge: Bool) -> Bool:
        for i in range(len(self.input_names)):
            if self.input_names[i] == name:
                return self.input_down[i] and (not edge or not self.input_prev[i])
        return False

    def _signalled(self, name: String) -> Bool:
        for s in self.signals:
            if s == name:
                return True
        return False

    def _holds(self, c: Cond, world: EmbedWorld) raises -> Bool:
        match c:
            case .tick_mod(n):
                return self.tick % n == 0
            case .compare(slot, op, value):
                return op.holds(self.var_values[slot], value)
            case .exists(body):
                return world.is_alive(body)
            case .below(body, y):
                return world.is_alive(body) and world.state(body).pos[1] < y
            case .on(signal):
                return self._signalled(signal)
            case .key(name, edge):
                return self._input(name, edge)
            case .touching(a, b):
                return world.touching(a, b)

    def _is_target_of(self, name: String, idx: Int) -> Bool:
        for c in self.events[idx].conds:
            if case .on(signal) = c:
                if signal == name:
                    return True
        return False

    def _may_spawn(mut self) -> Bool:
        if self.spawned >= MAX_SPAWNS:
            self.spawn_cut += 1
            return False
        self.spawned += 1
        return True

    def step(mut self, mut world: EmbedWorld) raises:
        """One tick of the sheet: every event once, in order. Call once per physics tick, before or after the step."""
        self.signals = List[String]()
        for i in range(len(self.events)):
            self.ran[i] = False
            self.held[i] = False
        for i in range(len(self.events)):
            var ev = self.events[i].copy()
            if ev.once and self.fired_once[i]:
                continue
            if ev.parent >= 0 and not self.held[ev.parent]:
                continue
            var ok = True
            for c in ev.conds:
                if not self._holds(c, world):
                    ok = False
                    break
            if not ok:
                continue
            self.held[i] = True
            self.ran[i] = True
            self.fired_once[i] = True
            for a in ev.acts:
                match a:
                    case .add(slot, amount):
                        self.var_values[slot] += amount
                    case .assign(slot, value):
                        self.var_values[slot] = value
                    case .velocity(body, v):
                        if world.is_alive(body):
                            world.set_velocity(body, v, world.state(body).omega)
                    case .impulse(body, j):
                        if world.is_alive(body):
                            world.apply_impulse(body, j)
                    case .remove(body):
                        if world.is_alive(body):
                            world.remove(body)
                    case .spawn_box(slot, at, half, mass):
                        if self._may_spawn():
                            self.var_values[slot] = Int(world.add_box(at, half, mass, False))
                    case .spawn_sphere(slot, at, radius, mass):
                        if self._may_spawn():
                            self.var_values[slot] = Int(world.add_sphere(at, radius, mass, False))
                    case .sound(cue):
                        if len(self.sounds) >= MAX_PENDING_SOUNDS:
                            self.sound_cut += 1
                        else:
                            self.sounds.append(cue)
                    case .scene(name):
                        self.next_scene = name.copy()
                    case .emit(signal):
                        # a signal reaches events later in the sheet; for one that already ran this tick it is cut
                        for j in range(len(self.events)):
                            if self._is_target_of(signal, j) and self.ran[j]:
                                self.cut += 1
                        self.signals.append(signal.copy())
        for i in range(len(self.input_down)):
            self.input_prev[i] = self.input_down[i]
        self.tick += 1
