"""Relationships, affinity and reputation (ludens-engine #168): a value per character or faction, named tiers, decay,
and a log of why it moved.

- `Standing.subject(name, initial, lo, hi)` adds a character (affinity) or a faction (reputation). Values are fixed-point
  integers in thousandths (`FX` = 1000 is 1.0), clamped to [lo, hi], so every target computes the same numbers.
- `tier(name, at_least)` names the tiers, shared by every subject: a value is in the highest tier whose `at_least` it
  reaches (for example hostile -1000000, unfriendly -20000, neutral -5000, friendly 20000, devoted 60000).
- `change(subject, delta, source, tick)` moves a value; the change goes in the history with its source text, and a
  change that crosses a tier boundary appends a `TierEvent` (old tier, new tier) that dialogue conditions and barks read.
- `decay(per_tick, toward, every)`: every `every` ticks each value moves `per_tick` toward its subject's `toward`
  (`tick()` applies it; a decay step is logged with source "decay" and can cross tiers too).
- `to_flags(flags)` writes each subject's value and tier into ludens-core `Flags` named `standing.<name>` and
  `standing.<name>.tier`, so a `Cond` in a dialogue choice or a bark rule can test them.

The history keeps the last `history_cap` entries (oldest dropped first, counted in `history_dropped`). State is plain
integers: `to_bytes` / `load` go into `GameMode.save_state`; the same calls give the same `hash()`.

Standard library, game/narrative_cond.mojo and ludens-core's `Flags`."""
from diag.bytes import FNV_OFFSET
from gameplay.flow import FlagKind, Flags
from game.narrative_cond import fnv, fnv_str, get_int, get_str, put_int, put_str

comptime FX = 1000

comptime _SAVE_MAGIC = 0x4454534C  # "LSTD"
comptime _SAVE_VERSION = 1


@fieldwise_init
struct HistoryEntry(Copyable, Movable):
    var subject: Int
    var delta: Int  # applied, after clamping
    var value: Int  # after the change
    var source: String
    var tick: Int


@fieldwise_init
struct TierEvent(Copyable, ImplicitlyCopyable, Movable):
    var subject: Int
    var old_tier: Int
    var new_tier: Int
    var tick: Int


struct _Subject(Copyable, Movable):
    var name: String
    var value: Int
    var lo: Int
    var hi: Int
    var toward: Int  # where decay pulls

    def __init__(out self, name: String, value: Int, lo: Int, hi: Int):
        self.name = name
        self.value = value
        self.lo = lo
        self.hi = hi
        self.toward = value


struct Standing(Movable):
    var subjects: List[_Subject]
    var tier_names: List[String]
    var tier_floor: List[Int]  # ascending
    var history: List[HistoryEntry]
    var history_cap: Int
    var history_dropped: Int
    var events: List[TierEvent]
    var decay_step: Int  # per decay, 0 = none
    var decay_every: Int
    var now: Int  # ticks seen by `tick`

    def __init__(out self, history_cap: Int = 256):
        self.subjects = List[_Subject]()
        self.tier_names = List[String]()
        self.tier_floor = List[Int]()
        self.history = List[HistoryEntry]()
        self.history_cap = history_cap
        self.history_dropped = 0
        self.events = List[TierEvent]()
        self.decay_step = 0
        self.decay_every = 1
        self.now = 0

    def subject(mut self, name: String, initial: Int = 0, lo: Int = -100 * FX, hi: Int = 100 * FX) raises -> Int:
        if lo > hi or initial < lo or initial > hi:
            raise Error("Standing.subject " + name + ": needs lo <= initial <= hi")
        if self.find(name) is not None:
            raise Error("Standing.subject " + name + ": already added")
        self.subjects.append(_Subject(name, initial, lo, hi))
        return len(self.subjects) - 1

    def find(self, name: String) -> Optional[Int]:
        for i in range(len(self.subjects)):
            if self.subjects[i].name == name:
                return i
        return None

    def tier(mut self, name: String, at_least: Int) raises:
        """Add a tier; tiers must be added in ascending `at_least`."""
        if len(self.tier_floor) > 0 and at_least <= self.tier_floor[len(self.tier_floor) - 1]:
            raise Error("Standing.tier " + name + ": tiers go in ascending order")
        self.tier_names.append(name)
        self.tier_floor.append(at_least)

    def decay(mut self, per_tick: Int, every: Int = 1) raises:
        if per_tick < 0 or every < 1:
            raise Error("Standing.decay: per_tick >= 0 and every >= 1")
        self.decay_step = per_tick
        self.decay_every = every

    def set_toward(mut self, subject: Int, value: Int):
        self.subjects[subject].toward = value

    def value(self, subject: Int) -> Int:
        return self.subjects[subject].value

    def tier_of_value(self, v: Int) -> Int:
        """The tier index of a value; -1 below the lowest tier or with no tiers."""
        var t = -1
        for i in range(len(self.tier_floor)):
            if v >= self.tier_floor[i]:
                t = i
        return t

    def tier_index(self, subject: Int) -> Int:
        return self.tier_of_value(self.subjects[subject].value)

    def tier_name(self, subject: Int) -> String:
        var t = self.tier_index(subject)
        return self.tier_names[t] if t >= 0 else String()

    def _set(mut self, subject: Int, target: Int, source: String, tick: Int):
        ref s = self.subjects[subject]
        var v = s.hi if target > s.hi else (s.lo if target < s.lo else target)
        var d = v - s.value
        if d == 0:
            return
        var t0 = self.tier_of_value(s.value)
        s.value = v
        if len(self.history) >= self.history_cap and self.history_cap > 0:
            _ = self.history.pop(0)
            self.history_dropped += 1
        if self.history_cap > 0:
            self.history.append(HistoryEntry(subject, d, v, source, tick))
        var t1 = self.tier_of_value(v)
        if t1 != t0:
            self.events.append(TierEvent(subject, t0, t1, tick))

    def change(mut self, subject: Int, delta: Int, source: String, tick: Int) raises:
        """Move a value by `delta` (thousandths), clamped to the subject's range, logged with `source`."""
        if subject < 0 or subject >= len(self.subjects):
            raise Error("Standing.change: no subject " + String(subject))
        self._set(subject, self.subjects[subject].value + delta, source, tick)

    def tick(mut self):
        """One simulation tick: every `decay_every` ticks each value moves `decay_step` toward its `toward`."""
        self.now += 1
        if self.decay_step == 0 or self.now % self.decay_every != 0:
            return
        for i in range(len(self.subjects)):
            var v = self.subjects[i].value
            var to = self.subjects[i].toward
            if v > to:
                self._set(i, max(to, v - self.decay_step), "decay", self.now)
            elif v < to:
                self._set(i, min(to, v + self.decay_step), "decay", self.now)

    def take_events(mut self) -> List[TierEvent]:
        var out = self.events^
        self.events = List[TierEvent]()
        return out^

    def why(self, subject: Int) -> List[HistoryEntry]:
        """The kept history of one subject, oldest first."""
        var out = List[HistoryEntry]()
        for i in range(len(self.history)):
            if self.history[i].subject == subject:
                out.append(self.history[i].copy())
        return out^

    def to_flags(self, mut flags: Flags) raises:
        """`standing.<name>` (fixed-point) and `standing.<name>.tier` (int, -1 below every tier) for every subject."""
        for i in range(len(self.subjects)):
            var base = "standing." + self.subjects[i].name
            flags.set(flags.declare(base, FlagKind.fixed), self.subjects[i].value)
            flags.set(flags.declare(base + ".tier", FlagKind.int), self.tier_index(i))

    def to_bytes(self) -> List[UInt8]:
        var b = List[UInt8]()
        put_int(b, _SAVE_MAGIC)
        put_int(b, _SAVE_VERSION)
        put_int(b, self.now)
        put_int(b, self.history_dropped)
        put_int(b, len(self.subjects))
        for i in range(len(self.subjects)):
            put_str(b, self.subjects[i].name)
            put_int(b, self.subjects[i].value)
            put_int(b, self.subjects[i].toward)
        put_int(b, len(self.history))
        for i in range(len(self.history)):
            ref e = self.history[i]
            put_str(b, self.subjects[e.subject].name)
            put_int(b, e.delta)
            put_int(b, e.value)
            put_str(b, e.source)
            put_int(b, e.tick)
        return b^

    def load(mut self, b: List[UInt8]) raises:
        """Values, decay targets and history by subject name; a saved subject that no longer exists is skipped. Values
        are clamped to the current range."""
        var at = 0
        if get_int(b, at) != _SAVE_MAGIC or get_int(b, at) != _SAVE_VERSION:
            raise Error("Standing.load: not a standing save of version 1")
        self.now = get_int(b, at)
        self.history_dropped = get_int(b, at)
        var n = get_int(b, at)
        for _ in range(n):
            var name = get_str(b, at)
            var v = get_int(b, at)
            var to = get_int(b, at)
            if case .some(i) = self.find(name):
                ref s = self.subjects[i]
                s.value = s.hi if v > s.hi else (s.lo if v < s.lo else v)
                s.toward = to
        self.history = List[HistoryEntry]()
        var m = get_int(b, at)
        for _ in range(m):
            var name = get_str(b, at)
            var d = get_int(b, at)
            var v = get_int(b, at)
            var src = get_str(b, at)
            var t = get_int(b, at)
            if case .some(i) = self.find(name):
                self.history.append(HistoryEntry(i, d, v, src, t))
        self.events = List[TierEvent]()

    def hash(self) -> UInt64:
        var h = fnv(FNV_OFFSET, UInt64(self.now))
        for i in range(len(self.subjects)):
            h = fnv_str(h, self.subjects[i].name)
            h = fnv(h, UInt64(self.subjects[i].value))
            h = fnv(h, UInt64(self.subjects[i].toward))
        for i in range(len(self.history)):
            ref e = self.history[i]
            h = fnv(h, UInt64(e.subject))
            h = fnv(h, UInt64(e.delta))
            h = fnv_str(h, e.source)
            h = fnv(h, UInt64(e.tick))
        return h
