"""The telemetry imports (ludens-engine #147, docs/telemetry.md): the collector the host sends batches and crash reports to,
and random bytes for the install id. Declared in wasm.toml `host_imports` (`os_*`).

    os_tel_collector(buf, cap) -> n   the collector's name (its URL on the web and Android, a directory natively) copied to
                                      `buf`: its length, 0 = this build has no collector (nothing is ever sent, the
                                      consent screen is not shown), -1 = longer than `cap`
    os_tel_send(ptr, len) -> 0        one message (an LTEL batch or an LCRS report) handed to the collector: 0 = taken
                                      (the web host POSTs it, Android posts it from a worker thread, the native host
                                      writes it as a file), -1 = no collector, -4 = the host's queue of unsent messages is
                                      full (try again later), -3 = longer than the host's limit (8 MiB)
    os_random(ptr, len) -> 0          `len` random bytes (crypto.getRandomValues, /dev/urandom, SecureRandom); -1 = none

`CollectorTransport` is the Transport (platform/transport.mojo) over the first two: send only, nothing is ever received."""
from std.ffi import external_call
from platform.transport import DELIVERY_RELIABLE_ORDERED, NET_FULL, NET_INVALID, NET_NO_PEER, NET_OK, Transport

comptime COLLECTOR_MAX_MESSAGE = 8 * 1024 * 1024


def os_tel_collector(buf: UInt64, cap: UInt64) -> Int32:
    return external_call["os_tel_collector", Int32](buf, cap)


def os_tel_send(ptr: UInt64, length: UInt64) -> Int32:
    return external_call["os_tel_send", Int32](ptr, length)


def os_random(ptr: UInt64, length: UInt64) -> Int32:
    return external_call["os_random", Int32](ptr, length)


def collector_name() -> String:
    """The host's collector, "" when it has none."""
    var buf = List[UInt8](length=1024, fill=0)
    var n = Int(os_tel_collector(UInt64(Int(buf.unsafe_ptr())), UInt64(len(buf))))
    if n <= 0:
        return String()
    buf.resize(n, 0)
    return String(StringSlice(unsafe_from_utf8=Span(buf)))


def random_bytes(n: Int) -> List[UInt8]:
    """`n` random bytes from the host; empty when it has none."""
    var b = List[UInt8](length=n, fill=0)
    if os_random(UInt64(Int(b.unsafe_ptr())), UInt64(n)) != 0:
        return List[UInt8]()
    return b^


struct CollectorTransport(Transport):
    var _full: Int

    def __init__(out self):
        self._full = 0

    def delivery(self) -> Int:
        return DELIVERY_RELIABLE_ORDERED

    def max_message(self) -> Int:
        return COLLECTOR_MAX_MESSAGE

    def send(mut self, ptr: UInt64, length: Int) -> Int:
        if length <= 0 or length > COLLECTOR_MAX_MESSAGE:
            return NET_INVALID
        var r = Int(os_tel_send(ptr, UInt64(length)))
        if r == 0:
            return NET_OK
        if r == NET_FULL:
            self._full += 1
            return NET_FULL
        if r == NET_INVALID:
            return NET_INVALID
        return NET_NO_PEER

    def poll(mut self, buf: UInt64, cap: Int) -> Int:
        return 0

    def dropped(self) -> Int:
        return 0

    def send_dropped(self) -> Int:
        return self._full

    def close(mut self):
        pass
