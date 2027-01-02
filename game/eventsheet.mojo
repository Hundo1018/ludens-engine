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
      when in boss angry          the state machine `boss` is in its state `angry`
      do enter boss calm          put `boss` in its state `calm` now

    machine boss                  a state machine (T30): its states, then its transitions (none yet: it does nothing)
      state patrol                the first state is where it starts
      state angry
      state phase2
      go patrol angry when var hp < 80     leave `patrol` for `angry` in a tick where the condition holds
      go angry phase2 when var hp < 50     (any condition of the table above, `in` included)
      go angry patrol when on calm

`Sheet.hit(line)` says whether a sheet line ran in the latest step (an `event` header whose conditions held, a `go`
line whose transition was taken): the editor stops play on it (a breakpoint).

An event runs when all its `when` lines hold (none = always). The tables of conditions and actions are fixed: each
action is one call on `EmbedWorld` or on the sheet's own variables, and a sheet has no other way out (no host calls, no
files, no network), which is what lets it ship in a game that must not download code. `sound` is no exception: it only
appends a number to a list the host reads; which sound that number means, and whether one plays, is the host's.
`scene` likewise only records a name (letters, digits, `_` and `-`: it cannot be a path); loading is the host's.

Bounded: every event runs at most once per tick, signals are seen in the same tick by events later in the sheet, and an
`emit` for an event that already ran this tick is dropped and counted in `cut` (a chain A -> B -> A stops at once and
is reported, it cannot loop). The worst case per tick is one evaluation of every event. Variables are integers (no
float drift); positions and velocities are the world's.

State machines step after the events of a tick, in sheet order, so they see the variables and signals of that tick. A
machine takes at most one transition per tick: the first `go` line from its current state whose condition holds. An
event's `when in` therefore sees the state the machine was in at the end of the previous tick. States are flat (no
states inside states); state and machine names are single words.

An action on a body that is gone does nothing (a sheet may outlive the objects it names).

Errors in a sheet name the event or the line: unknown condition or action, wrong argument count, a number that is not
one, a parent that does not exist or comes later, a duplicate event id."""
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3

from game.narrative_cond import Cmp
from game.sheet_vocab import ACTIONS, CONDITIONS, action, condition, word_list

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
    case in_state(Int)  # index into Sheet.refs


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
    case enter(Int)  # index into Sheet.refs


@fieldwise_init
struct Event(Copyable, Movable):
    var id: Int
    var parent: Int  # index into Sheet.events, -1 = none
    var once: Bool
    var conds: List[Cond]
    var acts: List[Act]
    var line: Int  # sheet line of the `event` header (1-based), for a breakpoint (`Sheet.hit`)


@fieldwise_init
struct Transition(Copyable, Movable):
    """One `go <from> <to> when <condition>` line; the states are indices into `Machine.states`."""
    var src: Int
    var dst: Int
    var cond: Cond
    var line: Int  # sheet line (1-based)


@fieldwise_init
struct Machine(Copyable, Movable):
    """A state machine of a sheet: flat states, transitions `go <from> <to> when <condition>` tried in order."""
    var name: String
    var states: List[String]
    var transitions: List[Transition]  # tried in this order
    var current: Int  # index into states
    var changed_tick: Int  # the tick of the latest transition or `enter`, -1 = none yet
    var last_go: Optional[Int]  # index into transitions: the one taken in the latest tick that took one

    def state_index(self, name: String) -> Optional[Int]:
        for i in range(len(self.states)):
            if self.states[i] == name:
                return i
        return None

    def state(self) -> String:
        return self.states[self.current].copy() if self.current >= 0 and self.current < len(self.states) else String()


@fieldwise_init
struct StateRef(Copyable, Movable):
    """The `<machine> <state>` of an `in` or `enter` word; the indices are known once the whole sheet is read."""
    var machine_name: String
    var state_name: String
    var line: Int  # 1-based
    var machine: Int
    var state: Int


def _name_ok(n: String) -> Bool:
    """A machine or state name: one word, no `#` and no `@` (those mean a comment and a body)."""
    return n.byte_length() > 0 and "#" not in n and not n.startswith("@")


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


def _point(w: List[String], at: Int) raises -> Vec3:
    return Vec3(_num(w[at], "x"), _num(w[at + 1], "y"), _num(w[at + 2], "z"), 0)


def _words(line: String) -> List[String]:
    var out = List[String]()
    for w in line.split(" "):
        var s = String(w.strip())
        if s.byte_length() > 0:
            out.append(s)
    return out^


struct Sheet(Copyable, Movable):
    var events: List[Event]
    var machines: List[Machine]
    var refs: List[StateRef]  # one per `in` / `enter`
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
        self.machines = List[Machine]()
        self.refs = List[StateRef]()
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
        var mcur = -1  # the machine whose `state` and `go` lines follow, -1 inside an event
        var lines = List(text.split("\n"))
        for ln in range(len(lines)):
            var raw = String(lines[ln])
            var w = _words(String(raw[byte = : raw.find("#").or_else(raw.byte_length())]))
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
                    s.events.append(Event(id, parent, once, List[Cond](), List[Act](), ln + 1))
                    cur = len(s.events) - 1
                    mcur = -1
                elif w[0] == "machine":
                    if len(w) != 2 or not _name_ok(w[1]):
                        raise Error("`machine` needs one name")
                    for m in s.machines:
                        if m.name == w[1]:
                            raise Error("machine " + w[1] + " is defined twice")
                    s.machines.append(Machine(w[1], List[String](), List[Transition](), 0, -1, None))
                    mcur = len(s.machines) - 1
                    cur = -1
                elif w[0] == "state":
                    if mcur < 0:
                        raise Error("`state` outside a `machine`")
                    if len(w) != 2 or not _name_ok(w[1]):
                        raise Error("`state` needs one name")
                    if s.machines[mcur].state_index(w[1]) is not None:
                        raise Error("state " + w[1] + " is defined twice")
                    s.machines[mcur].states.append(w[1])
                elif w[0] == "go":
                    if mcur < 0:
                        raise Error("`go` outside a `machine`")
                    if len(w) < 5 or w[3] != "when":
                        raise Error("`go` needs <from> <to> when <condition>")
                    for k in range(1, 3):
                        if s.machines[mcur].state_index(w[k]) is None:
                            raise Error("go: state `" + w[k] + "` is not a state of " + s.machines[mcur].name + " (states come before transitions)")
                    var fi = s.machines[mcur].state_index(w[1]).value()
                    var ti = s.machines[mcur].state_index(w[2]).value()
                    if fi == ti:
                        raise Error("go: from and to are the same state")
                    var cw = List[String]()
                    cw.append("when")
                    for k in range(4, len(w)):
                        cw.append(w[k])
                    var c = s._cond(cw, ln + 1)
                    s.machines[mcur].transitions.append(Transition(fi, ti, c^, ln + 1))
                elif w[0] == "when" or w[0] == "do":
                    if cur < 0:
                        raise Error("`" + w[0] + "` before any `event`" if mcur < 0 else "`" + w[0] + "` inside a machine (a machine has `state` and `go` lines)")
                    if len(w) < 2:
                        raise Error("`" + w[0] + "` needs a name")
                    if w[0] == "when":
                        var cond = s._cond(w, ln + 1)
                        s.events[cur].conds.append(cond^)
                    else:
                        var act = s._act(w, ln + 1)
                        s.events[cur].acts.append(act^)
                else:
                    raise Error("unknown line start `" + w[0] + "` (event, when, do, machine, state, go)")
            except e:
                var who = ""
                if cur >= 0 and w[0] != "event":
                    who = "event " + String(s.events[cur].id) + ", "
                elif mcur >= 0 and w[0] != "machine":
                    who = "machine " + s.machines[mcur].name + ", "
                raise Error(at + who + String(e))
        s._resolve_refs()
        for _ in range(len(s.events)):
            s.ran.append(False)
            s.held.append(False)
            s.fired_once.append(False)
        return s^

    def _cond(mut self, w: List[String], line: Int) raises -> Cond:
        guard case .some(word) = condition(w[1]) else:
            raise Error("unknown condition `" + w[1] + "` (" + word_list(materialize[CONDITIONS]()) + ")")
        if len(w) != word.args() + 2:
            raise Error(String(word.word) + " needs " + String(word.needs))
        match word.kind:
            case .tick_mod:
                var n = _int(w[2], "divisor")
                if n < 1:
                    raise Error("tick_mod divisor must be >= 1")
                return Cond.tick_mod(n)
            case .compare:
                guard case .some(op) = Cmp.parse(w[3]) else:
                    raise Error("unknown comparison `" + w[3] + "`")
                var value = _int(w[4], "value")
                return Cond.compare(self._slot(w[2]), op, value)
            case .exists:
                return Cond.exists(Int64(_int(w[2], "handle")))
            case .below:
                return Cond.below(Int64(_int(w[2], "handle")), _num(w[3], "y"))
            case .on:
                return Cond.on(w[2])
            case .key:
                return Cond.key(w[2], False)
            case .pressed:
                return Cond.key(w[2], True)
            case .touching:
                var a = _int(w[2], "handle")
                var b = _int(w[3], "handle")
                if a == b:
                    raise Error("touching needs two different bodies")
                return Cond.touching(Int64(a), Int64(b))
            case .in_state:
                return Cond.in_state(self._ref(w[2], w[3], line))

    def _act(mut self, w: List[String], line: Int) raises -> Act:
        guard case .some(word) = action(w[1]) else:
            raise Error("unknown action `" + w[1] + "` (" + word_list(materialize[ACTIONS]()) + ")")
        if len(w) != word.args() + 2:
            raise Error(String(word.word) + " needs " + String(word.needs))
        match word.kind:
            case .add:
                var amount = _int(w[3], "value")
                return Act.add(self._slot(w[2]), amount)
            case .assign:
                var value = _int(w[3], "value")
                return Act.assign(self._slot(w[2]), value)
            case .velocity:
                return Act.velocity(Int64(_int(w[2], "handle")), _point(w, 3))
            case .impulse:
                return Act.impulse(Int64(_int(w[2], "handle")), _point(w, 3))
            case .remove:
                return Act.remove(Int64(_int(w[2], "handle")))
            case .emit:
                return Act.emit(w[2])
            case .spawn_box:
                var hx = _num(w[6], "hx")
                var hy = _num(w[7], "hy")
                var hz = _num(w[8], "hz")
                var m = _num(w[9], "mass")
                if not (hx > 0 and hy > 0 and hz > 0) or not (m > 0):
                    raise Error("spawn_box: half extents and mass must be > 0")
                var at = _point(w, 3)
                return Act.spawn_box(self._slot(w[2]), at, Vec3(hx, hy, hz, 0), m)
            case .spawn_sphere:
                var r = _num(w[6], "radius")
                var m = _num(w[7], "mass")
                if not (r > 0) or not (m > 0):
                    raise Error("spawn_sphere: radius and mass must be > 0")
                var at = _point(w, 3)
                return Act.spawn_sphere(self._slot(w[2]), at, r, m)
            case .sound:
                var cue = _int(w[2], "cue")
                if cue < 0:
                    raise Error("sound: the cue number must be >= 0")
                return Act.sound(cue)
            case .scene:
                for b in w[2].as_bytes():
                    var ok = (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 45
                    if not ok:
                        raise Error("scene: the name `" + w[2] + "` may only have letters, digits, `_` and `-`")
                return Act.scene(w[2])
            case .enter:
                return Act.enter(self._ref(w[2], w[3], line))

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

    def _ref(mut self, machine: String, state: String, line: Int) -> Int:
        """The index in `refs` of a new, not yet resolved reference."""
        self.refs.append(StateRef(machine, state, line, -1, -1))
        return len(self.refs) - 1

    def _resolve_refs(mut self) raises:
        """After parsing, when every machine is known: the machine and state index of each reference. The error names the
        reference's line."""
        for r in range(len(self.refs)):
            var at = "line " + String(self.refs[r].line) + ": "
            guard case .some(m) = self.machine(self.refs[r].machine_name) else:
                raise Error(at + "no machine `" + self.refs[r].machine_name + "` in this sheet")
            guard case .some(i) = self.machines[m].state_index(self.refs[r].state_name) else:
                raise Error(at + "`" + self.refs[r].state_name + "` is not a state of " + self.machines[m].name)
            self.refs[r].machine = m
            self.refs[r].state = i

    def take_numbers(mut self, other: Sheet) raises:
        """Go on with the numbers of `other`, a parse of the same sheet in which only numbers differ (a data table was
        tuned while it runs, #119). Variables, states, `once` events that ran and held inputs stay. Call between two `step`s."""
        var same = len(self.events) == len(other.events) and len(self.machines) == len(other.machines)
        same = same and self.var_names == other.var_names and len(self.refs) == len(other.refs)
        if same:
            for i in range(len(self.machines)):
                same = same and self.machines[i].name == other.machines[i].name and self.machines[i].states == other.machines[i].states
                same = same and len(self.machines[i].transitions) == len(other.machines[i].transitions)
        if not same:
            raise Error("the sheets differ in more than numbers")
        self.events = other.events.copy()
        for i in range(len(self.machines)):
            self.machines[i].transitions = other.machines[i].transitions.copy()

    def machine(self, name: String) -> Optional[Int]:
        """The index of machine `name` in `machines`."""
        for i in range(len(self.machines)):
            if self.machines[i].name == name:
                return i
        return None

    def take_scene(mut self) -> String:
        """The scene a `scene` action asked for since the last call, or an empty string."""
        var out = self.next_scene.copy()
        self.next_scene = String()
        return out^

    def hit(self, line: Int) -> Bool:
        """Whether sheet line `line` (1-based) ran in the latest `step`: the `event` header of an event whose conditions
        held, or a `go` line whose transition was taken. A debugger stops play on it (a breakpoint); any other line never
        hits."""
        if self.tick == 0:
            return False
        for i in range(len(self.events)):
            if self.events[i].line == line:
                return self.ran[i]
        for m in self.machines:
            if m.changed_tick != self.tick - 1:
                continue
            if case .some(t) = m.last_go:
                if m.transitions[t].line == line:
                    return True
        return False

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
            case .in_state(ref_at):
                ref r = self.refs[ref_at]
                return self.machines[r.machine].current == r.state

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
                    case .enter(ref_at):
                        var mi = self.refs[ref_at].machine
                        var to = self.refs[ref_at].state
                        if self.machines[mi].current != to:
                            self.machines[mi].current = to
                            self.machines[mi].changed_tick = self.tick
                            self.machines[mi].last_go = None
        for m in range(len(self.machines)):
            var cur = self.machines[m].current
            for t in range(len(self.machines[m].transitions)):
                if self.machines[m].transitions[t].src != cur:
                    continue
                if self._holds(self.machines[m].transitions[t].cond, world):
                    self.machines[m].current = self.machines[m].transitions[t].dst
                    self.machines[m].changed_tick = self.tick
                    self.machines[m].last_go = t
                    break
        for i in range(len(self.input_down)):
            self.input_prev[i] = self.input_down[i]
        self.tick += 1
