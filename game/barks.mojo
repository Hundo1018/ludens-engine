"""Barks: short contextual lines ("Reloading!", "Over there!", idle chatter) chosen by rules, with priority, cooldowns,
a repeat limit and a seeded choice (ludens-engine #164).

- `line(key, priority, cooldown, max_repeats, duration, cue)` adds a line: a localization key, the sound cue that voices
  it (`GameMode.positioned_cues` numbering, 0 = text only), how many ticks the speaker is busy saying it, the ticks
  before the same line may play again, and how often it may play at all (0 = no limit).
- `rule(topic, speaker, conds, lines)`: when the game reports `topic` (an event id it chooses: a hit, "enemy seen" from
  core `ai/perception`, idle) for `speaker` (-1 = any speaker) and every `Cond` on the world flags holds, these lines
  are candidates.
- `on_event(topic, speaker, flags, tick, x, y, z)` picks one: candidates outside their cooldown and repeat limit, then
  the highest priority, then a seeded choice among equal priorities. A speaker still busy, or inside the
  per-speaker cooldown after its last line, only takes a line of higher priority than the one it said last: that one
  interrupts (`Bark.interrupted`). The choice goes to `out` with the position the game gave.

Everything is decided by the calls and the seed: the same seed and calls give the same barks, and `hash()` covers the
random state. `to_bytes` / `load` save the cooldowns, counts and random state.

Standard library, game/narrative_cond.mojo, game/cue.mojo and ludens-core's `Flags`."""
from diag.bytes import FNV_OFFSET
from gameplay.flow import Flags
from game.cue import SoundCue
from game.narrative_cond import Cond, all_hold, fnv, get_int, put_int

comptime _SAVE_MAGIC = 0x4B52424C  # "LBRK"
comptime _SAVE_VERSION = 1


@fieldwise_init
struct BarkLine(Copyable, Movable):
    var key: String
    var priority: Int
    var cooldown: Int  # ticks before this line may play again
    var max_repeats: Int  # 0 = no limit
    var duration: Int  # ticks the speaker is busy
    var cue: Int  # 0 = no sound
    var last: Int  # tick it last started, -1 = never
    var count: Int


struct BarkRule(Copyable, Movable):
    var topic: Int
    var speaker: Int  # -1 = any
    var conds: List[Cond]
    var lines: List[Int]

    def __init__(out self, topic: Int, speaker: Int, var conds: List[Cond], var lines: List[Int]):
        self.topic = topic
        self.speaker = speaker
        self.conds = conds^
        self.lines = lines^


@fieldwise_init
struct Bark(Copyable, Movable):
    var speaker: Int
    var line: Int
    var key: String
    var cue: Int
    var x: Float32
    var y: Float32
    var z: Float32
    var tick: Int
    var interrupted: Bool  # it cut off the speaker's previous line

    def sound(self) -> SoundCue:
        """The positioned cue that voices it (only meaningful when `cue` > 0)."""
        return SoundCue(self.cue, self.x, self.y, self.z, 0.0, True)


@fieldwise_init
struct _Speaker(Copyable, ImplicitlyCopyable, Movable):
    var busy_until: Int
    var ready_at: Int  # busy_until + the speaker cooldown
    var priority: Int  # of the last line


struct BarkDirector(Movable):
    var lines: List[BarkLine]
    var rules: List[BarkRule]
    var speakers: List[_Speaker]
    var speaker_cooldown: Int
    var rng: UInt64  # SplitMix64 state
    var out: List[Bark]
    var played: Int
    var blocked: Int  # events that found candidates but the speaker was busy with a line as important

    def __init__(out self, seed: UInt64, speaker_cooldown: Int = 0):
        self.lines = List[BarkLine]()
        self.rules = List[BarkRule]()
        self.speakers = List[_Speaker]()
        self.speaker_cooldown = speaker_cooldown
        self.rng = seed
        self.out = List[Bark]()
        self.played = 0
        self.blocked = 0

    def line(mut self, key: String, priority: Int = 0, cooldown: Int = 0, max_repeats: Int = 0, duration: Int = 60, cue: Int = 0) raises -> Int:
        if cooldown < 0 or max_repeats < 0 or duration < 0:
            raise Error("BarkDirector.line " + key + ": negative cooldown, repeats or duration")
        self.lines.append(BarkLine(key, priority, cooldown, max_repeats, duration, cue, -1, 0))
        return len(self.lines) - 1

    def rule(mut self, topic: Int, speaker: Int, var conds: List[Cond], var lines: List[Int]) raises:
        for l in lines:
            if l < 0 or l >= len(self.lines):
                raise Error("BarkDirector.rule: no line " + String(l))
        self.rules.append(BarkRule(topic, speaker, conds^, lines^))

    def _next(mut self) -> UInt64:
        self.rng += 0x9E3779B97F4A7C15
        var z = self.rng
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) * 0x94D049BB133111EB
        return z ^ (z >> 31)

    def _speaker(mut self, s: Int) -> Int:
        while len(self.speakers) <= s:
            self.speakers.append(_Speaker(-1, -1, -(1 << 62)))
        return s

    def available(self, line: Int, tick: Int) -> Bool:
        ref l = self.lines[line]
        if l.max_repeats > 0 and l.count >= l.max_repeats:
            return False
        return l.last < 0 or tick - l.last >= l.cooldown

    def on_event(mut self, topic: Int, speaker: Int, flags: Flags, tick: Int, x: Float32 = 0, y: Float32 = 0, z: Float32 = 0) raises -> Bool:
        """Pick and start a line for `speaker` (>= 0) about `topic`; True when one plays."""
        if speaker < 0:
            raise Error("BarkDirector.on_event: speaker must be >= 0")
        var cand = List[Int]()
        for r in range(len(self.rules)):
            ref rule = self.rules[r]
            if rule.topic != topic or (rule.speaker >= 0 and rule.speaker != speaker):
                continue
            if not all_hold(rule.conds, flags):
                continue
            for l in rule.lines:
                if self.available(l, tick):
                    var seen = False
                    for c in cand:
                        if c == l:
                            seen = True
                    if not seen:
                        cand.append(l)
        if len(cand) == 0:
            return False
        var best = self.lines[cand[0]].priority
        for c in cand:
            best = max(best, self.lines[c].priority)
        var top = List[Int]()
        for c in cand:
            if self.lines[c].priority == best:
                top.append(c)
        var s = self._speaker(speaker)
        var sp = self.speakers[s]
        var busy = tick < sp.busy_until
        if tick < sp.ready_at and best <= sp.priority:
            self.blocked += 1
            return False
        var pick = top[0] if len(top) == 1 else top[Int(self._next() % UInt64(len(top)))]
        ref l = self.lines[pick]
        l.last = tick
        l.count += 1
        self.speakers[s] = _Speaker(tick + l.duration, tick + l.duration + self.speaker_cooldown, l.priority)
        self.out.append(Bark(speaker, pick, l.key, l.cue, x, y, z, tick, busy))
        self.played += 1
        return True

    def take(mut self) -> List[Bark]:
        var o = self.out^
        self.out = List[Bark]()
        return o^

    def to_bytes(self) -> List[UInt8]:
        var b = List[UInt8]()
        put_int(b, _SAVE_MAGIC)
        put_int(b, _SAVE_VERSION)
        put_int(b, Int(self.rng))
        put_int(b, self.played)
        put_int(b, self.blocked)
        put_int(b, len(self.lines))
        for i in range(len(self.lines)):
            put_int(b, self.lines[i].last)
            put_int(b, self.lines[i].count)
        put_int(b, len(self.speakers))
        for i in range(len(self.speakers)):
            put_int(b, self.speakers[i].busy_until)
            put_int(b, self.speakers[i].ready_at)
            put_int(b, self.speakers[i].priority)
        return b^

    def load(mut self, b: List[UInt8]) raises:
        """Restore what `to_bytes` wrote; the lines must be the same (count checked)."""
        var at = 0
        if get_int(b, at) != _SAVE_MAGIC or get_int(b, at) != _SAVE_VERSION:
            raise Error("BarkDirector.load: not a bark save of version 1")
        self.rng = UInt64(get_int(b, at))
        self.played = get_int(b, at)
        self.blocked = get_int(b, at)
        var n = get_int(b, at)
        if n != len(self.lines):
            raise Error("BarkDirector.load: saved with " + String(n) + " lines, have " + String(len(self.lines)))
        for i in range(n):
            self.lines[i].last = get_int(b, at)
            self.lines[i].count = get_int(b, at)
        var m = get_int(b, at)
        if m < 0 or m > 1 << 20:
            raise Error("BarkDirector.load: corrupt speaker count")
        self.speakers = List[_Speaker]()
        for _ in range(m):
            var bu = get_int(b, at)
            var ra = get_int(b, at)
            var pr = get_int(b, at)
            self.speakers.append(_Speaker(bu, ra, pr))
        self.out = List[Bark]()

    def hash(self) -> UInt64:
        var h = fnv(FNV_OFFSET, self.rng)
        h = fnv(h, UInt64(self.played))
        h = fnv(h, UInt64(self.blocked))
        for i in range(len(self.lines)):
            h = fnv(h, UInt64(self.lines[i].last))
            h = fnv(h, UInt64(self.lines[i].count))
        for i in range(len(self.speakers)):
            h = fnv(h, UInt64(self.speakers[i].busy_until))
            h = fnv(h, UInt64(self.speakers[i].ready_at))
            h = fnv(h, UInt64(self.speakers[i].priority))
        return h
