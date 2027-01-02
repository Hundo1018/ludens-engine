"""FNV-1a, 64 bits: what `ui/` compares draw lists, layouts and pixels with. `ui/` imports only the standard library, so it
has its own copy of ludens-core's `diag/bytes.mojo`."""

comptime FNV_OFFSET = UInt64(0xCBF29CE484222325)
comptime _FNV_PRIME = UInt64(0x100000001B3)


def fold(h: UInt64, v: UInt64) -> UInt64:
    """One step with a whole number in place of a byte. Start from `FNV_OFFSET`."""
    return (h ^ v) * _FNV_PRIME


def fnv1a(data: Span[UInt8, _], start: UInt64 = FNV_OFFSET) -> UInt64:
    var h = start
    for b in data:
        h = fold(h, UInt64(b))
    return h
