"""Conditions on world flags and the byte helpers the narrative modules save with (game/quest.mojo, game/standing.mojo,
game/barks.mojo).

A `Cond` compares one of ludens-core's `gameplay/flow.mojo` `Flags` (by index) with a value: `flag op value`. A list of
conditions holds when every one holds; an empty list always holds. Saving: little-endian 64-bit integers and
length-prefixed UTF-8 strings, read back with a position that moves on, raising on a truncated buffer.

Standard library and ludens-core's `Flags`."""
from gameplay.flow import Flags

comptime OP_EQ = 0
comptime OP_NE = 1
comptime OP_LT = 2
comptime OP_LE = 3
comptime OP_GT = 4
comptime OP_GE = 5


@fieldwise_init
struct Cond(Copyable, ImplicitlyCopyable, Movable):
    var flag: Int
    var op: Int
    var value: Int

    def holds(self, flags: Flags) -> Bool:
        if self.flag < 0 or self.flag >= len(flags.values):
            return False
        var v = flags.get(self.flag)
        if self.op == OP_EQ:
            return v == self.value
        if self.op == OP_NE:
            return v != self.value
        if self.op == OP_LT:
            return v < self.value
        if self.op == OP_LE:
            return v <= self.value
        if self.op == OP_GT:
            return v > self.value
        return v >= self.value


def all_hold(conds: List[Cond], flags: Flags) -> Bool:
    for i in range(len(conds)):
        if not conds[i].holds(flags):
            return False
    return True


def put_int(mut b: List[UInt8], v: Int):
    var u = UInt64(v)
    for k in range(8):
        b.append(UInt8((u >> UInt64(8 * k)) & 0xFF))


def get_int(b: List[UInt8], mut at: Int) raises -> Int:
    if at + 8 > len(b):
        raise Error("narrative: truncated save")
    var u = UInt64(0)
    for k in range(8):
        u |= UInt64(b[at + k]) << UInt64(8 * k)
    at += 8
    return Int(u)


def put_str(mut b: List[UInt8], s: String):
    var bytes = s.as_bytes()
    put_int(b, len(bytes))
    for c in bytes:
        b.append(c)


def get_str(b: List[UInt8], mut at: Int) raises -> String:
    var n = get_int(b, at)
    if n < 0 or at + n > len(b):
        raise Error("narrative: truncated string")
    var chars = List[UInt8]()
    for k in range(n):
        chars.append(b[at + k])
    at += n
    return String(unsafe_from_utf8=chars)


def fnv(h: UInt64, v: UInt64) -> UInt64:
    return (h ^ v) * UInt64(0x100000001B3)


def fnv_str(h: UInt64, s: String) -> UInt64:
    var x = h
    for c in s.as_bytes():
        x = fnv(x, UInt64(c))
    return fnv(x, UInt64(len(s.as_bytes())))
