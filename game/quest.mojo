"""Quests made of stages, with failure, time limits, exclusive branches and a journal (ludens-engine #163).

ludens-core's `gameplay/objectives.mojo` counts events toward objectives with prerequisites; this module groups
objectives into quests and stages:

- A `QuestDef` is a list of `StageDef`. A stage has objectives (`ObjDef`: an event type counted to a target, optional
  or required, a localization key and a map marker id), fail events, fail conditions on world flags (`Cond`), an optional
  time limit in ticks and where to go next.
- A stage with no branches ends when every required objective is done, and the quest moves to `next` (-1 = the quest is
  complete). A stage with branches (`Branch`: objective index -> next stage) ends when the first branch objective is
  done: that branch is taken and the other branches are closed (they are recorded as closed in the journal).
- The quest fails when a fail event is posted, a fail condition holds at `check`, or the time limit runs out at `tick`.

`QuestLog.on_event(type, amount)`, `check(flags)` and `tick()` are the only inputs; they are processed in quest order,
then stage order, and every change is appended to `events` (started, stage, objective done, branch taken, completed,
failed) for the game to react to. State is plain integers: `to_bytes` / `load` go into `GameMode.save_state`, and a
replay that makes the same calls reaches the same `hash()`.

`journal()` is what a journal screen reads: per started quest its title key, status, the current stage's text key and
objectives with progress and marker, and the keys of the stages already passed. Text is looked up by the UI through the
string tables (ui/loc.mojo); this module stores keys only.

Standard library, game/narrative_cond.mojo and ludens-core's `Flags`."""
from diag.bytes import FNV_OFFSET
from gameplay.flow import Flags
from game.narrative_cond import Cond, all_hold, fnv, fnv_str, get_int, get_str, put_int, put_str


enum QuestStatus(Equatable, ImplicitlyCopyable, Writable):
    """Where a quest is; saved as `code()`."""

    case inactive
    case active
    case done
    case failed

    def code(self) -> Int:
        match self:
            case .inactive:
                return 0
            case .active:
                return 1
            case .done:
                return 2
            case .failed:
                return 3

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .inactive
            case 1:
                return .active
            case 2:
                return .done
            case 3:
                return .failed
            case _:
                raise Error(String("quest status ", code))



enum QuestEventKind(Equatable, ImplicitlyCopyable, Writable):
    """What a `QuestEvent` reports."""

    case started
    case stage  # entered stage `a`
    case objective  # objective `a` of stage `b` done
    case branch  # branch objective `a` taken, to stage `b`
    case done
    case failed  # `a`: QuestFail.event, QuestFail.cond or QuestFail.time



enum QuestFail(Equatable, ImplicitlyCopyable, Writable):
    """Why a quest failed; saved as `code()`."""

    case event
    case cond
    case time

    def code(self) -> Int:
        match self:
            case .event:
                return 0
            case .cond:
                return 1
            case .time:
                return 2

    @staticmethod
    def from_code(code: Int) raises -> Self:
        match code:
            case 0:
                return .event
            case 1:
                return .cond
            case 2:
                return .time
            case _:
                raise Error(String("quest failure ", code))


comptime _SAVE_MAGIC = 0x5154534C  # "LSTQ"
comptime _SAVE_VERSION = 1


@fieldwise_init
struct ObjDef(Copyable, Movable):
    var event_type: Int
    var target: Int
    var optional: Bool
    var key: String  # journal text
    var marker: Int  # map marker id, -1 = none


@fieldwise_init
struct Branch(Copyable, ImplicitlyCopyable, Movable):
    var objective: Int  # index into the stage's objectives
    var next: Int  # stage to go to, -1 = the quest is complete


struct StageDef(Copyable, Movable):
    var key: String
    var objectives: List[ObjDef]
    var branches: List[Branch]
    var next: Int  # without branches: the stage after this one, -1 = complete
    var fail_events: List[Int]
    var fail_conds: List[Cond]  # the quest fails when ALL of them hold (an empty list never fails)
    var time_limit: Int  # ticks, 0 = none

    def __init__(out self, key: String, next: Int = -1, time_limit: Int = 0):
        self.key = key
        self.objectives = List[ObjDef]()
        self.branches = List[Branch]()
        self.next = next
        self.fail_events = List[Int]()
        self.fail_conds = List[Cond]()
        self.time_limit = time_limit

    def objective(mut self, event_type: Int, target: Int, key: String, optional: Bool = False, marker: Int = -1) -> Int:
        self.objectives.append(ObjDef(event_type, target, optional, key, marker))
        return len(self.objectives) - 1

    def branch(mut self, objective: Int, next: Int):
        self.branches.append(Branch(objective, next))


struct QuestDef(Copyable, Movable):
    var name: String
    var key: String  # title in the journal
    var stages: List[StageDef]

    def __init__(out self, name: String, key: String):
        self.name = name
        self.key = key
        self.stages = List[StageDef]()

    def stage(mut self, var s: StageDef) -> Int:
        self.stages.append(s^)
        return len(self.stages) - 1


@fieldwise_init
struct QuestEvent(Copyable, ImplicitlyCopyable, Movable):
    var quest: Int
    var kind: QuestEventKind
    var a: Int
    var b: Int


struct _QState(Copyable, Movable):
    var status: QuestStatus
    var stage: Int
    var progress: List[Int]  # per objective of the current stage
    var left: Int  # ticks left of the stage's limit (0 = none)
    var passed: List[Int]  # stages already left, in order
    var closed: List[Int]  # branch objectives closed when another branch was taken (stage * 1024 + objective)
    var fail: Optional[QuestFail]  # once failed

    def __init__(out self):
        self.status = .inactive
        self.stage = -1
        self.progress = List[Int]()
        self.left = 0
        self.passed = List[Int]()
        self.closed = List[Int]()
        self.fail = None


@fieldwise_init
struct JournalObjective(Copyable, Movable):
    var key: String
    var progress: Int
    var target: Int
    var optional: Bool
    var done: Bool
    var marker: Int


struct JournalEntry(Copyable, Movable):
    var quest: Int
    var key: String
    var status: QuestStatus
    var stage_key: String  # the current stage, or the last one when done or failed
    var objectives: List[JournalObjective]
    var passed_keys: List[String]
    var ticks_left: Int

    def __init__(out self, quest: Int, key: String, status: QuestStatus, stage_key: String, ticks_left: Int):
        self.quest = quest
        self.key = key
        self.status = status
        self.stage_key = stage_key
        self.objectives = List[JournalObjective]()
        self.passed_keys = List[String]()
        self.ticks_left = ticks_left


struct QuestLog(Movable):
    var defs: List[QuestDef]
    var states: List[_QState]
    var events: List[QuestEvent]

    def __init__(out self):
        self.defs = List[QuestDef]()
        self.states = List[_QState]()
        self.events = List[QuestEvent]()

    def add(mut self, var q: QuestDef) raises -> Int:
        """Register a quest; raises on a stage or branch that points outside the quest, or a quest with no stage."""
        if len(q.stages) == 0:
            raise Error("QuestLog.add " + q.name + ": no stages")
        for s in range(len(q.stages)):
            ref st = q.stages[s]
            if st.next < -1 or st.next >= len(q.stages):
                raise Error("QuestLog.add " + q.name + ": stage " + String(s) + " next out of range")
            if st.time_limit < 0:
                raise Error("QuestLog.add " + q.name + ": negative time limit")
            for i in range(len(st.objectives)):
                if st.objectives[i].target < 1:
                    raise Error("QuestLog.add " + q.name + ": objective target must be >= 1")
            for i in range(len(st.branches)):
                var br = st.branches[i]
                if br.objective < 0 or br.objective >= len(st.objectives) or br.next < -1 or br.next >= len(q.stages):
                    raise Error("QuestLog.add " + q.name + ": stage " + String(s) + " branch out of range")
        self.defs.append(q^)
        self.states.append(_QState())
        return len(self.defs) - 1

    def find(self, name: String) -> Optional[Int]:
        for i in range(len(self.defs)):
            if self.defs[i].name == name:
                return i
        return None

    def status(self, q: Int) -> QuestStatus:
        return self.states[q].status

    def stage(self, q: Int) -> Int:
        return self.states[q].stage

    def progress(self, q: Int, objective: Int) -> Int:
        return self.states[q].progress[objective]

    def _enter(mut self, q: Int, stage: Int):
        ref s = self.states[q]
        if s.stage >= 0:
            s.passed.append(s.stage)
        if stage < 0:
            s.status = .done
            self.events.append(QuestEvent(q, .done, 0, 0))
            return
        ref st = self.defs[q].stages[stage]
        s.stage = stage
        s.progress = List[Int](length=len(st.objectives), fill=0)
        s.left = st.time_limit
        self.events.append(QuestEvent(q, .stage, stage, 0))

    def start(mut self, q: Int) -> Bool:
        """Start quest `q` at its first stage. False if it was started before (active, done or failed)."""
        if self.states[q].status != .inactive:
            return False
        self.states[q].status = .active
        self.events.append(QuestEvent(q, .started, 0, 0))
        self._enter(q, 0)
        return True

    def _fail(mut self, q: Int, why: QuestFail):
        self.states[q].status = .failed
        self.states[q].fail = why
        self.events.append(QuestEvent(q, .failed, why.code(), 0))

    def _required_done(self, q: Int) -> Bool:
        ref s = self.states[q]
        ref st = self.defs[q].stages[s.stage]
        for i in range(len(st.objectives)):
            if not st.objectives[i].optional and s.progress[i] < st.objectives[i].target:
                return False
        return True

    def on_event(mut self, event_type: Int, amount: Int = 1):
        """Count `amount` of `event_type` toward the objectives of every active quest's current stage; a fail event of a
        stage fails its quest first (the event is not counted there)."""
        for q in range(len(self.defs)):
            if self.states[q].status != .active:
                continue
            var stage = self.states[q].stage
            var failed = False
            for e in self.defs[q].stages[stage].fail_events:
                if e == event_type:
                    failed = True
            if failed:
                self._fail(q, .event)
                continue
            var n_obj = len(self.defs[q].stages[stage].objectives)
            var taken = -1
            for i in range(n_obj):
                ref od = self.defs[q].stages[stage].objectives[i]
                if od.event_type != event_type:
                    continue
                var before = self.states[q].progress[i]
                if before >= od.target:
                    continue
                var after = before + amount
                self.states[q].progress[i] = od.target if after > od.target else after
                if self.states[q].progress[i] >= od.target:
                    self.events.append(QuestEvent(q, .objective, i, stage))
                    if taken < 0:
                        for b in range(len(self.defs[q].stages[stage].branches)):
                            if self.defs[q].stages[stage].branches[b].objective == i:
                                taken = b
            ref st = self.defs[q].stages[stage]
            if len(st.branches) > 0:
                if taken >= 0:
                    var br = st.branches[taken]
                    for b in range(len(st.branches)):
                        if b != taken:
                            self.states[q].closed.append(stage * 1024 + st.branches[b].objective)
                    self.events.append(QuestEvent(q, .branch, br.objective, br.next))
                    self._enter(q, br.next)
            elif self._required_done(q):
                self._enter(q, st.next)

    def check(mut self, flags: Flags):
        """Fail every active quest whose current stage's fail conditions all hold."""
        for q in range(len(self.defs)):
            if self.states[q].status != .active:
                continue
            ref st = self.defs[q].stages[self.states[q].stage]
            if len(st.fail_conds) > 0 and all_hold(st.fail_conds, flags):
                self._fail(q, .cond)

    def tick(mut self):
        """One simulation tick of stage time limits: a stage whose limit runs out fails its quest."""
        for q in range(len(self.defs)):
            if self.states[q].status != .active or self.states[q].left <= 0:
                continue
            self.states[q].left -= 1
            if self.states[q].left == 0:
                self._fail(q, .time)

    def take_events(mut self) -> List[QuestEvent]:
        var out = self.events^
        self.events = List[QuestEvent]()
        return out^

    def is_closed(self, q: Int, stage: Int, objective: Int) -> Bool:
        for c in self.states[q].closed:
            if c == stage * 1024 + objective:
                return True
        return False

    def journal(self) -> List[JournalEntry]:
        """Every started quest, in registration order."""
        var out = List[JournalEntry]()
        for q in range(len(self.defs)):
            ref s = self.states[q]
            if s.status == .inactive:
                continue
            ref st = self.defs[q].stages[s.stage]
            var e = JournalEntry(q, self.defs[q].key, s.status, st.key, s.left)
            for i in range(len(st.objectives)):
                ref od = st.objectives[i]
                if s.status == .active and self.is_closed(q, s.stage, i):
                    continue
                e.objectives.append(JournalObjective(od.key, s.progress[i], od.target, od.optional, s.progress[i] >= od.target, od.marker))
            for p in s.passed:
                e.passed_keys.append(self.defs[q].stages[p].key)
            out.append(e^)
        return out^

    def to_bytes(self) -> List[UInt8]:
        """The state of every quest, by name (definitions are code and are not saved)."""
        var b = List[UInt8]()
        put_int(b, _SAVE_MAGIC)
        put_int(b, _SAVE_VERSION)
        put_int(b, len(self.defs))
        for q in range(len(self.defs)):
            ref s = self.states[q]
            put_str(b, self.defs[q].name)
            put_int(b, s.status.code())
            put_int(b, s.stage)
            put_int(b, s.left)
            put_int(b, s.fail.value().code() if s.fail else -1)
            for lst in [s.progress.copy(), s.passed.copy(), s.closed.copy()]:
                put_int(b, len(lst))
                for v in lst:
                    put_int(b, v)
        return b^

    def load(mut self, b: List[UInt8]) raises:
        """Restore the states written by `to_bytes` into the registered quests, matched by name. A saved quest that no
        longer exists is skipped; a registered one the save lacks stays inactive. Raises on a damaged buffer or a stage
        index the quest does not have."""
        var at = 0
        if get_int(b, at) != _SAVE_MAGIC or get_int(b, at) != _SAVE_VERSION:
            raise Error("QuestLog.load: not a quest save of version 1")
        for q in range(len(self.states)):
            self.states[q] = _QState()
        var n = get_int(b, at)
        for _ in range(n):
            var name = get_str(b, at)
            var s = _QState()
            s.status = QuestStatus.from_code(get_int(b, at))
            s.stage = get_int(b, at)
            s.left = get_int(b, at)
            var fail = get_int(b, at)
            s.fail = None if fail < 0 else Optional(QuestFail.from_code(fail))
            var lists = List[List[Int]]()
            for _ in range(3):
                var m = get_int(b, at)
                if m < 0 or m > 1 << 20:
                    raise Error("QuestLog.load: corrupt list")
                var l = List[Int]()
                for _ in range(m):
                    l.append(get_int(b, at))
                lists.append(l^)
            s.progress = lists[0].copy()
            s.passed = lists[1].copy()
            s.closed = lists[2].copy()
            guard case .some(q) = self.find(name) else:
                continue
            if s.stage >= len(self.defs[q].stages) or (s.stage >= 0 and len(s.progress) != len(self.defs[q].stages[s.stage].objectives)):
                raise Error("QuestLog.load: quest " + name + " saved at a stage it does not have")
            self.states[q] = s^

    def hash(self) -> UInt64:
        var h = FNV_OFFSET
        for q in range(len(self.defs)):
            ref s = self.states[q]
            h = fnv_str(h, self.defs[q].name)
            for v in [s.status.code(), s.stage, s.left, s.fail.value().code() if s.fail else -1]:
                h = fnv(h, UInt64(v))
            for lst in [s.progress.copy(), s.passed.copy(), s.closed.copy()]:
                h = fnv(h, UInt64(len(lst)))
                for v in lst:
                    h = fnv(h, UInt64(v))
        return h
