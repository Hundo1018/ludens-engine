"""Game feel on the fixed step (ludens-engine #143): hitstop, time scale and rumble patterns timed to events.

`TimeControl` sits between the host's real ticks and the game's simulation ticks. A game keeps counting real ticks the way
it does now (`world.ticks_due(frame_dt)`), and asks `TimeControl.advance(real)` how many simulation ticks to run for them:

- hitstop: `hitstop(n)` swallows the next `n` real ticks (no simulation tick runs). Several hits keep the longest freeze.
- time scale: `set_scale(num, den)` runs `num` simulation ticks per `den` real ticks, spread evenly by an integer
  remainder (Bresenham), so `num = 1, den = 4` runs every fourth real tick and `num = 2, den = 1` runs two per real tick.
- `slow_motion(num, den, n)`: that scale for the next `n` real ticks, then back to the base scale.

The simulation's `dt` never changes: a scale only changes how many ticks run, so a replay that records the same calls
(they come from game events, which are game state) runs the same ticks, on every target, at any frame rate. For several
groups with their own time (the world slowed, the player at full speed), keep one `TimeControl` per group. ludens-core's
`gameplay/combat.mojo` `HitStop` freezes single owners (attacker and target) instead of the whole world.

`alpha(real_alpha)` is the interpolation factor between the last two simulation states, so rendering stays smooth at a
low scale: 0 while frozen, otherwise the remainder and the real tick's fraction in units of one simulation tick.

`Rumbler` holds named vibration patterns (`[ms, strength, ms, strength, ...]`, platform/haptics.mojo `vibrate_wave`
limits) and plays them for game events: `trigger(id)` queues the pattern after its delay in real ticks, with a cooldown
that drops a trigger inside it (counted in `dropped`). `tick()` advances one real tick; `take()` hands the due patterns to
the host, which is what `GameMode.haptics` returns. Delays count real ticks, so a rumble set to start after a hitstop
starts when the freeze ends whatever the time scale. `strength_pct` scales every strength (0 = no rumble at all).

Screen shake is `game/camera_shake.mojo`: step it once per real tick with the tick's `dt` and it is the same for the same
seed. Standard library and platform/haptics.mojo limits only."""
from platform.haptics import MAX_PATTERN, MAX_VIBRATE_MS

comptime MAX_SCALE = 8  # at most 8 simulation ticks per real tick


struct TimeControl(Copyable, Movable):
    var num: Int  # simulation ticks ...
    var den: Int  # ... per this many real ticks
    var base_num: Int  # the scale `slow_motion` returns to
    var base_den: Int
    var acc: Int  # remainder, 0 .. den - 1
    var hold: Int  # real ticks of hitstop left
    var timed: Int  # real ticks of `slow_motion` left (0 = none)
    var real_ticks: UInt64  # real ticks seen
    var sim_ticks: UInt64  # simulation ticks handed out

    def __init__(out self):
        self.num = 1
        self.den = 1
        self.base_num = 1
        self.base_den = 1
        self.acc = 0
        self.hold = 0
        self.timed = 0
        self.real_ticks = 0
        self.sim_ticks = 0

    @staticmethod
    def _check(num: Int, den: Int) raises:
        if den < 1 or num < 0 or num > MAX_SCALE * den:
            raise Error("TimeControl: scale " + String(num) + "/" + String(den) + " outside 0 .. " + String(MAX_SCALE))

    def set_scale(mut self, num: Int, den: Int) raises:
        """The base scale: `num` simulation ticks per `den` real ticks (0 / 1 pauses). Ends a `slow_motion`. The remainder
        is kept in proportion, so changing the scale does not skip or repeat a tick."""
        Self._check(num, den)
        self.acc = self.acc * den // self.den
        self.num = num
        self.den = den
        self.base_num = num
        self.base_den = den
        self.timed = 0

    def slow_motion(mut self, num: Int, den: Int, real_ticks: Int) raises:
        """`num / den` for the next `real_ticks` real ticks, then the base scale again. A new call replaces a running one."""
        Self._check(num, den)
        if real_ticks <= 0:
            return
        self.acc = self.acc * den // self.den
        self.num = num
        self.den = den
        self.timed = real_ticks

    def hitstop(mut self, real_ticks: Int):
        """Freeze the simulation for the next `real_ticks` real ticks; a longer freeze already running is kept."""
        if real_ticks > self.hold:
            self.hold = real_ticks

    def frozen(self) -> Bool:
        return self.hold > 0

    def _one(mut self) -> Int:
        self.real_ticks += 1
        var n = 0
        if self.hold > 0:
            self.hold -= 1
        else:
            self.acc += self.num
            n = self.acc // self.den
            self.acc -= n * self.den
        if self.timed > 0:
            self.timed -= 1
            if self.timed == 0:
                self.acc = self.acc * self.base_den // self.den
                self.num = self.base_num
                self.den = self.base_den
        self.sim_ticks += UInt64(n)
        return n

    def advance(mut self, real_ticks: Int) -> Int:
        """Simulation ticks to run for `real_ticks` real ticks (the count `ticks_due` returned this frame)."""
        var n = 0
        for _ in range(real_ticks):
            n += self._one()
        return n

    def alpha(self, real_alpha: Float32) -> Float32:
        """The render interpolation factor 0 .. 1 between the last two simulation states, from the real tick's
        fraction `real_alpha`: 0 while frozen or paused."""
        if self.hold > 0 or self.num == 0:
            return 0.0
        var a = (Float32(self.acc) + real_alpha * Float32(self.num)) / Float32(self.den)
        return 1.0 if a > 1.0 else (0.0 if a < 0.0 else a)

    def hash(self) -> UInt64:
        var h = UInt64(0xCBF29CE484222325)
        for v in [self.num, self.den, self.base_num, self.base_den, self.acc, self.hold, self.timed]:
            h = (h ^ UInt64(v)) * UInt64(0x100000001B3)
        h = (h ^ self.real_ticks) * UInt64(0x100000001B3)
        return (h ^ self.sim_ticks) * UInt64(0x100000001B3)


@fieldwise_init
struct RumblePattern(Copyable, Movable):
    var name: String
    var wave: List[Int]  # [ms, strength, ms, strength, ...]
    var delay: Int  # real ticks from trigger to start
    var cooldown: Int  # real ticks after a trigger in which the next trigger is dropped
    var last: Int  # real tick of the last accepted trigger (-1 = never)


@fieldwise_init
struct _Pending(Copyable, Movable):
    var due: Int
    var pattern: Int


struct Rumbler(Movable):
    var patterns: List[RumblePattern]
    var pending: List[_Pending]  # in trigger order
    var due: List[List[Int]]  # ready for `take`
    var now: Int  # real ticks seen
    var strength_pct: Int  # 0 .. 100
    var dropped: Int  # triggers inside a cooldown

    def __init__(out self):
        self.patterns = List[RumblePattern]()
        self.pending = List[_Pending]()
        self.due = List[List[Int]]()
        self.now = 0
        self.strength_pct = 100
        self.dropped = 0

    def add(mut self, name: String, var wave: List[Int], delay: Int = 0, cooldown: Int = 0) raises -> Int:
        """A pattern with the `vibrate_wave` limits (1 .. MAX_PATTERN steps, 0 .. MAX_VIBRATE_MS each, strength 0 .. 255);
        returns its id for `trigger`."""
        var steps = len(wave) // 2
        if len(wave) % 2 != 0 or steps < 1 or steps > MAX_PATTERN:
            raise Error("Rumbler.add " + name + ": wave needs 1 .. " + String(MAX_PATTERN) + " (ms, strength) pairs")
        for i in range(steps):
            if wave[2 * i] < 0 or wave[2 * i] > MAX_VIBRATE_MS or wave[2 * i + 1] < 0 or wave[2 * i + 1] > 255:
                raise Error("Rumbler.add " + name + ": step " + String(i) + " out of range")
        if delay < 0 or cooldown < 0:
            raise Error("Rumbler.add " + name + ": negative delay or cooldown")
        self.patterns.append(RumblePattern(name, wave^, delay, cooldown, -1))
        return len(self.patterns) - 1

    def find(self, name: String) -> Optional[Int]:
        for i in range(len(self.patterns)):
            if self.patterns[i].name == name:
                return i
        return None

    def trigger(mut self, id: Int, extra_delay: Int = 0) -> Bool:
        """Queue pattern `id`, starting after its delay plus `extra_delay` real ticks (for example the hitstop just
        started). False when `id` is unknown or the pattern is inside its cooldown."""
        if id < 0 or id >= len(self.patterns):
            return False
        ref p = self.patterns[id]
        if p.last >= 0 and self.now - p.last < p.cooldown:
            self.dropped += 1
            return False
        p.last = self.now
        var d = p.delay + (extra_delay if extra_delay > 0 else 0)
        if d == 0:
            self._emit(id)
        else:
            self.pending.append(_Pending(self.now + d, id))
        return True

    def _emit(mut self, id: Int):
        if self.strength_pct <= 0:
            return
        var w = self.patterns[id].wave.copy()
        if self.strength_pct < 100:
            for i in range(len(w) // 2):
                w[2 * i + 1] = w[2 * i + 1] * self.strength_pct // 100
        self.due.append(w^)

    def tick(mut self):
        """One real tick: patterns whose delay ran out become due, in trigger order."""
        self.now += 1
        var keep = List[_Pending]()
        for i in range(len(self.pending)):
            if self.pending[i].due <= self.now:
                self._emit(self.pending[i].pattern)
            else:
                keep.append(self.pending[i].copy())
        self.pending = keep^

    def take(mut self) -> List[List[Int]]:
        """The due patterns, once (`GameMode.haptics`)."""
        var out = self.due^
        self.due = List[List[Int]]()
        return out^
