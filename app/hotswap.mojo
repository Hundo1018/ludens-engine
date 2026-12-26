"""Code hot swap (ludens-engine #14): the program every build of the hot-swap test module shares.

A module holds one world behind a handle (`hs_new`). `hs_tick` steps it with the game rule of *this build*: every
`PERIOD`-th tick the first box is kicked up by `kick` m/s. The build's `kick` is `-D HOTSWAP_KICK=<n>` (tenths of a m/s),
so two builds that differ only in that define are two versions of the game code. `hs_tick_with` takes the kick as an
argument, which is how a test runs "switch the rule at tick 60" inside one module to compare with a real swap.

`hs_save` / `hs_load` hand the world over with `embed.transfer` (ludens-core 17.91): the host runs the old module to a
tick boundary, saves, loads into the new module and drops the old one. When the load fails the new module's world is
unchanged and the host keeps the old module (scripts/hotswap.py)."""
from std.memory import alloc, Layout
from std.sys import get_defined_int, is_defined
from embed.transfer import transfer_load, transfer_save
from embed.world import EmbedWorld
from geometry.vec import Real, Vec3
from xfer import DT, build, names

comptime KICK_TENTHS: Int = get_defined_int["HOTSWAP_KICK", 0]()
comptime PERIOD = 20


def registered() -> List[String]:
    """What this build registers outside the snapshot (17.91): the shared program's names, plus `hotswap_extra` in a
    build made with `-D HOTSWAP_EXTRA_SYSTEM`, which therefore refuses a world saved by a build without it."""
    var n = names()
    comptime if is_defined["HOTSWAP_EXTRA_SYSTEM"]():
        n.append("hotswap_extra")
    return n^


struct Game(Movable):
    var w: EmbedWorld

    def __init__(out self) raises:
        self.w = build()


def game(h: UInt64) -> Pointer[Game, MutUnsafeUntrackedOrigin]:
    return Pointer[Game, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(h))


def rule(mut w: EmbedWorld, kick_tenths: Int) raises:
    """One fixed tick of the game: the rule, then physics."""
    if kick_tenths != 0 and w.tick % PERIOD == 0:
        var b = w.find_user(1000)
        if b >= 0:
            w.apply_impulse(b, Vec3(0.0, Real(kick_tenths) / 10.0, 0.0, 0.0))
    w.physics_tick()


def hs_new_impl() -> UInt64:
    try:
        var p = alloc(Layout[Game](length=1))^.unsafe_leak()
        p.unsafe_write(Game())
        return UInt64(Int(p))
    except e:
        print("hs_new:", e)
        return 0


def hs_empty_impl() -> UInt64:
    """A module's world before a load: no bodies, same step and gravity."""
    try:
        var p = alloc(Layout[Game](length=1))^.unsafe_leak()
        var g = Game()
        g.w = EmbedWorld(DT, Vec3(0.0, -9.81, 0.0, 0.0))
        p.unsafe_write(g^)
        return UInt64(Int(p))
    except e:
        print("hs_empty:", e)
        return 0


def hs_tick_with_impl(h: UInt64, n: Int32, kick_tenths: Int32) -> Int32:
    try:
        for _ in range(Int(n)):
            rule(game(h)[].w, Int(kick_tenths))
        return 0
    except e:
        print("hs_tick:", e)
        return -1


def hs_hash_impl(h: UInt64) -> UInt64:
    return game(h)[].w.hash()


def hs_tick_count_impl(h: UInt64) -> Int64:
    return Int64(game(h)[].w.tick)


def hs_save_impl(h: UInt64, buf: UInt64, cap: UInt64) -> Int64:
    """Writes the transfer blob to `buf`; returns its length, -(length) when `cap` is too small, -1 on error."""
    try:
        var blob = transfer_save(game(h)[].w, registered())
        if UInt64(len(blob)) > cap:
            return -Int64(len(blob))
        var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(buf))
        for i in range(len(blob)):
            p.unsafe_offset(i)[] = blob[i]
        return Int64(len(blob))
    except e:
        print("hs_save:", e)
        return -1


def hs_load_impl(h: UInt64, buf: UInt64, n: UInt64) -> Int32:
    """0 = loaded; -1 = refused (the world is unchanged and the reason is printed)."""
    try:
        var p = Pointer[UInt8, MutUnsafeUntrackedOrigin](unsafe_from_address=Int(buf))
        var blob = List[UInt8](capacity=Int(n))
        for i in range(Int(n)):
            blob.append(p.unsafe_offset(i)[])
        transfer_load(game(h)[].w, blob, registered())
        return 0
    except e:
        print("hs_load:", e)
        return -1
