"""The hot-swap test module (ludens-engine #14): `app/hotswap.mojo` with C-ABI exports. Built once per version of the
game code with `-D HOTSWAP_KICK=<n>`; `HOTSWAP_VERSION` is only reported (`hs_version`) so the host can tell builds
apart."""
from std.sys import get_defined_int
from hotswap import (
    KICK_TENTHS, hs_empty_impl, hs_hash_impl, hs_load_impl, hs_new_impl, hs_save_impl, hs_tick_count_impl,
    hs_tick_with_impl,
)


@export
def hs_version() abi("C") -> Int32:
    return Int32(get_defined_int["HOTSWAP_VERSION", 0]())


@export
def hs_kick() abi("C") -> Int32:
    return Int32(KICK_TENTHS)


@export
def hs_new() abi("C") -> UInt64:
    return hs_new_impl()


@export
def hs_empty() abi("C") -> UInt64:
    return hs_empty_impl()


@export
def hs_tick(h: UInt64, n: Int32) abi("C") -> Int32:
    return hs_tick_with_impl(h, n, Int32(KICK_TENTHS))


@export
def hs_tick_with(h: UInt64, n: Int32, kick_tenths: Int32) abi("C") -> Int32:
    return hs_tick_with_impl(h, n, kick_tenths)


@export
def hs_hash(h: UInt64) abi("C") -> UInt64:
    return hs_hash_impl(h)


@export
def hs_ticks(h: UInt64) abi("C") -> Int64:
    return hs_tick_count_impl(h)


@export
def hs_save(h: UInt64, buf: UInt64, cap: UInt64) abi("C") -> Int64:
    return hs_save_impl(h, buf, cap)


@export
def hs_load(h: UInt64, buf: UInt64, n: UInt64) abi("C") -> Int32:
    return hs_load_impl(h, buf, n)
