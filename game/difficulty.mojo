"""Difficulty profiles, assist options and a log of every choice so replays play back the same way (ludens-engine #145).

Profiles are data: a `difficulty` data table (game/table.mojo, docs/data-tables.md) under `DIFFICULTY_SCHEMA`, one entry
per profile (`story`, `normal`, `hard`, ...) with integer percentages and milliseconds, so the numbers are the same on
every target:

| field | meaning |
|---|---|
| `damage_taken` / `damage_dealt` | percent applied to damage (`scale_taken`, `scale_dealt`) |
| `enemy_health` | percent of enemies' health |
| `ai_reaction_ms` | how long AI waits before it reacts |
| `aim_assist` | 0 .. 100: how far `assist_aim` turns an aim toward a target inside its cone |
| `aim_cone_deg` | the cone, half angle in degrees |
| `steer_assist` | 0 .. 100: how far `assist_steer` pulls a direction toward the lane |
| `auto_recover` | health back per second when out of combat, percent of the maximum (0 = none) |

`Difficulty` holds the profile in use and player overrides of single assists (an options screen sets them), and logs every
change with its tick (`set_profile`, `set_assist`). A replay applies the log at the same ticks (`replay_to`), and `hash()`
covers the values and the log, so a run whose choices differ does not hash the same. `to_bytes` / `load` save it.

Standard library and game/table.mojo."""
from std.math import sqrt
from geometry.trig import cos
from game.narrative_cond import fnv, fnv_str, get_int, get_str, put_int, put_str
from game.table import Table

comptime DIFFICULTY_SCHEMA = """ludens-schema 1
difficulty.schema.version = 1
difficulty.schema.damage_taken.kind = integer
difficulty.schema.damage_taken.default = 100
difficulty.schema.damage_taken.min = 0
difficulty.schema.damage_taken.max = 1000
difficulty.schema.damage_dealt.kind = integer
difficulty.schema.damage_dealt.default = 100
difficulty.schema.damage_dealt.min = 0
difficulty.schema.damage_dealt.max = 1000
difficulty.schema.enemy_health.kind = integer
difficulty.schema.enemy_health.default = 100
difficulty.schema.enemy_health.min = 1
difficulty.schema.enemy_health.max = 1000
difficulty.schema.ai_reaction_ms.kind = integer
difficulty.schema.ai_reaction_ms.default = 250
difficulty.schema.ai_reaction_ms.min = 0
difficulty.schema.ai_reaction_ms.max = 5000
difficulty.schema.aim_assist.kind = integer
difficulty.schema.aim_assist.default = 0
difficulty.schema.aim_assist.min = 0
difficulty.schema.aim_assist.max = 100
difficulty.schema.aim_cone_deg.kind = integer
difficulty.schema.aim_cone_deg.default = 8
difficulty.schema.aim_cone_deg.min = 0
difficulty.schema.aim_cone_deg.max = 45
difficulty.schema.steer_assist.kind = integer
difficulty.schema.steer_assist.default = 0
difficulty.schema.steer_assist.min = 0
difficulty.schema.steer_assist.max = 100
difficulty.schema.auto_recover.kind = integer
difficulty.schema.auto_recover.default = 0
difficulty.schema.auto_recover.min = 0
difficulty.schema.auto_recover.max = 100
"""

comptime N_FIELDS = 8


def field_names() -> List[String]:
    """The table fields, in F_* order."""
    var f = List[String]()
    for n in ["damage_taken", "damage_dealt", "enemy_health", "ai_reaction_ms", "aim_assist", "aim_cone_deg", "steer_assist", "auto_recover"]:
        f.append(n)
    return f^

comptime F_DAMAGE_TAKEN = 0
comptime F_DAMAGE_DEALT = 1
comptime F_ENEMY_HEALTH = 2
comptime F_AI_REACTION = 3
comptime F_AIM = 4
comptime F_AIM_CONE = 5
comptime F_STEER = 6
comptime F_RECOVER = 7

comptime _SAVE_MAGIC = 0x4646444C  # "LDFF"
comptime _SAVE_VERSION = 1


@fieldwise_init
struct DifficultyChange(Copyable, Movable):
    var tick: Int
    var profile: String  # "" = an assist override
    var field: Int  # with profile "": which field
    var value: Int


struct Difficulty(Movable):
    var names: List[String]  # profiles, in table order
    var values: List[List[Int]]  # per profile, per field
    var profile: Int
    var current: List[Int]  # the profile's values with the overrides applied
    var overrides: List[Int]  # per field, -1 = the profile's
    var log: List[DifficultyChange]

    def __init__(out self, table: Table, start: String) raises:
        """Profiles from a `difficulty` table read under `DIFFICULTY_SCHEMA`; `start` is the profile in use."""
        if table.schema.table != "difficulty":
            raise Error("Difficulty: the table must be `difficulty`, got `" + table.schema.table + "`")
        self.names = List[String]()
        self.values = List[List[Int]]()
        # Before the loops: Mojo 1.3.0 destroys a field first set after a nested loop (core scripts/late_field_init.py).
        self.current = List[Int](length=N_FIELDS, fill=0)
        self.overrides = List[Int](length=N_FIELDS, fill=-1)
        self.log = List[DifficultyChange]()
        for e in range(len(table.entries)):
            var id = table.entries[e].id
            var row = List[Int]()
            for f in field_names():
                row.append(table.get_int(id, f))
            self.names.append(id)
            self.values.append(row^)
        self.profile = -1
        self._apply_profile(start)

    def _apply_profile(mut self, name: String) raises:
        var p = -1
        for i in range(len(self.names)):
            if self.names[i] == name:
                p = i
        if p < 0:
            raise Error("Difficulty: no profile `" + name + "`")
        self.profile = p
        self._refresh()

    def _refresh(mut self):
        for f in range(N_FIELDS):
            self.current[f] = self.overrides[f] if self.overrides[f] >= 0 else self.values[self.profile][f]

    def set_profile(mut self, name: String, tick: Int) raises:
        """Switch profile (player overrides stay); logged."""
        self._apply_profile(name)
        self.log.append(DifficultyChange(tick, name, -1, 0))

    def set_assist(mut self, field: Int, value: Int, tick: Int) raises:
        """Override one field (an assist slider); -1 goes back to the profile's value; logged."""
        if field < 0 or field >= N_FIELDS:
            raise Error("Difficulty.set_assist: no field " + String(field))
        if value < -1 or (field != F_AI_REACTION and field != F_DAMAGE_TAKEN and field != F_DAMAGE_DEALT and field != F_ENEMY_HEALTH and value > 100):
            raise Error("Difficulty.set_assist: " + field_names()[field] + " out of range")
        self.overrides[field] = value
        self._refresh()
        self.log.append(DifficultyChange(tick, String(), field, value))

    def get(self, field: Int) -> Int:
        return self.current[field]

    def name(self) -> String:
        return self.names[self.profile]

    def scale_taken(self, damage: Int) -> Int:
        """Damage the player takes, scaled (integer, rounded down)."""
        return damage * self.current[F_DAMAGE_TAKEN] // 100

    def scale_dealt(self, damage: Int) -> Int:
        return damage * self.current[F_DAMAGE_DEALT] // 100

    def enemy_health(self, base: Int) -> Int:
        return max(1, base * self.current[F_ENEMY_HEALTH] // 100)

    def replay_to(mut self, log: List[DifficultyChange], tick: Int) raises:
        """Apply the entries of a recorded `log` with this tick (call once per tick of a replay, before the tick runs)."""
        for i in range(len(log)):
            if log[i].tick == tick:
                if log[i].profile.byte_length() > 0:
                    self.set_profile(log[i].profile, tick)
                else:
                    self.set_assist(log[i].field, log[i].value, tick)

    def hash(self) -> UInt64:
        var h = fnv(UInt64(0xCBF29CE484222325), UInt64(self.profile))
        for v in self.current:
            h = fnv(h, UInt64(v))
        for v in self.overrides:
            h = fnv(h, UInt64(v))
        for i in range(len(self.log)):
            h = fnv(h, UInt64(self.log[i].tick))
            h = fnv_str(h, self.log[i].profile)
            h = fnv(h, UInt64(self.log[i].field))
            h = fnv(h, UInt64(self.log[i].value))
        return h

    def to_bytes(self) -> List[UInt8]:
        var b = List[UInt8]()
        put_int(b, _SAVE_MAGIC)
        put_int(b, _SAVE_VERSION)
        put_str(b, self.names[self.profile])
        for v in self.overrides:
            put_int(b, v)
        put_int(b, len(self.log))
        for i in range(len(self.log)):
            put_int(b, self.log[i].tick)
            put_str(b, self.log[i].profile)
            put_int(b, self.log[i].field)
            put_int(b, self.log[i].value)
        return b^

    def load(mut self, b: List[UInt8]) raises:
        var at = 0
        if get_int(b, at) != _SAVE_MAGIC or get_int(b, at) != _SAVE_VERSION:
            raise Error("Difficulty.load: not a difficulty save of version 1")
        var name = get_str(b, at)
        for f in range(N_FIELDS):
            self.overrides[f] = get_int(b, at)
        self._apply_profile(name)
        self.log = List[DifficultyChange]()
        var n = get_int(b, at)
        for _ in range(n):
            var t = get_int(b, at)
            var p = get_str(b, at)
            var f = get_int(b, at)
            var v = get_int(b, at)
            self.log.append(DifficultyChange(t, p, f, v))


def _norm(x: Float64, y: Float64, z: Float64) -> Tuple[Float64, Float64, Float64]:
    var l = sqrt(x * x + y * y + z * z)
    if l == 0:
        return (x, y, z)
    return (x / l, y / l, z / l)


def assist_aim(
    aim: Tuple[Float64, Float64, Float64], eye: Tuple[Float64, Float64, Float64], targets: List[Tuple[Float64, Float64, Float64]],
    strength_pct: Int, cone_deg: Int,
) -> Tuple[Tuple[Float64, Float64, Float64], Int]:
    """The aim direction turned `strength_pct` of the way toward the target nearest to it inside the cone, and that
    target's index (-1 = none: the aim unchanged). Ties go to the lower index. The direction is normalised."""
    var a = _norm(aim[0], aim[1], aim[2])
    if strength_pct <= 0 or cone_deg <= 0:
        return (a, -1)
    var cos_cone = cos(Float64(cone_deg) * 3.141592653589793 / 180.0)  # core geometry.trig: the same bits on every target
    var best = -1
    var best_dot = cos_cone
    for i in range(len(targets)):
        var d = _norm(targets[i][0] - eye[0], targets[i][1] - eye[1], targets[i][2] - eye[2])
        var dot = a[0] * d[0] + a[1] * d[1] + a[2] * d[2]
        if dot > best_dot:
            best_dot = dot
            best = i
    if best < 0:
        return (a, -1)
    var d = _norm(targets[best][0] - eye[0], targets[best][1] - eye[1], targets[best][2] - eye[2])
    var k = Float64(strength_pct) / 100.0
    return (_norm(a[0] + (d[0] - a[0]) * k, a[1] + (d[1] - a[1]) * k, a[2] + (d[2] - a[2]) * k), best)


def assist_steer(dir: Tuple[Float64, Float64], lane: Tuple[Float64, Float64], strength_pct: Int) -> Tuple[Float64, Float64]:
    """A 2D steering direction pulled `strength_pct` toward the lane direction (both normalised; the result too)."""
    if strength_pct <= 0:
        return dir
    var k = Float64(strength_pct) / 100.0
    var x = dir[0] + (lane[0] - dir[0]) * k
    var y = dir[1] + (lane[1] - dir[1]) * k
    var l = sqrt(x * x + y * y)
    return (x / l, y / l) if l > 0 else lane
