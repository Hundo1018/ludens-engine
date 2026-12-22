"""Conditions on world flags and the byte helpers the narrative modules save with (game/quest.mojo, game/standing.mojo,
game/barks.mojo).

A `Cond` compares one of ludens-core's `gameplay/flow.mojo` `Flags` (by index) with a value: `flag op value`. A list of
conditions holds when every one holds; an empty list always holds. Saving: little-endian 64-bit integers and
length-prefixed UTF-8 strings, read back with a position that moves on, raising on a truncated buffer.

Standard library and ludens-core's `Flags`."""
from gameplay.flow import Flags


enum Cmp(Equatable, ImplicitlyCopyable, Writable):
    """A comparison of two integers, written `==`, `!=`, `<`, `<=`, `>` or `>=` in storylets and event sheets."""

    case eq
    case ne
    case lt
    case le
    case gt
    case ge

    def holds(self, a: Int, b: Int) -> Bool:
        """`a <op> b`."""
        match self:
            case .eq:
                return a == b
            case .ne:
                return a != b
            case .lt:
                return a < b
            case .le:
                return a <= b
            case .gt:
                return a > b
            case .ge:
                return a >= b

    @staticmethod
    def parse(text: String) -> Optional[Cmp]:
        """The comparison written `text`, or None."""
        if text == "==":
            return Cmp.eq
        if text == "!=":
            return Cmp.ne
        if text == "<":
            return Cmp.lt
        if text == "<=":
            return Cmp.le
        if text == ">":
            return Cmp.gt
        if text == ">=":
            return Cmp.ge
        return None


@fieldwise_init
struct Cond(Copyable, ImplicitlyCopyable, Movable):
    var flag: Int
    var op: Cmp
    var value: Int

    def holds(self, flags: Flags) -> Bool:
        if self.flag < 0 or self.flag >= len(flags.values):
            return False
        return self.op.holds(flags.get(self.flag), self.value)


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
