"""Tutorials and contextual hints, each shown once and remembered in the save (ludens-engine #145).

A hint is a localization key, a priority, the world-flag conditions under which it applies (`Cond`, game/narrative_cond.mojo)
and how many ticks the conditions must hold before it shows (so a player who already does the right thing is not told).
`HintBook.tick(flags, tick)` returns the hint to show now, or None: the highest-priority hint not yet shown whose
conditions have held for its delay, at most one every `gap` ticks. `shown(id)` once the player has seen it (or
`dismiss(id)` to mark it without showing); `disabled` turns all hints off (an options toggle).

What was shown is saved by key (`to_bytes` / `load`), so a hint the player saw in one session stays seen in the next
(and in a new game when the game copies the bytes into its profile). The same flags and ticks give the same hints.

Standard library and game/narrative_cond.mojo."""
from diag.bytes import FNV_OFFSET
from gameplay.flow import Flags
from game.narrative_cond import Cond, all_hold, fnv, fnv_str, get_int, get_str, put_int, put_str

comptime _SAVE_MAGIC = 0x544E484C  # "LHNT"
comptime _SAVE_VERSION = 1


struct Hint(Copyable, Movable):
    var key: String
    var priority: Int
    var conds: List[Cond]
    var delay: Int  # ticks the conditions must hold
    var seen: Bool
    var held: Int  # ticks the conditions have held in a row

    def __init__(out self, key: String, priority: Int, var conds: List[Cond], delay: Int):
        self.key = key
        self.priority = priority
        self.conds = conds^
        self.delay = delay
        self.seen = False
        self.held = 0


struct HintBook(Movable):
    var hints: List[Hint]
    var gap: Int  # ticks between two hints
    var last: Int  # tick of the last hint shown, -1 = none
    var disabled: Bool

    def __init__(out self, gap: Int = 600):
        self.hints = List[Hint]()
        self.gap = gap
        self.last = -1
        self.disabled = False

    def add(mut self, key: String, priority: Int, var conds: List[Cond], delay: Int = 0) raises -> Int:
        for h in self.hints:
            if h.key == key:
                raise Error("HintBook.add: " + key + " twice")
        if delay < 0:
            raise Error("HintBook.add " + key + ": negative delay")
        self.hints.append(Hint(key, priority, conds^, delay))
        return len(self.hints) - 1

    def tick(mut self, flags: Flags, tick: Int) -> Optional[Int]:
        """The hint to show this tick, or None."""
        for i in range(len(self.hints)):
            if not self.hints[i].seen and all_hold(self.hints[i].conds, flags):
                self.hints[i].held += 1
            else:
                self.hints[i].held = 0
        if self.disabled or (self.last >= 0 and tick - self.last < self.gap):
            return None
        var best = Optional[Int]()
        for i in range(len(self.hints)):
            ref h = self.hints[i]
            if h.seen or h.held <= h.delay:
                continue
            if best is None or h.priority > self.hints[best.value()].priority:
                best = i
        if case .some(shown) = best:
            self.last = tick
            self.hints[shown].seen = True
        return best

    def dismiss(mut self, id: Int):
        self.hints[id].seen = True

    def seen_count(self) -> Int:
        var n = 0
        for h in self.hints:
            if h.seen:
                n += 1
        return n

    def to_bytes(self) -> List[UInt8]:
        var b = List[UInt8]()
        put_int(b, _SAVE_MAGIC)
        put_int(b, _SAVE_VERSION)
        put_int(b, 1 if self.disabled else 0)
        put_int(b, self.seen_count())
        for h in self.hints:
            if h.seen:
                put_str(b, h.key)
        return b^

    def load(mut self, b: List[UInt8]) raises:
        """Seen hints by key; a key no longer in the book is skipped."""
        var at = 0
        if get_int(b, at) != _SAVE_MAGIC or get_int(b, at) != _SAVE_VERSION:
            raise Error("HintBook.load: not a hint save of version 1")
        self.disabled = get_int(b, at) != 0
        var n = get_int(b, at)
        for i in range(len(self.hints)):
            self.hints[i].seen = False
            self.hints[i].held = 0
        for _ in range(n):
            var k = get_str(b, at)
            for i in range(len(self.hints)):
                if self.hints[i].key == k:
                    self.hints[i].seen = True
        self.last = -1

    def hash(self) -> UInt64:
        var h = fnv(FNV_OFFSET, UInt64(self.last))
        h = fnv(h, UInt64(1 if self.disabled else 0))
        for x in self.hints:
            h = fnv_str(h, x.key)
            h = fnv(h, UInt64(1 if x.seen else 0))
            h = fnv(h, UInt64(x.held))
        return h
