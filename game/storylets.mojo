"""Storylets: small pieces of story picked from the world state by weight, with repetition and cooldown rules
(ludens-engine #170).

A storylet is a section of a dialogue script (`.ldlg`, docs/dialogue-format.md) plus preconditions on flags, a
weight, a cooldown in ticks and a play limit. Affinity and quest state enter as flags too: `Standing.to_flags`
(game/standing.mojo) and the game's quest flags. They are written in the same file as the dialogue, as comment lines
the dialogue parser skips:

    # @storylet rumor_bandits ? rep >= 3, bandits_seen == 0 | weight 5 | cooldown 600 | max 2
    # @storylet tavern_song | weight 1
    === rumor_bandits
    barkeep: They say the bandits camp by the old mill.
    ...

`parse_storylets(text, flags)` reads those lines (a condition names a flag; one not yet declared is declared with 0).
`StoryDirector(seed)` picks: among storylets whose conditions hold, whose cooldown has passed since they last played
and that have plays left, one at random with probability weight / total weight, from a SplitMix64 stream (core
`scheduler/rng.mojo`). The same seed and the same calls give the same sequence; `hash`, `to_bytes` / `load` cover the
stream position and every storylet's plays.

`unmeetable(storylets, ranges)` reports storylets that no combination of the flags' recorded ranges (`FlagRange`,
game/narrative_walk.mojo) satisfies, and `missing_sections` those whose section is not in the script.

Standard library, ludens-core's `scheduler/rng.mojo`, `gameplay/flow.mojo`, game/narrative_cond.mojo and
game/narrative_walk.mojo."""
from gameplay.flow import FLAG_INT, Flags
from scheduler.rng import SplitMix64
from game.narrative_cond import (
    Cond, OP_EQ, OP_GE, OP_GT, OP_LE, OP_LT, OP_NE, all_hold, fnv, fnv_str, get_int, get_str, put_int, put_str,
)
from game.narrative_walk import FlagRange

comptime _SAVE_MAGIC = 0x5953544C  # "LTSY"
comptime _SAVE_VERSION = 1


struct Storylet(Copyable, Movable):
    var name: String  # the section of the dialogue script
    var conds: List[Cond]
    var weight: Int
    var cooldown: Int
    var max_plays: Int  # 0 = no limit
    var plays: Int
    var last: Int  # tick it last played, -1 = never

    def __init__(out self, name: String, var conds: List[Cond], weight: Int = 1, cooldown: Int = 0, max_plays: Int = 0):
        self.name = name
        self.conds = conds^
        self.weight = weight
        self.cooldown = cooldown
        self.max_plays = max_plays
        self.plays = 0
        self.last = -1


def _op(s: String) -> Int:
    if s == "==":
        return OP_EQ
    if s == "!=":
        return OP_NE
    if s == "<":
        return OP_LT
    if s == "<=":
        return OP_LE
    if s == ">":
        return OP_GT
    if s == ">=":
        return OP_GE
    return -1


def _parse_cond(s: String, mut flags: Flags, line_no: Int) raises -> Cond:
    var parts = s.split()
    if len(parts) != 3 or _op(String(parts[1])) < 0:
        raise Error("storylets:" + String(line_no) + ": a condition is `flag op number`, got `" + s + "`")
    var name = String(parts[0])
    var f = flags.find(name)
    if f < 0:
        f = flags.declare(name, FLAG_INT)
    try:
        return Cond(f, _op(String(parts[1])), Int(String(parts[2])))
    except:
        raise Error("storylets:" + String(line_no) + ": `" + String(parts[2]) + "` is not a number")


def parse_storylets(text: String, mut flags: Flags) raises -> List[Storylet]:
    """Every `# @storylet name ? cond, cond | weight N | cooldown N | max N` line of a dialogue script."""
    var out = List[Storylet]()
    var line_no = 0
    for raw in text.split("\n"):
        line_no += 1
        var l = String(String(raw).strip())
        if not l.startswith("# @storylet "):
            continue
        var fields = String(l[byte=12:]).split("|")
        var head = String(String(fields[0]).strip())
        var q = head.find("?").or_else(-1)
        var name = String(String(head[byte=:q]).strip()) if q >= 0 else head
        if name.byte_length() == 0 or " " in name:
            raise Error("storylets:" + String(line_no) + ": a storylet needs one section name, got `" + name + "`")
        var conds = List[Cond]()
        if q >= 0:
            for c in String(head[byte=q + 1:]).split(","):
                var t = String(String(c).strip())
                if t.byte_length() > 0:
                    conds.append(_parse_cond(t, flags, line_no))
        var st = Storylet(name, conds^)
        for i in range(1, len(fields)):
            var kv = String(String(fields[i]).strip()).split()
            if len(kv) != 2:
                raise Error("storylets:" + String(line_no) + ": expected `weight N`, `cooldown N` or `max N`, got `" + String(fields[i]) + "`")
            var v: Int
            try:
                v = Int(String(kv[1]))
            except:
                raise Error("storylets:" + String(line_no) + ": `" + String(kv[1]) + "` is not a number")
            if v < 0:
                raise Error("storylets:" + String(line_no) + ": negative " + String(kv[0]))
            if kv[0] == "weight":
                st.weight = v
            elif kv[0] == "cooldown":
                st.cooldown = v
            elif kv[0] == "max":
                st.max_plays = v
            else:
                raise Error("storylets:" + String(line_no) + ": unknown field `" + String(kv[0]) + "`")
        for s in out:
            if s.name == st.name:
                raise Error("storylets:" + String(line_no) + ": storylet " + st.name + " twice")
        out.append(st^)
    return out^


struct StoryDirector(Movable):
    var storylets: List[Storylet]
    var rng: SplitMix64
    var picks: Int

    def __init__(out self, var storylets: List[Storylet], seed: UInt64):
        self.storylets = storylets^
        self.rng = SplitMix64(seed)
        self.picks = 0

    def eligible(self, flags: Flags, tick: Int) -> List[Int]:
        var out = List[Int]()
        for i in range(len(self.storylets)):
            ref s = self.storylets[i]
            if s.weight <= 0:
                continue
            if s.max_plays > 0 and s.plays >= s.max_plays:
                continue
            if s.last >= 0 and tick - s.last < s.cooldown:
                continue
            if all_hold(s.conds, flags):
                out.append(i)
        return out^

    def pick(mut self, flags: Flags, tick: Int) -> Int:
        """The storylet to play now (marked played at `tick`), or -1 when none is eligible. Draws one number from the
        stream only when something is eligible."""
        var el = self.eligible(flags, tick)
        if len(el) == 0:
            return -1
        var total = 0
        for i in el:
            total += self.storylets[i].weight
        var r = Int(self.rng.next_u64() % UInt64(total))
        var chosen = el[len(el) - 1]
        for i in el:
            if r < self.storylets[i].weight:
                chosen = i
                break
            r -= self.storylets[i].weight
        self.storylets[chosen].plays += 1
        self.storylets[chosen].last = tick
        self.picks += 1
        return chosen

    def name(self, id: Int) -> String:
        return self.storylets[id].name

    def hash(self) -> UInt64:
        var h = fnv(UInt64(0xCBF29CE484222325), self.rng.state)
        for s in self.storylets:
            h = fnv_str(h, s.name)
            h = fnv(h, UInt64(s.plays))
            h = fnv(h, UInt64(s.last))
        return h

    def to_bytes(self) -> List[UInt8]:
        var b = List[UInt8]()
        put_int(b, _SAVE_MAGIC)
        put_int(b, _SAVE_VERSION)
        put_int(b, Int(self.rng.state))
        put_int(b, self.picks)
        put_int(b, len(self.storylets))
        for s in self.storylets:
            put_str(b, s.name)
            put_int(b, s.plays)
            put_int(b, s.last)
        return b^

    def load(mut self, b: List[UInt8]) raises:
        """Plays by name; a storylet not in the save starts fresh, one no longer in the game is skipped."""
        var at = 0
        if get_int(b, at) != _SAVE_MAGIC or get_int(b, at) != _SAVE_VERSION:
            raise Error("StoryDirector.load: not a storylet save of version 1")
        self.rng = SplitMix64(UInt64(get_int(b, at)))
        self.picks = get_int(b, at)
        for i in range(len(self.storylets)):
            self.storylets[i].plays = 0
            self.storylets[i].last = -1
        var n = get_int(b, at)
        for _ in range(n):
            var name = get_str(b, at)
            var plays = get_int(b, at)
            var last = get_int(b, at)
            for i in range(len(self.storylets)):
                if self.storylets[i].name == name:
                    self.storylets[i].plays = plays
                    self.storylets[i].last = last


def unmeetable(storylets: List[Storylet], flags: Flags, ranges: List[FlagRange]) -> List[Int]:
    """Storylets whose conditions no combination of the ranges satisfies. A flag with no range keeps its current value."""
    var out = List[Int]()
    var work = flags.copy()
    for i in range(len(storylets)):
        ref s = storylets[i]
        # only the ranges of flags this storylet reads
        var used = List[Int]()
        for c in s.conds:
            for r in range(len(ranges)):
                if ranges[r].flag == c.flag:
                    var dup = False
                    for u in used:
                        if u == r:
                            dup = True
                    if not dup:
                        used.append(r)
        var idx = List[Int](length=len(used), fill=0)
        var ok = False
        while True:
            for k in range(len(used)):
                work.values[ranges[used[k]].flag] = ranges[used[k]].values[idx[k]]
            if all_hold(s.conds, work):
                ok = True
                break
            var k = 0
            while k < len(used):
                idx[k] += 1
                if idx[k] < len(ranges[used[k]].values):
                    break
                idx[k] = 0
                k += 1
            if k == len(used):
                break
        for f in range(len(flags.values)):
            work.values[f] = flags.values[f]
        if not ok:
            out.append(i)
    return out^


def missing_sections(storylets: List[Storylet], sections: List[String]) -> List[Int]:
    var out = List[Int]()
    for i in range(len(storylets)):
        var found = False
        for s in sections:
            if s == storylets[i].name:
                found = True
        if not found:
            out.append(i)
    return out^
